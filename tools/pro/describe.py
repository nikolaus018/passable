#!/usr/bin/env python3
"""Turn aligned sets (align.py) into one row of numbers per transition,
measured the same way for a DJ's recording and for Passable's render.

    describe.py ALIGNED.json [ALIGNED.json ...] > rows.jsonl

A transition is two songs adjacent in the tracklist, both aligned. Per
transition (beats are the recording's own beats):
  overlap        beats both songs sound (each holding within 30 dB of its solo level)
  b_in_beat      B's first audible beat, a_out_beat A's last
  band handovers for each band, the beat B's gain passes A's
                 (bass_swap = low band), and its offset from the overlap start
  a_fall         beats A takes from -3 dB to -20 dB (0 = a cut)
  b_rise         beats B takes from -20 dB to -3 dB
  b_entry_s      where in B the DJ started: B's own seconds at its first beat
  b_entry_frac   ... as a share of B's length
  a_exit_left_s  seconds of A left unplayed when it's gone
  b_entry_bar_phase  B's first audible beat in B's own bar (0 = downbeat)
  b_entry_on_mix_downbeat  whether it lands on one of the recording's downbeats
  played_s       how long B plays (from its entry to its own exit)
  tempo_ratio    recording tempo / B's own tempo at B's entry
  shift_thirds   pitch moved (thirds of a semitone): 0 with key lock
  jumps          cue jumps inside B (more than one diagonal)
  fit            median fit residual over the transition
  fit_solo       median fit residual where the songs play alone just around
                 it: the recording's quality (lower is surer)
  vocal_clash_beats  beats both singers are heard (vocal stems known)
  a_voice_after_swap beats A's voice stays heard after B's bass takes over
  b_sings_at_swap    B heard singing within 2 beats of the bass swap
  vocal_hole_beats   longest run of beats nobody is heard singing while a
                 song that's in would be singing
  heard_overlap_s  A's last fingerprint-heard moment minus B's first (an
                 overlap measure independent of the gain fit)
"""
import json
import os
import sys

import numpy as np

AUDIBLE = -30.0
HOLD = 4
BANDS = ("low", "mid", "high")


def arr(x):
    return np.array([np.nan if v is None else v for v in x], dtype=float)


def first(mask):
    i = np.flatnonzero(mask)
    return int(i[0]) if len(i) else None


def last(mask):
    i = np.flatnonzero(mask)
    return int(i[-1]) if len(i) else None


SINGING = -20.0       # vocal stem within 20 dB of its own loud singing
_vocal = {}


def vocal_of(work, song):
    """(times, dB) of a song's vocal stem, or None."""
    vid = (song or {}).get("id")
    if not vid:
        return None
    if vid not in _vocal:
        p = os.path.join(work, "vocal", vid + ".npz")
        _vocal[vid] = (np.load(p)["times"], np.load(p)["db"]) if os.path.exists(p) else None
    return _vocal[vid]


def singing(song, gains_mid, beats_song, song_beat, n):
    """Per recording beat: (would sing in its own song, heard singing)."""
    would = np.zeros(n, bool)
    heard = np.zeros(n, bool)
    v = song["_vocal"]
    for i in range(n):
        sb = song_beat[i]
        if sb is None:
            continue
        t = np.interp(sb, np.arange(len(beats_song)), beats_song)
        lvl = np.interp(t, v[0], v[1])
        would[i] = lvl > SINGING
        g = gains_mid[i]
        heard[i] = would[i] and g is not None and np.isfinite(g) and lvl + g > SINGING
    return would, heard


def describe(path):
    al = json.load(open(path))
    work = os.path.dirname(os.path.dirname(os.path.abspath(path)))
    beats = np.array(al["mix_beats"])
    downs = np.array(al["mix_downbeats"])
    resid = arr(al["residual"])
    songs = sorted(al["songs"].values(), key=lambda s: s["index"])
    rows = []
    period = np.median(np.diff(beats))
    for A, B in zip(songs, songs[1:]):
        if B["index"] != A["index"] + 1:
            continue
        ga = {b: arr(A["gain_db"][b]) for b in BANDS + ("all",)}
        gb = {b: arr(B["gain_db"][b]) for b in BANDS + ("all",)}
        ga_all = np.nan_to_num(ga["all"], nan=-120)
        gb_all = np.nan_to_num(gb["all"], nan=-120)
        core_a, core_b = np.array(A["core"], bool), np.array(B["core"], bool)
        ca, cb = last(core_a), first(core_b)
        if ca is None or cb is None:
            continue
        # B comes in where its level first holds above -30 dB for 4 beats,
        # A is gone after the last beat it held there (checked against
        # Passable's own timeline: unbiased, median error ~8 s)
        lo, hi = max(0, cb - 120), min(len(beats) - 2, ca + 120)
        b_in = next((i for i in range(lo, hi) if np.median(gb_all[i:i + HOLD]) > AUDIBLE), None)
        a_out = next((i for i in range(hi, lo, -1) if np.median(ga_all[max(0, i - HOLD + 1):i + 1]) > AUDIBLE), None)
        if a_out is None or b_in is None:
            continue
        r = {"set": al["name"], "a": A["title"], "b": B["title"], "a_index": A["index"], "b_index": B["index"],
             "a_out_beat": a_out, "b_in_beat": b_in, "overlap": int(a_out - b_in + 1),
             "overlap_s": float(beats[min(a_out + 1, len(beats) - 1)] - beats[b_in])}
        span = np.arange(max(0, b_in - 4), min(len(beats) - 1, a_out + 5))
        for b in BANDS:
            d = np.nan_to_num(gb[b][span], nan=-99) - np.nan_to_num(ga[b][span], nan=-99)
            k = first(d > 0)
            r[f"{b}_swap_beat"] = None if k is None else int(span[k])
            r[f"{b}_swap_from_start"] = None if k is None else int(span[k] - b_in)
        # A's fall and B's rise (full band)
        a_hi = last(ga_all[:a_out + 1] > -3)
        r["a_fall"] = None if a_hi is None else int(a_out - a_hi)
        b_hi = first((gb_all > -3) & (np.arange(len(gb_all)) >= b_in))
        r["b_rise"] = None if b_hi is None else int(b_hi - b_in)
        sb = B["song_beat"][b_in]
        bbeats = np.array(B["song_beats"])
        if sb is not None:
            j = int(round(sb))
            t_in = float(bbeats[min(j, len(bbeats) - 1)])
            r["b_entry_s"] = t_in
            r["b_entry_frac"] = t_in / float(bbeats[-1] + period)
            bd = np.array(B["song_downbeats"])
            if len(bd):
                k = np.searchsorted(bbeats, bd)
                below = k[k <= j]
                r["b_entry_bar_phase"] = int((j - below[-1]) % 4) if len(below) else None
        sa = A["song_beat"][a_out]
        abeats = np.array(A["song_beats"])
        if sa is not None:
            r["a_exit_left_s"] = float(abeats[-1] - abeats[min(int(round(sa)), len(abeats) - 1)])
        r["b_entry_on_mix_downbeat"] = bool(len(downs) and np.min(abs(downs - beats[b_in])) < 0.25 * period)
        # tempo at B's entry: recording beats vs B's own beats over 16 beats
        e = min(b_in + 16, len(beats) - 1)
        sb2 = B["song_beat"][e] if e < len(B["song_beat"]) else None
        if sb is not None and sb2 is not None and e > b_in:
            own = float(np.interp(sb2, np.arange(len(bbeats)), bbeats) - np.interp(sb, np.arange(len(bbeats)), bbeats))
            r["tempo_ratio"] = own / float(beats[e] - beats[b_in]) if own > 0 else None
        r["shift_thirds"] = float(np.median(np.array(B["shift"])[core_b])) if core_b.any() else None
        r["jumps"] = len(B["segments"]) - 1
        # vocal handover (songs whose vocal stem Passable separated)
        va, vb = vocal_of(work, A.get("song")), vocal_of(work, B.get("song"))
        if va is not None and vb is not None:
            A["_vocal"], B["_vocal"] = va, vb
            n = len(beats) - 1
            # the voice's own gain where its stems were fitted as a part
            wa, ha_ = singing(A, A["gain_db"].get("voc", A["gain_db"]["mid"]), np.array(A["song_beats"]),
                              A["song_beat"], n)
            wb, hb_ = singing(B, B["gain_db"].get("voc", B["gain_db"]["mid"]), np.array(B["song_beats"]),
                              B["song_beat"], n)
            r["vocal_by_stem"] = "voc" in A["gain_db"] and "voc" in B["gain_db"]
            w0, w1 = max(0, b_in - 8), min(n, a_out + 9)
            r["vocal_clash_beats"] = int(np.sum(ha_[w0:w1] & hb_[w0:w1]))
            # nobody heard singing while A (still in) or B (already in) would be
            would = (wa[w0:w1] & (np.arange(w0, w1) <= a_out)) | (wb[w0:w1] & (np.arange(w0, w1) >= b_in))
            heardany = ha_[w0:w1] | hb_[w0:w1]
            hole = would & ~heardany
            run = best = 0
            for x in hole:
                run = run + 1 if x else 0
                best = max(best, run)
            r["vocal_hole_beats"] = int(best)
            # around the bass swap: does A's voice carry on over B's low end
            # until B sings, and is B singing yet?
            sw = r.get("low_swap_beat")
            if sw is not None and 0 <= sw < n:
                k = 0
                while sw + k < n and ha_[sw + k]:
                    k += 1
                r["a_voice_after_swap"] = int(k)
                r["a_would_after_swap"] = bool(wa[sw:min(n, sw + 8)].any())
                r["b_sings_at_swap"] = bool(hb_[max(0, sw - 2):sw + 3].any())
        # the same handover by the fingerprints alone: B's first heard moment
        # after A's main run began, A's last heard before B's main run ended
        ha = [t for run in A.get("segments", []) for t in run.get("heard", [])]
        hb = [t for run in B.get("segments", []) for t in run.get("heard", [])]
        if ha and hb:
            b_main = max(B["segments"], key=lambda x: x.get("moments", 0))
            a_main = max(A["segments"], key=lambda x: x.get("moments", 0))
            hb_after = [t for t in hb if t >= a_main["start"]]
            ha_before = [t for t in ha if t <= b_main["end"]]
            if hb_after and ha_before:
                r["heard_overlap_s"] = float(max(ha_before) - min(hb_after))
        r["fit"] = float(np.nanmedian(resid[span])) if len(span) else None
        # how well the recording itself is explained where each song plays
        # alone around the transition: recording quality, not mixing style
        # (a stem swap fits badly in its middle by nature)
        around = np.r_[max(0, b_in - 24):max(0, b_in - 2), a_out + 3:min(len(resid), a_out + 25)]
        vals = resid[around] if len(around) else np.array([])
        vals = vals[np.isfinite(vals)]
        r["fit_solo"] = float(np.median(vals)) if len(vals) >= 6 else None
        rows.append(r)
    # how long each B plays: its entry to the next transition's A exit
    for r, nxt in zip(rows, rows[1:]):
        if nxt["a_index"] == r["b_index"]:
            r["played_s"] = float(beats[nxt["a_out_beat"]] - beats[r["b_in_beat"]])
    return rows


def main():
    for p in sys.argv[1:]:
        for r in describe(p):
            print(json.dumps(r))


if __name__ == "__main__":
    main()
