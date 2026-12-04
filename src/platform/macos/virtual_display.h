/**
 * @file src/platform/macos/virtual_display.h
 * @brief Declarations for the macOS virtual display Sunshine creates for a stream.
 */
#pragma once

// standard includes
#include <functional>
#include <optional>
#include <string>

// platform includes
#include <CoreGraphics/CoreGraphics.h>

namespace platf::virtual_display {
  /**
   * @brief Run the main thread's event loop as an app until `should_stop` returns true.
   *
   * CoreGraphics only updates a process's view of the displays (their modes, for one) from window server events
   * delivered to the main run loop of an app. Without this, a display added after the process first used
   * CoreGraphics lists no modes, so the virtual display's mode can't be selected. The tray runs such a loop
   * already; call this on the main thread when it doesn't run.
   *
   * @param should_stop Checked about twice a second.
   */
  void run_main_event_loop(const std::function<bool()> &should_stop);

  /**
   * @brief Create the streaming display at the client's mode, or keep the one already up at that mode.
   *
   * Refuses while the Mac is locked or its displays are asleep: adding or removing a display then is
   * deferred by WindowServer, and processing it later has wedged WindowServer until a forced restart.
   * A display whose removal is waiting for an unlock is reused if the mode matches.
   *
   * @param width Client width in pixels.
   * @param height Client height in pixels.
   * @param fps Client frame rate.
   * @return An empty optional on success, or the reason it failed, worded for the client.
   */
  std::optional<std::string> prepare(int width, int height, int fps);

  /**
   * @brief Remove the streaming display.
   *
   * Removes it in the background when that is safe. While the Mac is locked or asleep it keeps the
   * display, lets the Mac sleep, and removes it a few seconds after unlock. Does nothing without one.
   */
  void release();

  /**
   * @brief The streaming display, if one is up and not waiting for removal.
   * @return Its display id.
   */
  std::optional<CGDirectDisplayID> active_display();

  /**
   * @brief Whether a removal is waiting for the Mac to unlock.
   *
   * Nothing may force-wake the displays meanwhile.
   * @return True while a removal is pending.
   */
  bool removal_pending();

  /**
   * @brief Where a display falls in the order Wine numbers monitors: the main display first, then the
   *        other online displays in CoreGraphics' order.
   * @param display_id Display to look for.
   * @return Its zero-based index, or an empty optional if it isn't online.
   */
  std::optional<int> display_index(CGDirectDisplayID display_id);

  /**
   * @brief Move an application's windows that aren't wholly on a display onto it: centered if they fit, else
   *        to its top-left corner.
   *
   * Uses the Accessibility API, so it needs the same permission as Sunshine's mouse and keyboard input.
   * Windows already inside the display, and windows already at its corner (larger than it), are left alone.
   *
   * @param pid Application process.
   * @param bounds Display bounds in global coordinates (points).
   * @return The number of windows moved.
   */
  int move_windows_onto(pid_t pid, CGRect bounds);
}  // namespace platf::virtual_display
