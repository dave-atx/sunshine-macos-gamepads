# Changelog

Changes in this fork, relative to upstream [Sunshine](https://github.com/SunshineStream/Sunshine). Upstream's own
history is in [docs/changelog.md](docs/changelog.md).

## [Unreleased]

Rebased on upstream Sunshine `master` as of 2026-12-27 (`a8168c25`), plus the latest review fixes for
[SunshineStream/Sunshine#6246](https://github.com/SunshineStream/Sunshine/pull/6246) and
[SunshineStream/Sunshine#6252](https://github.com/SunshineStream/Sunshine/pull/6252), and fixes for the problems
found in this fork's virtual display code in the review of
[SunshineStream/Sunshine#6392](https://github.com/SunshineStream/Sunshine/pull/6392).

### Added

- **Check for Updates in the tray**, from upstream, checks this fork's releases. Background checks are off unless you
  set `update_check_interval`.

### Fixed

- **The web UI's home page offers this fork's releases.** It compared your version with upstream's, whose app doesn't
  have this fork's changes.
- **A stream of a virtual display never switches to a physical one when the virtual display is released.** If closing
  the app released the display just as capture started or restarted, the client could be shown your real screen. The
  stream now ends instead.
- **A client that gave up connecting no longer takes the next client's display down.** Undoing its display changes
  could run after the next launch had set its own display up; the next launch is now told to try again until it's done.
- **Launches no longer get stuck on "Another client is starting a stream".** The timeout for a client that never
  connects could be cancelled by the client before it.
- **Closing an app while a resume changes the virtual display's mode no longer crashes Sunshine.** The resume is
  refused with a message instead.

## [2026.12.8] — 2026-12-17

Rebased on upstream Sunshine `master` as of 2026-12-17 (`30662b32`), which now includes
[SunshineStream/Sunshine#6253](https://github.com/SunshineStream/Sunshine/pull/6253), plus the review fixes for
[SunshineStream/Sunshine#6246](https://github.com/SunshineStream/Sunshine/pull/6246) and
[SunshineStream/Sunshine#6252](https://github.com/SunshineStream/Sunshine/pull/6252).

### Fixed

- **Quitting Sunshine while it's still starting up no longer risks a crash during the display restore.** A forced
  shutdown that began restoring the display could use settings Sunshine had already cleaned up; Sunshine now waits
  for that restore to finish before it exits.

## [2026.12.7] — 2026-12-08

Choose per app whether a stream uses the physical display or a virtual one, and how the game gets onto it. Rebased
on upstream Sunshine `master` as of 2026-12-07 (`dd2d240c`, with [SunshineStream/Sunshine#6249](https://github.com/SunshineStream/Sunshine/pull/6249) merged), plus the fixes going upstream in
[SunshineStream/Sunshine#6252](https://github.com/SunshineStream/Sunshine/pull/6252) and
[SunshineStream/Sunshine#6253](https://github.com/SunshineStream/Sunshine/pull/6253). Tested on macOS 27.2 (Apple
silicon) with the unit tests, and streaming LIMBO+ (`"virtual"`) and Mass Effect Legendary Edition through Wine
(`"virtual-move"`) to Moonlight, switching between them.

### Added

- **Per-app display.** An app in `apps.json` can set `display`, and the web UI's app editor sets it under Display:
  `"physical"` streams the physical display without a virtual one, `"virtual"` makes the virtual display the main
  display (menu bar and Dock) so the app opens on it, and `"virtual-move"` moves the `capture-apps` apps' windows
  onto the virtual display, as 2026.12.5 did for Wine games. `"virtual"` is for native Mac games, including
  fullscreen ones, which open on the main display and can't be moved. Your displays move back when the stream ends,
  or when Sunshine quits. Apps without `display` follow Stream a virtual display, as before.
- **The web UI lists `SUNSHINE_VIRTUAL_DISPLAY_ID` and `SUNSHINE_VIRTUAL_DISPLAY_INDEX`** with the other
  environment variables app commands get.

### Changed

- **Stream a virtual display is now the default for apps whose Display is Default**, and is labeled that way.
- **`capture-apps` only applies with `"display": "virtual-move"`.** Add `"display": "virtual-move"` to games that
  set `capture-apps`; without it they now stream the whole display.

### Fixed

- **A stream that hangs while disconnecting no longer leaves the physical displays off.** A stuck encoder triggers
  a forced shutdown when the client disconnects, and that shutdown now restores the display settings too, the same
  as the one on quit (SunshineStream/Sunshine#6246).
- **Stream notifications name the app being streamed.** They kept naming the first app streamed since Sunshine
  started ([SunshineStream/Sunshine#6253](https://github.com/SunshineStream/Sunshine/pull/6253)).
- **A stream that fails to start no longer takes Sunshine down.** A new session could be stopped as timed out
  before Moonlight connected, and Sunshine then waited 10 seconds for its first ping, which the hang check treats as
  stuck and shuts Sunshine down ("Hang detected!")
  ([SunshineStream/Sunshine#6252](https://github.com/SunshineStream/Sunshine/pull/6252)).

### Removed

- **The `capture_apps` setting.** Per-app lists replace it, and it made Desktop stream only black. Sunshine ignores
  it in `sunshine.conf`.

## [2026.12.6] — 2026-12-07

Adds the review fix for [SunshineStream/Sunshine#6249](https://github.com/SunshineStream/Sunshine/pull/6249).

### Fixed

- **A frame VideoToolbox drops is no longer skipped over.** The encoder could report a dropped frame without an
  error, or finish a frame ahead of an earlier one that then failed, and the client got frames that depend on one it
  never received (corrupted video until the next keyframe). Either now restarts the encoder on a keyframe.

## [2026.12.5] — 2026-12-07

Adds [SunshineStream/Sunshine#6249](https://github.com/SunshineStream/Sunshine/pull/6249), and the virtual display
lifecycle fixes from the review of
[SunshineStream/Sunshine#6247](https://github.com/SunshineStream/Sunshine/issues/6247). libvirtualdisplay now comes
from LizardByte's `master`, where [LizardByte/libvirtualdisplay#30](https://github.com/LizardByte/libvirtualdisplay/pull/30)
merged; the code is the same as in 2026.12.4.

### Added

- **Per-app `capture-apps`.** An app in `apps.json` can set which apps' windows the stream shows, replacing the
  `capture_apps` setting while it runs; `"capture-apps": []` shows the whole display. With `capture_apps = [wine]`,
  Desktop and Steam Big Picture used to stream only black. To filter only the games, clear the setting and add
  `"capture-apps": ["wine"]` to each game.

### Changed

- **4K60 with VideoToolbox.** Apple silicon now uses the standard HEVC encoder instead of the low-latency one, which
  topped out around 45 fps at 4K, and keeps up to 2 frames in flight instead of encoding one at a time. On an M3 Pro
  with full-screen motion, 4K60 HEVC went from 34 fps with dropped frames to 60 fps with none. H.264 at 4K is still
  limited to about 30 fps by the hardware.
- **Launching while another client is starting a stream** now fails with "Another client is starting a stream. Try
  again in a moment." It used to change the display under the first client.
- **With Virtual Display on, a launch fails if virtual displays aren't available**, with a message to turn the
  option off, instead of streaming a physical display.

### Fixed

- **A failed launch or resume no longer leaves a virtual display it changed**, and a launch whose client never
  connects removes its display after the timeout. The app keeps running.
- **A virtual display that takes more than 15 seconds to come up** fails the launch with a message to try again, and
  is removed when it does come up.
- **Capture no longer starts on a physical screen** when macOS lists a new virtual display late.

## [2026.12.4] — 2026-12-07

Rebased on upstream Sunshine `master` as of 2026-12-07 (`3fb19ad2`), which now has the fork's privacy indicator fix
([SunshineStream/Sunshine#6160](https://github.com/SunshineStream/Sunshine/pull/6160)) and legacy codec test
([SunshineStream/Sunshine#6240](https://github.com/SunshineStream/Sunshine/pull/6240)). Tested on macOS 27.2 (Apple
silicon) with the unit tests, and streaming to Moonlight with the virtual display: launch, resume at the same and
another mode, quit, locked and asleep refusals, removal after unlock, a display disabled mid-stream, and stopping
Sunshine mid-stream.

### Changed

- **The virtual display comes from LizardByte's
  [libvirtualdisplay](https://github.com/LizardByte/libvirtualdisplay)**, through its `DisplayBackend` API, instead
  of the fork's own code. The macOS backend is
  [LizardByte/libvirtualdisplay#30](https://github.com/LizardByte/libvirtualdisplay/pull/30); this build pins it from
  that PR's branch. It also reports the mode macOS actually applied, and tells Moonlight when the previous display is
  still being removed instead of failing.

  The display now has libvirtualdisplay's identity (vendor `0x4C84`) instead of the fork's (`0x5644`), so macOS sees
  it as a new display: if you arranged it in System Settings > Displays, arrange it once more. Scripts that look for
  the display by vendor id need the new one.

### Fixed

- **A stream no longer switches to one of your screens if its virtual display goes away**, for example because
  another app disabled it. Capture used to fall back to the main display, streaming it with no error; now the stream
  ends, and the next launch or resume makes a new display.
- **Stopping Sunshine mid-stream** (Ctrl-C, or a service stop) no longer restores the display settings and removes
  the virtual display while capture is still running, which made capture restart during shutdown. The fix isn't
  specific to the virtual display, so it's going upstream on its own
  ([SunshineStream/Sunshine#6246](https://github.com/SunshineStream/Sunshine/pull/6246)). If a stuck stream keeps
  Sunshine from stopping, the forced exit after 10 seconds now restores the display settings first.

## [2026.12.3] — 2026-12-06

Rebased on upstream Sunshine `master` as of 2026-12-06 (`4126fbef`), plus
[SunshineStream/Sunshine#6239](https://github.com/SunshineStream/Sunshine/pull/6239). Tested with the unit tests on
macOS 27.2 (Apple silicon).

### Added

- **A menu bar icon, without Qt.** The release now has the tray, built against an AppKit backend for LizardByte's
  `tray` library instead of Qt, so it adds about 0.3 MB where Qt adds about 62 MB. The backend isn't in upstream's
  `tray` yet. To build it yourself, configure with `-DSUNSHINE_ENABLE_TRAY=ON -DTRAY_BACKEND=native` and point
  `CPM_tray_SOURCE` at a checkout of
  [dave-atx/tray's `macos-native-backend` branch](https://github.com/dave-atx/tray/tree/macos-native-backend).

### Changed

- With `ojd_gamepads = enabled`, the menu bar icon leaves out the Virtual HID Broker submenu and doesn't post the
  broker's license or version notifications at startup, since OpenJoystickDriver publishes the gamepads. The
  version warning still goes to the log.

- The app is about 36 MB smaller. It no longer links ICU, which nothing used, and building no longer needs `icu4c`.
  Merged upstream as [SunshineStream/Sunshine#6235](https://github.com/SunshineStream/Sunshine/pull/6235).

## [2026.12.2] — 2026-12-05

Rebased on upstream Sunshine `master` as of 2026-12-05 (`13ca613c`). Tested with the unit tests on macOS 27.2
(Apple silicon).

### Fixed

- The content filter refresh that runs every 2 s could send an update to a stream that had just been stopped, if
  the stream ended while the refresh was looking up windows. It now checks again just before sending.

## [2026.12.1] — 2026-12-03

A virtual display for each stream. Same upstream base as 2026.12.0 (`10383ad0`). Tested on macOS 27.2 (Apple
silicon), streaming Mass Effect through Wine to an Apple TV at 1080p60.

### Added

- **`virtual_display`** (macOS): with `virtual_display = enabled`, a stream gets a display made at the client's
  resolution and frame rate (CoreGraphics' private `CGVirtualDisplay` API, as other macOS virtual display tools use),
  streams it instead of a physical display, and removes it when the stream ends. It sits next to the other displays,
  so the desktop, Dock and menu bar stay where they are. Its id is stable across streams, so macOS remembers where
  it goes. No separate tool or prep commands are needed. In the web UI under Configuration > Audio/Video.
  - With `capture_apps` set, windows of those apps that aren't wholly on the virtual display are moved onto it
    every 2 s: centered if they fit, else to its top-left corner (Accessibility API, which input already needs).
    Apps without a monitor setting, like game launchers, open on the main display otherwise.
  - App commands get `SUNSHINE_VIRTUAL_DISPLAY_ID` and `SUNSHINE_VIRTUAL_DISPLAY_INDEX` (main display first, then
    CoreGraphics' order, as Wine numbers monitors), for games that pick a monitor by index.
  - A stream won't start while the Mac is locked or its displays are asleep, and Moonlight shows why. If a stream
    ends while locked, the display is removed a few seconds after unlock. Display hotplug while locked is deferred
    by WindowServer, and processing it later has wedged WindowServer until a forced restart. For the same reason,
    capture no longer wakes the displays while a removal is waiting.

### Changed

- With the tray off, Sunshine's main thread on macOS runs an app event loop instead of only waiting for shutdown.
  CoreGraphics needs it to see displays added after startup. The app stays out of the Dock.

## [2026.12.0] — 2026-12-03

First release. Virtual gamepads on a macOS host through
[OpenJoystickDriver](https://gitlab.com/xte/openjoystickdriver/OpenJoystickDriver) (OJD), building on
[srikanthamsa/sunshine-macos-gamepads](https://github.com/srikanthamsa/sunshine-macos-gamepads), where
srikanthamsa did the original work. Based on upstream Sunshine `master` as of 2026-12-02 (`10383ad0`). A signed and
notarized DMG for Apple silicon is on the [releases page](https://github.com/dave-atx/sunshine-macos-gamepads/releases),
or build it as the README describes.

Tested on macOS 27.2 (Apple silicon) with OJD 0.6.1, streaming Mass Effect Legendary
Edition to an Apple TV and an iPad with a Bluetooth Xbox controller.

### Added

- **OpenJoystickDriver gamepads on macOS.** With `ojd_gamepads = enabled`, each Moonlight gamepad runs its own
  `ojd virtual feed --as sdl-compatible`, which publishes an SDL-compatible virtual HID gamepad that games see as a
  real controller. OJD handles its protocol, versioning and access control, so there's no token or socket to set up.
  Every frame lists every control, since OJD treats a missing one as released. Measured from Sunshine's write to the
  pad's HID value, it adds about 1.5 ms (median) with OJD 0.6.1; the 0.6.0 pre-releases add about 11 ms
  with one service connection per frame. Use OJD 0.6.1 or later, since 0.6.0 doesn't launch.
- **Rumble** with `ojd_rumble = enabled`. A game's rumble goes back only to the client that owns the pad, and a timed
  rumble is stopped when its duration runs out, as a physical controller would.
- **Settings in the web UI** under Configuration > Input, with documentation in `docs/configuration.md`. The home
  page no longer warns about a missing Virtual HID Broker license when OJD is on.
- **`capture_apps`** (macOS): stream only the windows of the listed apps (by name or bundle id) instead of the
  whole display, so the desktop, Dock, notifications and the lock screen stay out. Apps that start mid-stream are
  picked up within about 2 seconds.
- **`SUNSHINE_MACOS_SIGN_IDENTITY`** (CMake): re-sign the app with a real certificate after each build, so macOS
  privacy grants survive rebuilds.
- **macOS CI** (`.github/workflows/fork-macos.yml`): builds and runs the test suite on every push and pull request
  to `gamepads`.
- Unit tests for the OJD bridge, run against a shell stand-in for `ojd virtual feed`, so they don't need OJD
  installed.

### Changed

- **Bundle identifier** is `org.marquard.sunshine-gamepads` instead of upstream's `dev.lizardbyte.app.Sunshine`, so
  this build's privacy grants are separate from an installed upstream Sunshine. If you used an earlier build of
  this fork, grant Screen & System Audio Recording, Device Control and Data Access (Accessibility) and Local
  Network again.
- **Version** is `2026.12.0` instead of upstream's local `0.0.0`.
- The macOS privacy indicator (the purple recording dot) is left out of the captured frames.
- **libdisplaydevice** is pinned to master's `8d1974d` instead of `v2026.1008.124543`, for
  LizardByte/libdisplaydevice#332 (keep display device ids stable when macOS renumbers displays).

### Fixed

- The d-pad did nothing and the sticks' Y axes were inverted (fixed in srikanthamsa's fork, carried over).
- A pad whose `ojd virtual feed` exits mid-stream is restarted after 1 s and resumes from its last state; a resumed
  Moonlight session keeps its pads instead of losing them.

### Removed

- The `nexus-ojd` bridge from srikanthamsa's fork and its `ojd_socket_path` setting. The bridge is now
  `src/platform/macos/ojd_gamepad.{h,cpp}`, about 700 lines that replace about 2,700.
- Resizing the running ScreenCaptureKit stream when a later session asked for another resolution. All sessions
  share one stream, so resizing it only moved the size mismatch to the earlier session.

### Known issues

- If a pad doesn't start, Sunshine falls back to libvirtualhid, which needs the paid broker, so the controller does
  nothing. The log names the cause on the `OpenJoystickDriver` line. After updating or reinstalling OJD, its driver
  extension may need allowing again (`ojd diagnose`, then `ojd transport-extension activate`).
- No motion, touchpad or battery: OJD chooses the virtual pad's profile, and Sunshine doesn't pass the client
  controller's extra capabilities on.
- Tested with one pad and one client at a time.
- OJD is still before 1.0, and the frame format of `ojd virtual feed` may still change.
- The tray is off in the documented build, because it needs Qt.

### Upstream compatibility

With `ojd_gamepads` off and `capture_apps` empty, Sunshine behaves as upstream does. The libvirtualhid and ViGEmBus
paths and the `gamepad_driver` setting are unchanged.
