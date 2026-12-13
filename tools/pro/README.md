# tools/pro — Passable against real DJs

Measures how real DJs mix (their recorded sets) and how Passable mixes the
same songs in the same order, with one measurement for both, so the two can
be compared without anyone listening.

Pipeline (`.venv`: `uv venv --python 3.12 .venv`, then numpy scipy librosa
soundfile torch beat_this transformers nnAudio scikit-learn):

1. `harvest.py WORK` — DJ sets on YouTube (open format, hip-hop, R&B, pop,
   dancehall…) whose chapters or description list timestamped tracks.
2. `fetch.py WORK` — each set's audio and its songs (YouTube Music songs
   search, Opus as served).
3. `align.py WORK SET` — where every song plays in the recording
   (tempo- and pitch-robust triplet fingerprints after Six & Leman, ISMIR
   2014, ordered by the tracklist) and each song's low/mid/high (and, with
   Passable's stems, voice/instrumental) gain, fitted frame by frame inside
   every beat. Checked on Passable's own render against `passable-render
   --timeline`: B's entry and A's exit unbiased, median error ~8 s.
4. `passable_side.py WORK SET` — Passable mixes the set's songs in the DJ's
   order (study cache `WORK/pcache`, never the app's), then step 3 on it.
5. `describe.py` → one row per transition; `compare.py DJ_ROWS ROWS` — per
   descriptor, Passable's distance from the DJs in units of how far DJs are
   from each other (split-half Wasserstein; 1 = within DJ spread).
6. `variants.py WORK NAME "flags"` — the kept sets re-mixed with
   `passable-render` flags (`--swap-from`, `--b-with-swap`, `--a-tail`,
   `--cue-weight`) and compared again.
7. `critic.py` — MERT-v1-95M embeddings of each handover relative to its own
   songs; a held-out DJ-vs-Passable classifier.

`study.py djs|passable|report WORK` drives it.

## 2026-12-12 results (22 DJ sets, 454 transitions; Passable 3 sets, 57)

- Within the DJs' own spread: blend length, how long a song plays (~1:50),
  how much of A is left unplayed, vocal holes, key.
- Outside it: how B comes in. DJs hand B the bass within ~2 beats and have
  it at full level in ~8; Passable stages B in over ~55 beats. DJs start B
  near its beginning (median 4 s in), Passable ~34 s in. DJs also let two
  singers overlap (8–20 beats) and play songs ~3 % fast.
- Moving Passable toward the DJs' entry made the defect score on the user's
  113-song set worse: early swap + B's melody with it 406 → 502, cue weight
  10 alone 406 → 469, mostly vocal handovers (B in mid-part, words cut,
  blends barely shared). DJs' fast entry rides on vocal overlap Passable is
  built to avoid; the staged entry stays. Flags left in, default off.
- The MERT critic can't tell Passable's handovers from the DJs' on held-out
  sets (AUC 0.38).

## Overnight 2026-12-13 (score.py --fixed: the user's 113-song set and three 15-song sets, 536.1 before)

| Variant (passable-render flags) | Total | Verdict |
|---|---|---|
| `--voice-overlap 1` (A finishes its sentence over B's first beat) | 527.6 | noise: placements reshuffled |
| `--a-tail` alone (A's melody and drums fade to the end) | 687 | worse everywhere |
| early swap + B's melody on it + `--carry-any-groove` | 498 on the 113 alone | worse (vocals) |
| `--b-open 2` | 545.9 | worse |
| `--b-open 1` | 523.4 | better, no set worse |
| **`--b-open 0.5` (adopted)** | **519.1** | better, no set worse; 86-song set 297.2 -> 283.2 |
| `--b-open 0.25` | worse on the 113, a switch ticks | |
| `--b-melody 0.125` (B's melody at an eighth) | 533.8 | mixed |
| `--a-dissolve 3` | 529.7 | mixed |
| `--a-drums-tail` (A's tops fade from the swap to the end) | 536.2 | worse |

`order_stats.py`: DJs step 3.4 % in tempo between songs (90 % under 10 %), Passable's Auto-Order 4.0 %; 55 % of DJs' steps cross 3+ Camelot keys, Passable's 31 %.
Robustness: 48 unusual songs (90 s to 8 min, random genres) loaded, planned and rendered without a failure.
