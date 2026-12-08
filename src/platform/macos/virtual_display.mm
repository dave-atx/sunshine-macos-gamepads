/**
 * @file src/platform/macos/virtual_display.mm
 * @brief Definitions for the macOS helpers Sunshine's virtual display needs.
 */
// standard includes
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <mutex>

// platform includes
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>

// local includes
#include "src/logging.h"
#include "src/platform/macos/virtual_display.h"

namespace platf::virtual_display {
  using namespace std::literals;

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

  namespace {
    /**
     * @brief Move displays in one transaction, for this process only.
     * @param origins Each display and where to put it.
     * @return True if macOS applied it.
     */
    bool configure_origins(const display_origins_t &origins) {
      CGDisplayConfigRef config {};
      if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) {
        return false;
      }
      for (const auto &[id, origin] : origins) {
        if (CGConfigureDisplayOrigin(config, id, static_cast<int32_t>(origin.x), static_cast<int32_t>(origin.y)) != kCGErrorSuccess) {
          CGCancelDisplayConfiguration(config);
          return false;
        }
      }
      return CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly) == kCGErrorSuccess;
    }

    /**
     * @brief Get the active displays that aren't mirrors of another, with where they sit.
     * @return The displays and their origins.
     */
    display_origins_t current_origins() {
      std::array<CGDirectDisplayID, 32> ids {};
      std::uint32_t count = 0;
      display_origins_t origins;
      if (CGGetActiveDisplayList(static_cast<std::uint32_t>(ids.size()), ids.data(), &count) != kCGErrorSuccess) {
        return origins;
      }
      for (std::uint32_t i = 0; i < count; ++i) {
        if (CGDisplayMirrorsDisplay(ids[i]) == kCGNullDirectDisplay) {
          origins.emplace_back(ids[i], CGDisplayBounds(ids[i]).origin);
        }
      }
      return origins;
    }
  }  // namespace

  std::optional<display_origins_t> make_main_display(const CGDirectDisplayID display_id) {
    // Look the display up first: CGDisplayIsMain says yes for an id that isn't online.
    const auto before = current_origins();
    const auto target = std::find_if(before.begin(), before.end(), [display_id](const auto &entry) {
      return entry.first == display_id;
    });
    if (target == before.end()) {
      return std::nullopt;
    }
    // The main display is the one at (0, 0); shift every display by the same amount to keep the arrangement.
    const CGPoint shift = target->second;
    if (shift.x == 0 && shift.y == 0) {
      return display_origins_t {};
    }
    display_origins_t moved;
    for (const auto &[id, origin] : before) {
      moved.emplace_back(id, CGPointMake(origin.x - shift.x, origin.y - shift.y));
    }
    if (!configure_origins(moved)) {
      return std::nullopt;
    }
    return before;
  }

  bool restore_display_origins(const display_origins_t &origins) {
    const auto now = current_origins();
    display_origins_t still_here;
    for (const auto &entry : origins) {
      if (std::any_of(now.begin(), now.end(), [&entry](const auto &active) {
            return active.first == entry.first;
          })) {
        still_here.push_back(entry);
      }
    }
    return still_here.empty() || configure_origins(still_here);
  }

  bool session_locked() {
    const CFDictionaryRef session = CGSessionCopyCurrentDictionary();
    if (!session) {
      return true;
    }
    const auto locked = static_cast<CFBooleanRef>(CFDictionaryGetValue(session, CFSTR("CGSSessionScreenIsLocked")));
    const bool result = locked && CFBooleanGetValue(locked);
    CFRelease(session);
    return result;
  }
}  // namespace platf::virtual_display
