// Prints a timestamp each time a HID gamepad's X axis changes, for latency.py.
//
// Usage: observer [VENDOR PRODUCT]   (hex, default 045E 0B13: OJD's SDLCompatible persona)
//
// Prints "ready" when a matching device appears, then "<CLOCK_UPTIME_RAW ns> <x in -1...1>" per X change.
// IOHIDManager rather than GameController, which throttles events for background processes.
import Foundation
import IOKit.hid

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
let vendor = args.count > 2 ? Int(args[1], radix: 16) ?? 0x045E : 0x045E
let product = args.count > 2 ? Int(args[2], radix: 16) ?? 0x0B13 : 0x0B13

func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(
  manager, [kIOHIDVendorIDKey: vendor, kIOHIDProductIDKey: product] as CFDictionary)
IOHIDManagerRegisterDeviceMatchingCallback(manager, { _, _, _, _ in print("ready") }, nil)
IOHIDManagerRegisterInputValueCallback(
  manager,
  { _, _, _, value in
    let element = IOHIDValueGetElement(value)
    guard IOHIDElementGetUsagePage(element) == UInt32(kHIDPage_GenericDesktop),
      IOHIDElementGetUsage(element) == UInt32(kHIDUsage_GD_X)
    else { return }
    let lo = Double(IOHIDElementGetLogicalMin(element))
    let hi = Double(IOHIDElementGetLogicalMax(element))
    let v = (Double(IOHIDValueGetIntegerValue(value)) - lo) / (hi - lo) * 2 - 1
    print("\(now()) \(String(format: "%.3f", v))")
  }, nil)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
if result != kIOReturnSuccess { print("open failed \(result)") }
RunLoop.main.run()
