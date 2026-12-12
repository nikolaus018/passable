#!/usr/bin/env python3
"""Find where every song of a DJ set plays in the set's recording, and how
loud each of its bands is, beat by beat: the DJ's fader and EQ moves.

    align.py WORK_DIR SET_ID
    align.py WORK_DIR --audio MIX_FILE --tracklist LIST.json --name NAME
                                (any recording, e.g. Passable's own render of
                                 the same songs, measured the same way)

Method:
  1. Where each song plays: tempo- and pitch-robust audio fingerprints
     (fingerprint.py, after Six & Leman, ISMIR 2014) give straight runs
     (recording time = offset + ratio * song time, pitch moved by `shift`).
     A dynamic program picks one main run per song so the songs play in
     the tracklist's order (a chorus matching minutes away can't win);
     other runs of a song between its neighbours count as cue jumps.
     (Beat-synchronous chroma/MFCC alignment after Kim et al., ISMIR 2020,
     was tried first: in dense live recordings it traced repetitions.)
  2. Beats of the recording and of every song (Beat This!, on the CPU).
  3. Each run is carried on CARRY seconds either way (the song may sound
     quieter there, mixed under or EQ'd: step 4 decides how loud); further
     away the song is taken as absent.
  4. Per recording beat and band (low < 200 Hz, mid, high > 2.5 kHz), the
     recording's power on a semitone grid fitted as non-negative sums of
     the songs' power at their aligned moments: each song's band gains.
Gains are in dB against the song's own median level while it plays alone,
so a recording's master level and limiter don't matter.

Writes WORK_DIR/aligned/<name>.json.
"""
import argparse
import json
import os
import subprocess
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fingerprint as fp  # noqa: E402

fp.PER_SECOND, fp.FAN = 40, 6
SR = 22050
HOP = 512
N_FFT = 4096
CARRY = 40.0                   # seconds a run is carried on for the gain fit
MIN_RUN = 15.0                 # seconds a main run must span
FMIN = 32.70                   # C1
NBANDS = 96
LOW_HZ, HIGH_HZ = 200.0, 2500.0


def decode(path, sr=SR):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-ac", "1", "-ar", str(sr), "-f", "f32le", "-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype=np.float32).copy()


_beat_model = None


def beats_of(y):
    global _beat_model
    if _beat_model is None:
        from beat_this.inference import Audio2Beats
        _beat_model = Audio2Beats(checkpoint_path="small0", device="cpu", dbn=False)
    b, d = _beat_model(y, SR)
    return np.asarray(b, dtype=np.float64), np.asarray(d, dtype=np.float64)


def semitone_matrix():
    freqs = np.fft.rfftfreq(N_FFT, 1.0 / SR)
    centers = FMIN * 2.0 ** (np.arange(NBANDS) / 12.0)
    centers = centers[centers < SR / 2 * 0.95]
    W = np.zeros((len(centers), len(freqs)), dtype=np.float32)
    for i, c in enumerate(centers):
        lo, hi = c * 2 ** (-1 / 12), c * 2 ** (1 / 12)
        up = (freqs >= lo) & (freqs <= c)
        dn = (freqs > c) & (freqs <= hi)
        W[i, up] = (freqs[up] - lo) / (c - lo)
        W[i, dn] = (hi - freqs[dn]) / (hi - c)
        if not W[i].any():
            W[i, np.argmin(abs(freqs - c))] = 1
    return W, centers


SEMI, CENTERS = semitone_matrix()


def cache_key(path):
    """A file's name without extension; a render (set.wav) is named by its
    folder, since every render has the same file name."""
    key = os.path.basename(path).rsplit(".", 1)[0]
    if key == "set":
        # every render is set.wav, and a variant's folders repeat the set's
        # name: name it by the two folders above it
        d = os.path.dirname(os.path.abspath(path))
        key = os.path.basename(os.path.dirname(d)) + "-" + os.path.basename(d) + "-set"
    return key


def song_prints(path, cache_dir):
    """Fingerprints only (cheap): enough to find where a song plays."""
    key = cache_key(path)
    cp = os.path.join(cache_dir, key + ".fp.npz")
    if os.path.exists(cp):
        z = np.load(cp)
        return {k: z[k] for k in z.files}
    y = decode(path, fp.SR)
    h, t1, d, f1 = fp.prints(y)
    f = {"fp_h": h, "fp_t": t1, "fp_d": d, "fp_f": f1, "duration": np.array(len(y) / fp.SR)}
    os.makedirs(cache_dir, exist_ok=True)
    np.savez(cp, **f)
    return f


def features(path, cache_dir):
    """Fingerprints, beats, downbeats and frame-level semitone power."""
    import librosa
    key = cache_key(path)
    cp = os.path.join(cache_dir, key + ".v5.npz")
    if os.path.exists(cp):
        z = np.load(cp)
        f = {k: z[k] for k in z.files}
    else:
        y = decode(path)
        beats, downs = beats_of(y)
        if len(beats) < 32:
            raise RuntimeError(f"{path}: only {len(beats)} beats")
        P = SEMI @ (np.abs(librosa.stft(y, n_fft=N_FFT, hop_length=HOP)) ** 2)
        f = {"beats": beats, "downbeats": downs, "duration": np.array(len(y) / SR),
             "fpow": (P.T / (P.max() + 1e-20)).astype(np.float16)}   # relative: gains are normalised later
        os.makedirs(cache_dir, exist_ok=True)
        np.savez(cp, **f)
    f.update(song_prints(path, cache_dir))
    return f


def stem_power(work, song_path, cache_dir):
    """Frame-level semitone power of a song's voice and of the rest, from
    the stems Passable separated (WORK_DIR/pcache), or None."""
    import glob
    import librosa
    vid = os.path.basename(song_path).rsplit(".", 1)[0]
    cp = os.path.join(cache_dir, vid + ".stems.npz")
    if os.path.exists(cp):
        z = np.load(cp)
        return {"voc": z["voc"].astype(np.float32), "inst": z["inst"].astype(np.float32)}
    folder = None
    for src in glob.glob(os.path.join(work, "pcache", "*", "source.txt")):
        if os.path.basename(open(src).read().strip()).rsplit(".", 1)[0] == vid:
            folder = os.path.dirname(src)
    if folder is None or not os.path.exists(os.path.join(folder, "vocals.L.f32")):
        return None

    def mono(stem):
        x = np.fromfile(os.path.join(folder, stem + ".L.f32"), np.float32)
        x = x + np.fromfile(os.path.join(folder, stem + ".R.f32"), np.float32)[:len(x)]
        x = x[: len(x) // 2 * 2].reshape(-1, 2).mean(1) * 0.5      # 44.1 -> 22.05 kHz
        return x
    voc = mono("vocals")
    inst = mono("drums") + mono("bass") + mono("other")
    n = min(len(voc), len(inst))
    pv = SEMI @ (np.abs(librosa.stft(voc[:n], n_fft=N_FFT, hop_length=HOP)) ** 2)
    pi = SEMI @ (np.abs(librosa.stft(inst[:n], n_fft=N_FFT, hop_length=HOP)) ** 2)
    top = max(pv.max(), pi.max()) + 1e-20
    out = {"voc": (pv.T / top).astype(np.float16), "inst": (pi.T / top).astype(np.float16)}
    np.savez(cp, **out)
    return {k: v.astype(np.float32) for k, v in out.items()}


def prints_of(f):
    return (f["fp_h"], f["fp_t"], f["fp_d"], f["fp_f"])


def ordered_runs(cands):
    """One main run per song (or none), songs in tracklist order: the
    heaviest chain of runs whose song index and start time both increase
    (weight = agreeing moments). cands[k] = list of runs."""
    items = sorted([(r["start"], k, r) for k, runs in enumerate(cands) for r in runs], key=lambda x: x[0])
    n = len(items)
    best, back = [0.0] * n, [-1] * n
    for i, (st, k, r) in enumerate(items):
        best[i] = r["moments"]
        for j in range(i):
            sj, kj, _ = items[j]
            if kj < k and sj + 5 < st and best[j] + r["moments"] > best[i]:
                best[i], back[i] = best[j] + r["moments"], j
    choice = [None] * len(cands)
    if n:
        i = max(range(n), key=lambda i: best[i])
        while i != -1:
            choice[items[i][1]] = items[i][2]
            i = back[i]
    return choice


def shifted_power(P, k):
    x = np.arange(P.shape[1])
    src = x - k / 3.0
    return np.stack([np.interp(src, x, row, left=0, right=0) for row in P])


def nnls(A, y):
    from scipy.optimize import nnls as _nnls
    s = A.max() + 1e-12
    w = 1.0 / (np.sqrt(y) + 1e-3 * np.sqrt(y.max() + 1e-12))
    x, _ = _nnls(A * w[:, None] / s, y * w / s)
    return x


def db(x):
    return 20 * np.log10(np.maximum(x, 1e-6))


def measure(work, name, mix_path, tracks, song_paths):
    cache = os.path.join(work, "feat")
    mix = features(mix_path, cache)
    mbeats = mix["beats"]
    nmix = len(mbeats) - 1
    mprints = prints_of(mix)
    songs, cands = {}, []
    for k in range(len(tracks)):
        p = song_paths.get(k)
        runs = []
        if p:
            try:
                s = song_prints(p, cache)
                for r in fp.segments(fp.matches(prints_of(s), mprints)):
                    span = r["times"][-1] - r["times"][0]
                    if span >= MIN_RUN:
                        runs.append({**r, "start": float(r["times"][0]), "end": float(r["times"][-1])})
            except Exception as e:
                print("  skip", p, e, file=sys.stderr)
        cands.append(runs)
    main = ordered_runs(cands)
    for k, m in enumerate(main):          # beats and spectra only where a song was found
        if m is not None:
            try:
                songs[k] = features(song_paths[k], cache)
            except Exception as e:
                print("  skip", song_paths[k], e, file=sys.stderr)
                main[k] = None
    starts = [m["start"] if m else None for m in main]
    out_songs = {}
    maps = {}
    for k, m in enumerate(main):
        if m is None:
            continue
        # neighbours' main runs bound where this song's other runs may be
        prev_s = max([s for s in starts[:k] if s is not None], default=-1e9)
        next_s = min([s for s in starts[k + 1:] if s is not None], default=1e9)
        runs = [m] + [r for r in cands[k] if r is not m and r["start"] > prev_s and r["end"] < next_s + 60
                      and (r["end"] < m["start"] or r["start"] > m["end"])]
        runs.sort(key=lambda r: r["start"])
        s = songs[k]
        sbeats = s["beats"]
        pos = np.full(nmix, np.nan)
        core = np.zeros(nmix, bool)
        shift = np.zeros(nmix)
        for r in runs:
            lo, hi = r["start"] - CARRY, r["end"] + CARRY
            for i in np.flatnonzero((mbeats[:nmix] >= lo) & (mbeats[:nmix] <= hi)):
                t_song = (mbeats[i] - r["offset"]) / r["ratio"]
                if not (0 <= t_song <= sbeats[-1]):
                    continue
                if np.isnan(pos[i]) or r["start"] <= mbeats[i] <= r["end"]:
                    pos[i] = np.interp(t_song, sbeats, np.arange(len(sbeats)))
                    shift[i] = r["shift"]
                    core[i] = core[i] or (r["start"] <= mbeats[i] <= r["end"])
        maps[k] = (pos, core, shift)
        out_songs[k] = {"runs": [{"start": r["start"], "end": r["end"], "ratio": r["ratio"], "offset": r["offset"],
                                  "shift": r["shift"], "moments": r["moments"],
                                  "heard": np.round(r["times"], 2).tolist()} for r in runs]}
    # band gains, fitted frame by frame (23 ms) inside each recording beat:
    # the songs' hits and notes land at different instants, so their
    # time-frequency patterns tell them apart where beat averages can't
    bands = {"low": CENTERS < LOW_HZ, "mid": (CENTERS >= LOW_HZ) & (CENTERS < HIGH_HZ), "high": CENTERS >= HIGH_HZ,
             "all": np.ones(len(CENTERS), bool)}
    stems = {k: s for k in maps if (s := stem_power(work, song_paths[k], cache)) is not None}
    gains = {k: {b: np.full(nmix, np.nan) for b in list(bands) + (["voc", "inst"] if k in stems else [])}
             for k in maps}
    resid = np.full(nmix, np.nan)
    fps = SR / HOP
    mf = mix["fpow"].astype(np.float32)
    runs_of = {k: out_songs[k]["runs"] for k in maps}
    sf = {k: songs[k]["fpow"].astype(np.float32) for k in maps}
    shifted = {}
    for i in range(nmix):
        present = [k for k in maps if not np.isnan(maps[k][0][i])]
        if not present:
            continue
        f0, f1 = int(mbeats[i] * fps), int(mbeats[i + 1] * fps)
        f1 = min(max(f1, f0 + 1), len(mf))
        if f0 >= len(mf):
            break
        tmix = np.arange(f0, f1) / fps
        cols = []
        for k in present:
            # the run that maps this moment (main run or a cue jump)
            r = min(runs_of[k], key=lambda r: 0 if r["start"] <= mbeats[i] <= r["end"]
                    else min(abs(mbeats[i] - r["start"]), abs(mbeats[i] - r["end"])))
            sh = int(round(r["shift"]))
            if (k, sh) not in shifted:
                shifted[(k, sh)] = shifted_power(sf[k], sh) if sh else sf[k]
            idx = np.clip(np.round((tmix - r["offset"]) / r["ratio"] * fps).astype(int), 0, len(sf[k]) - 1)
            cols.append(shifted[(k, sh)][idx])            # [frames, bins]
        Y = mf[f0:f1]
        for b, sel in bands.items():
            X = np.stack([c[:, sel].ravel() for c in cols], 1)
            g = nnls(X, Y[:, sel].ravel())
            for k, gi in zip(present, g):
                gains[k][b][i] = np.sqrt(max(gi, 0))
        X = np.stack([c.ravel() for c in cols], 1)
        y = Y.ravel()
        g_all = nnls(X, y)
        w = 1.0 / (y + 1e-3 * y.max() + 1e-20)
        resid[i] = float(np.sum(w * (X @ g_all - y) ** 2) / np.sum(w * y ** 2))
        # songs whose stems are known: their voice and the rest as two parts,
        # so a voice kept up while the music is EQ'd away (stem mixing) or
        # muted while the music plays is measured as such
        if any(k in stems for k in present):
            cols2, owner = [], []
            for k, c in zip(present, cols):
                if k in stems:
                    r = min(runs_of[k], key=lambda r: 0 if r["start"] <= mbeats[i] <= r["end"]
                            else min(abs(mbeats[i] - r["start"]), abs(mbeats[i] - r["end"])))
                    idx = np.clip(np.round((tmix - r["offset"]) / r["ratio"] * fps).astype(int), 0,
                                  len(stems[k]["voc"]) - 1)
                    for part in ("voc", "inst"):
                        cols2.append(stems[k][part][idx].ravel())
                        owner.append((k, part))
                else:
                    cols2.append(c.ravel())
                    owner.append((k, None))
            g2 = nnls(np.stack(cols2, 1), y)
            for (k, part), gi in zip(owner, g2):
                if part:
                    gains[k][part][i] = np.sqrt(max(gi, 0))
    for k in maps:
        others = np.zeros(nmix, bool)
        for o in maps:
            if o != k:
                others |= ~np.isnan(maps[o][0])
        solo = maps[k][1] & ~others
        ref = {b: float(np.nanmedian(g[solo])) if solo.sum() >= 8 else float(np.nanmedian(g[maps[k][1]]))
               for b, g in gains[k].items()}
        if k in stems:
            # a voice's gain means something only where it sings: its
            # reference is the solo beats where its stem is within 20 dB of
            # its loud singing (elsewhere the fit has nothing to weigh)
            vp = stems[k]["voc"].sum(1)
            pos_k = maps[k][0]
            fb = SR / HOP
            sb = songs[k]["beats"]
            vlev = np.full(nmix, -200.0)
            for i in np.flatnonzero(~np.isnan(pos_k)):
                t = np.interp(pos_k[i], np.arange(len(sb)), sb)
                vlev[i] = 10 * np.log10(vp[min(int(t * fb), len(vp) - 1)] + 1e-20)
            loud = vlev > np.percentile(vlev[vlev > -200], 90) - 20 if (vlev > -200).any() else vlev > 0
            sel = solo & loud if (solo & loud).sum() >= 8 else maps[k][1] & loud
            if sel.sum() >= 4:
                ref["voc"] = float(np.nanmedian(gains[k]["voc"][sel]))
                ref["inst"] = float(np.nanmedian(gains[k]["inst"][solo])) if solo.sum() >= 8 else ref["inst"]
        pos, core, shift = maps[k]
        out_songs[k].update({
            "index": k, "title": tracks[k]["title"], "song": tracks[k].get("song"), "solo_beats": int(solo.sum()),
            "song_beat": [None if np.isnan(v) else round(float(v), 3) for v in pos],
            "core": core.astype(int).tolist(), "shift": shift.tolist(),
            "gain_db": {b: [None if not np.isfinite(v) else round(float(v), 2) for v in db(g / max(ref[b], 1e-9))]
                        for b, g in gains[k].items()},
            "song_beats": songs[k]["beats"].tolist(), "song_downbeats": songs[k]["downbeats"].tolist(),
            "segments": out_songs[k]["runs"]})
    res = {"name": name, "mix": mix_path, "mix_beats": mbeats.tolist(), "mix_downbeats": mix["downbeats"].tolist(),
           "residual": [None if np.isnan(v) else round(float(v), 4) for v in resid],
           "songs": {str(k): v for k, v in out_songs.items()}}
    os.makedirs(os.path.join(work, "aligned"), exist_ok=True)
    json.dump(res, open(os.path.join(work, "aligned", name + ".json"), "w"))
    order_ok = [m["start"] for m in main if m]
    print(f"{name}: {len(out_songs)}/{len(tracks)} songs found ({len(song_paths)} fetched), "
          f"median fit residual {np.nanmedian(resid):.3f}", flush=True)
    return res


def audio_path(folder, vid):
    for ext in (".webm", ".opus", ".m4a", ".wav", ".flac"):
        p = os.path.join(folder, vid + ext)
        if os.path.exists(p):
            return p
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("work")
    ap.add_argument("set_id", nargs="?")
    ap.add_argument("--audio")
    ap.add_argument("--tracklist")
    ap.add_argument("--name")
    a = ap.parse_args()
    if a.audio:
        tl = json.load(open(a.tracklist))
        tracks = tl["tracks"]
        paths = {k: t["path"] for k, t in enumerate(tracks) if t.get("path")}
        measure(a.work, a.name, a.audio, tracks, paths)
        return
    st = json.load(open(os.path.join(a.work, "sets", a.set_id + ".json")))
    tdir = os.path.join(a.work, "audio/tracks")
    paths = {k: audio_path(tdir, t["song"]["id"]) for k, t in enumerate(st["tracks"]) if t.get("song")}
    paths = {k: p for k, p in paths.items() if p}
    measure(a.work, a.set_id, audio_path(os.path.join(a.work, "audio/mixes"), a.set_id), st["tracks"], paths)


if __name__ == "__main__":
    main()
