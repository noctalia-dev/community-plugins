#!/usr/bin/env python3
"""Reads what the speakers play and prints one line of band levels (0-99) per frame.
Usage: spectrum.py BANDS. Stops by itself when nobody reads the output."""
import array, math, os, subprocess, sys
N = max(4, min(64, int(sys.argv[1]) if len(sys.argv) > 1 else 24))
RATE, SIZE, FPS = 12000, 512, 20
rec = subprocess.Popen(["parec", "-d", "@DEFAULT_MONITOR@", "--format=s16le", f"--rate={RATE}", "--channels=1",
                        "--latency-msec=40", "--client-name=Ultimate Widgets"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
freqs = [50 * (5200 / 50) ** (i / (N - 1)) for i in range(N)]
coef = [2 * math.cos(2 * math.pi * f / RATE) for f in freqs]
window = [0.5 - 0.5 * math.cos(2 * math.pi * i / SIZE) for i in range(SIZE)]
step = RATE // FPS * 2
buf, level, quiet = b"", [0.0] * N, 0
try:
    while True:
        chunk = rec.stdout.read(step)
        if not chunk: break
        buf = (buf + chunk)[-SIZE * 2:]
        if len(buf) < SIZE * 2: continue
        pcm = array.array("h", buf)
        if max(map(abs, pcm)) < 40:
            # Silence: let the bars fall, then only send a heartbeat (which also notices a closed pipe).
            quiet += 1
            level = [v * 0.7 for v in level]
            if quiet > 30 and quiet % FPS: continue
        else:
            quiet = 0
            x = [p * w for p, w in zip(pcm, window)]
            for i, c in enumerate(coef):
                a = b = 0.0
                for v in x: a, b = v + c * a - b, a
                mag = math.sqrt(max(a * a + b * b - c * a * b, 1e-9)) / SIZE / 32768 * 4
                v = (20 * math.log10(mag + 1e-9) + 62 + i / N * 14) / 62
                v = max(0.0, min(1.0, v))
                level[i] = v if v > level[i] else level[i] * 0.78 + v * 0.22
        os.write(1, (",".join(str(int(v * 99)) for v in level) + "\n").encode())
except (BrokenPipeError, KeyboardInterrupt): pass
finally: rec.terminate()
