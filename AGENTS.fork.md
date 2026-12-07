# Notes for agents: this fork

Rules for the macOS changes this fork carries on top of upstream Sunshine. Upstream's rules in `AGENTS.md` still apply.
The reasons behind the code-level ones are in comments next to the code (`src/display_device.cpp`,
`src/platform/macos/virtual_display.{h,mm}`, and libvirtualdisplay's macOS backend).

## Docs

- List every user-visible change in `README.md` and in the top section of `CHANGELOG.fork.md`.
- New config options also go in `docs/configuration.md`, `config_tabs.json` and `en.json`; `ConfigConsistencyTest`
  fails otherwise.

## Virtual display

- **Never add or remove a display while the Mac is locked or its displays are asleep, and never force-wake the
  displays** (`IOPMAssertionDeclareUserActivity`, `display_device::wake_display`) while a removal waits for an unlock.
  Doing both once wedged WindowServer until a forced restart. libvirtualdisplay (pinned in `package-lock.cmake`)
  refuses to create a display while locked or asleep and defers removal; Sunshine holds it through a
  `DisplayBackend` lease in `display_device.cpp`. Change that behavior in libvirtualdisplay, not here.
- Keep `run_main_event_loop()` on the main thread when the tray is off. Without `[NSApp run]`, CoreGraphics lists no
  modes for displays added later.
- To check whether a display is online, use `CGGetOnlineDisplayList()`, not `CGDisplayIsOnline()`.
- The macOS sources build without ARC. Capture an Objective-C object as `__block` in a block passed to
  `dispatch_async` if the block releases it.

## Tests

- `tests/unit/test_virtual_display.cpp` covers the lifecycle with libvirtualdisplay's `FakeDisplayBackend`; nothing in
  Sunshine's tests creates a real display. libvirtualdisplay's own tests cover the macOS backend.
