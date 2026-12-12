#!/usr/bin/env python3
"""Each song's singing over its own time, from the vocal stem Passable
separated (WORK_DIR/pcache), for describe.py's vocal handover measures.

    vocals.py WORK_DIR

Writes WORK_DIR/vocal/<video id>.npz: times (s, 10 per second) and the
vocal stem's level in dB under its own loud singing (90th percentile).
"""
import glob
import os
import sys

import numpy as np

SR = 44100
STEP = SR // 10


def main():
    work = sys.argv[1]
    os.makedirs(os.path.join(work, "vocal"), exist_ok=True)
    for src in glob.glob(os.path.join(work, "pcache", "*", "source.txt")):
        d = os.path.dirname(src)
        vid = os.path.basename(open(src).read().strip()).rsplit(".", 1)[0]
        out = os.path.join(work, "vocal", vid + ".npz")
        if os.path.exists(out) or not os.path.exists(os.path.join(d, "vocals.L.f32")):
            continue
        v = np.fromfile(os.path.join(d, "vocals.L.f32"), np.float32) ** 2
        v += np.fromfile(os.path.join(d, "vocals.R.f32"), np.float32)[:len(v)] ** 2
        n = len(v) // STEP
        rms = np.sqrt(v[:n * STEP].reshape(n, STEP).mean(1) + 1e-12)
        level = 20 * np.log10(rms)
        ref = np.percentile(level, 90)
        np.savez(out, times=np.arange(n) * STEP / SR, db=(level - ref).astype(np.float32))
        print(vid, f"{np.mean(level - ref > -20) * 100:.0f} % singing")


if __name__ == "__main__":
    main()
