/**
 * @file tests/unit/platform/macos/test_virtual_display.mm
 * @brief Unit tests for src/platform/macos/virtual_display.*.
 *
 * libvirtualdisplay creates and removes the display, and tests/unit/test_virtual_display.cpp covers Sunshine's use
 * of it with a fake backend. These cover the macOS helpers around it, without creating a display.
 */
// Only compile these tests on macOS
#ifdef __APPLE__
  // test includes
  #include "../../../tests_common.h"

  // standard includes
  #include <optional>

  // local includes
  #include <src/platform/macos/virtual_display.h>

TEST(MacVirtualDisplayHelpersTest, MainDisplayIsIndexZero) {
  EXPECT_EQ(platf::virtual_display::display_index(CGMainDisplayID()), std::optional {0});
  EXPECT_FALSE(platf::virtual_display::display_index(0xFFFFFFF0).has_value());
}

TEST(MacVirtualDisplayHelpersTest, MovingWindowsOfMissingProcessDoesNothing) {
  EXPECT_EQ(platf::virtual_display::move_windows_onto(-1, CGRectMake(0, 0, 1920, 1080)), 0);
}
#endif
