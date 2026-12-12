#!/usr/bin/env python3
"""How far DJs move in tempo and key from one song to the next, against
Passable's Auto-Order, measured the same way on both.

    order_stats.py WORK_DIR SET_LIST

DJ side: consecutive songs both found in a DJ set's recording (aligned/).
Passable side: SET_LIST (song files in Passable's order). For every song:
tempo from Beat This beats (median interval; half/double folded to the
nearer of the pair), key by Krumhansl-Schmuckler on its CQT chroma.
Prints the distributions of the tempo step (%) and of the key distance on
the Camelot wheel (0 = same key, 1 = a fifth or relative major/minor).
"""
import glob
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import align  # noqa: E402

MAJOR = np.array([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88])
MINOR = np.array([6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17])


def key_of(path, cache):
    cp = os.path.join(cache, align.cache_key(path) + ".key.json")
    if os.path.exists(cp):
        return json.load(open(cp))
    import librosa
    y = align.decode(path)
    c = librosa.feature.chroma_cqt(y=y, sr=align.SR, hop_length=2048).mean(1)
    best = max(((np.corrcoef(c, np.roll(prof, k))[0, 1], k, mode)
                for k in range(12) for mode, prof in (("maj", MAJOR), ("min", MINOR))))
    out = {"tonic": int(best[1]), "mode": best[2]}
    json.dump(out, open(cp, "w"))
    return out


def camelot(k):
    # Camelot number: C major = 8B, A minor = 8A; each fifth up adds 1
    if k["mode"] == "maj":
        return (k["tonic"] * 7 + 7) % 12 + 1, "B"
    return ((k["tonic"] - 9) * 7 + 7) % 12 + 1, "A"


def key_distance(a, b):
    (na, la), (nb, lb) = camelot(a), camelot(b)
    d = min((na - nb) % 12, (nb - na) % 12)
    return d + (0 if la == lb else 1) if d or la != lb else 0


def tempo_of(beats):
    return 60.0 / float(np.median(np.diff(beats)))


def step(t1, t2):
    r = t2 / t1
    r = min((r, 2 * r, r / 2), key=lambda x: abs(np.log(x)))
    return 100 * (r - 1)


def describe(pairs):
    s = np.array([abs(p[0]) for p in pairs])
    k = np.array([p[1] for p in pairs])
    q = np.percentile(s, [25, 50, 75, 90])
    return (f"tempo step median {q[1]:.1f} % [IQR {q[0]:.1f}-{q[2]:.1f}, 90th {q[3]:.1f}]; "
            f"key: same {np.mean(k == 0) * 100:.0f} %, 1 step {np.mean(k == 1) * 100:.0f} %, "
            f"2 {np.mean(k == 2) * 100:.0f} %, 3+ {np.mean(k >= 3) * 100:.0f} %  (n={len(pairs)})")


def main():
    work, lst = sys.argv[1], sys.argv[2]
    cache = os.path.join(work, "feat")
    tdir = os.path.join(work, "audio/tracks")
    dj = []
    for p in sorted(glob.glob(os.path.join(work, "aligned", "*.json"))):
        if os.path.basename(p).startswith("passable-") or '"failed"' in open(p).read(300):
            continue
        al = json.load(open(p))
        songs = sorted(al["songs"].values(), key=lambda s: s["index"])
        for a, b in zip(songs, songs[1:]):
            if b["index"] != a["index"] + 1 or not a.get("song") or not b.get("song"):
                continue
            pa, pb = align.audio_path(tdir, a["song"]["id"]), align.audio_path(tdir, b["song"]["id"])
            if not pa or not pb:
                continue
            dj.append((step(tempo_of(a["song_beats"]), tempo_of(b["song_beats"])),
                       key_distance(key_of(pa, cache), key_of(pb, cache))))
    print("DJs:     ", describe(dj), flush=True)
    files = [l.strip() for l in open(lst) if l.strip() and not l.startswith("#")]
    feats = []
    for f in files:
        y = align.decode(f)
        b, _ = align.beats_of(y)
        feats.append((tempo_of(b), key_of(f, cache)))
    pas = [(step(a[0], b[0]), key_distance(a[1], b[1])) for a, b in zip(feats, feats[1:])]
    print("Passable:", describe(pas))


if __name__ == "__main__":
    main()
