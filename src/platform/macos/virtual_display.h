/**
 * @file src/platform/macos/virtual_display.h
 * @brief Declarations for the macOS helpers Sunshine's virtual display needs.
 *
 * libvirtualdisplay creates and removes the display; these cover what it can't do for the process, and keeping
 * the windows of an app's capture-apps on the display.
 */
#pragma once

// standard includes
#include <functional>
#include <optional>
#include <utility>
#include <vector>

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
  /**
   * @brief Where each display sat, to put the displays back with restore_display_origins.
   */
  using display_origins_t = std::vector<std::pair<CGDirectDisplayID, CGPoint>>;

  /**
   * @brief Make a display the main display, the one with the menu bar and Dock, by moving every display so it sits
   *        at the origin, as dragging the menu bar in System Settings does.
   *
   * Applied for this process only (kCGConfigureForAppOnly), so macOS puts the displays back if Sunshine exits or
   * crashes. Don't call it while the session is locked or the displays are asleep.
   *
   * @param display_id Display to make main.
   * @return Where the displays were; empty if the display was main already. An empty optional if it failed.
   */
  std::optional<display_origins_t> make_main_display(CGDirectDisplayID display_id);

  /**
   * @brief Put displays back where make_main_display found them. Displays that are gone are skipped.
   * @param origins What make_main_display returned.
   * @return True if the displays were moved back.
   */
  bool restore_display_origins(const display_origins_t &origins);

  /**
   * @brief Check whether the session is locked. Display sleep sets the same flag.
   * @return True if locked, or if there is no session.
   */
  bool session_locked();
}  // namespace platf::virtual_display
