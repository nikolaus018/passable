#!/usr/bin/env python3
"""How far Passable's transitions are from real DJs', with the DJs' own
spread as the yardstick.

    compare.py PRO_ROWS.jsonl PASSABLE_ROWS.jsonl [--paired PASSABLE_TRACKLISTS_DIR]

Rows come from describe.py, measured the same way on both sides. For each
descriptor: the DJs' median and middle half, Passable's, and

    distance ratio = W(Passable, DJs) / W(DJs in one half of the sets,
                                          DJs in the other half)

(W: Wasserstein distance between the two distributions, the second averaged
over 200 random splits of the sets). 1 means Passable differs from DJs no
more than DJs differ among themselves: the ceiling for that descriptor.
Larger is further from what DJs do.
"""
import json
import sys

import numpy as np
from scipy.stats import wasserstein_distance

DESCRIPTORS = [
    ("overlap_s", "seconds both songs sound"),
    ("heard_overlap_s", "seconds both songs' fingerprints are heard"),
    ("overlap", "beats both songs sound"),
    ("low_swap_from_start", "beats from B's entry to the bass swap"),
    ("mid_swap_from_start", "beats from B's entry to the mid swap"),
    ("high_swap_from_start", "beats from B's entry to the high swap"),
    ("a_fall", "beats A takes to fall from -3 to -20 dB"),
    ("b_rise", "beats B takes to rise from -20 to -3 dB"),
    ("b_entry_s", "seconds into B where it starts"),
    ("b_entry_frac", "share of B skipped at its start"),
    ("a_exit_left_s", "seconds of A left unplayed"),
    ("b_entry_bar_phase", "B's entry beat in its own bar"),
    ("played_s", "seconds a song plays"),
    ("tempo_ratio", "tempo change at B's entry (ratio)"),
    ("vocal_clash_beats", "beats two singers are heard at once"),
    ("vocal_hole_beats", "longest beats nobody's heard singing though a song would"),
    ("a_voice_after_swap", "beats A's voice carries on over B's bass"),
    ("shift_thirds", "pitch moved (thirds of a semitone)"),
]


def load(path):
    return [json.loads(l) for l in open(path) if l.strip()]


def values(rows, key):
    return np.array([r[key] for r in rows if r.get(key) is not None and np.isfinite(r[key])], float)


def split_baseline(rows, key, n=200, seed=0):
    sets = sorted({r["set"] for r in rows})
    if len(sets) < 4:
        return np.nan
    rng = np.random.default_rng(seed)
    ds = []
    for _ in range(n):
        half = set(rng.permutation(sets)[: len(sets) // 2])
        a = values([r for r in rows if r["set"] in half], key)
        b = values([r for r in rows if r["set"] not in half], key)
        if len(a) > 3 and len(b) > 3:
            ds.append(wasserstein_distance(a, b))
    return float(np.mean(ds)) if ds else np.nan


def main():
    pro = [r for r in load(sys.argv[1]) if (r.get("fit_solo") if r.get("fit_solo") is not None else 1) < 0.5]
    pas = load(sys.argv[2])
    print(f"DJs: {len(pro)} transitions in {len({r['set'] for r in pro})} sets; "
          f"Passable: {len(pas)} transitions in {len({r['set'] for r in pas})} sets\n")
    print(f"{'descriptor':<24}{'DJs median [IQR]':>24}{'Passable median [IQR]':>26}{'ratio':>8}")
    for key, what in DESCRIPTORS:
        a, b = values(pro, key), values(pas, key)
        if len(a) < 5 or len(b) < 3:
            continue
        w = wasserstein_distance(a, b)
        base = split_baseline(pro, key)
        ratio = w / base if base and np.isfinite(base) and base > 0 else np.nan

        def s(x):
            q = np.percentile(x, [25, 50, 75])
            return f"{q[1]:7.1f} [{q[0]:6.1f},{q[2]:6.1f}]"
        print(f"{key:<24}{s(a):>24}{s(b):>26}{ratio:8.2f}   {what}")
    # bar phase as shares
    for name, rows in (("DJs", pro), ("Passable", pas)):
        v = values(rows, "b_entry_bar_phase")
        if len(v):
            print(f"\n{name}: B enters on beat 1/2/3/4 of its bar: " +
                  " / ".join(f"{np.mean(v == k) * 100:.0f} %" for k in range(4)) +
                  f";  on the recording's downbeat {np.mean([bool(r.get('b_entry_on_mix_downbeat')) for r in rows]) * 100:.0f} %")


if __name__ == "__main__":
    main()
