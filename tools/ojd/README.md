# OpenJoystickDriver input latency

`latency.py` times how long a gamepad input takes to reach the virtual pad that OpenJoystickDriver (OJD) publishes,
from writing a frame to a feed process's stdin until the pad's HID value changes. That HID value is what a game reads.
It's the measurement behind OJD's `ojd virtual feed` latency fixes in 0.6.1, and it works with any program that takes
the same frames.

Sunshine isn't in the path. Sunshine's bridge
([`src/platform/macos/ojd_gamepad.cpp`](../../src/platform/macos/ojd_gamepad.cpp)) writes each Moonlight gamepad
state to `ojd virtual feed`; this times `ojd virtual feed` and everything after it, but not the bridge.

## Running it

It needs OJD with its service running (`ojd status`) and the Swift compiler from Xcode or the Command Line Tools.

```sh
python3 tools/ojd/latency.py
```

The first run compiles `observer.swift` into `tools/ojd/observer`. Each run prints one line:

```
/usr/local/bin/ojd virtual feed --as sdl-compatible, 60 ms apart: 40/40 matched, median 1.49 ms, p90 1.71 ms, max 1.81 ms
```

Three environment variables change what it times:

| Variable | Default | |
|---|---|---|
| `OJD_FEED_CMD` | `ojd virtual feed --as sdl-compatible` | Program to time. It has to publish a pad and read one JSON frame per line on stdin, in `ojd virtual feed`'s format. |
| `OJD_GAP_MS` | `60` | Time between frames. |
| `OJD_PAD` | `045E:0B13` | Vendor and product ID of the pad to watch, in hex. The default is OJD's SDLCompatible persona. |

To compare two OJD clients, wrap each in a small program that publishes a pad and pushes the frames it reads on stdin,
then run `OJD_FEED_CMD=./sender-a python3 tools/ojd/latency.py` and the same with `sender-b`. With no
`OJD_FEED_CMD`, the default `ojd virtual feed` makes a good baseline.

## How it works

`observer.swift` watches the pad with IOHIDManager and prints a `CLOCK_UPTIME_RAW` timestamp each time its X axis
changes. `latency.py` starts the observer and the feed process, waits for the pad to appear, then writes 40 left-stick
X values that alternate in sign. It matches each one to the first X value within 0.02 of it that the observer saw
after the write. Both sides read the same clock.

## Reading the results

- **60 ms apart** is far enough that OJD's frame pacing never holds a frame back, so the median is the transport.
- **5 ms apart** (`OJD_GAP_MS=5`) shows whether frames get merged. "Matched" counts the values that reached the pad as
  their own HID value; anything under 40 means some were folded into a later frame. The 0.6.0-alpha.4 tester build,
  which held each frame for 8 ms, matched 23 - 30 of 40 here.
- The numbers move between days. OJD 1.33.61's median was 11.2 ms one day and 13.0 ms another, so compare senders
  in one session and run each a few times.

Two runs each on OJD 0.7.1 (1.41.29), macOS 27.2.1, M3 Pro, 2026-12-07, all 40 of 40 matched:

| `ojd virtual feed`, frames | Median | p90 | Max |
|---|---|---|---|
| 60 ms apart | 1.49 / 1.53 ms | 1.71 / 1.84 ms | 1.81 / 3.57 ms |
| 5 ms apart | 1.38 / 1.03 ms | 1.66 / 1.50 ms | 6.31 / 4.87 ms |

## Things that throw it off

- Don't swap the observer for GameController. macOS throttles its events for background processes, which read as
  about 390 ms.
- Another pad with the same IDs (a running Sunshine stream, a second feed) also reaches the observer. Stop it first.
