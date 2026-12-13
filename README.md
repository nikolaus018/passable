# Passable

[![CI](https://github.com/nikolaus018/passable/actions/workflows/ci.yml/badge.svg)](https://github.com/nikolaus018/passable/actions/workflows/ci.yml)

A macOS app that mixes songs like a DJ, stem by stem. Add songs to a set and
Passable puts them in an order that flows, plans every transition, and plays or
renders one continuous mix. Any transition can be opened and edited by hand.
Everything runs on your Mac.

[Listen to transitions from a real set](https://passable.ringtwo.win)

![Transition editor: eight stem lanes with their automation, On The Floor into Dark Horse](docs/screenshots/transition.png)

![A 59-song set, ordered, with every transition planned](docs/screenshots/set.png)

Top: one transition of a 59-song set, as planned automatically. A's voice
leaves at the end of its line and B's takes over, the melodies swap, and the
kick and bass change hands on one downbeat. Bottom: the set, ordered, with what
each transition does.

```mermaid
flowchart LR
    S[Songs] --> SEP[Stem separation<br/>HTDemucs + Mel-Band RoFormer]
    SEP --> AN[Analysis<br/>beats, key, structure, vocal lines]
    AN --> ORD[Set ordering]
    ORD --> TR[Transition planning<br/>per stem automation]
    TR --> OUT[Playback / render<br/>AAC, WAV, .passablemix]
```

## Features

- **Stem separation** into vocals, melody, drums and bass on Core ML: drums, bass and melody from BS-RoFormer SW (on the MUSDB18 test excerpts 2.2 dB closer to the true drums than HTDemucs v4, 2.9 dB closer to the true melody), the voice from two RoFormers together, 3.2 dB closer than HTDemucs' (about 100 s for a 3½-minute track on an M5 the first time, separation and analysis together; cached after)
- **Analysis**: neural beat tracking, per-bar grids for songs with a drifting tempo, key detection, song structure and vocal line timing
- **Automatic set ordering and transitions** based on tempo, key, energy and section alignment
- **Vocal handovers between lines**: line timing from on-device speech recognition and a map of each singer's breaths, so one voice leaves and the next comes in on a breath, not in the middle of a word
- **Song requests while the set plays**: a requested song is downloaded, separated and mixed in after the playing song, or as soon as it fits, without stopping the music
- **Hand-editable automation**: volume, filter, EQ, reverb and delay lanes for every stem
- **Sample-exact rendering** to AAC or 24-bit WAV, plus a `.passable` set format
- **Passable for iPhone** (in [`ios/`](ios)) plays the sets you send it over Wi-Fi, with song-by-song Next/Previous and lock-screen controls
- **Passable for Windows** (in [`windows/`](windows)) is a native WinUI 3 player for the same `.passablemix` files, with the same song-by-song skipping and media keys

## Download

Get the latest `Passable-…-macOS.zip` from [Releases](https://github.com/nikolaus018/passable/releases/latest), unzip it and move **Passable** to Applications. It needs macOS 14 or later (hearing song lyrics needs macOS 26) and runs on Apple silicon and Intel. The app is ad-hoc signed, not notarized, so the first time macOS blocks it: open **System Settings → Privacy & Security** and click **Open Anyway**, or run `xattr -dr com.apple.quarantine /Applications/Passable.app`. Finding songs online needs `yt-dlp` and `ffmpeg` (`brew install yt-dlp ffmpeg`).

## Set tab

1. Add songs: drop files onto the window, **Add Files…** (⌘O), or **Find Online…**, which downloads to `~/Music/Passable`. The sheet stays open, so you can add several. It searches YouTube Music and YouTube:
   - **YouTube** (via `yt-dlp` and `ffmpeg`): downloads keep YouTube's own Opus stream (AAC if Opus is refused), without re-encoding. It's lossy, so a WAV would be bigger and no better.
2. Each song is split into **vocals, melody, drums and bass**, locally through Core ML: HTDemucs v4 for the band, Mel-Band RoFormer for the voice. Passable then finds its tempo, beat 1, key, and bar-by-bar structure and loudness. On macOS 26 it also listens to the words: the vocal stem goes through the system's on-device speech recogniser (in the languages installed on the Mac; English and German are tried), which gets many sung words wrong but not where a line starts and ends or that it comes back. Only those times are kept, not the text. Its times are a sixteenth or so off (now and then a beat), so the vocal stem's own breaths, down to 40 ms, are mapped too: a voice is cut or let in on the breath next to a line's edge, to the millisecond. A song played by a drummer, whose tempo breathes a percent or two from bar to bar, is held to its average tempo: each bar is stretched or squeezed to the same length (the drummer's feel inside it kept), so it is beat-matched like any studio record. One whose bars stray further than 8 % (a tempo that really changes) gets its bars one by one instead of a constant grid.
3. When all songs are ready, Passable orders them. It minimises tempo stretch, prefers compatible keys, opens on a song that leaves the set room to build (the arc counts ten times at the opener: over the 85 transitions of an 86-song set, the defect score fell 304.8 → 288.0 and big energy drops 9 → 6), keeps the energy building towards the set's hardest song, and favours pairs whose sections line up. Every set built is then measured on its audio, transition by transition, in the background (two cores while it plays): the defects the score below weighs that belong to a blend (a step it adds, the two songs barely heard together, a dip, clutter, a stretch nobody sings, a voice cut mid-sentence or brought in mid-part, a jump in the singer's level, words cut in two). A pair measures nearly the same in whatever order it sits, while its planned price foresaw that only loosely (r = 0.17), so what each pair measured is kept and priced in: an 86-song set went from 288.0 in defects to 261.2 ordered with the 192 pairs measured so far, and to 236.0 once the pairs that order brought in were measured too. A set ordered from scratch is ordered again, up to four times while it isn't playing, with what its build heard and measured on the audio (pairs whose beats don't lock or whose keys clash as they play, and pairs whose beats do): an 86-song set's first order scored 341.2 in defects, 305.8 once its order stayed. What is heard that way is kept from one version of Passable to the next. Songs added to a set that already has its order are fitted in where they go best, and the others stay where they are. **Auto-Order** orders everything from scratch; drag rows to override.
4. Every transition is planned from the two songs alone:
   - **Where:** B's next section (ideally its chorus or drop) lands as A leaves. Energy stays level, with no chorus into a quiet intro and no breakdown or fade-out inside the blend. Vocals hand over instead of clashing, on the edges of parts: where a voice starts or stops, where the song goes from lines it comes back to (a chorus) to lines it sings once (a verse), and never where a line is sung through the bar. The new voice comes in only where a part of it starts (after a rest, or where its verse turns into its chorus), never on a line in the middle of a verse, even if that means a few bars of the two beats alone; the old one leaves between two sentences, never on a breath in the middle of one. A singer who sings straight through where the lines say they end is taken out on the nearest real breath instead of through a word.
   - **How:** the blend fits the music: 8 or 16 bars (never longer than 45 seconds), or a **Drop Swap** (A rides its build, everything flips on B's drop) where B really drops at the switch. Big switches get a build-up (A's beat thins and throws into an echo). Vocals hand over between lines (found on each voice's own breaths: where reverb and delay fill the gaps, as in emo rap, a breath is as deep as that voice really falls between its lines, not a fixed 15 dB), and two singers meet at one level: the louder is brought down to the quieter for the handover (by up to 8 dB) and eased back to its own level over the next bars, so a new voice never jumps out or drops away; when the keys fit, the grooves lock and A is instrumental, B's vocal can sing over A's beat early in the blend (a mashup). Where A's own bars don't carry a blend (its voice sings on, a breakdown follows, the song is over), **A's beat loops**: from the end of a part its drums, bass line and melody repeat their last full four bars as a bed, its voice leaves on its last word, and B comes in over that. Where A's own drums drop out inside the blend before B's beat is in, A's last full-beat bars loop over the break, so the floor never loses the beat. Exactly one kick and one bass line at a time. B enters with its low end killed, and the lows swap on one downbeat, as late as B's drop when B is still building. Clashing keys swap melodies instead of layering them. Where B would hardly be heard under all of A, A's melody makes way early and A's beat carries B's parts in. Tempos more than 10 % apart never share a beat: A plays whole to the end of its phrase, its last beat goes into an echo, and B lands whole on its downbeat at its own tempo (a **Cut**), so no song is ever played far off its own speed. A song whose tempo really changes gets a cut too, or a DJ's bridge (four or eight bars, whichever leaves less of a hole): A's beat leaves first, its melody and vocal float on beatless into a reverb wash, and B drops in whole on its downbeat. The kick and bass change hands only where B has a low end of its own to take them.
   - **Levels:** every song's loud sections are matched (trim), so nothing jumps.
   - **Tempo:** a small tempo difference is B's alone: it is matched to A only while they overlap, then glides home and plays untouched. A bigger one (over 3 %) the two share: A glides to a tempo between theirs over its last bars alone, the blend plays there, and B glides home afterwards, so neither song is heard more than 5 % off its own. Glides ride the tempo at about 0.5 % a bar, as a DJ eases the pitch fader, so no one hears a song speed up or slow down. Stretching is sample-exact: a phase-locked vocoder for tonal stems, with the original drum hits copied onto their new positions.
5. **Listen** plays from four bars before a transition. **Edit** opens it in the Transition tab.

## Transition tab

Shows the transition that's playing, or the one you picked with **Edit**: both songs' 8 stem lanes with **volume, DJ filter, 3-band EQ (with kill), reverb send and delay send** automation. Click a lane to add a point and drag to move it; points snap to the beat unless you hold ⌥. Right-click a point to change its curve or delete it. Scroll to pan; pinch or ⌘-scroll to zoom. You can also move where the transition sits, switch the preset or length, shift B's key, or fix a song's beat grid from its **Grid** menu.

Any change goes straight into the set and unticks **Automatic**. Moving the transition, or picking a preset, length or key, keeps Passable writing the automation for your choice from what it hears in the two songs (grooves, notes, vocal lines); drawing on a lane takes the automation over by hand, and it then plays exactly as drawn. Tick **Automatic** again to return to the automatic transition. Undo and redo (⌘Z / ⇧⌘Z) cover your edits. Mute and solo apply to the set's playback.

One transport serves both tabs: **Space** plays or pauses, holding **M** mutes the playing song's vocal (let the crowd sing the chorus) and holding **S** leaves only that vocal, for as long as the key is down, **⌘→** (or the keyboard's ⏭ key) jumps to where the next transition begins, **⌘←** (⏮) goes back to the start of the current song's transition, and twice quickly to the one before. The ⏯ ⏮ ⏭ keys, headphone buttons and Control Center work while Passable is in the background. **Render** writes the whole set, or just this transition, as an AAC `.m4a` (256 kbps), which is plenty for songs from YouTube. Type a `.wav` name to get a 24-bit, 44.1 kHz WAV, lossless for your own files, or for other software. The set and your edits are remembered between launches.

## On your iPhone

**iPhone** in the transport bar sends the set to the Passable app on your phone (in [`ios/`](ios), see its [README](ios/README.md)): the set is
rendered here, packed with a map of where each song sits, and sent over Wi-Fi once the phone says yes. On the phone you
get the playing song, a track list, Next/Previous between songs, and lock-screen controls, instead of one long file.
**Save as File…** in the same panel writes a `.passablemix` to AirDrop. The format is documented in
`Passable/Model/PassableMix.swift`, which the phone app in [`ios/`](ios) compiles too.

## Set files (.passable)

**Set File → Export Set…** (⇧⌘E) saves the set as one `.passable` file with every song inside it, so it opens on any Mac. **Open Set…** (⇧⌘O), dragging the file onto the set, or double-clicking it in Finder brings it back: songs unpack into `~/Music/Passable` (a copy that's already there is reused), in the saved order, with your hand-shaped transitions and each song's analysis, so beat grids are exactly as they were. Stems are separated again on a new Mac.

The format is a small chunked container: magic `PASSABLE\r\n\x1A\n`, a version, then chunks (`MNFT` JSON manifest, one `AUDI` per song, `END `). PCM songs are stored as Apple Lossless: bit-identical, about half the size. The full layout is documented in `Passable/Model/PassableFile.swift`.

## Build

```sh
brew install xcodegen yt-dlp ffmpeg uv
# One-time: export the Core ML models (~200 MB and ~80 MB, not checked in)
cd tools/convert-demucs && uv venv --python 3.12 .venv && \
  uv pip install --python .venv/bin/python torch==2.7.0 torchaudio==2.7.0 coremltools demucs numpy soundfile && \
  .venv/bin/python convert.py && .venv/bin/python make_fixtures.py && cd ../..
cd tools/convert-beats && uv venv --python 3.12 .venv && \
  uv pip install --python .venv/bin/python torch==2.7.0 torchaudio==2.7.0 coremltools==9.0 beat-this soundfile && \
  .venv/bin/python convert.py && cd ../..
# The vocal model (~440 MB): weights (913 MB, MIT) and its upstream code, then the export
cd tools/convert-roformer && uv venv --python 3.12 .venv && \
  uv pip install --python .venv/bin/python torch==2.7.0 coremltools==9.0 numpy==2.2.6 einops==0.8.1 \
    rotary_embedding_torch==0.3.5 beartype librosa soundfile pyyaml && \
  curl -L -o MelBandRoformer.ckpt https://huggingface.co/KimberleyJSN/melbandroformer/resolve/main/MelBandRoformer.ckpt && \
  for f in configs/config_vocals_mel_band_roformer.yaml models/mel_band_roformer/__init__.py \
           models/mel_band_roformer/attend.py models/mel_band_roformer/mel_band_roformer.py; do \
    mkdir -p upstream/$(dirname $f) && curl -sL -o upstream/$f \
      https://raw.githubusercontent.com/KimberleyJensen/Mel-Band-Roformer-Vocal-Model/main/$f; done && \
  .venv/bin/python convert.py && cd ../..
# The drums, bass and melody model (~335 MB): BS-RoFormer SW (699 MB) and the code it was trained with
cd tools/convert-roformer && \
  curl -L -o BS-Rofo-SW-Fixed.ckpt https://huggingface.co/ChanTrail/BS-RoFormer/resolve/main/BS-Rofo-SW-Fixed.ckpt && \
  curl -L -o BS-Rofo-SW-Fixed.yaml https://huggingface.co/ChanTrail/BS-RoFormer/resolve/main/BS-Rofo-SW-Fixed.yaml && \
  git clone --depth 1 https://github.com/ZFTurbo/Music-Source-Separation-Training.git msst && \
  .venv/bin/python convert_stems.py && cd ../..
xcodegen generate && open Passable.xcodeproj
```

The iPhone app needs no models: `cd ios && xcodegen generate && open PassableIos.xcodeproj` (see [`ios/README.md`](ios/README.md) for signing and installing on a phone).

## How the model runs

Core ML has no complex tensors, so `convert.py` exports HTDemucs **without** its STFT/iSTFT. `Separation/DemucsSTFT.swift` reimplements those in Accelerate to match torch exactly. `StemSeparator` also reproduces `demucs.apply_model` chunking: 7.8 s segments, 25 % overlap, triangular cross-fades, and context padding for the last chunk.

The voice comes from a third model, Kim's [Mel-Band RoFormer](https://huggingface.co/KimberleyJSN/melbandroformer) (MIT), exported by `tools/convert-roformer/convert.py` with its STFT and its mask averaging (a complex scatter) left out; `Separation/VocalSeparator.swift` does those and upstream's chunking (8 s chunks, half overlapping, faded). Its vocal replaces HTDemucs', and what the mix holds beyond it and the other three stems goes back to those three by their power per bin (`StemResidual`), so the four still add up to the song. On the MUSDB18 test excerpts its vocal is 11.5 dB SDR against HTDemucs' 8.9 (better on 49 of 50; `tools/convert-roformer/evaluate.py`, with `passable-render --dump-vocals` giving Passable's own). Songs separated before it get the new voice once, on their next load; their beat grids and keys are kept.

Drums, bass and melody come from BS-RoFormer SW (jarredou; six stems: its guitar and piano go into the melody), exported by `tools/convert-roformer/convert_stems.py` the same way and run by `Separation/StemRoformer.swift` (13.4 s chunks, half overlapping). On the 50 MUSDB18 test excerpts (`tools/convert-roformer/evaluate_stems.py`, median SDR) it beats HTDemucs v4 on every stem: drums 11.65 against 9.48 dB (better on 49 of 50), bass 9.65 against 9.19 (42 of 50), melody 8.07 against 5.20 (44 of 50). Its voice and the vocal model's are about as close to the true one (11.7 and 11.8 dB) and wrong in different places, so the voice is the two mixed, 70 % the vocal model's: 12.05 dB, better than the vocal model alone on 48 of 50. Its bass line and HTDemucs' are too, so the bass is the two mixed, 70 % the stem model's: 9.92 dB against 9.65, better on 33 of 50 (for drums and melody any share of HTDemucs made them worse). Songs separated before it get the new stems once, on their next load, their grids and keys kept. Without the model in the bundle, HTDemucs separates as before.

Measured and left out: ViperX's BS-RoFormer vocal model (UVR's "1297") is the closest single voice of all on the MUSDB18 excerpts (12.30 dB median against 11.77 and 11.74), and mixed half and half into the voice above it gained 0.44 dB median in Passable's own pipeline (better on 40 of 50), at 60 to 90 s more a song. But transitions measured worse with it (`tools/score/score.py`, 15 songs as listed: 54.0 to 62.0, nearly all of it vocal handovers: singers overlapping, words and sentences cut), because the voice's cues that place a cut (word gaps, breaths, quiet beats) changed under the planner tuned on the voice it has. HTDemucs fine-tuned on bass alone (htdemucs_ft's bass member; `tools/convert-demucs/convert.py --weights … --name HTDemucsBass` exports it), mixed 30 % into the bass, took it from 9.42 to 9.55 dB median (9.22 against 8.99 in Passable's own pipeline, better on 16 of 20), and the set measured worse with it too (54.0 to 58.5: blend dips and a blend too loud, as the stems' levels the planner predicts from moved). A cleaner stem is not a better set while the planner is tuned to the stems it has. unwa's Mel-Band RoFormer "big beta 5e" scored 11.50 dB alone and made any mix worse. A share of HTDemucs in the drums or the melody gained under 0.05 dB.

Beat grids start from a second model, [Beat This!](https://github.com/CPJKU/beat_this) (MIT), exported by `tools/convert-beats/convert.py` with its mel filterbank inside the graph; `Analysis/BeatTracker.swift` does the STFT and the 30-second chunking. It says which tempo, which hits the beat is on and which beat is the one; `TempoEstimator` then fits the grid to the drum hits to the millisecond. Without the model in the bundle, analysis falls back to onsets alone.

Song sections come from [All-In-One](https://github.com/mir-aidj/all-in-one) by Taejun Kim and Juhan Nam (MIT; license in `tools/convert-structure/LICENSE-all-in-one`), exported by `tools/convert-structure/convert.py`. `Analysis/StructureAnalyzer.swift` feeds it the four stems Passable already has. Without the model in the bundle, placement uses its measured section changes alone.

Both models run in FP16 on the GPU, twice as fast as FP32. The stems stay within 46 dB of PyTorch's (the difference at least 58 dB under the mix), and the beat grids come out the same (`PassableTests/PrecisionLab` compares two exports song by song). The Neural Engine's compiler rejects HTDemucs, and runs Beat This! slower than the GPU. A 4-minute track separates in about 5 s on an M5. Stems are cached in `~/Library/Caches/Passable` (about 400 MB a song, plus its tempo-matched copies). A song's folder goes at launch once the song is in neither the set nor the library and has gone unused for two weeks, and at once where its file was replaced (downloaded again, or edited).

Songs load as a pipeline: while one is separated, the next is decoded (the 48 kHz → 44.1 kHz resampling runs on every core, bit for bit what one pass gives) and the one before is analysed, its words heard alongside its beat and key, in every installed language at once. `PassableTests/IngestLab` (`TEST_RUNNER_PASSABLE_INGEST`) times each stage for songs never seen before, and adding them all at once.

## Checking a set

The quick way is `passable-render`, the engine as a command-line tool (no app, no test host, no Core ML for songs the app has loaded once). It builds in about 15 s and renders a set's transitions in a few seconds:

```sh
swift build -c release
.build/release/passable-render --out render-out song1.opus song2.opus song3.opus   # each transition as a WAV
.build/release/passable-render --moves song1.opus song2.opus                       # every automated move, bar by bar
.build/release/passable-render --seams song1.opus song2.opus                       # biggest change in a blend vs the songs' own
.build/release/passable-render --fidelity song1.opus song2.opus                    # set vs the original file where a song plays alone
.build/release/passable-render --order --report --list songs.txt                    # Auto-Order, then every transition measured
```

Songs play in the order given (`--order` orders them as the app's Auto-Order does and writes `order.txt`). Other measures: `--detail N` (one transition, every part bar by bar), `--steps` (where parts switch against the hits; a switch inside a held note is counted apart from one on an attack), `--levels` (each song's loudness as heard), `--limiter`, `--aac-peaks` (the iPhone file decoded again), `--renditions` (tempo-matched copies against a fresh render, and their size), `--tempos`, `--grids` (how far a beat tracker hears each song off its grid), `--scores`, `--twins` (the same song twice), `--prune-dry` (what a launch would clear from the cache), `--prune-now` (clears every folder of a song in neither the set nor the library, however recent; `--dry` to list them first). The tool's own tempo-matched copies (`render-matched`) are cleared a day after they were made. `--cut-cost`, `--clash-cost` and `--arc` try other ordering prices; `--relearn N` builds the set, measures it, and orders it again with what the build learnt, as the app does; `--pair-points` prints what each transition measures as the app measures it (the same as `--report` and `--vocals` weighted by the score, to the last transition: 85 of 85), `--measured FILE` (title, title, points) orders with pairs measured elsewhere and `--measured-weight` prices them (1.0; 0.3 ordered no better, 2.0 no better than 1.0); `--lock-log` prints, for every blend built, what the songs' hits said of the two grooves against what the audio said (over 164 blends of an 86-song set, 31 disagreed; a looser `--clear-margin` of 0.75 halved none of that once the set was ordered again with what was learnt: 323.2 against 305.8, and stays at 0.8), and `--dump-costs FILE` writes every pair's price (they vary in the sixth decimal from run to run) and plan. Set against what 14 measured full sets found in 192 distinct pairs, the price foresees a pair's measured defects only loosely (r = 0.17; the placement score alone −0.25; a fit of every planned quantity, cross-validated, 0.26): yet a pair measures nearly the same whatever order it sits in (132 pairs measured in three or more orders: 83 alike in all, a spread of 0.35 points within a pair against 2.56 between pairs), so what decides a set's defects is which pairs it uses, and the price can't yet tell: two orders of the same 86 songs score 288 and 340 alike. Building five more orders of the set first, so 72 pairs instead of 56 were known from the audio, ordered it no better (304.8). Also measured and left out on that set: an energy-drop price of 40 (one drop fewer, 294.0 against 288.0), the gain ridden to the bars each song plays alone (song-to-song levels already within 0.7 dB; the bars' plain level foresaw the played level too loosely, r = 0.63), and running a blend's two drum renders and two harmony checks on two cores (no faster: a build is ~26 s warm either way). `--club` measures the set as a dance floor hears it (which of each song's hooks play, `--hooks` for each song's bars; energy drops, tempo jumps over 6 %, 30-second holes in the mix and in the kick and bass, the opener's energy, distance from the arc; `-v` lists each), `--opener-weight`, `--warm-up` and `--drop-penalty` try other ways of pricing the set's shape (a warm-up stretch weighted like the opener, and a price on drops, both cost more in blends than they saved); `--as-listed` prices the list's own order instead of searching one (`--order --order-only -v` shows each song's energy and its distance from the set's arc), and `--report -v` lists every voice that came in or left between words. `--vocals` measures each handover of the voices (beats both sing, the longest silence the blend made, singer level, cuts mid-sentence or mid-part, and words cut in two: the voice within 15 dB of its loud moments, on the audio, where its channel shuts or opens; `-v` lists those), `--word-times` how far the speech recogniser's word starts and ends fall from the vocal stem's own rises and falls, and `--breaths` each song's breath map (how many, how long, how many at a line's edge). `--parts` checks, for every transition whose melodies clash, whether leaving out one song's guitar or piano (the stem model's own, kept under `PASSABLE_PARTS`) would let them layer: over 62 transitions of a 64-song library, 12 clashed, 9 of them on keys too far apart for any part to help, and 2 (3 %) would have layered, too few for six lanes a song. `--clicks` measures every switch a transition makes (a part cut in or out, a filter, an EQ band or a send opened or shut): the energy the switch itself adds in a band, against what the whole mix carries there (`-v` lists the loudest). Songs never loaded are separated with the installed app's models. `PassableTests/SetLab` builds a set from a list of songs and measures every transition (levels, both songs heard, doubled lows and voices, flams). Its measures come from Passable's own analysis, so a wrong beat grid looks fine to it. For a second opinion, have it write each transition out and run the audit, which tracks the songs and the rendered blends with Beat This! in PyTorch and says where two songs don't share a beat or a bar:

```sh
TEST_RUNNER_PASSABLE_SET=songs.txt TEST_RUNNER_PASSABLE_SET_AUDIT=/tmp/audit \
  xcodebuild test -project Passable.xcodeproj -scheme Passable -only-testing:PassableTests/SetLab
tools/convert-beats/.venv/bin/python tools/audit/audit.py /tmp/audit
```

The planner's weights were swept that way on two sets of 15 songs (`--cut-scale` for what a voice cut on less than a line costs a spot, `--busy-scale` for clutter, `--hole-scale` for level holes; 0.5× to 2.5×): every change scored the same or worse on both (54.0 and 48.8 as they are; 50.8 with cuts at 1.5× and 2×, 59.8 with clutter at 2.5×, 56.8 to 61.5 with holes at 0.5× to 2.5×). Within that range the spots hardly move: what defects remain are the songs' (a voice that sings straight through at the spot, keys too far apart), not the weights'.

Every part's hard openings are snapped, last of all, ahead of the attack they open on, as the finished set plays them (`SetBuilder.snapOpenings`: the part's own audio, its loudest 5 ms window near the switch and the first one back that's under a quarter of it, 5 ms clear; the voice included, closings left alone). Each transition's switches were snapped as it was built, but what's written after (loops, bridges, a song's way in and way out together) put some back onto hits: over the 85 transitions of a real set, hits cut at their attack went from 29 to 7 and the whole set's score from 348.2 to 305.5. A fixed lead instead (35 ms rather than 25) scored worse (162.0 against 159.2 on three 15-song sets). Moving a voice's cut into the nearest gap between words moved nothing: the words still cut in two are sung straight through, with no gap within a quarter of a second.

To judge a change to the planner as a whole, `tools/score/score.py` runs `--report`, `--vocals`, `--clicks`, `--steps` and `--shifts` on one list of songs and adds every defect they find into one score, weighted by how bad it is (a click or a word cut in two at full voice far above a busy bar; lower is better). Measure the version before and after, then compare; `--fixed` keeps the list's order so both judge the same pairs:

```sh
python3 tools/score/score.py run --fixed --bin before/passable-render --out render-out/before songs.txt
python3 tools/score/score.py run --fixed --out render-out/after songs.txt
python3 tools/score/score.py diff render-out/before render-out/after
```

Where the time goes: with `PASSABLE_TIMING=1`, the app and the tool print each step of a first load (decoding, the stem model, the bass blend, the vocal model, analysis, sections, words) and of building a set (planning, renditions) to stderr; `--stretch-time` times each song's tempo-matched copy. A new song takes about 100 s, nearly all of it the two separation models on the GPU (the stem model's 42 chunks of a 4½-minute song at about 1.3 s each). They overlap by half a chunk because that's the measured best: on two 170 s tracks joined from the MUSDB18 test excerpts (`PASSABLE_STEM_STEP` sets the step), a ¾-chunk step lost 0.05 to 0.13 dB median SDR on every stem for 35 % less time, and a ⅓-chunk step gained nothing (bass +0.11, drums and vocals −0.03 dB) for 35 % more. The vocal model's half-chunk step measured the same way: a ⅓-chunk step moved the voice +0.03 dB (median and mean) for 40 % more time, a ¾-chunk step +0.11 dB median but −0.05 dB mean. An 85-song set builds in about 27 s on launch (planning half of it, the other half each transition rendered and measured). A relaunched set plays from its first three songs in about 10 s while the rest builds (`SetSession.rebuild`: each transition is planned from those before it alone, so the whole set opens the same way). Two chunks per network call instead of one gained nothing: the GPU is already full with one (1.16 against 1.22 s a chunk).

`PassableTests/GridProbe` (`TEST_RUNNER_PASSABLE_GRIDS`, `TEST_RUNNER_PASSABLE_GRIDS_OUT`) lists each song's grid and key as cached and as estimated now, without touching the cache.

With `TEST_RUNNER_PASSABLE_SET_FIXED=1`, SetLab plays the songs in the order listed, so two runs measure the same pairs (ordered automatically, a small change reshuffles the whole set). `PassableTests/LyricsProbe` (`TEST_RUNNER_PASSABLE_LYRICS`) prints what was heard of each song's words and what they make of its phrase edges. `PassableTests/LiveLab` (`TEST_RUNNER_PASSABLE_LIVE`) checks that a set built from the last one is the set built from scratch, sample for sample.

## Measured against real DJs

`tools/pro` measures how DJs actually mix, without anyone listening: it finds every song of a recorded open-format DJ set (hip-hop, R&B, pop, Afrobeats, dancehall) inside the recording with tempo- and pitch-robust fingerprints, and fits each song's bass, mids, highs and voice beat by beat: the DJ's faders and EQ. Passable then mixes the same songs in the same order and is measured the same way (checked against Passable's own timeline: song entries and exits found without bias). Over 22 sets and 454 DJ transitions:

- **Like the DJs:** how long blends last, how long each song plays (about 1:50), where a song is left, vocal holes, and tempo steps between songs (3.4 % for DJs, 4.0 % for Passable). Passable is more careful with keys than open-format DJs are (31 % of its steps cross three or more Camelot keys, against 55 %).
- **Unlike them:** DJs hand the next song the bass within about two beats and have it at full level in about eight; Passable brings it in part by part, its bass and voice on the swap. Moving the swap earlier made every test set worse (406 → 502 on a 113-song set), mostly in vocal handovers: the DJs' fast entry rides on two singers overlapping for 8–20 beats, which Passable is built to avoid. What did hold: B's hats and melody now open over half a bar instead of a quarter and an eighth of the blend, so B's first sound lands on its own downbeat as a DJ's does, with fewer thin blends, dips and loud blends (536 → 519 on the four test sets, 297 → 283 on an 86-song set it wasn't tuned on).
- **With all 40 sets measured** (782 DJ transitions) the picture holds: on a 113-song set, Passable's distance from the DJs (in units of how far DJs are from each other) went from 1.86 to 1.66 for how long both songs sound, 1.89 to 1.43 for A's fade, 3.95 to 2.63 for B landing on its own downbeat; how long a song plays stays within the DJs' spread (0.81).
- **To a listener-free critic** (MERT music embeddings of each handover, against its own two songs), Passable's handovers and the DJs' can't be told apart on held-out sets.

`tools/pro/README.md` has the pipeline and every variant measured (`passable-render --swap-from`, `--b-with-swap`, `--a-tail`, `--cue-weight`, `--voice-overlap`, `--carry-any-groove`, `--b-melody`, `--a-dissolve`, `--b-open`, `--b-staged`).

## Layout

| Folder | Contents |
|---|---|
| `Passable/Separation` | Core ML HTDemucs and Mel-Band RoFormer, STFTs, stem cache |
| `Passable/Analysis` | beat grid (Beat This! tracker for the metre, onset comb search for the fit; per-bar grids for songs without a steady tempo), key (Krumhansl chroma), lyrics (line times from on-device speech recognition) |
| `Passable/Audio` | decoding/resampling, mmap'd stems, time map + sample-exact stretcher (phase vocoder, transient copy, sinc resampler) |
| `Passable/DSP` | mixer, biquads, FDN reverb, ping-pong delay, true-peak limiter: shared by preview and render |
| `Passable/Model` | automation envelopes, presets, session |
| `Passable/Library` | online search and download: YouTube (yt-dlp) |
| `Passable/UI` | SwiftUI: decks, transition panel, timeline, search |
| `PassableTests` | unit tests, and the measurement harnesses below |
| `ios` | Passable for iPhone: plays `.passablemix` sets sent from the Mac (compiles `Passable/Model/PassableMix.swift`) |
| `tools` | Core ML model export, the beat audit, the app icon |

Measurement harnesses (skipped unless their variable is set; `xcodebuild` only passes variables prefixed with `TEST_RUNNER_`), each taking a file with one path per line:

- `TEST_RUNNER_PASSABLE_SET=list.txt xcodebuild test -scheme Passable -only-testing:PassableTests/SetLab` builds a set from the songs, prints the order, measures every transition (level change, dips, doubled low end, clashing vocals) and renders `~/Music/Passable/Lab/Set.wav`.
- `TEST_RUNNER_PASSABLE_LAB=list.txt … -only-testing:PassableTests/TransitionLab` does the same for consecutive pairs through the editor's pipeline.
- `TEST_RUNNER_PASSABLE_PACK=list.txt TEST_RUNNER_PASSABLE_PACK_OUT=set.passable … -only-testing:PassableTests/SetPack` orders the songs as the Set tab does and packs them into a `.passable` file.
- `TEST_RUNNER_PASSABLE_PROBE=list.txt … -only-testing:PassableTests/RealTrackProbe` prints analysis and placement.

## License

MIT, see [`LICENSE`](LICENSE). [Beat This!](https://github.com/CPJKU/beat_this) (MIT), HTDemucs (MIT) and Mel-Band RoFormer (Kim's vocal model, MIT) are used under their own licenses. The drums, bass and melody model is BS-RoFormer SW by jarredou, trained with [Music-Source-Separation-Training](https://github.com/ZFTurbo/Music-Source-Separation-Training) (ZFTurbo, MIT); its weights carry no license of their own, and are included here for free, non-commercial use with credit to their author (as CC-BY-NC-SA 4.0 would ask).
