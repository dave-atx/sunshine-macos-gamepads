/**
 * @file tests/unit/platform/macos/test_virtual_display.mm
 * @brief Unit tests for src/platform/macos/virtual_display.*.
 *
 * None of these create a display: the paths that would are refused before reaching WindowServer.
 */
// Only compile these tests on macOS
#ifdef __APPLE__
  // test includes
  #include "../../../tests_common.h"

  // standard includes
  #include <algorithm>
  #include <atomic>
  #include <chrono>
  #include <functional>
  #include <thread>

  // platform includes
  #import <Foundation/Foundation.h>

  // local includes
  #include <src/config.h>
  #include <src/display_device.h>
  #include <src/platform/macos/virtual_display.h>
  #include <src/rtsp.h>

namespace {
  /**
   * @brief Makes the virtual display code see a locked Mac while it exists.
   */
  struct simulated_lock_t {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"sunshine-virtual-display-simulate-lock"];

    simulated_lock_t() {
      [[NSFileManager defaultManager] createFileAtPath:path contents:[NSData data] attributes:nil];
    }

    ~simulated_lock_t() {
      [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    }

    simulated_lock_t(const simulated_lock_t &) = delete;
    simulated_lock_t &operator=(const simulated_lock_t &) = delete;
  };

  /**
   * @brief Whether a display is in the online list. CGDisplayIsOnline() keeps answering true for a removed display.
   */
  bool is_online(CGDirectDisplayID display_id) {
    CGDirectDisplayID ids[32];
    uint32_t count = 0;
    CGGetOnlineDisplayList(32, ids, &count);
    return std::find(ids, ids + count, display_id) != ids + count;
  }

  /**
   * @brief Run `body` on another thread while the main thread runs the event loop, as in Sunshine.
   *
   * Without the loop, displays added after this process first used CoreGraphics list no modes.
   */
  void with_main_event_loop(const std::function<void()> &body) {
    std::atomic<bool> done {false};
    std::thread worker([&] {
      body();
      done = true;
    });
    platf::virtual_display::run_main_event_loop([&] {
      return done.load();
    });
    worker.join();
  }
}  // namespace

TEST(VirtualDisplayTest, RefusesWhileLocked) {
  simulated_lock_t lock;
  const auto error = platf::virtual_display::prepare(1920, 1080, 60);
  ASSERT_TRUE(error.has_value());
  EXPECT_NE(error->find("locked"), std::string::npos) << *error;
  EXPECT_FALSE(platf::virtual_display::active_display().has_value());
}

TEST(VirtualDisplayTest, RefusesUnsupportedModes) {
  // Whether the refusal names the mode or the lock depends on the machine's state; either way nothing is created.
  EXPECT_TRUE(platf::virtual_display::prepare(320, 240, 60).has_value());
  EXPECT_TRUE(platf::virtual_display::prepare(1920, 1080, 1000).has_value());
  EXPECT_FALSE(platf::virtual_display::active_display().has_value());
}

TEST(VirtualDisplayTest, ReleaseWithoutDisplayIsHarmless) {
  platf::virtual_display::release();
  EXPECT_FALSE(platf::virtual_display::removal_pending());
  EXPECT_FALSE(platf::virtual_display::active_display().has_value());
  EXPECT_TRUE(display_device::virtual_display_environment().empty());
}

TEST(VirtualDisplayTest, MainDisplayIsIndexZero) {
  EXPECT_EQ(platf::virtual_display::display_index(CGMainDisplayID()), std::optional {0});
  EXPECT_FALSE(platf::virtual_display::display_index(0xFFFFFFF0).has_value());
}

TEST(VirtualDisplayTest, MovingWindowsOfMissingProcessDoesNothing) {
  EXPECT_EQ(platf::virtual_display::move_windows_onto(-1, CGRectMake(0, 0, 1920, 1080)), 0);
}

/**
 * Creates a real display, so it is disabled by default. Run it on an unlocked Mac with
 * --gtest_also_run_disabled_tests --gtest_filter='*VirtualDisplayTest*'.
 */
TEST(VirtualDisplayTest, DISABLED_CreatesReusesAndRemovesDisplay) {
  with_main_event_loop([] {
    ASSERT_FALSE(platf::virtual_display::prepare(1920, 1080, 60).has_value());
    const auto first = platf::virtual_display::active_display();
    ASSERT_TRUE(first.has_value());
    EXPECT_EQ(CGDisplayPixelsWide(*first), 1920u);
    EXPECT_EQ(CGDisplayPixelsHigh(*first), 1080u);
    EXPECT_NE(CGMainDisplayID(), *first);
    EXPECT_EQ(display_device::map_output_name("anything"), std::to_string(*first));
    const auto environment = display_device::virtual_display_environment();
    ASSERT_EQ(environment.size(), 2u);
    EXPECT_EQ(environment[0].second, std::to_string(*first));
    EXPECT_EQ(environment[1].second, std::to_string(*platf::virtual_display::display_index(*first)));

    // Same mode: the same display. Another mode: a new one.
    ASSERT_FALSE(platf::virtual_display::prepare(1920, 1080, 60).has_value());
    EXPECT_EQ(platf::virtual_display::active_display(), first);
    ASSERT_FALSE(platf::virtual_display::prepare(2560, 1440, 60).has_value());
    const auto second = platf::virtual_display::active_display();
    ASSERT_TRUE(second.has_value());
    EXPECT_EQ(CGDisplayPixelsWide(*second), 2560u);

    platf::virtual_display::release();
    EXPECT_FALSE(platf::virtual_display::active_display().has_value());
    // Removal finishes in the background; a new prepare waits for it.
    for (int i = 0; i < 200 && is_online(*second); i++) {
      std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }
    EXPECT_FALSE(is_online(*second));
  });
}

/**
 * Creates a real display, so it is disabled by default. Stops while "locked", then "unlocks".
 */
TEST(VirtualDisplayTest, DISABLED_DefersRemovalUntilUnlock) {
  with_main_event_loop([] {
    ASSERT_FALSE(platf::virtual_display::prepare(1920, 1080, 60).has_value());
    const auto display = platf::virtual_display::active_display();
    ASSERT_TRUE(display.has_value());
    {
      simulated_lock_t lock;
      platf::virtual_display::release();
      EXPECT_TRUE(platf::virtual_display::removal_pending());
      std::this_thread::sleep_for(std::chrono::seconds(3));
      EXPECT_TRUE(is_online(*display));
    }
    // About 2 s to notice the unlock, 3 s to settle, then the removal.
    for (int i = 0; i < 300 && is_online(*display); i++) {
      std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }
    EXPECT_FALSE(is_online(*display));
    EXPECT_FALSE(platf::virtual_display::removal_pending());
  });
}

TEST(VirtualDisplayTest, DisabledOptionCreatesNothing) {
  config::video_t video_config {};
  video_config.virtual_display = false;
  rtsp_stream::launch_session_t session {};
  session.width = 1920;
  session.height = 1080;
  session.fps = 60;
  EXPECT_FALSE(display_device::prepare_virtual_display(video_config, session).has_value());
  EXPECT_FALSE(platf::virtual_display::active_display().has_value());
}
#endif
