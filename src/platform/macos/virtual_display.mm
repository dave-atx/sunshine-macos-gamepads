/**
 * @file src/platform/macos/virtual_display.mm
 * @brief Definitions for the macOS helpers Sunshine's virtual display needs.
 */
// standard includes
#include <cmath>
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
}  // namespace platf::virtual_display
