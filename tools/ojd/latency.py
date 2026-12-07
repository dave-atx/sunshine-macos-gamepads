"""Input latency of an OpenJoystickDriver feed, from frame write to the HID value.

Starts a feed process (default `ojd virtual feed --as sdl-compatible`), writes 40
left-stick X changes to its stdin, and times each one until observer.swift sees the
virtual pad's X axis take the new value. See README.md.

    python3 tools/ojd/latency.py
    OJD_GAP_MS=5 python3 tools/ojd/latency.py
    OJD_FEED_CMD="./my-sender --flag" python3 tools/ojd/latency.py
"""

import atexit
import json
import os
import queue
import shlex
import shutil
import statistics
import subprocess
import sys
import threading
import time
from pathlib import Path

FRAMES = 40
HERE = Path(__file__).resolve().parent
OJD = shutil.which("ojd") or "/usr/local/bin/ojd"
FEED_CMD = shlex.split(os.environ.get("OJD_FEED_CMD", "")) or [
    OJD,
    "virtual",
    "feed",
    "--as",
    "sdl-compatible",
]
GAP = float(os.environ.get("OJD_GAP_MS", "60")) / 1000
PAD = os.environ.get("OJD_PAD", "045E:0B13").split(":")


def now():
    return time.clock_gettime_ns(time.CLOCK_UPTIME_RAW)


def build_observer():
    """Compile observer.swift next to this script unless its build is up to date."""
    source, binary = HERE / "observer.swift", HERE / "observer"
    if not binary.exists() or binary.stat().st_mtime < source.stat().st_mtime:
        subprocess.run(["swiftc", "-O", str(source), "-o", str(binary)], check=True)
    return binary


def frame(x):
    axes = [
        "LeftStickX",
        "LeftStickY",
        "RightStickX",
        "RightStickY",
        "LeftTrigger",
        "RightTrigger",
    ]
    return {
        "buttons": [],
        "dpad": [],
        "axes": {name: x if name == "LeftStickX" else 0.0 for name in axes},
    }


def wait_ready(lines, timeout=10):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        try:
            if lines.get(timeout=0.5).startswith("ready"):
                return True
        except queue.Empty:
            pass
    return False


def drain(lines):
    while not lines.empty():
        lines.get()


def measure(send, lines):
    """Send FRAMES alternating X values GAP apart.

    Returns the latency in ms of each value the pad showed, sorted.
    """
    sends = []
    for k in range(FRAMES):
        x = round((0.3 + 0.015 * k) * (1 if k % 2 else -1), 3)
        t = now()
        send(frame(x))
        sends.append((t, x))
        time.sleep(GAP)
    time.sleep(0.3)
    seen = []
    while not lines.empty():
        line = lines.get()
        if line[:1].isdigit():
            t, v = line.split()
            seen.append((int(t), float(v)))
    latencies = []
    for t, x in sends:
        hit = next((st for st, sv in seen if st >= t and abs(sv - x) <= 0.02), None)
        if hit is not None:
            latencies.append((hit - t) / 1e6)
    return sorted(latencies)


def main():
    observer = subprocess.Popen(
        [str(build_observer()), *PAD], stdout=subprocess.PIPE, text=True, bufsize=1
    )
    atexit.register(
        observer.terminate
    )  # Also on an error, or the observer outlives the script.
    lines = queue.Queue()
    threading.Thread(
        target=lambda: [lines.put(line.strip()) for line in observer.stdout],
        daemon=True,
    ).start()
    time.sleep(0.5)
    drain(lines)  # Drop "ready" from a matching pad that was already there.

    feed = subprocess.Popen(
        FEED_CMD,
        stdin=subprocess.PIPE,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        text=True,
        bufsize=1,
    )
    atexit.register(feed.kill)
    if not wait_ready(lines):
        sys.exit(f"no {':'.join(PAD)} pad appeared from {FEED_CMD[0]}")
    time.sleep(0.5)
    drain(lines)

    def send(f):
        feed.stdin.write(json.dumps(f) + "\n")
        feed.stdin.flush()

    lat = measure(send, lines)
    feed.stdin.close()
    feed.wait(timeout=10)

    name = " ".join(FEED_CMD)
    if not lat:
        print(f"{name}: 0/{FRAMES} matched")
        return
    p90 = lat[max(int(len(lat) * 0.9) - 1, 0)]
    print(
        f"{name}, {GAP * 1000:g} ms apart: {len(lat)}/{FRAMES} matched, "
        f"median {statistics.median(lat):.2f} ms, p90 {p90:.2f} ms, "
        f"max {lat[-1]:.2f} ms"
    )


if __name__ == "__main__":
    main()
