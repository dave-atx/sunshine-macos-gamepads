/**
 * @file src/platform/macos/virtual_display.mm
 * @brief Definitions for the macOS virtual display Sunshine creates for a stream.
 *
 * Uses the private CGVirtualDisplay API (macOS 11+), the same one every macOS virtual display tool uses.
 * The display exists as long as Sunshine holds the CGVirtualDisplay object, and goes away with the process.
 */

// standard includes
#include <algorithm>
#include <chrono>
#include <cmath>
#include <mutex>
#include <thread>

// platform includes
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Foundation/Foundation.h>
#include <IOKit/pwr_mgt/IOPMLib.h>

// local includes
#include "src/logging.h"
#include "src/platform/macos/virtual_display.h"

using namespace std::literals;

// ---- Private CoreGraphics API ----------------------------------------------------------------

@class CGVirtualDisplay;

@interface CGVirtualDisplayDescriptor: NSObject
@property (retain, nonatomic) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int vendorID;
@property (retain, nonatomic) dispatch_queue_t queue;
@end

@interface CGVirtualDisplayMode: NSObject
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings: NSObject
@property (nonatomic) unsigned int hiDPI;
@property (retain, nonatomic) NSArray<CGVirtualDisplayMode *> *modes;
@end

@interface CGVirtualDisplay: NSObject
@property (readonly, nonatomic) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

// -----------------------------------------------------------------------------------------------

namespace platf::virtual_display {
  namespace {
    // A vendor id outside the range real panels use, and a fixed serial, so the display keeps the same
    // libdisplaydevice id (macos-cg-8362b26f6b4599bd) and macOS remembers its arrangement between streams.
    constexpr unsigned int vendor_id = 0x5644;  ///< Display vendor id ("VD").
    constexpr unsigned int product_id = 0x0001;  ///< Display product id.
    constexpr unsigned int serial_number = 0x53554E31;  ///< Fixed display serial ("SUN1").
    constexpr auto online_timeout = 5s;  ///< How long a new display may take to come online.
    constexpr auto offline_timeout = 10s;  ///< How long a removed display may take to go offline.
    constexpr auto poll_interval = 50ms;  ///< Interval between display state checks.
    constexpr auto mode_timeout = 2s;  ///< How long to wait for a new display's modes to be listed.
    constexpr auto after_unlock_delay = 3s;  ///< How long WindowServer settles after an unlock before a removal.

    /**
     * @brief The streaming display and its removal state. Guarded by state_mutex.
     */
    struct state_t {
      CGVirtualDisplay *display = nil;  ///< The display object, retained; the display exists while it does.
      CGDirectDisplayID display_id = kCGNullDirectDisplay;  ///< The display's CoreGraphics id.
      int width = 0;  ///< Mode width in pixels.
      int height = 0;  ///< Mode height in pixels.
      int fps = 0;  ///< Mode refresh rate.
      IOPMAssertionID assertion = kIOPMNullAssertionID;  ///< Display sleep assertion held while the display streams.
      bool pending = false;  ///< Removal waits for an unlock.
      dispatch_source_t pending_timer = nullptr;  ///< Checks for the unlock while a removal is pending.
      std::uint64_t generation = 0;  ///< Bumped whenever a pending removal is resolved, so stale checks do nothing.
    };

    std::mutex state_mutex;  ///< Guards state.
    state_t state;  ///< The streaming display.

    /**
     * @brief CGVirtualDisplay's own queue. It finishes a removal there, so nothing may block on this queue.
     * @return The queue.
     */
    dispatch_queue_t display_queue() {
      static dispatch_queue_t q = dispatch_queue_create("sunshine.virtual-display.callbacks", DISPATCH_QUEUE_SERIAL);
      return q;
    }

    /**
     * @brief Runs removals, which wait for the display to go offline. Never takes state_mutex, so prepare() can wait on it.
     * @return The queue.
     */
    dispatch_queue_t queue() {
      static dispatch_queue_t q = dispatch_queue_create("sunshine.virtual-display", DISPATCH_QUEUE_SERIAL);
      return q;
    }

    /**
     * @brief Watches for the unlock that lets a pending removal run. Takes state_mutex.
     * @return The queue.
     */
    dispatch_queue_t unlock_queue() {
      static dispatch_queue_t q = dispatch_queue_create("sunshine.virtual-display.unlock", DISPATCH_QUEUE_SERIAL);
      return q;
    }

    /**
     * @brief Whether a display is in the online list.
     * @param display_id Display to look for.
     * @return True if it is online.
     */
    bool display_is_online(CGDirectDisplayID display_id) {
      CGDirectDisplayID ids[32];
      uint32_t count = 0;
      if (CGGetOnlineDisplayList(32, ids, &count) != kCGErrorSuccess) {
        return false;
      }
      return std::find(ids, ids + count, display_id) != ids + count;
    }

    /**
     * @brief Whether the console session is locked, or there is none (the login window).
     * @return True if locked.
     */
    bool session_is_locked() {
      CFDictionaryRef session = CGSessionCopyCurrentDictionary();
      if (!session) {
        return true;  // no GUI session, e.g. at the login window
      }
      auto locked = (CFBooleanRef) CFDictionaryGetValue(session, CFSTR("CGSSessionScreenIsLocked"));
      bool result = locked && CFBooleanGetValue(locked);
      CFRelease(session);
      return result;
    }

    /**
     * @brief Why adding or removing a display is unsafe right now, if it is.
     *
     * WindowServer defers display hotplug while the session is locked or the displays sleep, and
     * processing it later has left WindowServer unable to stream any display until a forced restart.
     * Never force-wake the displays to get around this: that is what triggered it.
     */
    std::optional<std::string> unsafe_reason() {
      @autoreleasepool {
        // Test hook for the locked paths: touch $TMPDIR/sunshine-virtual-display-simulate-lock
        NSString *hook = [NSTemporaryDirectory() stringByAppendingPathComponent:@"sunshine-virtual-display-simulate-lock"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:hook]) {
          return "the Mac is locked (simulated)"s;
        }
      }
      if (session_is_locked()) {
        return "the Mac is locked"s;
      }
      if (CGDisplayIsAsleep(CGMainDisplayID())) {
        return "the displays are asleep"s;
      }
      return std::nullopt;
    }

    /**
     * @brief Wait up to offline_timeout for a removed display to go offline.
     * @param display_id Display that was removed.
     */
    void wait_offline(CGDirectDisplayID display_id) {
      const auto deadline = std::chrono::steady_clock::now() + offline_timeout;
      while (display_is_online(display_id) && std::chrono::steady_clock::now() < deadline) {
        std::this_thread::sleep_for(poll_interval);
      }
      if (display_is_online(display_id)) {
        BOOST_LOG(warning) << "Virtual display "sv << display_id << " still online 10 s after removal"sv;
      }
    }

    /**
     * @brief Stop waiting for an unlock and resolve the pending removal. Call with state_mutex held.
     */
    void cancel_pending_timer() {
      if (state.pending_timer) {
        dispatch_source_cancel(state.pending_timer);
        dispatch_release(state.pending_timer);
        state.pending_timer = nullptr;
      }
      state.pending = false;
      ++state.generation;
    }

    /**
     * @brief Detach the display from the state and remove it. Call with state_mutex held.
     * @param wait Wait until WindowServer has removed it, instead of finishing in the background.
     */
    void teardown(bool wait) {
      if (!state.display) {
        return;
      }
      cancel_pending_timer();
      // __block: under MRC a copied block (dispatch_async) retains captured objects, which kept the display
      // alive until the block finished, so it never went offline while the block waited for that.
      __block CGVirtualDisplay *display = state.display;
      const CGDirectDisplayID display_id = state.display_id;
      const IOPMAssertionID assertion = state.assertion;
      state.display = nil;
      state.display_id = kCGNullDirectDisplay;
      state.assertion = kIOPMNullAssertionID;

      BOOST_LOG(info) << "Removing virtual display "sv << display_id;
      auto remove = ^{
        [display release];
        // Keep display sleep off until WindowServer has actually removed it.
        wait_offline(display_id);
        if (assertion != kIOPMNullAssertionID) {
          IOPMAssertionRelease(assertion);
        }
        BOOST_LOG(info) << "Virtual display "sv << display_id << " removed"sv;
      };
      if (wait) {
        dispatch_sync(queue(), remove);
      } else {
        dispatch_async(queue(), remove);
      }
    }

    /**
     * @brief Hold display sleep off while the display streams, if not already. Call with state_mutex held.
     */
    void hold_display_awake() {
      if (state.assertion == kIOPMNullAssertionID) {
        // Display sleep is global, and usually locks the session.
        IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep, kIOPMAssertionLevelOn, CFSTR("Sunshine virtual display active"), &state.assertion);
      }
    }

    /**
     * @brief Create the display at a mode and select that mode. Call with state_mutex held and no display up.
     * @param width Width in pixels.
     * @param height Height in pixels.
     * @param fps Refresh rate.
     * @return An empty optional on success, else what failed.
     */
    std::optional<std::string> create(int width, int height, int fps) {
      @autoreleasepool {
        Class display_class = NSClassFromString(@"CGVirtualDisplay");
        if (!display_class) {
          return "virtual displays are not available on this version of macOS"s;
        }

        CGVirtualDisplayDescriptor *descriptor = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
        descriptor.name = @"Sunshine";
        descriptor.maxPixelsWide = (unsigned int) width;
        descriptor.maxPixelsHigh = (unsigned int) height;
        // Claim a 96 ppi panel: macOS marks the "default" mode from the physical size, and games and Wine
        // reset to that default on fullscreen changes. At 96 ppi the default is the native mode; denser
        // panels default to a smaller mode (2560x1440 at 163 ppi defaulted to 1280x720).
        // Limit: at 3840x2160 macOS marks 1920x1080 as default at any density.
        constexpr double mm_per_pixel = 25.4 / 96.0;
        descriptor.sizeInMillimeters = CGSizeMake(width * mm_per_pixel, height * mm_per_pixel);
        descriptor.vendorID = vendor_id;
        descriptor.productID = product_id;
        descriptor.serialNum = serial_number;
        descriptor.queue = display_queue();

        CGVirtualDisplay *display = [[display_class alloc] initWithDescriptor:descriptor];
        [descriptor release];
        if (!display || display.displayID == kCGNullDirectDisplay) {
          [display release];
          return "WindowServer refused to create the virtual display"s;
        }
        const CGDirectDisplayID display_id = display.displayID;

        // One mode at exactly the client's size.
        CGVirtualDisplaySettings *settings = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
        CGVirtualDisplayMode *mode = [[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:width height:height refreshRate:fps];
        settings.hiDPI = 0;
        settings.modes = @[mode];
        const BOOL applied = [display applySettings:settings];
        [mode release];
        [settings release];

        auto fail = [&](std::string message) {
          [display release];
          wait_offline(display_id);
          return std::optional {std::move(message)};
        };
        if (!applied) {
          return fail("failed to apply the virtual display mode");
        }

        const auto deadline = std::chrono::steady_clock::now() + online_timeout;
        while (!display_is_online(display_id)) {
          if (std::chrono::steady_clock::now() >= deadline) {
            return fail("the virtual display did not come online in time");
          }
          std::this_thread::sleep_for(poll_interval);
        }

        // A new display can land in a mirror set with an existing one; break that.
        if (CGDisplayIsInMirrorSet(display_id)) {
          CGDisplayConfigRef config;
          if (CGBeginDisplayConfiguration(&config) == kCGErrorSuccess) {
            CGConfigureDisplayMirrorOfDisplay(config, display_id, kCGNullDirectDisplay);
            CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly);
          }
        }

        // macOS adds its own standard modes up to the maximum and picks a default, so select ours. Right after
        // a display with the same serial was removed, the new one can come online before its modes are listed:
        // retry for a while.
        CGError mode_error = kCGErrorFailure;
        CFIndex mode_count = 0;
        bool found = false;
        const auto mode_deadline = std::chrono::steady_clock::now() + mode_timeout;
        do {
          CGDisplayModeRef chosen = nullptr;
          NSDictionary *options = @{(__bridge NSString *) kCGDisplayShowDuplicateLowResolutionModes: @YES};
          CFArrayRef modes = CGDisplayCopyAllDisplayModes(display_id, (__bridge CFDictionaryRef) options);
          mode_count = modes ? CFArrayGetCount(modes) : 0;
          for (CFIndex i = 0; i < mode_count; i++) {
            auto candidate = (CGDisplayModeRef) CFArrayGetValueAtIndex(modes, i);
            if (CGDisplayModeGetPixelWidth(candidate) == (size_t) width && CGDisplayModeGetPixelHeight(candidate) == (size_t) height && CGDisplayModeGetWidth(candidate) == (size_t) width && (!chosen || std::fabs(CGDisplayModeGetRefreshRate(candidate) - fps) < std::fabs(CGDisplayModeGetRefreshRate(chosen) - fps))) {
              chosen = candidate;
            }
          }
          found = chosen != nullptr;
          if (chosen) {
            CGDisplayConfigRef config;
            mode_error = CGBeginDisplayConfiguration(&config);
            if (mode_error == kCGErrorSuccess) {
              mode_error = CGConfigureDisplayWithDisplayMode(config, display_id, chosen, nullptr);
              if (mode_error == kCGErrorSuccess) {
                mode_error = CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly);
              } else {
                CGCancelDisplayConfiguration(config);
              }
            }
          }
          if (modes) {
            CFRelease(modes);
          }
          if (mode_error == kCGErrorSuccess) {
            break;
          }
          std::this_thread::sleep_for(poll_interval);
        } while (std::chrono::steady_clock::now() < mode_deadline);
        if (mode_error != kCGErrorSuccess) {
          BOOST_LOG(error) << "Virtual display "sv << display_id << ": " << mode_count << " modes listed, "sv
                           << (found ? "selecting "sv : "none at "sv) << width << 'x' << height << " failed (CGError "sv << mode_error << ')';
          return fail("could not select the client's mode on the virtual display");
        }

        state.display = display;
        state.display_id = display_id;
        state.width = width;
        state.height = height;
        state.fps = fps;
        return std::nullopt;
      }
    }
  }  // namespace

  void run_main_event_loop(const std::function<bool()> &should_stop) {
    @autoreleasepool {
      // Display change events reach CoreGraphics only through a running NSApplication; a bare CFRunLoop isn't
      // enough. LSUIElement keeps Sunshine out of the Dock; Accessory does the same for an unbundled binary.
      [NSApplication sharedApplication];
      [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
      std::function<bool()> stop_check = should_stop;
      NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                       repeats:YES
                                                         block:^(NSTimer *t) {
                                                           if (stop_check()) {
                                                             [t invalidate];
                                                             [NSApp stop:nil];
                                                             // stop: takes effect after the next event.
                                                             [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:YES];
                                                           }
                                                         }];
      (void) timer;
      [NSApp run];
    }
  }

  std::optional<std::string> prepare(int width, int height, int fps) {
    std::lock_guard lock {state_mutex};

    if (const auto reason = unsafe_reason()) {
      BOOST_LOG(warning) << "Not starting the stream on a virtual display: "sv << *reason;
      return "Can't start the stream: " + *reason + ". Unlock it, then start the stream again.";
    }
    if (width < 640 || height < 480 || width > 7680 || height > 4320 || fps < 24 || fps > 240) {
      BOOST_LOG(error) << "Unsupported virtual display mode "sv << width << 'x' << height << '@' << fps;
      return "The client's mode " + std::to_string(width) + 'x' + std::to_string(height) + '@' + std::to_string(fps) + " isn't supported by the virtual display.";
    }

    if (state.display) {
      if (state.width == width && state.height == height && state.fps == fps) {
        // E.g. the client reconnected: keep the display, so the game's windows stay put.
        if (state.pending) {
          BOOST_LOG(info) << "Keeping virtual display "sv << state.display_id << " that was waiting for removal"sv;
          cancel_pending_timer();
        } else {
          BOOST_LOG(info) << "Reusing virtual display "sv << state.display_id;
        }
        hold_display_awake();
        return std::nullopt;
      }
      // Unlocked now (checked above), so removing it is safe.
      teardown(true);
    }
    // Let a removal still running in the background finish: a new display with the same serial is
    // refused while the old one is online.
    dispatch_sync(queue(), ^ {});

    hold_display_awake();
    if (auto failure = create(width, height, fps)) {
      if (state.assertion != kIOPMNullAssertionID) {
        IOPMAssertionRelease(state.assertion);
        state.assertion = kIOPMNullAssertionID;
      }
      BOOST_LOG(error) << "Virtual display: "sv << *failure;
      return "Can't start the stream: " + *failure + '.';
    }
    BOOST_LOG(info) << "Virtual display "sv << state.display_id << " ready at "sv << width << 'x' << height << '@' << fps;
    return std::nullopt;
  }

  void release() {
    std::lock_guard lock {state_mutex};
    if (!state.display || state.pending) {
      return;
    }

    const auto reason = unsafe_reason();
    if (!reason) {
      teardown(false);
      return;
    }

    // Keep the display until it's safe to remove it, and let the Mac sleep normally meanwhile.
    BOOST_LOG(info) << "Keeping virtual display "sv << state.display_id << " until unlock: "sv << *reason;
    state.pending = true;
    if (state.assertion != kIOPMNullAssertionID) {
      IOPMAssertionRelease(state.assertion);
      state.assertion = kIOPMNullAssertionID;
    }
    const auto generation = state.generation;
    state.pending_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, unlock_queue());
    dispatch_source_set_timer(state.pending_timer, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), 2 * NSEC_PER_SEC, NSEC_PER_SEC / 2);
    dispatch_source_set_event_handler(state.pending_timer, ^{
      if (unsafe_reason()) {
        return;
      }
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, std::chrono::nanoseconds(after_unlock_delay).count()), unlock_queue(), ^{
        std::lock_guard inner {state_mutex};
        if (state.generation != generation || !state.pending || unsafe_reason()) {
          return;
        }
        teardown(false);
      });
    });
    dispatch_resume(state.pending_timer);
  }

  std::optional<CGDirectDisplayID> active_display() {
    std::lock_guard lock {state_mutex};
    if (!state.display || state.pending) {
      return std::nullopt;
    }
    return state.display_id;
  }

  bool removal_pending() {
    std::lock_guard lock {state_mutex};
    return state.pending;
  }

  std::optional<int> display_index(CGDirectDisplayID display_id) {
    CGDirectDisplayID ids[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, ids, &count) != kCGErrorSuccess) {
      return std::nullopt;
    }
    const CGDirectDisplayID main_id = CGMainDisplayID();
    if (display_id == main_id) {
      return 0;
    }
    int index = 1;
    for (uint32_t i = 0; i < count; i++) {
      if (ids[i] == main_id) {
        continue;
      }
      if (ids[i] == display_id) {
        return index;
      }
      ++index;
    }
    return std::nullopt;
  }

  int move_windows_onto(pid_t pid, CGRect bounds) {
    if (!AXIsProcessTrusted()) {
      static std::once_flag warned;
      std::call_once(warned, [] {
        BOOST_LOG(warning) << "Can't keep windows on the virtual display: Sunshine has no Accessibility permission"sv;
      });
      return 0;
    }

    int moved = 0;
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (!app) {
      return 0;
    }
    // Wine and some games answer slowly or not at all; don't hold up the capture loop for long.
    AXUIElementSetMessagingTimeout(app, 0.5f);
    CFArrayRef windows = nullptr;
    if (AXUIElementCopyAttributeValue(app, kAXWindowsAttribute, (CFTypeRef *) &windows) == kAXErrorSuccess && windows) {
      for (CFIndex i = 0; i < CFArrayGetCount(windows); i++) {
        auto window = (AXUIElementRef) CFArrayGetValueAtIndex(windows, i);
        CFTypeRef position_value = nullptr;
        CFTypeRef size_value = nullptr;
        CGPoint position {};
        CGSize size {};
        const bool known = AXUIElementCopyAttributeValue(window, kAXPositionAttribute, &position_value) == kAXErrorSuccess &&
                           AXUIElementCopyAttributeValue(window, kAXSizeAttribute, &size_value) == kAXErrorSuccess &&
                           AXValueGetValue((AXValueRef) position_value, (AXValueType) kAXValueCGPointType, &position) &&
                           AXValueGetValue((AXValueRef) size_value, (AXValueType) kAXValueCGSizeType, &size);
        if (position_value) {
          CFRelease(position_value);
        }
        if (size_value) {
          CFRelease(size_value);
        }
        const CGRect frame {position, size};
        if (!known || CGRectContainsRect(bounds, frame) || CGPointEqualToPoint(position, bounds.origin)) {
          continue;
        }
        // Center a window that fits, such as a launcher or a loading window, as it would open on a screen of its
        // own; a larger one goes to the corner so its top-left part shows.
        CGPoint target = bounds.origin;
        if (size.width <= bounds.size.width && size.height <= bounds.size.height) {
          target.x += std::floor((bounds.size.width - size.width) / 2);
          target.y += std::floor((bounds.size.height - size.height) / 2);
        }
        AXValueRef target_value = AXValueCreate((AXValueType) kAXValueCGPointType, &target);
        if (AXUIElementSetAttributeValue(window, kAXPositionAttribute, target_value) == kAXErrorSuccess) {
          BOOST_LOG(info) << "Moved a "sv << size.width << 'x' << size.height << " window of pid "sv << pid << " from ("sv << position.x << ',' << position.y
                          << ") to ("sv << target.x << ',' << target.y << ") on the virtual display"sv;
          ++moved;
        }
        CFRelease(target_value);
      }
      CFRelease(windows);
    }
    if (moved > 0) {
      // Like a window opening on the display: bring the app to the front, so it gets the input.
      AXUIElementSetAttributeValue(app, kAXFrontmostAttribute, kCFBooleanTrue);
    }
    CFRelease(app);
    return moved;
  }
}  // namespace platf::virtual_display
