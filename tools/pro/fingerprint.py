#!/usr/bin/env python3
"""Find a song inside a DJ recording by audio fingerprints that survive the
tempo fader (with or without key lock): after Six & Leman, "Panako - a
scalable acoustic fingerprinting system handling time-scale and pitch
modification" (ISMIR 2014).

Spectral peaks (local maxima of a log-frequency spectrogram) are joined in
triplets p1 < p2 < p3 close in time. A triplet's hash keeps only what a
tempo or pitch change leaves alone:
    (t2 - t1) / (t3 - t1)            (time ratios: tempo-free)
    f2 - f1, f3 - f1 in semitones    (pitch differences: transposition-free)
    f1 in coarse 6-semitone bands    (looked up in the neighbouring band too)
A song triplet and a recording triplet with the same hash vote for the
tempo ratio (t3 - t1 in the recording / in the song) and the offset where
the song's start would sit. A song that really plays gives hundreds of
votes in one (ratio, offset) cell; chance gives a few per cell. The votes'
times say when the song is heard.
"""
import numpy as np
from scipy.ndimage import maximum_filter, uniform_filter

SR = 11025
N_FFT = 1024
HOP = 128                          # 11.6 ms
FPS = SR / HOP
BPO = 36                           # log-frequency bins per octave (thirds of a semitone)
FLO, FHI = 110.0, 3520.0           # 5 octaves


def logspec(y):
    import librosa
    S = np.abs(librosa.stft(y, n_fft=N_FFT, hop_length=HOP)) + 1e-9
    freqs = np.fft.rfftfreq(N_FFT, 1 / SR)
    n = int(round(np.log2(FHI / FLO) * BPO))
    centers = FLO * 2 ** (np.arange(n) / BPO)
    # each log bin: max of the FFT bins nearest it (keeps peaks sharp)
    idx = np.clip(np.searchsorted(freqs, centers), 1, len(freqs) - 1)
    L = np.log(np.maximum(S[idx], S[idx - 1]))
    return L                       # [bins, frames]


def peaks(y, per_second=24):
    L = logspec(y)
    local = maximum_filter(L, size=(9, 25), mode="nearest")
    mean = uniform_filter(L, size=(30, 100), mode="nearest")
    cand = (L == local) & (L > mean + 1.0)
    f, t = np.nonzero(cand)
    v = L[f, t] - mean[f, t]
    # strongest peaks, evenly over time: per 1 s block keep the top ones
    keep = []
    block = int(FPS)
    order = np.argsort(t)
    f, t, v = f[order], t[order], v[order]
    edges = np.searchsorted(t, np.arange(0, L.shape[1] + block, block))
    for a, b in zip(edges, edges[1:]):
        if b > a:
            top = a + np.argsort(-v[a:b])[:per_second]
            keep.extend(sorted(top))
    keep = np.array(keep, dtype=int)
    return t[keep].astype(np.int64), f[keep].astype(np.int64)


def triplets(t, f, fan=4, dmin=4, dmax=110):
    """Hashes and (t1, t3 - t1, f1) for triplets from each peak and its next ones."""
    n = len(t)
    H, T1, D, F1 = [], [], [], []
    for i in range(n):
        j = i + 1
        nxt = []
        while j < n and t[j] - t[i] <= dmax and len(nxt) < fan + 1:
            if t[j] - t[i] >= dmin:
                nxt.append(j)
            j += 1
        for a in range(len(nxt)):
            for b in range(a + 1, len(nxt)):
                j2, j3 = nxt[a], nxt[b]
                d31 = t[j3] - t[i]
                d21 = t[j2] - t[i]
                if d31 < dmin * 2 or d21 == 0 or d21 == d31:
                    continue
                r = int(round(16 * d21 / d31))
                s21 = int(round((f[j2] - f[i]) / 3))
                s31 = int(round((f[j3] - f[i]) / 3))
                band = int(f[i] // 18)
                H.append(((r * 64 + (s21 + 32)) * 64 + (s31 + 32)) * 16 + band)
                T1.append(t[i])
                D.append(d31)
                F1.append(f[i])
    return (np.array(H, np.int64), np.array(T1, np.int64), np.array(D, np.int64), np.array(F1, np.int64))


PER_SECOND, FAN = 24, 4


def prints(y):
    t, f = peaks(y, PER_SECOND)
    return triplets(t, f, fan=FAN)


def matches(song, mix, ratio=(0.86, 1.16), max_shift=6):
    """All hash agreements: (recording frame, song frame, tempo ratio, pitch shift in thirds)."""
    hs, ts, ds, fs = song
    hm, tm, dm, fm = mix
    out = []
    order = np.argsort(hm)
    hm_s = hm[order]
    for band_move in (-1, 0, 1):
        # look the song's hash up with f1 one coarse band higher/lower too
        q = hs - (hs % 16) + np.clip(hs % 16 + band_move, 0, 15)
        lo = np.searchsorted(hm_s, q, "left")
        hi = np.searchsorted(hm_s, q, "right")
        cnt = hi - lo
        if cnt.sum() == 0:
            continue
        si = np.repeat(np.arange(len(hs)), cnt)
        mi = order[np.concatenate([np.arange(a, b) for a, b in zip(lo[cnt > 0], hi[cnt > 0])])]
        r = dm[mi] / ds[si]
        sh = fm[mi] - fs[si]
        ok = (r >= ratio[0]) & (r <= ratio[1]) & (abs(sh) <= max_shift)
        out.append(np.stack([tm[mi][ok], ts[si][ok], r[ok], sh[ok]], 1))
    return np.concatenate(out) if out else np.zeros((0, 4))


def segments(m, min_moments=12, ratios=np.arange(0.86, 1.16, 0.004), tol=0.12, moment=0.5, max_segs=6):
    """Straight runs of a song: a tempo ratio R and offset where many
    different moments of the recording agree (one held note repeats a hash
    many times at one instant, so votes are counted once per half second).
    Each run's line is then fitted on its votes: recording time =
    offset + R * song time. Returns runs with the recording frames heard."""
    if len(m) == 0:
        return []
    tm, ts, r = m[:, 0] / FPS, m[:, 1] / FPS, m[:, 2]
    alive = np.ones(len(m), bool)
    segs = []
    for _ in range(max_segs):
        best = None
        for R in ratios:
            sel = alive & (abs(r / R - 1) < 0.10)
            if sel.sum() < min_moments:
                continue
            off = tm[sel] - ts[sel] * R
            ob = np.floor(off / (2 * tol)).astype(np.int64)
            mb = np.floor(tm[sel] / moment).astype(np.int64)
            pair = np.unique(ob * 10_000_000 + mb)
            cells, n = np.unique(pair // 10_000_000, return_counts=True)
            k = np.argmax(n)
            if best is None or n[k] > best[0]:
                best = (n[k], R, (cells[k] + 0.5) * 2 * tol)
        if best is None or best[0] < min_moments:
            break
        _, R, off0 = best
        inl = alive & (abs(tm - ts * R - off0) < 2 * tol)
        for _ in range(3):        # refine the line on its votes
            A = np.stack([np.ones(inl.sum()), ts[inl]], 1)
            (off0, R), *_ = np.linalg.lstsq(A, tm[inl], rcond=None)
            inl = alive & (abs(tm - ts * R - off0) < tol)
            if inl.sum() < min_moments:
                break
        alive &= ~inl
        # chance votes fall on the line too, thinly, wherever the song isn't:
        # keep the dense stretch (>= 3 moments per 4 s, gaps up to 8 s)
        frames = dense(np.sort(tm[inl]), moment)
        moments = len(np.unique(np.floor(frames / moment)))
        if moments < min_moments:
            continue
        segs.append({"ratio": float(R), "offset": float(off0), "votes": int(len(frames)), "moments": int(moments),
                     "shift": float(np.median(m[inl, 3])), "times": frames})
    return segs


def dense(times, moment=0.5, window=4.0, need=3, gap=8.0):
    """The longest stretch of `times` where every `window` seconds hold at
    least `need` distinct moments, bridging gaps up to `gap` seconds."""
    if len(times) == 0:
        return times
    mom = np.unique(np.floor(times / moment)) * moment
    ok = np.array([np.sum((mom >= t) & (mom < t + window)) >= need for t in mom])
    good = mom[ok]
    if len(good) == 0:
        return times[:0]
    # split where good moments are more than `gap` apart; keep the longest
    cuts = np.flatnonzero(np.diff(good) > gap)
    pieces = np.split(good, cuts + 1)
    best = max(pieces, key=lambda p: (len(p), p[-1] - p[0]))
    lo, hi = best[0], best[-1] + window
    return times[(times >= lo) & (times <= hi)]
