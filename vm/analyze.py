#!/usr/bin/env python3
# usage: analyze.py file <audio file>
#        analyze.py capture <raw 16 kHz mono s16le> <capture start, seconds since the epoch>
import array
import math
import subprocess
import sys
import time

RATE = 16000
TONES = (440, 880)


def goertzel(samples, freq):
    w = 2 * math.pi * freq / RATE
    c = 2 * math.cos(w)
    s1 = s2 = 0.0
    for x in samples:
        s1, s2 = x + c * s1 - s2, s1
    return (s1 * s1 + s2 * s2 - c * s1 * s2) * 2 / len(samples)


def window(samples):
    n = len(samples)
    energy = sum(x * x for x in samples)
    rms = math.sqrt(energy / n)
    shares = {f: (goertzel(samples, f) / energy if energy else 0.0) for f in TONES}
    return rms, shares


def decode(path):
    raw = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", path, "-f", "s16le", "-ac", "1", "-ar", str(RATE), "-"],
        check=True, capture_output=True).stdout
    return array.array("h", raw)


def describe(rms, shares):
    tone = max(shares, key=shares.get)
    label = f"{tone} Hz tone" if shares[tone] > 0.5 else "no test tone"
    return f"rms {rms:7.1f}  440 Hz {shares[440]:.2f}  880 Hz {shares[880]:.2f}  {label}"


def analyze_file(path):
    samples = decode(path)
    print(f"file: {path}")
    print(f"decoded duration: {len(samples) / RATE:.2f} s")
    if not samples:
        return
    for i in range(0, len(samples) - RATE + 1, RATE):
        rms, shares = window(samples[i:i + RATE])
        print(f"second {i // RATE:3d}: {describe(rms, shares)}")
    rms, shares = window(samples)
    print(f"whole file: {describe(rms, shares)}")


def analyze_capture(path, start):
    with open(path, "rb") as f:
        raw = f.read()
    samples = array.array("h", raw[:len(raw) // 2 * 2])
    print(f"capture: {len(samples) / RATE:.0f} s from {time.strftime('%H:%M:%S', time.gmtime(start))} UTC")
    active = 0
    for i in range(0, len(samples) - RATE + 1, RATE):
        chunk = samples[i:i + RATE]
        if max(chunk) - min(chunk) < 200:
            continue
        rms, shares = window(chunk)
        active += 1
        at = time.strftime("%H:%M:%S", time.gmtime(start + i // RATE))
        print(f"{at} UTC (+{i // RATE:5d} s): {describe(rms, shares)}")
    print(f"seconds with sound: {active}")


if sys.argv[1] == "file":
    analyze_file(sys.argv[2])
else:
    analyze_capture(sys.argv[2], float(sys.argv[3]))
