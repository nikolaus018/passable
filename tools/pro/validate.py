#!/usr/bin/env python3
"""Known-answer test of the measurement: align.py + describe.py run on
Passable's own render against what Passable says it did (--timeline).

    validate.py ALIGNED.json TIMELINE.json

Prints, per transition, measured vs true: B's entry (set seconds), A's
exit, and where in B the set picked it up; then median absolute errors.
"""
import json
import sys

import numpy as np

sys.path.insert(0, __import__("os").path.dirname(__file__))
from describe import describe  # noqa: E402


def main():
    al = json.load(open(sys.argv[1]))
    tl = json.load(open(sys.argv[2]))
    beats = np.array(al["mix_beats"])
    rows = {(r["a_index"], r["b_index"]): r for r in describe(sys.argv[1])}
    errs = {"entry": [], "exit": [], "b_pos": []}
    print(f"{'pair':>6} {'B in meas/true':>18} {'A out meas/true':>18} {'B pos meas/true':>18}  preset")
    for t in tl["transitions"]:
        r = rows.get((t["from"], t["to"]))
        if not r:
            print(f"{t['from']:2d}->{t['to']:2d}  not measured  ({t['preset']} {t['bars']})")
            continue
        b_in = beats[r["b_in_beat"]]
        a_out = beats[min(r["a_out_beat"] + 1, len(beats) - 1)]
        s2m = np.array(tl["songs"][t["to"]]["song_to_master"])
        true_pos = float(np.interp(t["begins"], s2m[:, 1], s2m[:, 0]))
        e1, e2 = b_in - t["begins"], a_out - t["end"]
        e3 = (r.get("b_entry_s") or np.nan) - true_pos
        errs["entry"].append(e1)
        errs["exit"].append(e2)
        errs["b_pos"].append(e3)
        print(f"{t['from']:2d}->{t['to']:2d} {b_in:8.1f}/{t['begins']:8.1f} {a_out:8.1f}/{t['end']:8.1f} "
              f"{r.get('b_entry_s', float('nan')):8.1f}/{true_pos:8.1f}  {t['preset']} {t['bars']}")
    for k, v in errs.items():
        v = np.array(v, float)
        v = v[np.isfinite(v)]
        if len(v):
            print(f"{k}: median |error| {np.median(abs(v)):.2f} s, 90th pct {np.percentile(abs(v), 90):.2f} s, n={len(v)}")


if __name__ == "__main__":
    main()
