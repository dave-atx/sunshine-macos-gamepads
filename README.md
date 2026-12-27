# Sunshine with virtual gamepads on macOS

A fork of [Sunshine](https://github.com/SunshineStream/Sunshine), the self-hosted game stream host for Moonlight,
that makes controllers work when the host is a Mac. A controller connected to a Moonlight client (an Apple TV, iPad,
iPhone, another computer, etc) shows up to the game as a real HID gamepad, rumble included. SIP stays on and no
paid license is involved.

It can also give each stream a [virtual display](#virtual-display) of its own, made at the client's resolution, so
the game streams from there and your own screens stay as they are.

This builds on [srikanthamsa/sunshine-macos-gamepads](https://github.com/srikanthamsa/sunshine-macos-gamepads),
where srikanthamsa did the original work: working out that OpenJoystickDriver's endpoint could stand in for an
entitlement Sunshine can't hold, writing the first bridge to it, giving the app its own bundle identifier and stable
signing, and checking that disabling SIP isn't a way around any of it. Thanks to them for all of it. This fork
replaces their bridge with OJD's own `ojd virtual feed` command, adds rumble and the virtual display, and carries a
few ScreenCaptureKit changes described below.

> [!NOTE]
> Pre-release. It's in daily use on one Mac (macOS 27.2, Apple silicon) with OpenJoystickDriver 0.6.1, streaming to
> an Apple TV and an iPad with a Bluetooth Xbox controller. Use OJD 0.6.1 or later: 0.6.0 doesn't launch, and the
> 0.6.0 pre-releases open a new service connection for every frame `ojd virtual feed` sends, which adds about 11 ms of
> input latency (see OJD's [changelog](https://gitlab.com/xte/openjoystickdriver/OpenJoystickDriver/-/blob/main/CHANGELOG.md)).

## Why a fork is needed

To create a virtual HID device, a macOS app needs the `com.apple.developer.hid.virtual.device` entitlement, which
Apple grants to a team only after it applies and is approved. Upstream Sunshine has two ways to emulate a gamepad on
macOS: the paid [Virtual HID Broker](https://github.com/LizardByte/libvirtualhid), which holds that entitlement, or
nothing. If you'd rather pay for the broker, use stock Sunshine; it's the simpler route.

[OpenJoystickDriver](https://gitlab.com/xte/openjoystickdriver/OpenJoystickDriver) (OJD) is a separately signed, notarized
app that also holds the entitlement. Its `ojd virtual feed` command publishes a virtual gamepad and drives it from
JSON lines on stdin. This fork runs that command, so Sunshine never creates a HID device itself.

```
Moonlight client + controller
        │  controller packets
        ▼
Sunshine ── one `ojd virtual feed` per pad ──▶ OpenJoystickDriver ──▶ virtual HID gamepad ──▶ the game
        ◀──────────────── rumble ────────────────┘
```

Each Sunshine gamepad runs its own `ojd virtual feed --as sdl-compatible` and writes a frame line to its stdin for
each state change. The game's rumble comes back on its stdout and goes only to the client that owns the pad. OJD
handles its own protocol, versioning and access control, so there's no token to set up, and a version bump in OJD
doesn't need a Sunshine update. If the process exits mid-stream (OJD restarted, for example), Sunshine starts it
again with the last state. If a pad doesn't start, Sunshine falls back to its usual libvirtualhid path. The code is in
[`src/platform/macos/ojd_gamepad.cpp`](src/platform/macos/ojd_gamepad.cpp); from the write to the pad's HID value it
adds about 1.5 ms (median, OJD 0.6.1, measured with [`tools/ojd`](tools/ojd)).

## Setup

Requires macOS 14.2 or later and a Moonlight client.

Download the latest
[`Sunshine-gamepads-arm64.dmg`](https://github.com/dave-atx/sunshine-macos-gamepads/releases/latest/download/Sunshine-gamepads-arm64.dmg)
(Apple silicon, signed and notarized; older versions are on the
[releases](https://github.com/dave-atx/sunshine-macos-gamepads/releases) page) and drag
**Sunshine.app** into Applications, or build it as described in [Building from source](#building-from-source).
**Check for Updates** in the tray menu and the web UI's home page tell you when there's a newer release here.

### 1. Install OpenJoystickDriver

Download the DMG from OJD's [releases](https://gitlab.com/xte/openjoystickdriver/OpenJoystickDriver/-/releases), drag
**OpenJoystickDriver.app** into Applications and open it. It asks for Input Monitoring and Accessibility (Device
Control and Data Access on macOS 27), and for its driver extension to be allowed in System Settings > General > Login
Items & Extensions > Driver Extensions.

OJD can install an `ojd` command at `/usr/local/bin/ojd`. If it isn't there:

```sh
ln -sf /Applications/OpenJoystickDriver.app/Contents/MacOS/OpenJoystickDriver /usr/local/bin/ojd
```

Then check that everything passes:

```sh
ojd diagnose
```

### 2. Configure Sunshine

In the web UI (`https://localhost:47990`), go to **Configuration > Input > OpenJoystickDriver gamepads**, or add the
settings to `~/.config/sunshine/sunshine.conf`:

```ini
controller = enabled
ojd_gamepads = enabled
ojd_rumble = enabled
```

`ojd_gamepads` turns the OJD backend on; Sunshine runs `/usr/local/bin/ojd`, or the binary inside
`/Applications/OpenJoystickDriver.app` if the command isn't installed.
`ojd_rumble` sends the game's rumble back to the Moonlight client. With `ojd_gamepads` off, gamepads behave as they do
upstream. Restart Sunshine after changing these.

### 3. Grant Sunshine's permissions

macOS keys each grant to the app's bundle identifier (`org.marquard.sunshine-gamepads`) and its signature, so a build
with a different identifier or signing certificate needs every grant again. In System Settings > Privacy & Security:

| Permission | What it's for | When macOS asks |
|---|---|---|
| Screen & System Audio Recording | Video, and system audio when no `audio_sink` is set | When Sunshine starts; restart Sunshine after granting |
| Device Control and Data Access (Accessibility before macOS 27) | Moonlight's mouse and keyboard, and moving game windows onto the [virtual display](#virtual-display) | When Sunshine starts; if Sunshine isn't listed, add it with + |
| Local Network | Finding clients and connecting to them (macOS 15 and later) | First stream, and again after each update or rebuild |
| Microphone | Capturing audio from an `audio_sink` device | First stream, and only with `audio_sink` set |
| Automation (per app) | App commands that script other apps with `osascript`, e.g. System Events | The first time each command runs |

macOS tracks Local Network by the app's build, not its signature, so every new build asks again. Running a release from
Applications keeps that to once per update. macOS also asks now and then to confirm Screen Recording, whatever the
signature.

Gamepads need no grant for Sunshine itself; OJD's own permissions cover them. Do the first stream sitting at the Mac,
because the prompts appear on its screen.

### 4. Pair and play

Pair the Moonlight client, start an app, and pick up the controller. Sunshine's log should show:

```
Info: Gamepad 0 uses OpenJoystickDriver with rumble
```

and `ojd status` lists the published pad while the stream runs.

## Virtual display

Optional. With it on, each stream gets a display made at the client's resolution and frame rate, added next to your
others, and Sunshine streams that instead of a physical screen. Nothing on your own screens changes size, your
desktop, Dock and menu bar stay where they are unless the app opens on the virtual display (below), and the
display goes away when the stream ends. No extra app or driver is needed: it uses CoreGraphics' `CGVirtualDisplay`, the private API that every macOS virtual display tool uses,
through LizardByte's [libvirtualdisplay](https://github.com/LizardByte/libvirtualdisplay).

Choose it per app in the web UI under **Applications > Edit > Display**, or with `display` in `apps.json`:

| Display | `display` | What it does |
|---|---|---|
| Default | (none) | A virtual display if `virtual_display` is on, otherwise the physical display. |
| Physical Display: Best for the Desktop | `"physical"` | The whole display from `output_name` (Display Id), no virtual display. |
| Virtual Display: Best for Mac Games | `"virtual"` | Makes the virtual display the main display, with the menu bar and Dock, so the app opens on it. Best for native Mac games, including fullscreen ones. |
| Virtual Display: Best for Wine Games | `"virtual-move"` | Moves the `capture-apps` apps' windows onto the virtual display and streams only their windows. For Wine games, which show up as `wine`. |

```json
{ "name": "Mass Effect 2", "display": "virtual-move", "capture-apps": ["wine"], "detached": ["..."] }
{ "name": "Hades", "display": "virtual", "cmd": "open -W -a Hades" }
```

Apps without `display` follow **Configuration > Audio/Video > Stream a virtual display by default**
(`virtual_display`). It's off unless you turn it on, so they stream the physical display, as upstream Sunshine does.
With it on, they get a virtual display that isn't made main.

If the virtual display goes away during a stream, the stream ends. Sunshine doesn't switch it to a physical screen.

Restart Sunshine after changing these. The log then shows, for each stream:

```
Info: Virtual display: Virtual display 161 ready at 1920x1080@60.
Info: Streaming virtual display 161 at 1920x1080@60
Info: Configuring selected display (161) to stream
...
Info: Virtual display: Removing virtual display 161.
```

- **When it exists.** Created when an app launches or resumes, removed when the app quits. If the client disconnects
  while the app keeps running, the display stays, and reconnecting at the same resolution picks it up again; at
  another resolution, it's replaced. If the display goes away during a stream, for example because another app
  disabled it, the stream ends instead of switching to one of your screens. `output_name` and the `dd_` options are
  ignored while it's up.
- **Getting the game onto it.** Apps open on the main display unless they have a monitor setting. With `"virtual"`,
  the virtual display is the main display while the stream runs; Sunshine moves your displays back when it ends,
  or macOS does if Sunshine quits. With `"virtual-move"`, Sunshine checks every 2 seconds and moves those apps' windows onto the virtual display when
  they aren't wholly on it: centered if they fit (launchers, loading windows), otherwise into its top-left corner.
  This uses the same Accessibility permission as mouse and keyboard input.
- **Games with a monitor setting.** App commands get `SUNSHINE_VIRTUAL_DISPLAY_INDEX` (the display's position with
  the main display first and the rest in CoreGraphics' order, which is how Wine numbers monitors) and
  `SUNSHINE_VIRTUAL_DISPLAY_ID` (its CoreGraphics id), so a prep command can point the game's settings at it before
  launch. `SUNSHINE_CLIENT_WIDTH` and `SUNSHINE_CLIENT_HEIGHT` give its size.
- **The Mac must be unlocked.** WindowServer defers adding and removing displays while the Mac is locked or its
  displays sleep, and catching up on that later has left it unable to stream until a forced restart. So a stream
  won't start while the Mac is locked (Moonlight shows why), and a display whose stream ended while locked is
  removed a few seconds after the next unlock.
- **macOS remembers where it goes.** The display has the same identity every time, so arrange it once in System
  Settings > Displays and macOS keeps that arrangement.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| Log shows `OpenJoystickDriver gamepad didn't start`, then the gamepad falls back to libvirtualhid | Check the `OpenJoystickDriver:` lines just above it. If `ojd diagnose` warns about `transport-extension-registration`, OJD's driver extension isn't registered (`ojd diagnose` warns about `transport-extension-registration`). This happened after OJD was replaced with another build. Run `ojd transport-extension activate`, allow it under Login Items & Extensions > Driver Extensions, then restart the stream. |
| Controller does nothing, log shows `create libvirtualhid gamepad: macOS broker directory is missing` | That line is the fallback. The cause is the `OpenJoystickDriver` error just above it. |
| Screen Recording shows as allowed, but the log says `No screen capture permission!` | The build is ad-hoc signed, so its signature changes with every rebuild and the grant no longer matches. Sign it (see [Signing](#signing)), or run `tccutil reset ScreenCapture` after each rebuild and grant it again. |
| Mouse and keyboard from Moonlight do nothing | Device Control and Data Access (Accessibility) isn't granted to this build. |
| Stream audio crackles; the log shows `Lost N ms of audio: ...` | Sunshine's capture stalled for longer than its buffers hold. Heavy swapping is the usual cause (check `sysctl vm.swapusage`): quit memory-heavy apps or restart the Mac. Notification banners can stall the system audio tap too, so turn on Do Not Disturb while streaming. |
| Moonlight says `Can't start the stream: the Mac is locked` or `...displays are asleep` | `virtual_display` is on and the Mac is locked or its displays are asleep. Unlock it, then start the stream again. |
| Moonlight says `Can't start the stream: the previous virtual display is still being removed` | The last stream's display is still going away, which takes a few seconds after an unlock. Try again shortly. |
| The stream shows an empty desktop while the game runs on another screen | The game opened on the main display. Set the app's Display to "Virtual Display: Best for Mac Games" (`"display": "virtual"`), or to "Best for Wine Games" with the game's process (Wine games show up as `wine`), check that Accessibility is granted (the log warns once if it isn't), or set the game's monitor from `SUNSHINE_VIRTUAL_DISPLAY_INDEX`. |
| Controller works but feels laggy | OJD is older than 0.6.1 (`ojd --version`). The 0.6.0 pre-releases add about 11 ms to each frame. Update OJD. |

## Limits

- **No motion, touchpad or battery.** OJD picks the virtual pad's profile (SDL-compatible), and Sunshine doesn't pass
  the client controller's extra capabilities on to it.
- **Tested with one pad and one client at a time.** Sunshine runs one `ojd virtual feed` per pad. srikanthamsa's earlier
  bridge was tested with four pads; this client hasn't been, and neither have several Moonlight clients at once.
- **OJD is still before 1.0.** The frame format of `ojd virtual feed` may still change.
- **The virtual display uses a private API.** `CGVirtualDisplay` isn't documented, and a macOS update could change it.
- **4K on the virtual display.** At 3840x2160, macOS marks 1920x1080 as the display's default mode, and games that
  reset to the default mode drop to 1080p. 1080p and 1440p are fine.
- **Windows are moved only with ScreenCaptureKit capture.** If capture falls back to AVFoundation, Sunshine still
  streams the virtual display but doesn't move windows onto it.

## Other changes in this fork

- **`virtual_display`** (macOS): see [Virtual display](#virtual-display) and
  [docs/configuration.md](docs/configuration.md#virtual_display).
- **`display` and `capture-apps`** in `apps.json` (macOS): which display each app streams; see
  [Virtual display](#virtual-display).
- The purple screen-recording indicator is left out of the captured frames. The upstream version of this is
  [SunshineStream/Sunshine#6160](https://github.com/SunshineStream/Sunshine/pull/6160).
- The app's bundle identifier is `org.marquard.sunshine-gamepads`, so its privacy grants are separate from an
  installed upstream Sunshine.
- The version is the fork's (`SUNSHINE_FORK_VERSION` in `CMakeLists.txt`) instead of upstream's local `0.0.0`.

Everything else follows upstream Sunshine, merged regularly.

## Building from source

Needs Xcode's command line tools, [Homebrew](https://brew.sh) and [uv](https://docs.astral.sh/uv/). The steps below
match what CI runs ([`.github/workflows/fork-macos.yml`](.github/workflows/fork-macos.yml)).

```sh
brew install boost cmake node pkgconf miniupnpc ninja openssl@4 opus

git clone --recursive https://github.com/dave-atx/sunshine-macos-gamepads.git
cd sunshine-macos-gamepads
uv sync --locked --no-install-project

cmake -S . -B build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_DOCS=OFF \
  -DBUILD_TESTS=OFF \
  -DSUNSHINE_ENABLE_TRAY=OFF \
  -DOPENSSL_ROOT_DIR="$(brew --prefix openssl@4)" \
  -DOpus_ROOT_DIR="$(brew --prefix opus)" \
  -DSUNSHINE_MACOS_SIGN_IDENTITY="Apple Development: Your Name (TEAMID)"
cmake --build build
open build/Sunshine.app
```

This leaves the tray off. Releases build it with an AppKit backend instead of Qt; see the changelog for the options. Set `-DBUILD_TESTS=ON` to build the test suite, then
run `build/tests/test_sunshine --gtest_filter='-*AudioTest*'` (the audio tests wait on a microphone prompt). The
OJD bridge's tests are in
[`tests/unit/platform/macos/test_ojd_gamepad.cpp`](tests/unit/platform/macos/test_ojd_gamepad.cpp) and run against
a shell stand-in for `ojd virtual feed`, so they don't need OJD installed.

CI also builds against [a libdisplaydevice branch](https://github.com/dave-atx/libdisplaydevice) that keeps display
ids stable on Apple silicon (LizardByte/libdisplaydevice#332), via
`-DCPM_libdisplaydevice_SOURCE=/path/to/libdisplaydevice`. Without it, Sunshine uses upstream's libdisplaydevice.

### Signing

CMake leaves the app ad-hoc signed, and an ad-hoc signature is a hash of the exact binary. It changes on every
rebuild, so macOS stops matching the privacy grants to the app: System Settings shows Screen Recording as allowed,
and Sunshine still can't capture. `SUNSHINE_MACOS_SIGN_IDENTITY` re-signs the bundle with a real certificate after
each build, which gives it a requirement based on the identifier and certificate, so grants survive rebuilds. A free
Apple Development certificate is enough. Find yours with:

```sh
security find-identity -v -p codesigning
```

and check the result with:

```sh
codesign -d -r- build/Sunshine.app | tail -1
# identifier "org.marquard.sunshine-gamepads" and ...  -> grants survive rebuilds
# cdhash H"..."                                         -> grants break on the next build
```

This signature is for local builds; to run the app on another Mac it needs a release build (below).

### Releasing

`scripts/release-macos.sh` turns a configured `build/` into a release, using upstream's packaging
(`cmake/packaging/macos.cmake`): it bundles the Homebrew libraries into the app, signs everything with the hardened
runtime and a Developer ID Application certificate, builds the DMG, notarizes and staples it.

```sh
xcrun notarytool store-credentials sunshine-gamepads --apple-id you@example.com --team-id TEAMID  # once
scripts/release-macos.sh 2026.12.0                # build/cpack_artifacts/Sunshine-gamepads-2026.12.0-arm64.dmg
scripts/release-macos.sh 2026.12.0 --publish      # GitHub release v2026.12.0-gamepads, the DMG as Sunshine-gamepads-arm64.dmg
```

The version must match `SUNSHINE_FORK_VERSION` in `CMakeLists.txt`, and the release notes are its section in
[CHANGELOG.fork.md](CHANGELOG.fork.md), which needs a date before `--publish`. `--no-notarize` stops after building
and checking the signed DMG. The script refuses to rebuild while Sunshine runs from `build/`.

## Why not disable SIP?

From srikanthamsa's testing: signing your own binary with the restricted entitlement gets it killed by AMFI
(`Killed: 9`) even with SIP disabled, because SIP and AMFI are separate. Getting past AMFI as well takes
`amfi_get_out_of_my_way=1`, which on Apple silicon means dropping the boot policy to Permissive with `bputil`, a
system-wide security downgrade. Re-signing OJD with your own certificate fails the same way, since the entitlement is
tied to OJD's team. Going through OJD leaves `csrutil status` at `enabled`.

## Credits

- [srikanthamsa/sunshine-macos-gamepads](https://github.com/srikanthamsa/sunshine-macos-gamepads): the original
  fork this one builds on.
- [SunshineStream/Sunshine](https://github.com/SunshineStream/Sunshine): the host itself.
- [xte/openjoystickdriver](https://gitlab.com/xte/openjoystickdriver/OpenJoystickDriver): the virtual
  gamepad driver and its `ojd` command.
- [moonlight-stream](https://github.com/moonlight-stream): the client and its protocol.

Upstream's README is kept as [README.upstream.md](README.upstream.md), and the fork's changes are in
[CHANGELOG.fork.md](CHANGELOG.fork.md).

## License

GPL-3.0-or-later, the same as Sunshine.

OpenJoystickDriver has its own license,
[MIT OR Apache-2.0](https://gitlab.com/xte/openjoystickdriver/OpenJoystickDriver/-/blob/main/LICENSE) from 0.7.0
(MPL-2.0 up to 0.6.2). This fork runs its `ojd` command and doesn't include any of its code.

This fork isn't affiliated with or endorsed by the Sunshine project.
