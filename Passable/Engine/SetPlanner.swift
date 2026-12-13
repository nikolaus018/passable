import Accelerate
import CryptoKit
import Foundation

/// The mixing rules shared by the two-deck editor and the set builder.
enum MixMath {
    /// Loud sections of every track play at this level (dB RMS), like a DJ
    /// riding the trim so each record hits equally hard.
    static let targetLoudness: Float = -12

    /// B's tempo multiplier relative to A, folded by an octave when the two
    /// were detected at half/double time of each other.
    static func tempoMultiplier(a: Double, b: Double) -> Double {
        guard a > 0, b > 0 else { return 1 }
        return [0.5, 1, 2].min { abs(log2(a / (b * $0))) < abs(log2(a / (b * $1))) }!
    }

    /// B's rate while it plays under A: exactly 1 where the tempos are
    /// the same (see `TimeMap.sameTempo`).
    static func rate(a: Double, b: Double) -> Double {
        guard a > 0, b > 0 else { return 1 }
        let r = a / (b * tempoMultiplier(a: a, b: b))
        return abs(r - 1) < TimeMap.sameTempo ? 1 : r
    }

    /// How the two songs of a blend share the stretch: the rate each plays
    /// at through it (`b / a` is B's `rate` to A). A small one is B's
    /// alone, as a DJ nudges the incoming record; a bigger one they split,
    /// each moving half-way (in ratio) to a tempo between the two, so
    /// neither is heard far off its own: A glides there over its last
    /// bars alone, B glides home from there afterwards.
    static func shared(_ rate: Double) -> (a: Double, b: Double) {
        guard stretch(rate) > shareAbove else { return (1, rate) }
        let b = rate.squareRoot()
        return (b / rate, b)
    }

    /// How far apart two tempos are, the same whichever song is faster:
    /// the faster one's over the slower one's, less one. (`abs(rate - 1)`,
    /// as this was, called B 10 % slower than A a stretch of 0.10 but B
    /// 10 % faster one of 0.11: the same pair blended one way round and
    /// cut the other, which locked a set's slow songs onto its end, the
    /// only place they could be reached without a cut.)
    static func stretch(_ rate: Double) -> Double {
        guard rate > 0 else { return 0 }
        return max(rate, 1 / rate) - 1
    }

    /// Stretches up to this (B up to 3 % slower or faster than A) are the
    /// incoming song's alone.
    static let shareAbove = 1 / 0.97 - 1

    /// Beyond this (B's rate to A), the two aren't beat-matched: B comes in
    /// on a cut, each song at its own tempo (see `TransitionPreset.echoOut`
    /// at one bar). Up to it (B up to 10 % slower or faster: see
    /// `stretch`) they meet half-way (see `shared`), each no more than
    /// about 5 % off its own tempo: what a club DJ's pitch fader does
    /// with key lock on before a record everyone knows sounds too fast or
    /// too slow. (At 42 %, as this was, every steady pair was blended, and
    /// songs played up to 19 % off their own tempo: heard as wrong at once.
    /// 146 into 135 BPM, 8 %, still blends.)
    static let maxStretch = 1 / 0.90 - 1

    /// What a cut or Wash Out costs the set's order, against a blend's
    /// roughly -2 (great) to +1 (weak): a cut only where no order of the
    /// songs carries a beat across, never to buy smoother blends elsewhere.
    /// On a 66-song set: at 1.5, 4 cuts; at 3, 3; at 8, 2; at 15, 1 (the
    /// one song with no steady tempo), the blends as good as at 8 (a few
    /// more clashing-key swaps, fewer crowded bars). Variable only for
    /// passable-render's trials.
    nonisolated(unsafe) static var cutCost = 15.0

    /// What a pair whose keys clash (melodies swap, never layer) costs
    /// the order on top. Raised to 5.0 (still well below `cutCost = 15.0`
    /// so it adds zero extra tempo cuts) so Auto-Order strongly prefers
    /// harmonic neighbors and avoids swap-only pairs.
    /// Variable only for passable-render's trials.
    nonisolated(unsafe) static var clashCost = 5.0

    /// Up to this (each song no more than 4 % off its own tempo) a blend
    /// may run long. Past it the blend is a quick one: both songs are off
    /// their own tempo through it, which is heard the longer it lasts.
    static let easyStretch = 1 / 0.92 - 1

    static func recommendedPreset(rate: Double) -> TransitionPreset {
        stretch(rate) > maxStretch ? .echoOut : .stemSwap
    }

    /// As above, from the two tempos. (Songs detected at half or double
    /// time of each other share a beat too: see `Metre`.)
    static func recommendedPreset(a: Double, b: Double) -> TransitionPreset {
        recommendedPreset(rate: rate(a: a, b: b))
    }

    /// The preset for two songs: as their tempos say, unless one of them
    /// has no steady tempo at all (a drummer's: see `BeatGrid.downbeats`).
    /// Two beats can't be laid over each other where one of them wanders;
    /// such a song is bridged in and out on its downbeats.
    static func preset(_ a: TrackAnalysis, _ b: TrackAnalysis) -> TransitionPreset {
        a.grid.isSteady && b.grid.isSteady ? recommendedPreset(a: a.grid.bpm, b: b.grid.bpm) : .echoOut
    }

    /// Bars B takes to glide from A's tempo back to its own once A is gone:
    /// about 0.75 % per bar (< 0.19 % per beat, still imperceptible to the
    /// ear while returning the incoming track to untouched original audio
    /// noticeably sooner).
    static func glideBars(rate: Double) -> Int {
        let percent = abs(rate - 1) * 100
        return percent < 0.05 ? 1 : min(16, max(2, Int((percent / 0.75).rounded(.up))))
    }

    /// Bars A takes to glide to the blend's tempo before it (0 where the
    /// stretch is all B's).
    static func runUpBars(rate: Double) -> Int {
        let a = shared(rate).a
        return a == 1 ? 0 : glideBars(rate: a)
    }

    /// Level match for a track, in dB. Boosts are capped: past that a quiet
    /// track would just be squashed by the limiter.
    /// `targetLoudness` as heard (K-weighted): pop and dance masters read
    /// 0.4 dB lower K-weighted than plain on average (30 songs), so the
    /// set as a whole plays as loud as it did.
    static let targetHeard: Float = -12.4

    static func trimDB(_ analysis: TrackAnalysis?) -> Double {
        guard let structure = analysis?.structure else { return 0 }
        if let heard = structure.heardReference { return Double(max(-12, min(8, targetHeard - heard))) }
        return Double(max(-12, min(8, targetLoudness - structure.referenceLoudness)))
    }

    /// No automatic blend runs longer than this, whatever the songs would
    /// allow: past it a crowd hears two songs fighting, not a mix. In
    /// seconds, because that's what feels long: 16 bars stay possible down
    /// to 86 BPM.
    static let maxBlendSeconds = 45.0

    static func keysClash(_ a: MusicalKey, _ b: MusicalKey) -> Bool {
        b.harmonicShift(toMatch: a, limit: 0) == nil
    }

    /// The most an automatic transition pitches a song to fit the one
    /// before: not at all. A song plays shifted for all of its time in the
    /// set, the next one is then fitted to it as it sounds (and shifted in
    /// turn), and a song everyone knows a semitone off its key is noticed
    /// more than the blend it buys. Keys that clash swap melodies instead;
    /// a shift can still be chosen by hand in the editor.
    static let maxKeyShift = 0

    /// Tempos this close layer a vocal over the other song's beat without
    /// the stretch being heard.
    static let mashupStretch = 1 / 0.95 - 1

    /// Bars to a loop of the outgoing song's beat: one four-bar phrase,
    /// which is what a DJ loops (shorter is a stutter, longer goes round
    /// too seldom to be a bed).
    static let loopBars = 4
}

/// Everything decided about one transition, from the two analyses alone.
struct PairPlan: Equatable {
    var preset: TransitionPreset
    var bars: Int
    /// B's rate during the overlap (1 for Wash Out).
    var rate: Double
    var placement: AutoPlacement.Result
    /// The melodies clash even after B's shift, so they are swapped: heard
    /// in the notes that overlap at the placed spot, or failing that
    /// guessed from the two keys.
    var keysClash: Bool
    /// B's pitch shift, for the whole time it plays.
    var semitones: Int = 0
    /// The two drum grooves were found to lock at this spot (from the
    /// songs' own drum hits), so it was placed for B's drums building in
    /// under A's rather than for the worst case of them not layering.
    var drumsLock = false
    /// What the songs' hits said at the worst-case spot (lock and windows
    /// before the swap, then after; empty without hits): for
    /// passable-render to set against what the audio says.
    var lockEvidence: [Double] = []

    var stretchPercent: Double { (rate - 1) * 100 }
    /// The rates A and B play at through the blend (see `MixMath.shared`).
    var shared: (a: Double, b: Double) { preset == .echoOut ? (1, 1) : MixMath.shared(rate) }

    /// - Parameter aShift: semitones A itself plays shifted by (its own
    ///   transition in), so B is fitted to the key A is heard in.
    /// - Parameter soloFrom: A's bar from which it plays on its own, to
    ///   pace its exit (see `AutoPlacement.pacing`).
    /// - Parameter drums: both songs' drum hits (`BeatAlign.attacks(of:)`),
    ///   to tell whether the grooves lock where the pair is placed. Without
    ///   them every spot is judged as if they might not.
    /// - Parameter fixed: the spot, preset, length and key are the user's
    ///   (see `TransitionEdit.byHand`): only what happens inside is planned.
    static func make(a: TrackAnalysis, b: TrackAnalysis, entryRange: ClosedRange<Int>? = nil, aShift: Int = 0,
                     soloFrom: Int? = nil, skip: Range<Int>? = nil, drums: (a: [Float], b: [Float])? = nil,
                     fixed: TransitionEdit? = nil, clashing: Bool = false, locking: Bool = false,
                     loops: Bool = true, allowMashup: Bool = true,
                     targetSoloSeconds: Double = SetBuilder.minimumSoloSeconds,
                     hookBoost: Float = 1.0, dropMinBars: Int = SetBuilder.dropMomentBars) -> PairPlan {
        let rate = MixMath.rate(a: a.grid.bpm, b: b.grid.bpm)
        // (A song without a steady tempo is bridged whatever was chosen
        // for it: there is no beat to lay another on.)
        let steady = a.grid.isSteady && b.grid.isSteady
        // Songs read at half or double time of each other: B is planned
        // as counted in A's bars (see `Metre`), and cued in its own. Two
        // of its bars to one can be counted from either of them: both
        // are tried, since a part of B may start on any bar of its own.
        // (Only where the two are beat-matched at all: a cut plays B in its
        // own bars.)
        if steady, (fixed?.preset ?? MixMath.preset(a, b)) != .echoOut,
           MixMath.tempoMultiplier(a: a.grid.bpm, b: b.grid.bpm) != 1 {
            var counts = [Metre(a: a.grid, b: b.grid, cue: fixed?.cueBar ?? 0)]
            if fixed == nil, counts[0].bars == 2 { counts.append(Metre(a: a.grid, b: b.grid, cue: 1)) }
            return counts.map { metre -> PairPlan in
                let counted = b.counted(metre)
                func plan(_ fixed: TransitionEdit?) -> PairPlan {
                    make(a: a, b: counted, entryRange: entryRange, aShift: aShift, soloFrom: soloFrom, skip: skip,
                         drums: drums, fixed: fixed, clashing: clashing, locking: locking, loops: loops,
                         allowMashup: allowMashup, targetSoloSeconds: targetSoloSeconds,
                         hookBoost: hookBoost, dropMinBars: dropMinBars)
                }
                var chosen = fixed
                chosen?.cueBar = metre.counted(fixed?.cueBar ?? 0)
                var made = plan(chosen)
                // (Each of B's bars counted as two: it is cued on the first
                // half of one, where its downbeat is.)
                if metre.bars == 0.5, fixed == nil, made.placement.cueBar % 2 != 0 {
                    made = plan(TransitionEdit(entryBar: made.placement.entryBar, cueBar: made.placement.cueBar - 1,
                                               preset: made.preset, bars: made.bars, semitones: made.semitones, lanes: [],
                                               byHand: false))
                }
                made.placement.cueBar = metre.own(made.placement.cueBar)
                return made
            }.max { $0.placement.score < $1.placement.score }!
        }
        let fixed = steady || fixed?.preset == .echoOut ? fixed : nil
        let preset = fixed?.preset ?? MixMath.preset(a, b)
        let aKey = a.key.transposed(by: aShift)
        // Where the keys clash, B could be pitched into A's key (up to
        // `MixMath.maxKeyShift`, which allows none): then the melodies can
        // layer and B can sing over A's beat. The shift stays on for all of
        // B, and a song everyone knows sounds wrong off its key, so it
        // costs a lot: only a much better blend would be worth it.
        var shifts = [0]
        if MixMath.keysClash(aKey, b.key),
           let shift = b.key.harmonicShift(toMatch: aKey, limit: MixMath.maxKeyShift), shift != 0 {
            shifts.append(shift)
        }
        func clash(_ shift: Int) -> Bool { MixMath.keysClash(aKey, b.key.transposed(by: shift)) }
        func place(_ preset: TransitionPreset, _ bars: Int, _ shift: Int, _ drumsLock: Bool,
                   _ drumsLinger: Bool, _ loop: Int) -> AutoPlacement.Result {
            AutoPlacement.place(a: a, b: b, bars: bars, preset: preset,
                                trimA: Float(MixMath.trimDB(a)), trimB: Float(MixMath.trimDB(b)),
                                entryRange: entryRange, keysClash: clash(shift),
                                // (Heard to clash on the audio, wherever placed: see
                                // `SetBuilder.build(clashed:)`.)
                                clashAbove: clashing ? -.infinity : Harmony.tolerance(aKey, b.key.transposed(by: shift)),
                                mashup: !clash(shift) && MixMath.stretch(rate) < MixMath.mashupStretch, soloFrom: soloFrom,
                                skip: skip, aShift: aShift, bShift: shift, drumsLock: drumsLock, drumsLinger: drumsLinger,
                                at: fixed.map { ($0.entryBar, $0.cueBar) },
                                glide: preset == .echoOut ? 0 : MixMath.glideBars(rate: MixMath.shared(rate).b),
                                runUp: preset == .echoOut ? 0 : MixMath.runUpBars(rate: rate), loop: loop,
                                targetSoloSeconds: targetSoloSeconds,
                                hookBoost: hookBoost, dropMinBars: dropMinBars)
        }
        // The key estimate only proposes the shift; the notes that will
        // overlap at the spot it was placed on decide. B keeps its own key
        // wherever that sits: it moves only where its notes clearly clash
        // there and the shift clearly fixes that.
        func shiftPays(_ preset: TransitionPreset, _ bars: Int, _ shift: Int, _ p: AutoPlacement.Result) -> Bool {
            guard preset != .echoOut, let sa = a.structure, let sb = b.structure else { return false }
            func heard(_ bShift: Int) -> Float? {
                AutoPlacement.overlapClash(a: sa, aShift: aShift, entry: p.entryBar, b: sb, bShift: bShift, cue: p.cueBar,
                                           preset: preset, bars: bars, lowSwap: p.lowSwap)
            }
            guard let own = heard(0), let shifted = heard(shift) else { return false }
            // And only for a real blend: fitting notes that are hardly heard
            // together anyway aren't worth a song off its key.
            guard let together = p.together, together >= min(6, bars / 2 + 2) else { return false }
            return own > Harmony.shiftTolerance && shifted <= Harmony.clashTolerance && own - shifted >= 0.04
        }
        // A DJ fits the blend to the music: long where both sides just
        // groove, short where vocals or a drop leave no room. Every length
        // is judged by the same simulation; the priors only break near-ties
        // (long blends are the smoother ride, and a long stretch is only
        // worth it when the tempos are close).
        // A Drop Swap is in the running too; it only wins where B really
        // drops at the switch (placement rewards that, nothing else does).
        // How long a club DJ blends: about 15 to 30 seconds of the two
        // songs, whatever the tempo (eight bars of rap at 95 BPM is a full
        // blend, eight of house at 128 a quick one). Lengths are nudged
        // towards that; the simulation decides.
        let barSeconds = a.grid.barSeconds
        func length(_ bars: Int) -> Float { -0.03 * Float(abs(Double(bars) * barSeconds - 24)) }
        var options = [(preset: preset, bars: preset.defaultBars, prior: preset == .echoOut ? 0 : length(preset.defaultBars),
                        loop: 0)]
        if preset == .echoOut {
            if steady {
                // Two steady beats too far apart in tempo: a cut on the
                // one, so the beat goes on. A beatless bridge between two
                // songs that both have a beat is a hole in the floor—except
                // where A has a natural low-drum breakdown/outro or B opens
                // with a beatless vocal/melody intro that floats cleanly.
                options = [(.echoOut, 1, 0, 0)]
                let aHasBreak = a.structure.map { s in
                    let d = s.activity(.drums), start = d.count / 2
                    return start + 4 <= d.count && (start..<(d.count - 3)).contains { k in
                        s.meanActivity(.drums, bars: k..<(k + 4)) < 0.25 && s.meanActivity(.other, bars: k..<(k + 4)) > 0.3
                    }
                } ?? false
                let bBeatlessIntro = b.structure.map { s in
                    s.activity(.drums).count >= 4 && s.meanActivity(.drums, bars: 0..<4) < 0.25
                        && (s.meanActivity(.vocals, bars: 0..<4) > 0.3 || s.meanActivity(.other, bars: 0..<4) > 0.4)
                } ?? false
                if aHasBreak || bBeatlessIntro {
                    options.append((.echoOut, 4, -0.35, 0))
                }
            } else {
                // A song without a steady beat: a shorter bridge too (two
                // bars for A's beat to leave, two of its melody floating
                // on), or a cut. Which one leaves less of a hole where
                // it's placed is for the simulation to say.
                options.append((.echoOut, 4, 0, 0))
                options.append((.echoOut, 1, 0, 0))
            }
        }
        if preset == .stemSwap {
            options.append((.stemSwap, 8, length(8), 0))
            options.append((.dropSwap, 16, length(16), 0))
            options.append((.dropSwap, 8, length(8) - 0.15, 0))
            // Groove-led harmonic pairs at close tempos can ride a 16- or
            // 24-bar Long Blend; placement checks vocal density on the actual
            // bars being mixed rather than a whole-song average.
            if MixMath.stretch(rate) < 0.06, !clash(0) {
                options.append((.longBlend, 16, length(16) + 0.35, 0))
                if Double(24) * barSeconds <= MixMath.maxBlendSeconds {
                    options.append((.longBlend, 24, length(24) + 0.45, 0))
                }
            }
            // Full club mashup candidates (16 or 24 bars, with or without A's
            // 4-bar groove looped underneath) when tempos fit. On compatible
            // keys, B sings over A's full groove; on clashing keys with locking
            // grooves, Drum-Bed Mashup strips A's melody so B's vocal soars
            // clash-free over A's beat into B's drop.
            if allowMashup, MixMath.stretch(rate) < MixMath.mashupStretch {
                if !clash(0) {
                    options.append((.mashup, 16, length(16) + 0.45, 0))
                    if loops { options.append((.mashup, 16, length(16) + 0.45, MixMath.loopBars)) }
                    if Double(24) * barSeconds <= MixMath.maxBlendSeconds {
                        options.append((.mashup, 24, length(24) + 0.30, 0))
                        if loops { options.append((.mashup, 24, length(24) + 0.30, MixMath.loopBars)) }
                    }
                } else if loops {
                    // Drum-bed mashup over A's looped iconic beat.
                    options.append((.mashup, 16, length(16) + 0.25, MixMath.loopBars))
                }
            }
            // And each Stem Swap over A's beat looped (see
            // `TransitionBuilder.loop`): four bars, the phrase a DJ loops.
            if loops {
                options.append((.stemSwap, 16, length(16), MixMath.loopBars))
                options.append((.stemSwap, 8, length(8), MixMath.loopBars))
            }
        }
        options = options.filter { $0.preset == .echoOut || $0.preset == .longBlend
            || Double($0.bars) * barSeconds <= MixMath.maxBlendSeconds || $0.bars <= 8 }
        // Tempos far apart: a quick blend. Both songs are well off their
        // own tempo through it, which is heard the longer it lasts.
        if MixMath.stretch(rate) > MixMath.easyStretch { options = options.filter { $0.preset == .echoOut || $0.bars <= 8 } }
        if let fixed {
            options = [(fixed.preset, fixed.bars, 0, 0)]
            if fixed.preset == .stemSwap || fixed.preset == .mashup {
                options.append((fixed.preset, fixed.bars, 0, MixMath.loopBars))
            }
            shifts = [fixed.semitones]
        }
        typealias Candidate = (preset: TransitionPreset, bars: Int, shift: Int, placement: AutoPlacement.Result, prior: Float)
        func search(drumsLock: Bool, drumsLinger: Bool = true) -> Candidate {
            let all = options.flatMap { option in shifts.map { (option, $0) } }
                .map { option, shift -> Candidate in
                    (option.preset, option.bars, shift,
                     place(option.preset, option.bars, shift, drumsLock, drumsLinger, option.loop),
                     option.prior - 1.0 * Float(abs(shift)))
                }
                .filter { $0.shift == 0 || fixed != nil || shiftPays($0.preset, $0.bars, $0.shift, $0.placement) }
            return all.max { $0.placement.score + $0.prior < $1.placement.score + $1.prior }!
        }
        /// Whether the two grooves clearly lock where `c` puts the blend,
        /// and whether A's drums can then play on under B's after the swap.
        var evidence: [Double] = []
        func locks(_ c: Candidate) -> (before: Bool, after: Bool) {
            guard let drums, c.preset != .echoOut else { return (false, false) }
            let start = a.grid.downbeat(c.placement.entryBar)
            let sw = TransitionBuilder.switchBar(c.preset, bars: c.bars, lowSwap: c.placement.lowSwap)
            let lock = BeatAlign.predicted(a: drums.a, b: drums.b, from: start, to: start + Double(c.bars) * barSeconds,
                                           split: start + sw * barSeconds,
                                           bOffset: start - b.grid.scaled(by: rate).downbeat(c.placement.cueBar),
                                           rate: rate,
                                           loop: c.placement.loopBars > 0
                                               ? (Double(c.placement.loopBack) * barSeconds, Double(c.placement.loopBars) * barSeconds)
                                               : nil)
            if evidence.isEmpty { evidence = [lock.lockBefore, Double(lock.votesBefore), lock.lockAfter, Double(lock.votesAfter)] }
            return (lock.clearlyGrooves, lock.groovesAfter)
        }
        // Without knowing whether the grooves lock, every spot is judged by
        // its worst case: B's drums not layering under A's. Most of what
        // makes a blend a blend is lost in that case, so a pair whose
        // grooves do lock was placed (and priced, for the set's order) as
        // if they didn't. Where they lock at the spot found that way, the
        // pair is placed again for what will really play, and that spot
        // kept if they lock there too.
        var best = search(drumsLock: false), drumsLock = false
        // (Heard to lock on the audio where the worst case was planned:
        // see `SetBuilder.build(locked:)`.)
        let found = locking ? (before: true, after: locks(best).after) : locks(best)
        if found.before {
            // A's drums linger past the swap only where they sit there too:
            // placed for what was found, and once more without them if at
            // the new spot they don't.
            var layered = search(drumsLock: true, drumsLinger: found.after)
            var there = locks(layered)
            if there.before, found.after, !there.after {
                layered = search(drumsLock: true, drumsLinger: false)
                there = locks(layered)
            }
            if there.before || locking { (best, drumsLock) = (layered, true) }
        }
        // Whether the melodies swap is what placement heard at the spot it
        // chose (the keys only for songs analysed without notes to go by):
        // that is what will play, and what the pair is priced on.
        return PairPlan(preset: best.preset, bars: best.bars, rate: best.preset == .echoOut ? 1 : rate,
                        placement: best.placement,
                        keysClash: best.preset != .echoOut && (best.placement.notesClash ?? clash(best.shift)),
                        semitones: best.shift, drumsLock: drumsLock, lockEvidence: evidence)
    }

    /// Lower is better. What a DJ weighs when picking the next record:
    /// how far it has to be stretched, whether the keys sit together,
    /// whether the energy keeps going, and how well the two songs' sections
    /// line up for a blend.
    func cost(a: TrackAnalysis, b: TrackAnalysis) -> Double {
        let stretch = MixMath.stretch(MixMath.rate(a: a.grid.bpm, b: b.grid.bpm)) * 100
        var cost: Double
        // A Wash Out or a cut is priced as one whatever the tempos say:
        // it's a jump in tempo, fine once, not all night. A blend costs as
        // much more as the songs are pulled off their own tempos.
        switch stretch {
        case _ where preset == .echoOut: cost = MixMath.cutCost + 0.05 * stretch // fine once, not all night
        case ..<3: cost = 0.05 * stretch
        default: cost = 0.15 + 0.14 * (stretch - 3)
        }
        // Clashing songs can't blend, only swap: next to each other they
        // sound like two songs in a row. When their drum grooves don't lock
        // either, nothing can overlap before the swap at all.
        if keysClash, preset != .echoOut {
            cost += MixMath.clashCost + (drumsLock ? 0 : 1.5)
        }
        // Nor can a blend where placement already knows the two are hardly
        // heard together (a short one, B's intro too thin under A): as much
        // two songs in a row as a clash, so priced like one.
        if preset != .echoOut, let together = placement.together {
            let short = max(0, min(6, bars / 2 + 2) - together)
            cost += 0.55 * Double(short) + 0.6 * Double(max(0, 4 - together))
        }
        // A song a semitone off its own key, for all of its time in the
        // set: only worth it where nothing else sits.
        cost += 0.5 * Double(abs(semitones))
        // A lift is how a set builds; a drop is what empties a floor, and
        // one big drop far more than the same in small steps.
        let drop = SetOrdering.energy(a) - SetOrdering.energy(b)
        cost += drop > 0 ? 2.0 * drop + 6.0 * drop * drop : 0.2 * -drop
        // Timbral continuity: nudge Auto-Order to group tracks with compatible
        // sonic texture (bright synths with bright synths, dark 808s with dark
        // 808s) without ever overriding tempo, key, or energy fundamentals.
        if let dist = TrackStructure.timbreDistance(a.structure?.timbre, b.structure?.timbre) {
            cost += 2.2 * dist * dist
        }
        cost -= 0.3 * Double(placement.score)
        return cost
    }
}

/// What each pair built has measured on its audio (`TransitionMeasure`),
/// kept between launches, and priced in when the set is ordered: a pair
/// measures nearly the same in any order, where its price foresaw it
/// loosely. An 86-song set ordered with the 192 pairs measured so far
/// scored 261.2 in defects, against 288.0 for the best order without.
/// What a pair measures is the planner's doing too: named after its
/// version, and measured again under another.
enum MeasuredPairs {
    /// Price per defect point a pair measured above the mean of the pairs
    /// measured (passable-render --measured-weight; 0.3 ordered no better).
    nonisolated(unsafe) static var weight = 1.0
    private static var url: URL {
        StemCache.root.deletingLastPathComponent().appendingPathComponent("measured-pairs-\(PairCosts.planner).json")
    }
    private static let lock = NSLock()
    /// What this run measured, in memory (a measuring tool's are never
    /// written: see `SetMix.Learned.isReadOnly`).
    nonisolated(unsafe) private static var session: [PairKey: Double] = [:]
    private struct Entry: Codable { let from: URL, to: URL, points: Double }

    static func load() -> [PairKey: Double] {
        lock.lock(); defer { lock.unlock() }
        var all: [PairKey: Double] = [:]
        if let data = try? Data(contentsOf: url), let entries = try? JSONDecoder().decode([Entry].self, from: data) {
            for e in entries { all[PairKey(from: e.from, to: e.to)] = e.points }
        }
        all.merge(session) { _, new in new }
        return all
    }

    static func remember(_ new: [PairKey: Double]) {
        guard !new.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        session.merge(new) { _, new in new }
        guard !SetMix.Learned.isReadOnly else { return }
        var all: [PairKey: Double] = [:]
        if let data = try? Data(contentsOf: url), let entries = try? JSONDecoder().decode([Entry].self, from: data) {
            for e in entries { all[PairKey(from: e.from, to: e.to)] = e.points }
        }
        all.merge(new) { _, new in new }
        // (Every pair of a few long sets at the most: past that it starts over.)
        if all.count > 50_000 { all = new }
        let entries = all.map { Entry(from: $0.key.from, to: $0.key.to, points: $0.value) }
            .sorted { ($0.from.path, $0.to.path) < ($1.from.path, $1.to.path) }
        try? JSONEncoder().encode(entries).write(to: url, options: .atomic)
        let folder = url.deletingLastPathComponent()
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("measured-pairs") && old.lastPathComponent != url.lastPathComponent {
            try? FileManager.default.removeItem(at: old)
        }
    }

    /// Every transition of `mix` not measured yet (nor shaped by hand),
    /// measured on all cores, remembered; how many were new.
    @discardableResult
    static func measure(_ mix: SetMix, cores: Int = ProcessInfo.processInfo.activeProcessorCount) -> Int {
        let known = load()
        let todo = mix.transitions.indices.filter { i in
            let t = mix.transitions[i]
            return !t.isEdited && known[PairKey(from: mix.tracks[t.from].url, to: mix.tracks[t.to].url)] == nil
        }
        guard !todo.isEmpty else { return 0 }
        var points = [Double](repeating: 0, count: todo.count)
        let next = Counter()
        points.withUnsafeMutableBufferPointer { out in
            let out = out
            DispatchQueue.concurrentPerform(iterations: max(1, min(cores, todo.count))) { _ in
                while let k = next.take(below: todo.count) {
                    out[k] = TransitionMeasure.measure(mix, todo[k]).total
                }
            }
        }
        var new: [PairKey: Double] = [:]
        for (k, i) in todo.enumerated() {
            let t = mix.transitions[i]
            new[PairKey(from: mix.tracks[t.from].url, to: mix.tracks[t.to].url)] = points[k]
        }
        remember(new)
        return new.count
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func take(below limit: Int) -> Int? {
            lock.lock(); defer { lock.unlock() }
            guard value < limit else { return nil }
            value += 1
            return value - 1
        }
    }
}

/// Pair prices for ordering, kept between launches: a pair is planned in
/// full to be priced (tens of milliseconds), and a set of 58 songs has
/// 3,306 of them. Keyed by each song's analysis, so a song analysed again
/// (or a planner that prices differently: `version`) is priced again.
enum PairCosts {
    /// Bumped whenever planning or pricing changes; the cut price is part
    /// of it (0.1.5 raised it from 3 to 15 under the same version, and
    /// Auto-Order went on reading prices made at 3).
    static let planner = "47"
    static var version: String {
        "\(planner)-cut\(MixMath.cutCost)" + "-clash\(MixMath.clashCost)" + (TrackStructure.hookAtFirstBar ? "-hook0" : "")
    }

    /// One file per version: prices of another planner are dropped with
    /// it, not carried until the file fills up.
    private static var folder: URL { StemCache.root.deletingLastPathComponent() }
    private static var url: URL { folder.appendingPathComponent("pair-costs-\(version).json") }
    private static let lock = NSLock()

    static func fingerprint(_ analysis: TrackAnalysis) -> String {
        // (Keys sorted: a dictionary's are written in an order that changes
        // with every launch, and an analysis has several. Unsorted, no
        // song had the same fingerprint twice and nothing was ever
        // remembered from one launch to the next.)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(analysis)) ?? Data()
        return SHA256.hash(data: data + Data(version.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func load() -> [String: Double] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Double].self, from: data)) ?? [:]
    }

    static func save(_ costs: [String: Double]) {
        guard !SetMix.Learned.isReadOnly else { return }
        lock.lock(); defer { lock.unlock() }
        // (No more than a few sets' worth: oldest entries aren't tracked, so
        // past that it starts over.)
        let kept = costs.count > 200_000 ? [:] : costs
        if let data = try? JSONEncoder().encode(kept) { try? data.write(to: url, options: .atomic) }
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("pair-costs") && old.lastPathComponent != url.lastPathComponent {
            try? FileManager.default.removeItem(at: old)
        }
    }
}

enum SetOrdering {
    /// The same song twice: two downloads of one record (a video's audio
    /// and the single, say), which a DJ never plays twice in a set. Same
    /// key, tempo within 0.5 %, and the song's chords over its whole length
    /// alike to 0.998 (two copies measured 0.9993 and 0.9995 on a 68-song
    /// library; the closest two different songs, 0.9924 at 4 % apart).
    static func sameRecording(_ a: TrackAnalysis, _ b: TrackAnalysis) -> Bool {
        guard a.key == b.key, a.grid.bpm > 0, abs(a.grid.bpm / b.grid.bpm - 1) < 0.005 else { return false }
        func profile(_ t: TrackAnalysis) -> [Float]? {
            guard let bars = t.structure?.harmonyChroma ?? t.structure?.barChroma, !bars.isEmpty else { return nil }
            var p = [Float](repeating: 0, count: 12)
            for bar in bars { for k in 0..<min(12, bar.count) { p[k] += bar[k] } }
            let norm = p.reduce(0) { $0 + $1 * $1 }.squareRoot()
            return norm > 0 ? p.map { $0 / norm } : nil
        }
        guard let pa = profile(a), let pb = profile(b) else { return false }
        return zip(pa, pb).reduce(0) { $0 + $1.0 * $1.1 } >= 0.998
    }

    /// 0…1: how hard a track drives — tempo, and how much of it has a full
    /// beat and low end going.
    static func energy(_ t: TrackAnalysis) -> Double {
        let tempo = min(1, max(0, (t.grid.bpm * foldToClubRange(t.grid.bpm) - 95) / 40))
        guard let s = t.structure else { return tempo }
        let drums = s.activity(.drums)
        let low = lowEndGoing(s) ?? s.activity(.bass).map { $0 > 0.5 }
        let n = min(drums.count, low.count)
        guard n > 0 else { return tempo }
        let full = (0..<n).filter { drums[$0] > 0.5 && low[$0] }.count
        return 0.45 * tempo + 0.55 * Double(full) / Double(n)
    }

    /// Per bar: the song's low end is going, from whichever parts carry it
    /// (all of them below the low split, within 6 dB of the song's full
    /// low end, its 80th-percentile bar). By the bass stem alone, as this
    /// was, a low end in the kick (an 808) or in a synth the separation
    /// calls melody read as none: Yeah! went 21 % of its bars with a bass,
    /// SexyBack 17 %, Give Me Everything 9 %, and they were rated a set's
    /// gentlest records.
    static func lowEndGoing(_ s: TrackStructure) -> [Bool]? {
        s.lowEndGoing()
    }

    /// Every ordered pair's transition cost.
    /// - Parameter drums: each song's drum hits (`BeatAlign.attacks(of:)`),
    ///   so pairs whose grooves lock are priced as the blends they'll be.
    /// - Parameter remembered: keep each pair's price on disk (see
    ///   `PairCosts`): ordering the same songs again, or a set sharing
    ///   songs with one ordered before, only prices the pairs it hasn't.
    /// - Parameter urls: when provided, incorporates pairs already verified on
    ///   rendered audio (`SetMix.Learned`) so Auto-Order avoids pairs known to
    ///   flam or clash.
    /// Called with every pair planned to price it (passable-render
    /// --dump-costs), from any core.
    nonisolated(unsafe) static var planNotes: ((Int, Int, PairPlan) -> Void)?

    static func costMatrix(_ analyses: [TrackAnalysis], drums: [[Float]?]? = nil, remembered: Bool = false,
                           urls: [URL]? = nil) -> [[Double]] {
        let n = analyses.count
        let prints = remembered ? analyses.map { PairCosts.fingerprint($0) } : []
        let known = remembered ? PairCosts.load() : [:]
        let learned = urls != nil ? SetMix.Learned.load() : SetMix.Learned()
        // Every pair is independent: all cores at once.
        var flat = [Double](repeating: 0, count: n * n)
        flat.withUnsafeMutableBufferPointer { out in
            let out = out
            DispatchQueue.concurrentPerform(iterations: n * n) { k in
                let i = k / n, j = k % n
                guard i != j else { return }
                let pairKey = urls.map { PairKey(from: $0[i], to: $0[j]) }
                let isUnlocked = pairKey.map { learned.unlocked.contains($0) } ?? false
                let isClashed = pairKey.map { learned.clashed.contains($0) } ?? false
                let isLocked = pairKey.map { learned.locked.contains($0) && !isUnlocked } ?? false
                let hasLearned = isUnlocked || isClashed || isLocked
                if remembered, !hasLearned, let cost = known[prints[i] + prints[j]] { out[k] = cost; return }
                // As the set will play it: A has the floor from about a
                // quarter in (after its own transition in), and leaves
                // paced for a club crowd, not wherever suits this pair best.
                let a = analyses[i], soloFrom = a.grid.barCount(duration: a.duration) / 4
                let hits = isUnlocked ? nil : drums.flatMap { d in d[i].flatMap { x in d[j].map { (a: x, b: $0) } } }
                // (Priced without a loop, which only ever makes a pair
                // better, and is decided when the set is built: twice as
                // quick, for a long set half a minute less of ordering.)
                let solo = SetBuilder.clubSoloSeconds(energy: energy(a))
                let plan = PairPlan.make(a: a, b: analyses[j],
                                       entryRange: (soloFrom + SetBuilder.minimumSoloBars(a.grid, seconds: solo))...Int.max,
                                       soloFrom: soloFrom, drums: hits, clashing: isClashed, locking: isLocked,
                                       loops: false, targetSoloSeconds: solo,
                                       hookBoost: SetBuilder.clubHookBoost,
                                       dropMinBars: SetBuilder.dropMomentBars)
                out[k] = plan.cost(a: a, b: analyses[j])
                if let note = planNotes { note(i, j, plan) }
            }
        }
        if remembered {
            var all = known
            for i in 0..<n { for j in 0..<n where i != j { all[prints[i] + prints[j]] = flat[i * n + j] } }
            PairCosts.save(all)
        }
        // What pairs measured once built, on top (see `MeasuredPairs`): a
        // pair that measured worse than the pairs measured do on the whole
        // costs more, one that measured better less.
        if let urls, MeasuredPairs.weight > 0 {
            let measured = MeasuredPairs.load()
            if !measured.isEmpty {
                let mean = measured.values.reduce(0, +) / Double(measured.count)
                for i in 0..<n { for j in 0..<n where i != j {
                    if let points = measured[PairKey(from: urls[i], to: urls[j])] {
                        flat[i * n + j] += MeasuredPairs.weight * (points - mean)
                    }
                } }
            }
        }
        return (0..<n).map { Array(flat[($0 * n)..<($0 * n + n)]) }
    }

    /// Hip-hop detected at 70-something is felt at double time in a club;
    /// at 85 it's felt at 85 (calling it 170 made it the set's hardest
    /// record).
    private static func foldToClubRange(_ bpm: Double) -> Double { bpm < 80 ? 2 : 1 }

    /// Which ordered pairs can only be a Wash Out (tempos too far apart).
    static func washOuts(_ analyses: [TrackAnalysis]) -> [[Bool]] {
        analyses.map { a in
            analyses.map { b in MixMath.preset(a, b) == .echoOut }
        }
    }

    /// A song between two Wash Outs is heard only between two beatless
    /// bridges: it flickers past with no beat carried in or out. A song in
    /// a tempo of its own belongs at an end of the set, not wedged in.
    static let washOutPairPenalty = 1.5

    /// A Wash Out is fine once, not all night: every one after a set's
    /// first costs this much more. Two songs out of the others' tempo
    /// range belong next to each other, not each behind a bridge of its own.
    static let extraWashOutPenalty = 0.75

    /// A night has a shape: it opens with the set's gentler records,
    /// builds to its hardest about four fifths of the way in, and winds
    /// down a little for the last few (see `EnergyArc`). Each song is
    /// priced for how far its energy is from what its place in the set
    /// asks for, squared: a little off is nearly free (the blends decide),
    /// a song far from its place costs (0.5 off: 1.0, a fair blend's
    /// worth). Squared, too, because by the distance alone two songs both
    /// below their places cost the same either way round, and a set could
    /// end on its gentlest song as cheaply as open with it. (This was a
    /// price on energy lost against the set's peak so far: after the peak
    /// every song paid for it, so the cheapest set held its peak back and
    /// then dropped everything left after it. On a 58-song set the last
    /// ten songs were its ten gentlest, energy 0.22–0.55 after a 0.90
    /// peak, and its worst blends with them.)
    nonisolated(unsafe) static var arcPenalty = 4.0
    /// What a song costs for the energy it gives up against the one before
    /// it, beyond `dropGrace` (squared; passable-render --drop-penalty). At
    /// 40 a real set's drops over 0.2 went 6 -> 4, its blends' defects
    /// 288 -> 300 (scattered, partly the other pairs met): left at 0.
    nonisolated(unsafe) static var dropPenalty = 0.0
    nonisolated(unsafe) static var dropGrace = 0.15
    /// How much more the opener's distance from the arc counts than any
    /// other place's (passable-render --opener-weight). At 1 the set
    /// opened on its second-hardest song (Blinding Lights, 0.92) and fell
    /// to 0.4 for twenty songs; at 10 it opens at 0.44 (the gentlest 6 %),
    /// and over three sets the order's blends came out cheaper too (a
    /// real set's defects 304.8 -> 288.0, its drops over 0.2 9 -> 6).
    nonisolated(unsafe) static var openerWeight = 10.0
    /// The share of the set, from its start, the arc counts more over: the
    /// opener `openerWeight` times, fading to once at `warmUpShare` (0: the
    /// opener alone; passable-render --warm-up).
    nonisolated(unsafe) static var warmUpShare = 0.0

    /// How much more a place's distance from the arc counts (see
    /// `openerWeight`, `warmUpShare`).
    @inline(__always) static func warmUp(place: Int, count: Int) -> Double {
        guard place > 0 else { return openerWeight }
        guard warmUpShare > 0, count > 1 else { return 1 }
        let x = Double(place) / Double(count - 1)
        return 1 + (openerWeight - 1) * max(0, 1 - x / warmUpShare)
    }

    /// What each place in a set's order asks for: the energy of the set's
    /// own song at that rank (so any set has an arc it can follow,
    /// whatever its songs), at a place `x` of 0…1 through the set: the
    /// 10 % mark at the start, rising to the hardest at 0.8, back to the
    /// 70 % mark at the end.
    struct EnergyArc {
        let energies: [Double]
        private let sorted: [Double]
        /// How much each step off the arc costs (`arcPenalty`).
        var weight = arcPenalty
        init(_ energies: [Double]) { self.energies = energies; sorted = energies.sorted() }

        /// Two-wave club dramaturgy: gentle opener (0.10) → early mini-peak
        /// (0.72 at 42 %) → brief breather (0.50 at 56 %) → massive peak climax
        /// (1.00 at 80 %) → euphoric closer (0.72 at 100 %).
        static func shape(_ x: Double) -> Double {
            if x <= 0.42 {
                return 0.10 + 0.62 * (x / 0.42)
            } else if x <= 0.56 {
                return 0.72 - 0.22 * ((x - 0.42) / 0.14)
            } else if x <= 0.80 {
                return 0.50 + 0.50 * ((x - 0.56) / 0.24)
            } else {
                return 1.00 - 0.28 * ((x - 0.80) / 0.20)
            }
        }

        /// The song's price for playing `place`th (from 0) of `count`.
        @inline(__always) func cost(_ song: Int, place: Int, count: Int) -> Double {
            guard count > 1, !sorted.isEmpty else { return 0 }
            let q = Self.shape(Double(place) / Double(count - 1)) * Double(sorted.count - 1)
            let lo = Int(q), hi = min(lo + 1, sorted.count - 1), f = q - Double(lo)
            let off = energies[song] - (sorted[lo] * (1 - f) + sorted[hi] * f)
            return weight * SetOrdering.warmUp(place: place, count: count) * off * off
        }
    }

    /// The order with the lowest total cost: every transition's own, and
    /// what the set as a whole pays for (Wash Outs after the first, a song
    /// wedged between two, each song's distance from the set's arc; see
    /// `total`). Exact for sets of up to twelve songs, local search beyond.
    /// - Parameter energies: each song's `energy`, so the set has a shape:
    ///   see `arcPenalty`.
    static func order(_ costs: [[Double]], washOuts: [[Bool]]? = nil, energies: [Double]? = nil, shakes: Int? = nil) -> [Int] {
        let n = costs.count
        // Two songs have an order too: whichever leads into the other best.
        guard n > 1 else { return Array(0..<n) }
        let arc = energies.map(EnergyArc.init)
        // A song pulling the energy down far from the one before costs on
        // top of its blend (see `dropPenalty`).
        var costs = costs
        if let e = energies, dropPenalty > 0 {
            for i in 0..<n { for j in 0..<n where i != j {
                let drop = max(0, e[i] - e[j] - dropGrace)
                costs[i][j] += dropPenalty * drop * drop
            } }
        }
        if n <= 12 { return exact(costs, washOuts, arc) }
        return search(costs, washOuts, arc, shakes: shakes)
    }

    /// `order` for a set too long to try every order of: the best of the
    /// cheapest few greedy chains (one from every song), each settled;
    /// then, from there, shaken and settled again and again (runs of songs
    /// moved or turned round as one, and a few runs swapped at random to
    /// get out of an order no single move improves), keeping what's
    /// better; before and after that, the set's end tried at its start
    /// (see `rotate`). Always the same for the same songs.
    static func search(_ costs: [[Double]], _ washOuts: [[Bool]]? = nil, _ energies: EnergyArc? = nil,
                       shakes: Int? = nil) -> [Int] {
        let n = costs.count
        guard n > 2 else { return Array(0..<n) }
        var best = Array(0..<n), bestCost = Double.infinity
        // The best few greedy chains, each settled. (Every chain was tidied
        // one move at a time on one core, as this was: 45 s of a 117-song
        // set's ordering, for an order the shakes below then remade.)
        let chains = (0..<n).map { start -> (path: [Int], cost: Double, start: Int) in
            let path = greedy(costs, from: start)
            return (path, total(path, costs, washOuts, energies), start)
        }.sorted { ($0.cost, $0.start) < ($1.cost, $1.start) }
        for chain in chains.prefix(6) {
            var path = chain.path
            let c = settle(&path, costs, washOuts, energies)
            if c < bestCost - 1e-9 { (best, bestCost) = (path, c) }
        }
        guard n >= 8 else { return best }
        rotate(&best, &bestCost, costs, washOuts, energies)
        var random = SplitMix(state: 0x9E37_79B9_7F4A_7C15)
        // About as much work whatever the set's length (each settle costs
        // ~n² with `OrderPricer`): ~1,500 rounds at 117 songs, ten seconds
        // or so, 3,000 at 80 and under. (A hundred rounds, as 117 songs
        // got before, left an order 12 dearer than 1,500 found.)
        for round in 0..<(shakes ?? max(60, min(3000, 20_000_000 / (n * n)))) {
            // Three cuts, the two middle runs swapped: a change no move of
            // one run undoes in one step.
            // (Within a stretch of the set at most `kickSpan` songs long: a
            // swap of two runs from far ends of the set changes most of it
            // at once, and nearly always settles somewhere worse. At 117
            // songs, 800 rounds found an order 0.8 cheaper so than across
            // the whole set, in half the time.)
            // Every other round anywhere in the set, all the same: a song
            // whose place is at the far end needs a swap that long.
            let span = round % 2 == 0 ? min(n - 1, kickSpan) : n - 1
            let from = Int(random.next() % UInt64(n - span)) + 1
            var cuts = (0..<3).map { _ in from + Int(random.next() % UInt64(span)) }.sorted()
            guard cuts[0] < cuts[1], cuts[1] < cuts[2] else { continue }
            if cuts[2] == n { cuts[2] = n - 1; guard cuts[1] < cuts[2] else { continue } }
            var path: [Int] = Array(best[..<cuts[0]])
            path += best[cuts[1]..<cuts[2]]
            path += best[cuts[0]..<cuts[1]]
            path += best[cuts[2]...]
            let cost = settle(&path, costs, washOuts, energies)
            if cost < bestCost - 1e-9 { (best, bestCost) = (path, cost) }
        }
        rotate(&best, &bestCost, costs, washOuts, energies)
        return best
    }

    /// How many of the set's ends moved to its start, the cheapest as they
    /// are, `rotate` settles.
    nonisolated(unsafe) static var rotationsSettled = 8

    /// The longest stretch of the set every other shake of `search` swaps
    /// runs within.
    nonisolated(unsafe) static var kickSpan = 30

    /// The set's end moved to its start, either way round, at every split,
    /// each settled, while that finds a better order: a block of songs in a
    /// tempo of their own (a set's slow hip-hop) sits at one end, the only
    /// place it's reached without a cut, and moving it to the other end is
    /// one move of many songs no other step makes. Which end it takes is
    /// the prices' to say. (A 58-song set ordered without this kept its
    /// slow block at the end where opening with it, rising through double
    /// time into the main block, was 1.7 cheaper at the prices of then.)
    private static func rotate(_ best: inout [Int], _ bestCost: inout Double, _ costs: [[Double]],
                               _ washOuts: [[Bool]]?, _ energies: EnergyArc?) {
        let n = best.count
        var rotated = true
        while rotated {
            rotated = false
            // Every split priced as it is, and only the most promising few
            // settled: settling all of them, both ways round, was most of a
            // long set's ordering (232 settles at 117 songs, 30 s), and the
            // one that pays is among the cheapest unsettled (where the arc
            // and the seam it opens say so).
            var tries: [(cost: Double, path: [Int])] = []
            for k in 1..<n {
                for reversed in [false, true] {
                    let path = (reversed ? Array(best[k...].reversed()) : Array(best[k...])) + best[..<k]
                    tries.append((total(path, costs, washOuts, energies), path))
                }
            }
            for var t in tries.sorted(by: { $0.cost < $1.cost }).prefix(rotationsSettled) {
                let cost = settle(&t.path, costs, washOuts, energies)
                if cost < bestCost - 1e-9 { (best, bestCost, rotated) = (t.path, cost, true) }
            }
        }
    }

    /// A small, fixed random sequence (the same set always gets the same
    /// order).
    private struct SplitMix {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Takes the best single move there is (a run of up to three songs
    /// moved elsewhere, either way round, or any run turned round where
    /// it is) until none improves the order; returns its cost.
    private static func settle(_ path: inout [Int], _ costs: [[Double]], _ washOuts: [[Bool]]?,
                               _ energies: EnergyArc?) -> Double {
        let n = path.count
        var current = total(path, costs, washOuts, energies)
        // Every move, priced on all cores: (block start, length; 0 = turn
        // round the run from `i` to `j`), then the best taken, ties to the
        // first in this order (the same set always gets the same order).
        typealias Move = OrderMove
        var moves: [Move] = []
        for length in 1...min(3, n - 1) {
            for i in 0...(n - length) {
                for j in 0...(n - length) where j != i {
                    moves.append(Move(i: i, length: length, j: j, reversed: false))
                    if length > 1 { moves.append(Move(i: i, length: length, j: j, reversed: true)) }
                }
            }
        }
        for i in 0..<(n - 1) { for j in (i + 1)..<n { moves.append(Move(i: i, length: 0, j: j, reversed: true)) } }
        let chunks = max(1, min(moves.count, ProcessInfo.processInfo.activeProcessorCount * 4))
        while true {
            var found = [(cost: Double, index: Int)](repeating: (.infinity, -1), count: chunks)
            let pricer = OrderPricer(path: path, costs, washOuts, energies)
            found.withUnsafeMutableBufferPointer { out in
                let out = out
                DispatchQueue.concurrentPerform(iterations: chunks) { c in
                    var best = (cost: Double.infinity, index: -1)
                    var k = c * moves.count / chunks
                    let end = (c + 1) * moves.count / chunks
                    while k < end {
                        let cost = pricer.price(moves[k])
                        if cost < best.cost { best = (cost, k) }
                        k += 1
                    }
                    out[c] = best
                }
            }
            guard let best = found.filter({ $0.index >= 0 }).min(by: { ($0.cost, $0.index) < ($1.cost, $1.index) }),
                  best.cost < current - 1e-9 else { return current }
            path = moves[best.index].applied(to: path)
            current = total(path, costs, washOuts, energies)
        }
    }

    /// One change `settle` tries on an order: the run of `length` songs
    /// from `i` moved to place `j` of what's left (turned round or not),
    /// or, with `length` 0, the run from `i` to `j` turned round in place.
    struct OrderMove: Equatable {
        let i: Int, length: Int, j: Int, reversed: Bool

        func applied(to path: [Int]) -> [Int] {
            var p = path
            if length == 0 { p[i...j].reverse(); return p }
            let block = Array(p[i..<(i + length)])
            p.removeSubrange(i..<(i + length))
            p.insert(contentsOf: reversed ? block.reversed() : block, at: j)
            return p
        }

        /// The order once made, as runs of the old one, each where it now
        /// starts: (old start, old end (exclusive), turned round, new start).
        func runs(count n: Int) -> [(from: Int, to: Int, reversed: Bool, at: Int)] {
            if length == 0 { return [(0, i, false, 0), (i, j + 1, true, i), (j + 1, n, false, j + 1)] }
            let block = (from: i, to: i + length, reversed: reversed, at: j)
            if j > i {
                return [(0, i, false, 0), (i + length, j + length, false, i), block, (j + length, n, false, j + length)]
            }
            return [(0, j, false, 0), block, (j, i, false, j + length), (i + length, n, false, i + length)]
        }
    }

    /// Prices every `OrderMove` of one order without making it: what
    /// `total` would say of the order made, from sums along the order kept
    /// once, so a move costs the few seams it opens and the songs whose
    /// place on the arc it shifts by more than three, not the whole set.
    /// (Each was priced as a whole new order, as this was: on a 117-song
    /// set 74,000 moves of 117 songs a step, and four fifths of its
    /// ordering time.)
    struct OrderPricer {
        let n: Int
        let path: [Int]
        let costs: [[Double]]
        let washOuts: [[Bool]]?
        let energies: EnergyArc?
        /// Sums over the transitions before each (k: from song k to k + 1),
        /// played forward and turned round: cost, Wash Outs, and Wash Outs
        /// right after one.
        private var cost = [[Double]](repeating: [], count: 2)
        private var washes = [[Int]](repeating: [], count: 2)
        private var pairs = [[Int]](repeating: [], count: 2)
        /// Sums over the songs before each place of their arc price,
        /// played `s` places later (`s` + 3 here, -3…3).
        private var arcs: [[Double]] = []

        init(path: [Int], _ costs: [[Double]], _ washOuts: [[Bool]]?, _ energies: EnergyArc?) {
            n = path.count
            self.path = path
            self.costs = costs
            self.washOuts = washOuts
            self.energies = energies
            let edges = max(0, n - 1)
            for dir in 0..<2 {
                var c = [0.0], w = [0], p = [0, 0]
                for k in 0..<edges {
                    let (a, b) = dir == 0 ? (path[k], path[k + 1]) : (path[k + 1], path[k])
                    c.append(c[k] + costs[a][b])
                    let here = washOuts?[a][b] == true
                    w.append(w[k] + (here ? 1 : 0))
                    if k >= 1 {
                        let (x, y) = dir == 0 ? (path[k - 1], path[k]) : (path[k], path[k - 1])
                        let before = washOuts?[x][y] == true
                        p.append(p[k] + (here && before ? 1 : 0))
                    }
                }
                cost[dir] = c
                washes[dir] = w
                pairs[dir] = p
            }
            if let energies {
                arcs = (-3...3).map { s in
                    var sum = [0.0]
                    for t in 0..<n {
                        let place = t + s
                        sum.append(sum[t] + (place >= 0 && place < n ? energies.cost(path[t], place: place, count: n) : 0))
                    }
                    return sum
                }
            }
        }

        /// `total` of the order `m` makes.
        func price(_ m: OrderMove) -> Double {
            var sum = 0.0, washCount = 0, washPairs = 0
            var last: Int? = nil
            /// The Wash Out flag of the transition before, if any yet.
            var previous: Bool? = nil
            func seam(_ a: Int, _ b: Int) {
                sum += costs[a][b]
                guard let washOuts else { return }
                let w = washOuts[a][b]
                if w { washCount += 1; if previous == true { washPairs += 1 } }
                previous = w
            }
            for run in m.runs(count: n) where run.to > run.from {
                let first = run.reversed ? path[run.to - 1] : path[run.from]
                if let last { seam(last, first) }
                last = run.reversed ? path[run.from] : path[run.to - 1]
                if run.to - run.from >= 2 {
                    // Its own transitions, k from `from` to `to` − 2.
                    let dir = run.reversed ? 1 : 0, a = run.from, b = run.to - 1
                    sum += cost[dir][b] - cost[dir][a]
                    if washOuts != nil {
                        washCount += washes[dir][b] - washes[dir][a]
                        if b - a >= 2 { washPairs += pairs[dir][b] - pairs[dir][a + 1] }
                        // (Into its first transition from the one before.)
                        let firstK = run.reversed ? b - 1 : a
                        let (x, y) = run.reversed ? (path[firstK + 1], path[firstK]) : (path[firstK], path[firstK + 1])
                        if previous == true && washOuts![x][y] { washPairs += 1 }
                        let lastK = run.reversed ? a : b - 1
                        let (u, v) = run.reversed ? (path[lastK + 1], path[lastK]) : (path[lastK], path[lastK + 1])
                        previous = washOuts![u][v]
                    }
                }
                if let energies {
                    let s = run.at - run.from
                    if !run.reversed, abs(s) <= 3 {
                        sum += arcs[s + 3][run.to] - arcs[s + 3][run.from]
                    } else {
                        for t in run.from..<run.to {
                            let place = run.reversed ? run.at + (run.to - 1 - t) : run.at + (t - run.from)
                            sum += energies.cost(path[t], place: place, count: n)
                        }
                    }
                }
            }
            if washOuts != nil {
                sum += washOutPairPenalty * Double(washPairs)
                if n > 2 { sum += extraWashOutPenalty * Double(max(0, washCount - 1)) }
            }
            return sum
        }
    }

    /// Songs added to a set that already has its order go where they fit
    /// best, each in turn; the songs already there stay as they are (a
    /// set that reshuffles from top to bottom for one new song is no set
    /// to get to know). `path` and `new` are indices into `costs`.
    static func insert(_ new: [Int], into path: [Int], _ costs: [[Double]], washOuts: [[Bool]]? = nil,
                       energies: [Double]? = nil) -> [Int] {
        var path = path, left = new
        let energies = energies.map(EnergyArc.init)
        while !left.isEmpty {
            var best: (cost: Double, song: Int, at: Int)?
            for (k, song) in left.enumerated() {
                for at in 0...path.count {
                    var p = path
                    p.insert(song, at: at)
                    let c = total(p, costs, washOuts, energies)
                    if c < best?.cost ?? .infinity { best = (c, k, at) }
                }
            }
            guard let best else { break }
            path.insert(left.remove(at: best.song), at: best.at)
        }
        return path
    }

    static func total(_ path: [Int], _ costs: [[Double]], _ washOuts: [[Bool]]? = nil,
                      _ energies: [Double]? = nil) -> Double {
        total(path, costs, washOuts, energies.map(EnergyArc.init))
    }

    static func total(_ path: [Int], _ costs: [[Double]], _ washOuts: [[Bool]]?, _ energies: EnergyArc?) -> Double {
        path.withUnsafeBufferPointer { p in total(count: p.count, costs, washOuts, energies) { p[$0] } }
    }

    /// `total` of the order whose song at each place `song` gives.
    @inline(__always)
    static func total(count n: Int, _ costs: [[Double]], _ washOuts: [[Bool]]?, _ energies: EnergyArc?,
                      song: (Int) -> Int) -> Double {
        guard n > 0 else { return 0 }
        var sum = 0.0, washOutCount = 0, previousWashOut = false
        var last = song(0)
        if let energies { sum += energies.cost(last, place: 0, count: n) }
        for k in 1..<max(1, n) {
            let next = song(k)
            sum += costs[last][next]
            if let energies { sum += energies.cost(next, place: k, count: n) }
            if let washOuts {
                let w = washOuts[last][next]
                if w {
                    washOutCount += 1
                    if previousWashOut { sum += washOutPairPenalty }
                }
                previousWashOut = w
            }
            last = next
        }
        if washOuts != nil, n > 2 { sum += extraWashOutPenalty * Double(max(0, washOutCount - 1)) }
        return sum
    }

    /// Shortest Hamiltonian path over the full cost of `total`, by dynamic
    /// programming over (songs played, last song, Wash Outs so far): what
    /// a path has cost depends on no more than that (its hardest song so
    /// far is that of the songs played).
    private static func exact(_ costs: [[Double]], _ washOuts: [[Bool]]?, _ energies: EnergyArc?) -> [Int] {
        let n = costs.count, full = 1 << n
        // 0: no Wash Out yet; 1: one before, the last transition wasn't; 2: the last transition was one.
        let flags = 3
        func index(_ mask: Int, _ last: Int, _ flag: Int) -> Int { (mask * n + last) * flags + flag }
        var dp = [Double](repeating: .infinity, count: full * n * flags)
        var parent = [Int32](repeating: -1, count: full * n * flags)
        for i in 0..<n { dp[index(1 << i, i, 0)] = energies?.cost(i, place: 0, count: n) ?? 0 }
        for mask in 1..<full {
            for last in 0..<n where mask & (1 << last) != 0 {
                for flag in 0..<flags {
                    let here = dp[index(mask, last, flag)]
                    guard here < .infinity else { continue }
                    for next in 0..<n where mask & (1 << next) == 0 {
                        let m = mask | (1 << next)
                        var c = here + costs[last][next]
                        var f = flag == 0 ? 0 : 1
                        if washOuts?[last][next] == true {
                            if flag != 0 { c += extraWashOutPenalty }
                            if flag == 2 { c += washOutPairPenalty }
                            f = 2
                        }
                        if let energies { c += energies.cost(next, place: mask.nonzeroBitCount, count: n) }
                        if c < dp[index(m, next, f)] {
                            dp[index(m, next, f)] = c
                            parent[index(m, next, f)] = Int32(last * flags + flag)
                        }
                    }
                }
            }
        }
        var best = (last: 0, flag: 0, cost: Double.infinity)
        for last in 0..<n {
            for flag in 0..<flags where dp[index(full - 1, last, flag)] < best.cost {
                best = (last, flag, dp[index(full - 1, last, flag)])
            }
        }
        var (last, flag, mask) = (best.last, best.flag, full - 1)
        var path = [last]
        while true {
            let p = parent[index(mask, last, flag)]
            guard p >= 0 else { break }
            mask &= ~(1 << last)
            (last, flag) = (Int(p) / flags, Int(p) % flags)
            path.append(last)
        }
        return path.reversed()
    }

    private static func greedy(_ costs: [[Double]], from start: Int) -> [Int] {
        var path = [start]
        var left = Set(0..<costs.count).subtracting([start])
        // Ties go to the lower index: a Set's order changes from launch to
        // launch, and the same songs should always give the same set.
        while let next = left.sorted().min(by: { costs[path.last!][$0] < costs[path.last!][$1] }) {
            path.append(next)
            left.remove(next)
        }
        return path
    }
}

/// A transition shaped by hand in the editor. It replaces the automatic plan
/// for that pair of songs for as long as they stay neighbours.
struct TransitionEdit: Equatable, Codable {
    var entryBar: Int
    var cueBar: Int
    var preset: TransitionPreset
    var bars: Int
    var semitones: Int
    /// Automation of both songs, timed in A's own (unstretched) seconds, the
    /// editor's timeline.
    var lanes: [Lane]
    /// Beat rolls, timed like the lanes.
    var rolls: [Roll] = []
    /// The automation was drawn by hand and plays as it is. Otherwise only
    /// the spot, preset, length and key were chosen: the set writes the
    /// automation for them itself, from what it hears there (grooves,
    /// notes, vocal lines), exactly as it does for its own plans.
    var byHand = true
}

extension TransitionEdit {
    /// Edits saved before rolls existed have none.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entryBar = try c.decode(Int.self, forKey: .entryBar)
        cueBar = try c.decode(Int.self, forKey: .cueBar)
        preset = try c.decode(TransitionPreset.self, forKey: .preset)
        bars = try c.decode(Int.self, forKey: .bars)
        semitones = try c.decode(Int.self, forKey: .semitones)
        lanes = try c.decode([Lane].self, forKey: .lanes)
        rolls = try c.decodeIfPresent([Roll].self, forKey: .rolls) ?? []
        byHand = try c.decodeIfPresent(Bool.self, forKey: .byHand) ?? true
    }
}

/// Two neighbouring songs, by file.
struct PairKey: Hashable, Codable {
    let from: URL, to: URL
}

/// A whole set, planned and ready to render: every track with its time map,
/// its place on the master timeline and its automation.
struct SetMix: @unchecked Sendable {
    struct Track {
        let url: URL
        let loaded: TrackProcessor.Loaded
        var map: TimeMap
        /// The stretched rendition (nil: the track plays untouched).
        var matched: TrackProcessor.Matched?
        /// Master seconds at which output frame 0 plays.
        var offset: Double
        var envelopes: [StemKind: [Envelope]]
        /// Beat rolls, master seconds.
        var rolls: [Roll] = []
        /// A club edit: the track's own seconds it jumps over, from the
        /// first straight to the second. Always where it plays at its own
        /// tempo, so it's the same length in the set.
        var skip: (from: Double, to: Double)?
        /// Its automation and rolls from its way in alone, as written
        /// before its way out was added: what's reused of it when the set
        /// is built again and its way in hasn't changed.
        var incoming: (envelopes: [StemKind: [Envelope]], rolls: [Roll]) = ([:], [])

        var stems: [StemKind: StemAudio] { matched?.stems ?? loaded.stems }

        /// Master time of a moment in the track's own (unstretched) clock
        /// (for a skipped moment: where it would have been).
        func master(_ seconds: Double) -> Double {
            // (The jump lies where the track plays at its own tempo: what
            // it leaves out is as long in the set as in the song.)
            let skipped = skip.map { seconds >= $0.to ? $0.to - $0.from : 0 } ?? 0
            return offset + map.output(seconds * AudioIO.sampleRate) / AudioIO.sampleRate - skipped
        }

        /// Master seconds at which the track jumps.
        var skipAt: Double? { skip.map { master($0.from) } }

        /// Master time of the stems' frame 0 as they sound at master `t`:
        /// past the jump they're `skip`'s length further on.
        func stemOffset(at t: Double) -> Double {
            guard let skip, let at = skipAt, t >= at else { return offset }
            return offset - (skip.to - skip.from)
        }
    }

    struct Transition {
        var from: Int, to: Int
        let plan: PairPlan
        /// What was actually used: the plan's, or the hand edit's.
        let edit: TransitionEdit
        let isEdited: Bool
        /// Master seconds.
        var start: Double, end: Double
        /// Master seconds at which the incoming song is back at its own tempo.
        var settled: Double
        let barSeconds: Double
        /// Master seconds minus A's own seconds around the transition (A is
        /// at its own tempo there), i.e. set time minus editor time.
        var delta: Double
        /// Bars of A the transition may start on: not before A is back at its
        /// own tempo.
        let entryRange: ClosedRange<Int>
        /// Where the transition itself begins: B's first bar, or where a
        /// Wash Out's bridge starts taking A's beat away.
        var begins: Double {
            start - (edit.preset == .echoOut ? Double(max(1, min(8, edit.bars))) : 0) * barSeconds
        }
        /// Where to start listening: four bars before anything happens (a
        /// Wash Out begins up to eight bars before B's downbeat).
        var cue: Double {
            let lead = edit.preset == .echoOut ? Double(max(1, min(8, edit.bars))) : 0
            return max(0, start - (lead + 4) * barSeconds)
        }
        /// Seconds B was moved to lock its hits onto A's, and how well the
        /// two grooves sit together (0…1).
        var nudge: Double = 0
        var grooveLock: Double = 1
        var grooveLags: [Double] = []
        /// B's drums built in under A's; A's played on under B's after the
        /// swap.
        var drumsLayered = true, drumsLinger = true
        /// B's hats alone layered under A's beat (see `TransitionBuilder.hats`).
        var hatsLayered = false
        /// Master seconds at which A's vocal is taken out and B's let in
        /// (nil: not automatic, or no vocal to hand over).
        var vocalOut: Double?
        var vocalIn: Double?
        /// What makes it more than a crossfade (hook on the switch, mashup,
        /// roll into the drop), in words.
        var payoff: [String] = []
        /// Master seconds of the switch A rolls into, with its moment of
        /// silence just before (nil: no drop moment).
        var dropAt: Double?
        /// Extra bars after `dropAt` before B's kick & bass slam in (1.0 on a
        /// fakeout drop; 0 on standard drops).
        var dropDelayBars: Double = 0
        /// Whether this drop style calls for a subtle stereo air riser/downlifter
        /// (false for natural tension moves like bass pull, a cappella break,
        /// echo freeze, or turntable drops).
        var wantsAirSweep: Bool = true
        /// How B's vocal came in: "breath" (before a line), "word" (in the
        /// gap before a word), "bar" (opened on the downbeat, singing),
        /// "grid" (on the bar, nothing sounding); nil if automatic phrasing
        /// wasn't used.
        var vocalInKind: String?
        /// What A's vocal left on: "line" (a breath between lines), "word"
        /// (a gap between words), "bar" (cut on the downbeat, singing); nil
        /// if automatic phrasing wasn't used.
        var vocalOutKind: String?
        /// Bars of A a club edit left out before this transition.
        var skippedBars = 0
        /// The melodies were heard to clash, so they were swapped rather
        /// than layered.
        var melodiesClash = false
        /// dB A's drums and melody made way for B's (EQ).
        var room = 0.0
        /// Bars of A's beat that loop under the blend (0: none).
        var loopBars = 0
        /// What it was built from and what it wrote on the outgoing song:
        /// built again from the same, it's taken over as it is, moved to
        /// where it then plays (see `SetBuilder.build(previous:)`).
        var made: Made?

        struct Made {
            let key: SetBuilder.BuildKey
            let outgoing: [StemKind: [Envelope]]
            let outgoingRolls: [Roll]
        }

        /// The same transition `seconds` later in the set.
        func moved(by seconds: Double, from: Int, to: Int) -> Transition {
            var t = self
            (t.from, t.to) = (from, to)
            t.start += seconds
            t.end += seconds
            t.settled += seconds
            t.delta += seconds
            t.vocalOut = vocalOut.map { $0 + seconds }
            t.vocalIn = vocalIn.map { $0 + seconds }
            t.dropAt = dropAt.map { $0 + seconds }
            t.made = made.map {
                Made(key: $0.key, outgoing: $0.outgoing.mapValues { $0.map { $0.shifted(by: seconds) } },
                     outgoingRolls: $0.outgoingRolls.map { $0.shifted(by: seconds) })
            }
            return t
        }
    }

    var tracks: [Track]
    var transitions: [Transition]
    var length: Double
    /// What building it learnt from the audio about pairs whose plan it
    /// didn't bear out (see `SetBuilder.build`): carried into the next
    /// build, which then plans them right first time.
    var learned = Learned()

    struct Learned: Codable {
        var unlocked: Set<PairKey> = [], clashed: Set<PairKey> = [], locked: Set<PairKey> = []

        /// What builds have learnt, kept between launches: without it the
        /// first build after every launch planned those pairs wrong again,
        /// rendered them, heard it, and planned and rendered them a second
        /// time (and the second renditions replaced the first, so it all
        /// happened again next launch): ~50 s for a 66-song set.
        private static var url: URL {
            StemCache.root.deletingLastPathComponent().appendingPathComponent("learned-pairs-\(version).json")
        }
        /// Bumped when what's heard on the audio changes (the lock and clash
        /// checks), not with `PairCosts.planner`: what two songs' audio does
        /// together is the same whatever the planner prices. (Named after
        /// the planner until 0.1.39, every planner change threw it away: an
        /// 86-song set ordered without its 56 learnt pairs scored 338.5
        /// against 288.0 with them.)
        static let version = "44"
        private static let lock = NSLock()

        static func load() -> Learned {
            lock.lock(); defer { lock.unlock() }
            var all = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Learned.self, from: $0) } ?? Learned()
            all.unlocked.formUnion(session.unlocked)
            all.clashed.formUnion(session.clashed)
            all.locked.formUnion(session.locked)
            return all
        }

        /// How many pairs it holds.
        var count: Int { unlocked.count + clashed.count + locked.count }

        /// What this run's builds learnt, kept in memory: a measuring
        /// tool's builds learn (and plan with it) without writing it down.
        nonisolated(unsafe) static var session = Learned()

        /// A measuring tool's builds leave the app's memory alone: what an
        /// experiment learnt would change the next real set, and the next
        /// measurement.
        nonisolated(unsafe) static var isReadOnly = false

        static func remember(_ new: Learned) {
            lock.lock(); defer { lock.unlock() }
            session.unlocked.formUnion(new.unlocked)
            session.clashed.formUnion(new.clashed)
            session.locked.formUnion(new.locked)
            guard !isReadOnly else { return }
            var all = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Learned.self, from: $0) } ?? Learned()
            let before = (all.unlocked.count, all.clashed.count, all.locked.count)
            all.unlocked.formUnion(new.unlocked)
            all.clashed.formUnion(new.clashed)
            all.locked.formUnion(new.locked)
            guard (all.unlocked.count, all.clashed.count, all.locked.count) != before else { return }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            try? encoder.encode(all).write(to: url, options: .atomic)
            // (What another planner learnt goes with it.)
            let folder = url.deletingLastPathComponent()
            for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where old.lastPathComponent.hasPrefix("learned-pairs") && old.lastPathComponent != url.lastPathComponent {
                try? FileManager.default.removeItem(at: old)
            }
        }
    }

    func snapshot(masterGain: Float, including: (Int, StemKind) -> Bool = { _, _ in true }) -> MixSnapshot {
        let sr = AudioIO.sampleRate
        var lanes: [MixSnapshot.LaneData] = []
        for (i, t) in tracks.enumerated() {
            let trim = Float(pow(10, MixMath.trimDB(t.loaded.analysis) / 20))
            for stem in StemKind.laneOrder {
                var rolls = t.rolls.filter { $0.stem == stem }
                // The jump plays as one roll that never loops back: from it
                // on, the stem sounds from `skip`'s length further on.
                if let skip = t.skip, let at = t.skipAt, let count = t.stems[stem]?.count {
                    let end = max(at + 1, t.offset + Double(count) / sr)
                    rolls.append(Roll(side: .a, stem: stem, start: at, end: end, anchor: at + skip.to - skip.from,
                                      length: end - at))
                }
                let frameRolls = rolls.sorted { $0.start < $1.start }.compactMap { MixSnapshot.FrameRoll($0, sampleRate: sr) }
                lanes.append(.init(audio: t.stems[stem], offset: Int((t.offset * sr).rounded()),
                                   envelopes: t.envelopes[stem] ?? Lane(side: .a, stem: stem).envelopes,
                                   audible: including(i, stem), trim: trim, rolls: frameRolls,
                                   isVocal: stem == .vocals, trackIndex: i,
                                   isOther: stem == .other, isDrums: stem == .drums))
            }
        }
        // Each transition echoes at the outgoing track's tempo with a musical
        // subdivision: quarter-note on fast tracks (>=132 BPM) or Cuts/Drop
        // Swaps for punchy stadium repeats, eighth-note on slow tracks
        // (<=98 BPM) so echoes stay crisp, and dotted-eighth in between.
        var schedule: [(from: Int, seconds: Double)] = []
        var previousEnd = 0.0
        for tr in transitions {
            let from = schedule.isEmpty ? 0 : (previousEnd + tr.start) / 2
            let beat = tr.barSeconds / 4
            let bpm = beat > 0 ? 60.0 / beat : 120.0
            let mult: Double = (tr.edit.preset == .echoOut || tr.edit.preset == .dropSwap || bpm >= 132)
                ? 1.0 : (bpm <= 98 ? 0.5 : 0.75)
            schedule.append((Int(from * sr), beat * mult))
            previousEnd = tr.end
        }
        let first = schedule.first?.seconds ?? 0.35
        // Subtle stereo air riser, tight sub-impact accent, and post-drop
        // punch ONLY on drop styles that benefit from an air sweep.
        var sweeps: [MixSnapshot.FrameSweep] = []
        for tr in transitions {
            guard let dropAt = tr.dropAt, tr.edit.preset != .echoOut, tr.wantsAirSweep else { continue }
            let realDrop = dropAt + tr.dropDelayBars * tr.barSeconds
            let startF = Int(((dropAt - 2 * tr.barSeconds) * sr).rounded())
            let dropF = Int((realDrop * sr).rounded())
            let endF = Int(((realDrop + min(2.0, 1.25 * tr.barSeconds)) * sr).rounded())
            let cutF = Int(((tr.dropDelayBars + 0.125) * tr.barSeconds * sr).rounded())
            let punchEndF = Int(((realDrop + 4.0 * tr.barSeconds) * sr).rounded())
            let isBigDrop = tr.edit.preset == .dropSwap || tr.dropDelayBars > 0
                || (tracks.indices.contains(tr.to) && SetOrdering.energy(tracks[tr.to].loaded.analysis) >= 0.72)
            let sweepIntensity: Float = isBigDrop ? 0.80 : 0.55
            if startF >= 0 && dropF > startF {
                sweeps.append(.init(start: startF, drop: dropF, end: endF, cutBeforeDrop: cutF,
                                    punchEnd: punchEndF, intensity: sweepIntensity))
            }
        }
        return MixSnapshot(lanes: lanes, length: Int(length * sr), delaySeconds: first, masterGain: masterGain,
                           delaySchedule: schedule, sweeps: sweeps, energyPunch: 0.35)
    }
}

/// Locks B's hits onto A's, the way a DJ nudges the platter until the two
/// grooves sit as one. Both beat grids put the beat where the kick peaks,
/// but kicks differ (a clicky one peaks early, a boomy 808 late), and what
/// overlaps in a stem swap is A's whole kit against B's hats and snares: a
/// constant 10–20 ms between them is heard as a smeared, flamming groove.
enum BeatAlign {
    /// A third of a sixteenth at 128 BPM: far enough to fix a grid that
    /// sits off a track's audible hits (Missing's is 37 ms out), not so far
    /// that it could lock onto the next subdivision.
    static let maxNudge = 0.04

    /// How far to delay B (negative: earlier) so its drum hits land on A's,
    /// and how well the two grooves sit together once they do, measured
    /// over the overlap `from…to` (master seconds).
    /// - Parameters:
    ///   - a, b: the drums as they play (A at its own tempo there, B
    ///     stretched to it), output frame 0 at master `aOffset`/`bOffset`.
    ///   - split: where the drums change hands (master seconds; nil:
    ///     half-way). Before it B's tops layer under A's kit, after it A's
    ///     may linger under B's, and each side is judged on its own.
    static func nudge(a: StemAudio, aOffset: Double, b: StemAudio, bOffset: Double,
                      from: Double, to: Double, split: Double? = nil) -> Result {
        let perSecond = AudioIO.sampleRate / Double(onsetHop)
        let pad = 2 * maxNudge
        let bFrom = from - bOffset - pad
        guard let ea = onsets(a, from: from - aOffset, to: to - aOffset),
              let eb = onsets(b, from: bFrom, to: to - bOffset + pad) else { return Result(nudge: 0, lock: 1) }
        return nudge(ea: ea, eb: eb, from: from, to: to, split: split, scale: perSecond, shift: -(bOffset + bFrom) * perSecond)
    }

    private final class SongAttacks: @unchecked Sendable {
        let lock = NSLock()
        var songs: [URL: [Float]?] = [:]
    }
    private static let songAttacks = SongAttacks()

    /// Each song's drum hits (`attacks(of:)`), measured once per song and
    /// app run, all cores at once.
    static func attacks(of songs: [TrackProcessor.Loaded]) -> [[Float]?] {
        var out = [[Float]?](repeating: nil, count: songs.count)
        out.withUnsafeMutableBufferPointer { out in
            let out = out
            DispatchQueue.concurrentPerform(iterations: songs.count) { i in
                let key = songs[i].directory
                songAttacks.lock.lock()
                let known = songAttacks.songs[key]
                songAttacks.lock.unlock()
                if let known { out[i] = known; return }
                let measured = songs[i].stems[.drums].flatMap(attacks(of:))
                songAttacks.lock.lock()
                songAttacks.songs[key] = .some(measured)
                songAttacks.lock.unlock()
                out[i] = measured
            }
        }
        return out
    }

    /// Every drum attack of a song (see `attacks`), frame k at `k ·
    /// onsetHop` samples of the stem; nil if it has none.
    static func attacks(of drums: StemAudio) -> [Float]? {
        var mono = [Float](repeating: 0, count: drums.count)
        var half: Float = 0.5
        vDSP_vasm(drums.left.pointer, 1, drums.right.pointer, 1, &half, &mono, 1, vDSP_Length(drums.count))
        return attacks(mono)
    }

    /// `nudge` before B has been rendered at A's tempo, from the two songs'
    /// own attacks: B's hits keep their shape when it's stretched and land
    /// where its time map puts them, so they can be placed without the
    /// audio. What ordering and planning go by; the builder still measures
    /// the rendition that plays.
    /// - Parameters:
    ///   - a, b: `attacks(of:)` of each song's drums.
    ///   - from, to, split: on A's own clock (seconds).
    ///   - bOffset: A's clock at which B's first frame plays.
    ///   - rate: B's rate through the blend.
    ///   - loop: A's beat loops from `from` on (seconds before `from` its
    ///     looped stretch starts, and how long that is): its hits there
    ///     are those of the loop, over and over.
    static func predicted(a: [Float], b: [Float], from: Double, to: Double, split: Double?, bOffset: Double,
                          rate: Double, loop: (back: Double, length: Double)? = nil) -> Result {
        let perSecond = AudioIO.sampleRate / Double(onsetHop)
        if let loop {
            let source = Int((from - loop.back) * perSecond), length = Int(loop.length * perSecond)
            let count = Int((to - from) * perSecond)
            guard source >= 0, length > 0, source + length <= a.count, Double(count) > perSecond else {
                return Result(nudge: 0, lock: 1)
            }
            let looped = (0..<count).map { a[source + $0 % length] }
            return nudge(ea: looped, eb: b, from: from, to: to, split: split, scale: rate * perSecond,
                         shift: -bOffset * rate * perSecond)
        }
        let first = max(0, Int(from * perSecond)), last = min(a.count, Int(to * perSecond))
        guard Double(last - first) > perSecond else { return Result(nudge: 0, lock: 1) }
        // B's own time at A's clock t is (t − bOffset) · rate.
        return nudge(ea: Array(a[first..<last]), eb: b, from: Double(first) / perSecond, to: to, split: split,
                     scale: rate * perSecond, shift: -bOffset * rate * perSecond)
    }

    /// `nudge` on the attacks themselves: `ea`'s frame 0 at master `from`,
    /// and master time t at frame `t · scale + shift` of `eb`.
    private static func nudge(ea: [Float], eb: [Float], from: Double, to: Double, split: Double?, scale: Double,
                              shift: Double) -> Result {
        let sr = AudioIO.sampleRate, hop = Double(onsetHop)
        func score(_ lag: Double, _ frames: Range<Int>) -> Double {
            var sum = 0.0
            for i in frames where ea[i] > 0 {
                let master = from + Double(i) * hop / sr
                let j = (master - lag) * scale + shift
                let k = Int(j)
                guard j >= 0, k + 1 < eb.count else { continue }
                let f = j - Double(k)
                sum += Double(ea[i]) * (Double(eb[k]) * (1 - f) + Double(eb[k + 1]) * f)
            }
            return sum
        }
        // Every two bars on their own: how well the two patterns' hits land
        // together at each lag. A real offset shows up the same in most
        // windows. Each half of the blend is judged on its own: before the
        // swap it's A's kit under B's tops, after it the other way round,
        // and grooves can sit differently.
        let window = max(1, Int((to - from) / 8 * sr / hop))
        let frame = hop / sr, reach = Int((maxNudge / frame).rounded())
        /// A window's score at every lag from -reach to reach frames, as a
        /// share of its best, and the lag (seconds) its hits land together
        /// at.
        typealias Curve = [Double]
        typealias Window = (curve: Curve, lag: Double)
        /// Where a curve peaks (seconds). Whole onset frames (a
        /// millisecond) first, then the peak's own shape through the best
        /// and its neighbours: hits are sharp, so it's a V (two lines of
        /// equal slope), not a parabola, which would pull the offset
        /// towards the nearest frame.
        func peak(_ scores: [Double]) -> Double {
            let k = scores.indices.max { scores[$0] < scores[$1] }!
            var lag = Double(k - reach)
            if k > 0, k < scores.count - 1 {
                let left = scores[k - 1], right = scores[k + 1]
                let fall = scores[k] - min(left, right)
                if fall > 0 { lag += 0.5 * (right - left) / fall }
            }
            return lag * frame
        }
        // Only a window whose hits line up clearly better at one lag than
        // at any other says anything about the groove. In a sparse intro (a
        // few hats, a lone snare against a full kit) several lags far
        // apart score about the same and the best one is noise: counted
        // as votes, such bars called beats that sit together perfectly
        // "won't lock" (measured: their best lag beat the one the full
        // bars lock at by 2–18 %). Nor is a best lag at the edge of the
        // search a peak: the hits meet somewhere past it, if at all.
        //
        // Two kits can also meet at two lags close together: the kicks at
        // one, the claps at another (one song's clap sits a little behind
        // its kick, the other's on it). Neither is the lag: at either, the
        // other pair flams. Where everything that scores nearly as well
        // as the best lies within 16 ms, the window's lag is the middle
        // of the best of that, where every pair of hits is within 8 ms:
        // under what's heard as a flam. (Such windows used to have no say, B stayed
        // where its grid put it, and the claps flammed by 19 ms.)
        func curves(_ frames: Range<Int>) -> [Window] {
            var out: [Window] = []
            for w in stride(from: frames.lowerBound, to: frames.upperBound - window + 1, by: window) {
                let f = w..<(w + window)
                guard ea[f].reduce(0, +) > 0 else { continue }
                let scores = (-reach...reach).map { score(Double($0) * frame, f) }
                let k = scores.indices.max { scores[$0] < scores[$1] }!
                let best = scores[k], mean = scores.reduce(0, +) / Double(scores.count)
                guard best > 0, best > 1.25 * mean, k > 0, k < scores.count - 1 else { continue }
                let curve = scores.map { $0 / best }
                // 12 ms: the far side of a hit's own width and of the
                // little a groove's bars differ among themselves.
                let strong = scores.indices.filter { scores[$0] >= 0.8 * best }
                if !strong.contains(where: { abs($0 - k) > 12 }) {
                    out.append((curve, peak(scores)))
                } else if let first = strong.first, let last = strong.last, last - first <= 16 {
                    // Between the lags that are all but as good as the
                    // best (a second pair of hits only four fifths as
                    // strong doesn't pull the lag off the first).
                    let top = scores.indices.filter { scores[$0] >= 0.9 * best }
                    out.append((curve, Double(top.first! + top.last! - 2 * reach) / 2 * frame))
                }
            }
            return out
        }
        /// A window sits at an offset if its hits land within 8 ms of it
        /// (a flam is heard from about 10).
        func sits(_ window: Window, at lag: Double) -> Bool { abs(window.lag - lag) <= 0.008 }
        /// The offset a clear majority of the windows sit at; nil if there
        /// are too few to say or they don't agree. Where they land
        /// together best taken as one (each counting the same), then the
        /// middle of those that sit there: bars at -1 and at 8 ms are all
        /// within 5 of 4, and 9 off each other's.
        func consensus(_ windows: [Window]) -> Double? {
            guard windows.count >= 2 else { return nil }
            var sum = [Double](repeating: 0, count: 2 * reach + 1)
            for w in windows { for k in sum.indices { sum[k] += w.curve[k] } }
            let common = peak(sum)
            let near = windows.map(\.lag).filter { abs($0 - common) <= 0.008 }
            if let low = near.min(), let high = near.max() {
                let lag = (low + high) / 2
                if 4 * windows.filter({ sits($0, at: lag) }).count >= 3 * windows.count { return lag }
            }
            // The windows can also sit in two groups a little apart (bars at
            // 14 and at 24 ms: the peak of them all is one group's, and the
            // other is 10 off it), all of them within 8 ms of the middle:
            // the most windows that fit a span of 16 ms, if that's a clear
            // majority, and the middle of that span.
            let lags = windows.map(\.lag).sorted()
            var best: (count: Int, lag: Double)?
            for (i, low) in lags.enumerated() {
                let group = lags[i...].prefix { $0 - low <= 0.016 }
                if group.count > best?.count ?? 0 { best = (group.count, (low + group.last!) / 2) }
            }
            guard let best, 4 * best.count >= 3 * windows.count else { return nil }
            return best.lag
        }
        let half = split.map { min(ea.count, max(0, Int((($0 - from) * sr / hop).rounded()))) } ?? ea.count / 2
        let first = curves(0..<half), second = curves(half..<ea.count)
        // One nudge moves all of B, and the two halves can each sit at their
        // own offset (B's intro hats against its main kit): their average
        // sits under neither, which called beats that lock clearly (26 ms
        // before the swap, 0 after) a flam throughout. Before the swap is
        // where both kits play for bars, so it decides; A's drums linger
        // after it only if they sit at the same nudge there.
        // A single window is too little to move B by: the two grids, each
        // fitted to its song's hits over the whole song, are better
        // evidence than two bars (one window's 31 ms put Safari 39 ms off
        // Good Feeling, whose grids met within 8).
        let all = first + second
        let nudge = consensus(first) ?? consensus(second) ?? 0
        // Before the swap it's A's kit under B's tops, after it the other
        // way round: each half can groove or not on its own.
        func lock(_ windows: [Window]) -> Double {
            windows.count < 2 ? 1 : Double(windows.filter { sits($0, at: nudge) }.count) / Double(windows.count)
        }
        // How much of the blend sits once nudged. Too few clear windows to
        // judge: the two beat grids (tracked, then nudged) are all there
        // is, and they agree by construction.
        return Result(nudge: abs(nudge) >= 0.003 ? nudge : 0, lock: all.count < 3 ? 1 : lock(all), lags: all.map(\.lag),
                      lockBefore: lock(first), lockAfter: lock(second), votesBefore: first.count, votesAfter: second.count)
    }

    struct Result {
        /// Seconds to delay B by.
        var nudge: Double
        /// 0…1: how much of the overlap the two drum parts sit together.
        var lock: Double
        /// The best lag of every window that clearly had one (seconds).
        var lags: [Double] = []
        /// The same for each half of the overlap.
        var lockBefore: Double = 1, lockAfter: Double = 1
        /// Windows before and after the swap that clearly had a lag.
        var votesBefore = 0, votesAfter = 0
        /// B's drums, layered under A's as the blend would play them,
        /// were heard to flam (see `SetBuilder`): they come in whole on
        /// the switch instead.
        var topsSplit = false
        /// The same of A's drums playing on under B's after the swap:
        /// they stop on it instead.
        var lingerSplit = false
        /// Two patterns that differ (a dancehall riddim over a straight
        /// beat) leave some windows without a clear lag, and those don't
        /// vote. Of the windows that do, a clear majority has to sit
        /// together: half the blend flamming is still a flam. B's tops
        /// layer under A's kit if the first half grooves.
        var grooves: Bool { lockBefore >= 0.75 && !topsSplit }
        /// A's drums play on under B's after the swap.
        var groovesAfter: Bool { grooves && lockAfter >= 0.75 && !lingerSplit }
        /// For a lock predicted from the songs' own hits rather than
        /// measured on the rendition: by a clear margin, since the rendition
        /// can still smear the soft hits a bare majority rests on. And on
        /// evidence: windows that show it before the swap, or, where B's
        /// tops are too sparse there to show anything (and so to flam),
        /// after it, where both full kits prove the two grids sit as one.
        /// With neither, the lock is only assumed.
        var clearlyGrooves: Bool {
            votesBefore >= 2 ? lockBefore > BeatAlign.clearMargin : votesAfter >= 2 && lockAfter > BeatAlign.clearMargin
        }
    }

    /// The share of windows a lock predicted from the songs' own hits needs
    /// (see `Result.clearlyGrooves`; passable-render --clear-margin).
    nonisolated(unsafe) static var clearMargin = 0.8

    /// Samples per onset frame: a millisecond. The tempo detector's 10 ms
    /// frames smear where a hit lands inside them, so a steady 8 ms flam
    /// read as 0 or 10 by turns: never fixed, and taken for no groove.
    static let onsetHop = 44

    /// Attacks above 150 Hz (the hats, snares and the kick's click, which
    /// is where a flam is heard; the kick's body is never doubled): the
    /// rise of the level, log-compressed so soft hits count, over two
    /// milliseconds, local mean removed, every millisecond of a stretch of
    /// the stem, or nil if it's all but silent.
    private static func onsets(_ stem: StemAudio, from: Double, to: Double) -> [Float]? {
        let sr = AudioIO.sampleRate
        // Frame 0 is `from` even where that's before the file starts.
        let start = Int(from * sr), end = min(stem.count, Int(to * sr))
        guard end - max(0, start) > Int(sr) else { return nil }
        var mono = [Float](repeating: 0, count: end - start)
        for i in max(0, -start)..<mono.count {
            mono[i] = 0.5 * (stem.left.pointer[start + i] + stem.right.pointer[start + i])
        }
        return attacks(mono)
    }

    /// How far apart the hits of two drum parts land where both play (seconds
    /// B is late by, one value per stretch of `window` seconds in which
    /// the two clearly hit together at some lag), from what's heard: the
    /// two parts rendered as the mix plays them, frame 0 of each at the
    /// same moment. Anything past about 10 ms is heard as a flam.
    static func heardLags(a: [Float], b: [Float], window seconds: Double) -> [Double] {
        guard let ea = attacks(a), let eb = attacks(b) else { return [] }
        let fps = AudioIO.sampleRate / Double(onsetHop), reach = 40
        let window = Int(seconds * fps)
        guard window > 4 * reach else { return [] }
        var out: [Double] = []
        var w = 0
        while w + window <= min(ea.count, eb.count) {
            defer { w += window }
            let ra = Array(ea[w..<(w + window)]), rb = Array(eb[w..<(w + window)])
            let sa = ra.reduce(0, +), sb = rb.reduce(0, +)
            // Both kits really there, not one side's bleed or echo.
            guard sa > 0, sb > 0, min(sa, sb) / max(sa, sb) > 0.2 else { continue }
            let scores = (-reach...reach).map { lag -> Float in
                var dot: Float = 0
                for i in reach..<(window - reach) { dot += ra[i] * rb[i + lag] }
                return dot
            }
            let k = scores.indices.max { scores[$0] < scores[$1] }!
            let mean = scores.reduce(0, +) / Float(scores.count)
            // Playing at the same time and hitting together near some lag
            // (normalised correlation): a window with A's drums in one half
            // and B's in the other (a hard swap) has nothing that could
            // flam, and without a clear common lag it's two patterns, not
            // a flam.
            let norm = (ra.reduce(0) { $0 + $1 * $1 } * rb.reduce(0) { $0 + $1 * $1 }).squareRoot()
            guard norm > 0, scores[k] / norm > 0.2, scores[k] > 1.25 * mean else { continue }
            var lag = Double(k - reach)
            if k > 0, k < scores.count - 1 {
                let fall = scores[k] - min(scores[k - 1], scores[k + 1])
                if fall > 0 { lag += Double(0.5 * (scores[k + 1] - scores[k - 1]) / fall) }
            }
            out.append(lag / fps)
        }
        return out
    }

    /// The flam typical of those lags (seconds): in some windows the two
    /// patterns simply differ and meet anywhere.
    static func flam(_ lags: [Double]) -> Double {
        lags.isEmpty ? 0 : lags.map(abs).sorted()[lags.count / 2]
    }

    /// Whether two kits heard together flam: typically more than 10 ms
    /// apart, or clearly apart (20 ms) for two bars anywhere. (Two bars of
    /// a 28 ms flam between two that sit are still heard: the median
    /// called that pair locked.)
    static func flams(_ lags: [Double]) -> Bool {
        !lags.isEmpty && (flam(lags) > 0.010 || lags.contains { abs($0) > 0.020 })
    }

    /// Whether sequential lag windows show a monotonic tempo drift exceeding
    /// 15 ms across the overlap (a slight grid BPM inaccuracy): when they do,
    /// A's drums shouldn't linger past the swap.
    static func drifts(_ lags: [Double]) -> Bool {
        guard lags.count >= 3 else { return false }
        let n = Double(lags.count)
        let meanX = (n - 1) / 2
        let meanY = lags.reduce(0, +) / n
        var num = 0.0, den = 0.0
        for (i, y) in lags.enumerated() {
            let dx = Double(i) - meanX
            num += dx * (y - meanY)
            den += dx * dx
        }
        guard den > 0 else { return false }
        let span = abs(num / den) * (n - 1)
        return span > 0.015
    }

    /// Detects swing/triplet vs straight-16th groove clashes when two drum kits
    /// have aligned downbeats/backbeats: folds attacks into 24 subdivisions per
    /// beat (bins 6, 12, 18 = straight 16ths; bins 4, 8, 16, 20 = triplets/swing).
    /// Returns true if one kit is strongly straight and the other strongly swung.
    static func subdivisionClash(a: [Float], b: [Float], beatSeconds: Double) -> Bool {
        guard beatSeconds > 0.2, let ea = attacks(a), let eb = attacks(b) else { return false }
        let fps = AudioIO.sampleRate / Double(onsetHop)
        let beatFrames = beatSeconds * fps
        func swingRatio(_ e: [Float]) -> Double? {
            var bins = [Double](repeating: 0, count: 24)
            var total = 0.0
            for (i, v) in e.enumerated() where v > 0 {
                let phase = (Double(i) / beatFrames).truncatingRemainder(dividingBy: 1)
                let b = Int((phase * 24).rounded()) % 24
                bins[b] += Double(v)
                total += Double(v)
            }
            guard total > 0 else { return nil }
            // Offbeat straight 8ths/16ths (6, 12, 18) vs triplet/swung offbeats (4, 8, 16, 20).
            let straight = bins[6] + bins[12] + bins[18] + bins[5] + bins[7] + bins[11] + bins[13] + bins[17] + bins[19]
            let swung = bins[4] + bins[8] + bins[16] + bins[20]
            let offbeats = straight + swung
            // Only judge when offbeat subdivisions carry meaningful kit activity.
            guard offbeats > 0.15 * total else { return nil }
            return swung / offbeats
        }
        guard let ra = swingRatio(ea), let rb = swingRatio(eb) else { return false }
        return (ra < 0.25 && rb > 0.65) || (rb < 0.25 && ra > 0.65)
    }

    /// `onsets` of mono audio, frame 0 at its first sample.
    static func attacks(_ input: [Float]) -> [Float]? {
        let sr = AudioIO.sampleRate
        var mono = input, twin = input
        var hp = Biquad()
        hp.set(.highPass(frequency: 150, q: 0.707), sampleRate: sr)
        mono.withUnsafeMutableBufferPointer { m in
            twin.withUnsafeMutableBufferPointer { t in hp.process(m.baseAddress!, t.baseAddress!, count: m.count) }
        }
        let bins = mono.count / onsetHop
        guard bins > 4 else { return nil }
        var level = [Float](repeating: 0, count: bins)
        mono.withUnsafeBufferPointer { m in
            for i in 0..<bins {
                var e: Float = 0
                vDSP_svesq(m.baseAddress! + i * onsetHop, 1, &e, vDSP_Length(onsetHop))
                level[i] = log1p(100 * (e / Float(onsetHop)).squareRoot())
            }
        }
        let rise = (0..<bins).map { i in i < 2 ? 0 : max(0, level[i] - level[i - 2]) }
        guard rise.contains(where: { $0 > 0 }) else { return nil }
        // Minus the mean over ±100 ms: only what stands out is a hit.
        var prefix = [Float](repeating: 0, count: bins + 1)
        for i in 0..<bins { prefix[i + 1] = prefix[i] + rise[i] }
        let w = 100
        return (0..<bins).map { i in
            let lo = max(0, i - w), hi = min(bins, i + w + 1)
            return max(0, rise[i] - (prefix[hi] - prefix[lo]) / Float(hi - lo))
        }
    }
}

/// What the notes that will really play together say, rather than the
/// songs' overall keys: a key estimate can be off, and a song's key isn't
/// every section's.
enum Harmony {
    /// Pitch-class energy (strongest = 1) of `stems` summed, from master
    /// `from` to `to`, each stem's frame 0 at master `offset`; nil if it's
    /// all but silent there.
    static func chroma(_ stems: [StemAudio], offset: Double, from: Double, to: Double) -> [Float]? {
        let sr = AudioIO.sampleRate
        let count = stems.map(\.count).min() ?? 0
        let start = max(0, Int((from - offset) * sr)), end = min(count, Int((to - offset) * sr))
        guard end - start > Int(sr) else { return nil }
        var mono = [Float](repeating: 0, count: end - start)
        for stem in stems {
            for channel in [stem.left, stem.right] {
                vDSP_vadd(mono, 1, channel.pointer + start, 1, &mono, 1, vDSP_Length(mono.count))
            }
        }
        var rms: Float = 0
        vDSP_rmsqv(mono, 1, &rms, vDSP_Length(mono.count))
        // `mono` is left plus right: half of it is the level per channel.
        guard 20 * log10(max(rms / 2, 1e-9)) > heardFloor else { return nil }
        return KeyDetector.computeChroma(samples: mono, sampleRate: sr).map(Float.init)
    }

    /// A part under this level (dB, per channel) has no notes to speak of:
    /// what's left of a melody in a drums-only intro is separation bleed,
    /// and its pitch classes are noise. Compared note for note it would
    /// count as much as the other song's full melody.
    static let heardFloor: Float = -50

    /// The two sit together: B's notes lie in A's scale (the diatonic
    /// scale A's notes fit best) about as well as in the scale that suits B
    /// best. A different chord of the same scale fits; notes a semitone or
    /// a tritone off don't.
    /// - Parameter tolerance: the most the two may `clash`.
    static func fits(_ a: [Float], _ b: [Float], tolerance: Float = fitTolerance) -> Bool {
        clash(a, b) <= tolerance
    }

    /// How much less the two together sit in one diatonic scale than each
    /// does on its own (0: they share one; whole scales a fifth apart
    /// ≈ 0.07, a whole tone ≈ 0.13, a tritone or semitone ≈ 0.3; real
    /// stretches of music use fewer notes and come out lower, see
    /// `clashTolerance`). Heard as one sound, which is what a blend is,
    /// rather than B measured against A's best guess of a scale (which let
    /// almost anything through).
    static func clash(_ a: [Float], _ b: [Float]) -> Float {
        let major = [0, 2, 4, 5, 7, 9, 11]
        func best(_ x: [Float]) -> Float {
            let total = max(1e-6, x.reduce(0, +))
            return (0..<12).map { tonic in major.reduce(0) { $0 + x[($1 + tonic) % 12] } }.max()! / total
        }
        let sa = max(1e-6, a.reduce(0, +)), sb = max(1e-6, b.reduce(0, +))
        let both = zip(a, b).map { $0 / sa + $1 / sb }
        return min(best(a), best(b)) - best(both)
    }

    /// How rough the two sound together, note against note: how much of
    /// A's notes and B's (each as a share of its own) lie a semitone
    /// apart, or a tritone (counted for half), whatever scale either is
    /// in. `clash` asks whether the two share a scale, which a song in no
    /// plain major or minor (a Phrygian riff, a blues) answers wrongly,
    /// and which two songs a semitone apart can pass on a stretch that
    /// uses few notes.
    ///
    /// Measured on 80 songs (HarmonyProbe): eight bars of one song's melody
    /// and bass line against eight of another's melody, moved into its
    /// key and then by 0 to 11 semitones. Same key: the middle one reads
    /// 0.175, nine in ten under 0.20. A semitone or a tritone off: the
    /// middle one 0.24, nine in ten over 0.21. At `roughTolerance`, 3 % of
    /// each are on the wrong side; `clash` at its own best threshold
    /// misses 11 % of those clashes, and at the tolerance a blend of
    /// neighbouring keys is given, about a third.
    static func roughness(_ a: [Float], _ b: [Float]) -> Float {
        let sa = max(1e-6, a.reduce(0, +)), sb = max(1e-6, b.reduce(0, +))
        var rough: Float = 0
        for p in 0..<12 {
            let x = a[p] / sa
            rough += x * (b[(p + 1) % 12] + b[(p + 11) % 12]) / sb + 0.5 * x * b[(p + 6) % 12] / sb
        }
        return rough
    }

    /// Pitch classes moved up by `semitones`.
    static func transposed(_ chroma: [Float], by semitones: Int) -> [Float] {
        (0..<12).map { chroma[(($0 - semitones) % 12 + 12) % 12] }
    }

    /// `clash` of what two sets of stems play from master `from` to `to`;
    /// nil unless both have notes there.
    static func clash(_ a: [StemAudio], aOffset: Double, _ b: [StemAudio], bOffset: Double, from: Double,
                      to: Double) -> Float? {
        guard let ca = chroma(a, offset: aOffset, from: from, to: to),
              let cb = chroma(b, offset: bOffset, from: from, to: to) else { return nil }
        return clash(ca, cb)
    }

    /// `fits`, when both sides have notes to compare; nothing to clash
    /// with counts as fitting.
    static func fits(_ a: [StemAudio], aOffset: Double, _ b: [StemAudio], bOffset: Double, from: Double, to: Double,
                     tolerance: Float = fitTolerance) -> Bool {
        clash(a, aOffset: aOffset, b, bOffset: bOffset, from: from, to: to).map { $0 <= tolerance } ?? true
    }

    /// Where the songs' keys sit together (the same scale or a fifth
    /// apart), only a clear clash heard in the notes that overlap breaks up
    /// a blend; where they don't, the notes have to show clearly that this
    /// stretch fits all the same.
    /// Measured on songs with published keys, stretches of 4 to 16 s of one
    /// song's melody and bass line against another's melody: in fitting
    /// keys 9 in 10 stay under 0.02; three fifths or more apart the middle
    /// one is at 0.07, and 1 in 10 under -0.03 (two bars on notes both keys
    /// share). With these two, no fitting stretch was called a clash and
    /// about 4 in 5 of the clashing ones were (1 in 25 before).
    static let clashTolerance: Float = 0.07
    static let keysClashTolerance: Float = 0.01
    /// How badly the notes of a stretch may `clash` before two songs in
    /// these keys swap melodies there instead of layering them. Three
    /// fifths or more apart, the keys are believed whatever the stretch
    /// reads: a stretch of two such songs reads as fitting 1 time in 5 (a
    /// bar or two on notes both keys share), far more often than both keys
    /// are misread, and the next bar brings the notes they don't share.
    static func tolerance(_ a: MusicalKey, _ b: MusicalKey) -> Float {
        let d = abs(a.camelotNumber - b.camelotNumber)
        switch min(d, 12 - d) {
        case 0, 1: return clashTolerance
        case 2: return keysClashTolerance
        default: return -.infinity
        }
    }

    /// Past this `roughness`, two songs' notes grate: their melodies swap
    /// rather than layer, whatever their keys were read as.
    static let roughTolerance: Float = 0.206

    /// `roughness` of what two sets of stems play from master `from` to
    /// `to`; nil unless both have notes there.
    static func roughness(_ a: [StemAudio], aOffset: Double, _ b: [StemAudio], bOffset: Double, from: Double,
                          to: Double) -> Float? {
        guard let ca = chroma(a, offset: aOffset, from: from, to: to),
              let cb = chroma(b, offset: bOffset, from: from, to: to) else { return nil }
        return roughness(ca, cb)
    }

    /// A voice over the other song's chords (a mashup, an a cappella) has
    /// to sit in them, not merely avoid a clear clash.
    static let fitTolerance: Float = 0.04
    /// B is pitched only where its notes clash worse than this (see
    /// `PairPlan.make`): a song off its own key is noticed, so layering is
    /// given up long before that.
    static let shiftTolerance: Float = 0.10
}

extension BeatAlign {
    /// Which beat (0…3) of the bars before `barStart + 4 beats` carries the
    /// snare: the one whose hits have the most bite (high-frequency energy
    /// in their first 60 ms), over the last two bars.
    static func snareBeat(_ drums: StemAudio, offset: Double, barStart: Double, beat: Double) -> Int? {
        let sr = AudioIO.sampleRate, n = Int(0.06 * sr)
        var bite = [Float](repeating: 0, count: 4)
        for bar in [-1.0, 0.0] {
            for k in 0..<4 {
                let i = Int((barStart + (bar * 4 + Double(k)) * beat - offset) * sr)
                guard i >= 0, i + n < drums.count else { return nil }
                for j in max(1, i)..<(i + n) {
                    let d = (drums.left.pointer[j] - drums.left.pointer[j - 1]) + (drums.right.pointer[j] - drums.right.pointer[j - 1])
                    bite[k] += d * d
                }
            }
        }
        guard let best = bite.indices.max(by: { bite[$0] < bite[$1] }), bite[best] > 0 else { return nil }
        return best
    }
}

/// Where vocal lines start and stop, to the sixteenth. A DJ lets the new
/// vocal in on the breath before its next line and takes the old one out on
/// the breath after its last, never mid-word; bars are too coarse for that,
/// and so are beats: a line that ends on the "and" of four and the next
/// that starts on the one leave no beat of the grid silent, and a voice was
/// then faded out through the sentence it was singing.
enum VocalPhrasing {
    /// What a voice is cut on.
    enum Cut: String {
        /// A breath between two lines: half a beat or more of silence.
        case line
        /// A gap between two words, a sixteenth long: the sentence isn't
        /// over, but no word is cut in two (and taken out here, its last
        /// word rings on in the echo).
        case word
        /// A breath inside a sentence (for a voice let in, inside a part):
        /// silent, but what's sung goes on across it ("I gotta get my body
        /// | moving"), so the words are cut short all the same.
        case mid
        /// Between two words by the lyrics, but the voice isn't down there
        /// at all (`sungThrough`): it's heard cut through what's sung.
        case through
    }

    /// Sixteenths to a bar.
    static let slots = 16

    /// Where to cut a voice in or out, as near to its target as the voice
    /// allows, in sixteenths from the target (slot k runs from k to k + 1).
    /// Taken out, the cut has to fall in a silent sixteenth; let in, the
    /// sixteenth before it has to be silent (whatever is sung from there on
    /// starts there). A voice that never falls silent (long notes, a
    /// reverb that fills the gaps) still has words: where a sixteenth is
    /// 10 dB under the one before, a word has died away, and where it is
    /// 10 dB over it, one starts. The target is where the voice's part ends
    /// or begins (a phrase boundary of its song, as placement chose it), so
    /// the cut stays with it: a gap between words right there beats a
    /// breath a beat away, which is a line into the next part, or one short
    /// of this one's end. Dense vocals (backing voices, a long reverb)
    /// leave few real breaths anyway. nil: it sings straight through
    /// `from...through`.
    /// - Parameter level: the voice's level (dB) over sixteenth k.
    /// - Parameter reference: the level it sings at.
    /// - Parameter turns: whether a clause of the lyrics ends at sixteenth
    ///   k (see `TrackStructure.clauseEnd`): between two sentences is a
    ///   line's end whether or not the voice breathes there, which a
    ///   rapper, or a chorus over its own backing voices, doesn't.
    /// - Parameter inside: whether a sentence of the lyrics is being sung
    ///   through sixteenth k (see `TrackStructure.midSentence`): a breath
    ///   there is a pause in the middle of it, cut only where nothing
    ///   clean is in reach.
    /// Let in, `turns` is where a part of the voice starts and `inside`
    /// the middle of one (see `TrackStructure.partStart`): a voice comes in
    /// on a part's start wherever one is in reach, never on a line in the
    /// middle of a verse because it's nearer.
    /// - Parameter sung: whether a word is being sung at the start of
    ///   sixteenth k, by the recogniser's word times (see
    ///   `TrackStructure.inWord`): never cut there, unless the voice is
    ///   silent anyway (it stretches a word over the pause after it).
    /// - Parameter between: whether a word starts or ends right there (see
    ///   `TrackStructure.wordEdge`): a gap between two words as heard,
    ///   where the voice may be cut though the stem never falls quiet in
    ///   it (a rapper's, a reverb's).
    /// - Parameter breaths: where the voice breathes (see
    ///   `TrackStructure.breaths`), in sixteenths from the target: a line's
    ///   edge by the lyrics is put on the longest near it, to the
    ///   millisecond (`at`, in sixteenths from the target).
    static func cut(opening: Bool, from: Int, through: Int, reference: Float, turns: ((Int) -> Bool)? = nil,
                    inside: ((Int) -> Bool)? = nil, sung: ((Int) -> Bool)? = nil, between: ((Int) -> Bool)? = nil,
                    breaths: [ClosedRange<Double>] = [], breathsOpen: Bool = false, quietBelow: Float = quietBelow,
                    level: (Int) -> Float) -> (slot: Int, kind: Cut, at: Double?)? {
        guard from <= through else { return nil }
        let song = reference
        let reference = local(reference, from: from, through: through, level: level)
        func silent(_ k: Int) -> Bool { level(k) < reference - quietBelow }
        /// Where the voice itself stops (taken out) or starts (let in) at
        /// sixteenth k, as the audio has it: a silent sixteenth, or one
        /// 10 dB down from the last (up to the next).
        func edge(_ k: Int) -> Bool {
            silent(opening ? k - 1 : k) || (opening ? level(k) - level(k - 1) >= 10 : level(k - 1) - level(k) >= 10)
        }
        // A line's edge by the lyrics is where the voice breathes near it:
        // the recogniser's times scatter about ±125 ms and now and then a
        // beat or more, and its words then run through the breath. The
        // longest breath within `turnReach` of it (a line's end is the
        // voice's longest pause around it), or, with none there, the
        // longest within three sixteenths, or a rest of a sixteenth or more
        // within `breathReach`. Let in, the line starts as the breath ends;
        // taken out, it ends as the breath begins. The lyrics' own spot,
        // sung through, is then the middle of a phrase.
        // (Left on the lyrics', Umbrella's voice came in mid-phrase half a
        // second before the breath its line starts after, and Chabos'
        // rapper was cut mid-flow half a beat before he breathed.)
        // Without breaths (songs measured before them): a rest of
        // `restLeast` silent sixteenths within `restReach` of a line's
        // edge that's sung straight through.
        var movedAt: [Int: Double] = [:], displaced = Set<Int>()
        if let turns {
            let reach = breaths.isEmpty ? turnReach + restReach : breathReach
            for t in ((from - reach)...(through + reach)) where turns(t) {
                // (nil: no breath near; .some(nil): one, out of the window.)
                let edgeAt: Double??
                if !breaths.isEmpty {
                    // (Within `turnReach` first, where the recogniser
                    // usually is: reached past, a pause inside the
                    // sentence a beat back, longer than the breath at its
                    // end, took its last words: 4 of 58 voices on a
                    // 59-song set were cut mid-sentence, against 1.)
                    let line = Double(t)
                    let near = breaths.map { b in (b, max(0, b.lowerBound - line, line - b.upperBound)) }
                    let tier = near.filter { $0.1 <= Double(turnReach) }
                    // (Further, only a rest of a sixteenth or more: the
                    // gaps between words are shorter, and one a beat off
                    // a sentence's end, taken for its breath, cut it.)
                    edgeAt = (tier.isEmpty ? near.filter { $0.1 <= (($0.0.upperBound - $0.0.lowerBound) >= 1 ? Double(breathReach) : 3) } : tier)
                        .max { $0.0.upperBound - $0.0.lowerBound < $1.0.upperBound - $1.0.lowerBound }
                        // (Anywhere in it is clean: as near its edge as the
                        // window allows. A rest that began before the window
                        // was passed over for a cut through the next line.)
                        .map { b -> Double? in
                            let e = opening ? min(b.0.upperBound, Double(through)) : max(b.0.lowerBound, Double(from))
                            // (In the window too: a rest that ended before
                            // it opened a voice on the word after it.)
                            return b.0.contains(e) && e >= Double(from) && e <= Double(through) ? e : nil
                        }
                } else {
                    guard !(-turnReach...turnReach).contains(where: { edge(t + $0) }) else { continue }
                    let span = turnReach + restReach + 8
                    var rests: [ClosedRange<Int>] = []
                    for k in ((t - span)...(t + span)).filter(silent) {
                        if let last = rests.last, last.upperBound == k - 1 { rests[rests.count - 1] = last.lowerBound...k } else { rests.append(k...k) }
                    }
                    let near: [(rest: ClosedRange<Int>, distance: Int)] = rests.filter { $0.count >= restLeast }
                        .map { r in (r, max(0, r.lowerBound - t, t - r.upperBound)) }
                        .filter { $0.distance <= restReach }
                    let rest: Double? = near.min { $0.distance < $1.distance }
                        .map { Double(opening ? $0.rest.upperBound + 1 : $0.rest.lowerBound) }
                    // (One out of the window is checked below, as ever.)
                    if let rest { edgeAt = Optional<Double>.some(rest) } else { edgeAt = nil }
                }
                // (A breath there that's out of reach still says where the
                // line's edge is: the lyrics' spot, sung through, is no
                // edge. Left as one, a voice opened on a word's tail a
                // breath before its line.)
                guard case var e?? = edgeAt else {
                    if case .some(.none) = edgeAt { displaced.insert(t) }
                    continue
                }
                // Let in: where a short fragment of the voice, clearly under
                // what follows, comes before another breath (an ad-lib, a
                // breathy "yeah", a backing voice's tail), the line starts
                // after that breath: a voice let in on the fragment is heard
                // as a scrap before its line. (Roadrunner's opened on 160 ms
                // of mumble, 4 dB under the line that came 275 ms later.)
                if opening { e = pastFragments(e, breaths: breaths, through: Double(through)) { span($0, $1, level: level) } }
                // (The sixteenth a cut there is told by: let in, the one
                // whose start it's in reach of; taken out, the one it's in.)
                let k = opening ? Int(e.rounded(.up)) : Int(e.rounded(.down))
                guard k >= from, k <= through else { continue }
                if movedAt[k] == nil || abs(e - Double(t)) < abs(movedAt[k]! - Double(t)) { movedAt[k] = e }
                if k != t { displaced.insert(t) }
            }
        }
        let moved = Set(movedAt.keys)
        func turnAt(_ k: Int) -> Bool { moved.contains(k) || (turns?(k) == true && !displaced.contains(k)) }
        /// A line's end (start) by the lyrics within `turnReach` of k: the
        /// recogniser's times are near, not exact, so the line's edge is
        /// where the voice stops (starts) there.
        func nearTurn(_ k: Int) -> Bool { (-turnReach...turnReach).contains { turnAt(k + $0) } }
        var best: (slot: Int, kind: Cut, cost: Double, within: Bool, at: Double?)?, clean: (slot: Int, kind: Cut, cost: Double, within: Bool, at: Double?)?
        var breathy: (slot: Int, kind: Cut, cost: Double, within: Bool, at: Double?)?
        for k in from...through {
            let gap = opening ? k - 1 : k
            var kind: Cut?, extra = 0.0
            let turn = turnAt(k)
            let near = nearTurn(k)
            if let e = movedAt[k] {
                // On the breath that is the line's edge.
                let cost = 2 * abs(e) / Double(slots) + ((opening ? k < 0 : k > 0) ? 0.1 : 0)
                if cost < best?.cost ?? .infinity { best = (k, .line, cost, false, e) }
                if cost < clean?.cost ?? .infinity { clean = (k, .line, cost, false, e) }
                continue
            }
            // (Through a word, as heard: never. Unless the voice has
            // really stopped there, `wordSilence` under what it sings at:
            // in a dense verse a dip of 15 dB is a consonant, not a gap.
            // Nor where the voice stops or starts by the audio next to a
            // line's edge by the lyrics: that is the edge, and the word
            // the recogniser had running through it is its timing off by
            // a sixteenth. Vetoed, a voice opened on the lyrics' line
            // start, a sixteenth early, with the last word before it.)
            // (Second pass, where nothing but a cut through what's sung
            // was found: a breath the breath map has there, the voice
            // really silent in it, is a gap whatever the recogniser's
            // word times run through.)
            let breath = breathsOpen && silent(gap) ? breaths.first { b in
                min(b.upperBound, Double(gap + 1)) - max(b.lowerBound, Double(gap)) >= 0.5
            } : nil
            if breath == nil, sung?(k) == true, level(gap) >= min(reference, song) - wordSilence, !(near && edge(k)) { continue }
            if silent(gap) {
                kind = silent(gap - 1) || silent(gap + 1) || near ? .line : .word
            } else if opening ? level(k) - level(k - 1) >= 10 : level(k - 1) - level(k) >= 10 {
                let quietSide = level(gap) < reference - 12
                (kind, extra) = near && quietSide ? (.line, 0.1) : (.word, 0.25)
            } else if turn {
                // (A breath, where there is one as near, is still the
                // cleaner cut. Where the voice stops or starts a sixteenth
                // or two off it, that is where the line really ends or
                // begins: cut here, through sound, it takes the last word's
                // tail with it, or opens on it. At 0.2 a voice let in on
                // the lyrics' line start beat the audio's a sixteenth on:
                // 15 of 59 cuts on a 60-song set fell 80 to 140 ms short
                // of the gap they were meant for.)
                // (Sung at full through it, the voice not down at all
                // there: cut, it's heard cut whatever the words say, so
                // it's told and priced as a cut between words, here and in
                // placement, which then looks for a spot where the singer
                // does pause. Told as a line, Chabos' rapper was taken out
                // mid-flow, rapping straight on into his next line.)
                let audible = (-turnReach...turnReach).contains { $0 != 0 && edge(k + $0) }
                let full = level(gap) > reference - sungThrough
                (kind, extra) = audible ? (.line, 1.5) : full ? (.word, 0) : (.line, 0.2)
            } else if between?(k) == true {
                kind = .word
            }
            guard var kind else { continue }
            // (Between words with the voice not down at all there: a cut
            // through what's sung, taken only where nothing cleaner is
            // within half a bar, and told as what it is. Told as a gap
            // between words, placement priced it a third of no cut at all,
            // and ten of 58 voices on a 59-song set were cut at full
            // level.)
            if kind == .word, !silent(gap), level(gap) > reference - sungThrough {
                kind = .through
                extra += 2 * throughCost
            }
            // (By more than a bar's distance: a line that ends anywhere in
            // the window beats a cut through a sentence right on target.)
            // (Next to a line's edge only where the voice stops or starts
            // there: between two words of a sentence near its end is
            // still inside it.)
            // (Nor is the lyrics' edge where the voice sings straight on to
            // a rest: that's the middle of its phrase.)
            let within = !(turn || (near && edge(k))) && (inside?(k) == true || displaced.contains(k))
            if within { extra += 4.4 }
            // Taken out late, it sings over the song that has taken over;
            // let in early, over the one that hasn't left.
            let wrongSide = opening ? k < 0 : k > 0
            // (Between two words of a line costs half a bar of waiting: a
            // DJ lets a singer in on the start of a line and out on its end
            // a beat or two off the bar rather than mid-sentence on it. At
            // an eighth of a bar, as this was, a gap between words on the
            // bar beat a line starting half a beat later: 14 of 57 voices
            // came in mid-line on a 58-song set.)
            let cost = 2 * Double(abs(k)) / Double(slots) + (kind == .word || kind == .through ? wordCost : 0) + extra / 2 + (wrongSide ? 0.1 : 0)
            let at = breath.map { opening ? $0.upperBound : $0.lowerBound }
            if at != nil, cost < breathy?.cost ?? .infinity { breathy = (k, kind, cost, within, at) }
            if cost < best?.cost ?? .infinity { best = (k, kind, cost, within, at) }
            if !within, cost < clean?.cost ?? .infinity { clean = (k, kind, cost, within, at) }
        }
        // Cut through what's sung at full: a breath of the song's instead,
        // where there is one in the window (for both outgoing and incoming
        // vocals — Whisper's word spans can stretch over a real breath on B too).
        if !breathsOpen, !breaths.isEmpty, (clean ?? best)?.kind == .through,
           let open = cut(opening: opening, from: from, through: through, reference: song, turns: turns, inside: inside,
                          sung: sung, between: between, breaths: breaths, breathsOpen: true, quietBelow: quietBelow, level: level),
           open.kind != .through {
            return open
        }
        // A breath inside a sentence (a part, for a voice let in) is no
        // line's end: it's priced and told as what it is. (Told as a
        // line, placement took it for free: 10 of 57 voices on a 58-song
        // set were taken out on a breath mid-sentence.)
        // (The second pass: the breath, even inside a sentence, over a
        // word cut at full.)
        if breathsOpen { return breathy.map { ($0.slot, $0.within ? .mid : $0.kind, $0.at) } }
        return (clean ?? best).map { ($0.slot, $0.within ? .mid : $0.kind, $0.at) }
    }

    /// The level a voice sings at around a cut: its loud sixteenths (90th
    /// percentile) from two bars before the window to two bars after,
    /// within 12 dB under the song's `reference` and 6 over. Against the
    /// song's alone, a verse sung softly under a loud chorus read its quiet
    /// words as silence (cut through), and a dense chorus never breathed.
    static func local(_ reference: Float, from: Int, through: Int, level: (Int) -> Float) -> Float {
        var sung = ((from - 2 * slots)...(through + 2 * slots)).map(level).filter { $0 > reference - 40 }
        guard sung.count >= slots / 2 else { return reference }
        return min(reference + 6, max(reference - 12, Percentile.select(&sung, rank: (sung.count - 1) * 9 / 10)))
    }

    /// What a cut between two words of a line costs against one between
    /// lines, in `cut`'s units (2 a bar away from the target).
    static let wordCost = 1.0

    /// Sixteenths a line's edge by the lyrics is trusted to: the voice
    /// stopping or starting this near it is that edge. (The recogniser's
    /// word times scatter about ±125 ms around the stem's own rises and
    /// falls on a 60-song set, with no lean either way.)
    static let turnReach = 2

    /// Sixteenths of rest, and how far (sixteenths) from a line's edge by
    /// the lyrics that's sung straight through, that make the rest the
    /// line's edge instead (see `cut`): half a beat's breath, within a beat.
    static let restLeast = 2, restReach = 4

    /// Sixteenths from a line's edge by the lyrics a breath may be for it
    /// to be put on (see `cut`): a beat and a half.
    static let breathReach = 6

    /// A fragment of a voice before its line (see `cut`): sixteenths long
    /// at the most, and dB under the line at the least.
    static let fragmentMost = 2.0
    static let fragmentUnder: Float = 3

    /// Where a voice let in at `e` (sixteenths from the target) really
    /// starts its line: past any fragment before it (see `cut`), up to
    /// `through`.
    /// - Parameter span: the voice's level (dB, mean power) from one
    ///   moment to another, in sixteenths from the target.
    static func pastFragments(_ e: Double, breaths: [ClosedRange<Double>], through: Double,
                              span: (Double, Double) -> Float) -> Double {
        var e = e
        while let next = breaths.first(where: { $0.lowerBound > e && $0.lowerBound - e <= fragmentMost }), next.upperBound <= through {
            // (The fragment against the line's first sixteenth.)
            guard span(e, next.lowerBound) <= span(next.upperBound, next.upperBound + 1) - fragmentUnder else { break }
            e = next.upperBound
        }
        return e
    }

    /// `span` from per-sixteenth levels: the mean power of the sixteenths
    /// the moments touch.
    static func span(_ a: Double, _ b: Double, level: (Int) -> Float) -> Float {
        let ks = Array(Int(a.rounded(.down))...max(Int(a.rounded(.down)), Int(b.rounded(.up)) - 1))
        return 10 * log10(max(ks.reduce(Float(0)) { $0 + pow(10, level($1) / 10) } / Float(ks.count), 1e-12))
    }

    /// dB under what a voice sings at around a cut within which a
    /// sixteenth is sung at full (see `cut`).
    static let sungThrough: Float = 6

    /// What a cut through what's sung costs on top of one between words,
    /// in `cut`'s units (2 a bar).
    static let throughCost = 0.5

    /// dB under what a voice sings at (locally, and in the song) that it
    /// has to fall to for a word the recogniser heard there to be over
    /// after all (it stretches a word over the pause after it).
    static let wordSilence: Float = 20

    /// Seconds a gap is looked through for its quietest moment.
    static let gapFrame = 0.002

    /// Frames either side a frame's level is held to (see `refine`): a
    /// moment is quiet only where 10 ms around it are.
    static let gapSpread = 2

    /// Where in the gap around `time` (master seconds; the start of the
    /// sixteenth `cut` chose) the voice really is quietest, to the
    /// millisecond: a sixteenth is 120 ms at 125 BPM, and its start may be
    /// the tail of the last word or the first consonant of the next.
    /// Taken out, it shuts as soon as the voice is down there (with its
    /// release over the quiet that follows, up to `TransitionBuilder.vocalRelease`);
    /// let in, it opens as late as the voice is still down there, right
    /// before the word. Within `earliest...latest`.
    /// Never inside a word as heard (`sung`, at a master time), unless the
    /// voice is silent there (under `quiet`, dB).
    /// - Parameter reach: sixteenths either side looked through instead,
    ///   where the cut goes through sound on a line's edge by the lyrics
    ///   (nothing quiet in its sixteenth): the voice's own breath there
    ///   may be shorter than a sixteenth, and the recogniser's time a
    ///   sixteenth or two off it. Its words' times aren't trusted there.
    private static func refine(_ stem: StemAudio, offset: Double, at time: Double, slot: Double, opening: Bool,
                               earliest: Double, latest: Double, quiet: Float, sung: ((Double) -> Bool)?,
                               reach: Int? = nil) -> Double {
        let from = max(earliest, reach.map { time - Double($0) * slot } ?? (opening ? time - slot : time - slot / 2))
        let to = min(latest, reach.map { time + Double($0) * slot } ?? (opening ? time + slot / 2 : time + slot))
        let sung = reach == nil ? sung : nil
        let count = Int((to - from) / gapFrame)
        guard count > 1 else { return time }
        // (Each frame as loud as the loudest within `gapSpread` of it: a
        // sung note's waveform has troughs a couple of milliseconds long,
        // and the quietest 2 ms in a vowel read as a gap.)
        let raw = (-gapSpread..<(count + gapSpread)).map { level(stem, at: from + Double($0) * gapFrame - offset, length: gapFrame) }
        let heard = (0..<count).map { raw[$0...($0 + 2 * gapSpread)].max()! }
        let free = (0..<count).map { heard[$0] < quiet || !(sung?(from + Double($0) * gapFrame) ?? false) }
        // (Nothing outside a word in reach: where the cut was found.)
        guard free.contains(true) else { return time }
        let levels = heard.indices.map { free[$0] ? heard[$0] : .infinity }
        guard let low = levels.min() else { return time }
        func down(_ i: Int) -> Bool { levels[i] <= low + 3 }
        if opening {
            guard let i = levels.indices.last(where: down) else { return time }
            return from + Double(i) * gapFrame
        }
        guard let i = levels.indices.first(where: down) else { return time }
        var j = i
        let release = Int(TransitionBuilder.vocalRelease / gapFrame)
        while j + 1 < count, j - i < release, down(j + 1) { j += 1 }
        return min(latest, from + Double(j + 1) * gapFrame)
    }

    /// 90th-percentile 5 ms RMS level (dB) around `center` (±2 bars), so
    /// switch-window quietness tracks local singing loudness on the same
    /// time scale as word attacks and releases.
    private static func localFiveMsP90(_ stem: StemAudio, offset: Double, around center: Double, bar: Double) -> Float {
        let step = 0.010, frame = 0.005
        var vals: [Float] = []
        vals.reserveCapacity(Int(4 * bar / step) + 2)
        var t = center - 2 * bar
        let end = center + 2 * bar
        while t < end {
            vals.append(level(stem, at: t - offset, length: frame))
            t += step
        }
        guard !vals.isEmpty else { return -90 }
        vals.sort()
        return vals[vals.count * 9 / 10]
    }

    /// Scans `[lo, hi]` (master seconds) at 2 ms resolution and places the cut
    /// where the actual switch window (`[t - vocalRelease, t + 20 ms]` when
    /// closing, `[t - 40 ms, t]` when opening) has minimal peak 5 ms RMS.
    /// Among deeply quiet windows (`<= threshold`), chooses the earliest point
    /// when closing (shutting promptly after the outgoing word decays) and the
    /// latest point when opening (opening cleanly right before the next word).
    private static func placeCleanCut(_ stem: StemAudio, offset: Double, from lo: Double, to hi: Double,
                                      opening: Bool, localP90: Float,
                                      sung: ((Double) -> Bool)? = nil) -> (time: Double, worstDB: Float)? {
        guard hi >= lo else { return nil }
        let step = gapFrame
        let frame = 0.005
        let before = opening ? 0.040 : TransitionBuilder.vocalRelease
        let after = opening ? 0.0 : 0.020
        let scanStart = lo - before
        let scanEnd = hi + after
        let totalTicks = Int(((scanEnd - scanStart) / step).rounded(.up)) + 1
        let candCount = max(1, Int(((hi - lo) / step).rounded(.down)) + 1)
        guard totalTicks > 0 else { return nil }
        var rms = [Float](repeating: -120, count: totalTicks)
        for i in 0..<totalTicks {
            rms[i] = level(stem, at: scanStart + Double(i) * step - offset, length: frame)
        }
        let winSpan = max(0, before + after - frame)
        let winTicks = max(0, Int((winSpan / step).rounded(.up)))
        var winMax = [Float](repeating: -120, count: candCount)
        var free = [Bool](repeating: true, count: candCount)
        for k in 0..<candCount {
            let endTick = min(totalTicks - 1, k + winTicks)
            var m: Float = -120
            if k <= endTick {
                for j in k...endTick { if rms[j] > m { m = rms[j] } }
            }
            winMax[k] = m
            if let sung {
                let t = lo + Double(k) * step
                free[k] = m < localP90 - 15 || !sung(t)
            }
        }
        let useFree = free.contains(true)
        var bestVal: Float = .infinity
        var bestIdx = 0
        for k in 0..<candCount {
            if useFree && !free[k] { continue }
            if winMax[k] < bestVal { bestVal = winMax[k]; bestIdx = k }
        }
        guard bestVal.isFinite else { return nil }
        // If Whisper's word-boundary mask forced a hot cut (> -15 dB), check
        // whether an acoustic valley exists nearby unrestricted; real silence
        // in the stem beats ±125 ms recognizer jitter.
        if useFree && sung != nil && bestVal > localP90 - 15 {
            var anyVal: Float = .infinity, anyIdx = 0
            for k in 0..<candCount where winMax[k] < anyVal { anyVal = winMax[k]; anyIdx = k }
            if anyVal <= min(bestVal - 4, localP90 - 16) || anyVal <= localP90 - 19 {
                bestVal = anyVal; bestIdx = anyIdx
            }
        }
        let chosen: Int
        if bestVal <= localP90 - 20 {
            let thresh = min(localP90 - 20, max(bestVal + 3, localP90 - 26))
            if opening {
                chosen = (0..<candCount).last { (!useFree || free[$0] || winMax[$0] <= localP90 - 16) && winMax[$0] <= thresh } ?? bestIdx
            } else {
                chosen = (0..<candCount).first { (!useFree || free[$0] || winMax[$0] <= localP90 - 16) && winMax[$0] <= thresh } ?? bestIdx
            }
        } else {
            chosen = bestIdx
        }
        return (lo + Double(chosen) * step, winMax[chosen])
    }

    /// Fallback acoustic valley finder when `cut(...)` returns nil: scans
    /// `±reach` around `target` (clamped to `earliest...latest`) and picks the
    /// nearest point whose switch window stays quiet (`<= p90 - 16 dB`), or
    /// the quietest moment available if none is that deep.
    static func cleanNear(_ stem: StemAudio, offset: Double, opening: Bool, target: Double,
                          earliest: Double, latest: Double, bar: Double, reach: Double = 0.35) -> Double {
        let lo = max(earliest, target - reach * bar)
        let hi = min(latest, target + reach * bar)
        guard hi > lo else { return min(latest, max(earliest, target)) }
        let p90 = localFiveMsP90(stem, offset: offset, around: target, bar: bar)
        guard var placed = placeCleanCut(stem, offset: offset, from: lo, to: hi, opening: opening, localP90: p90) else {
            return min(latest, max(earliest, target))
        }
        // If the narrow search still lands inside hot singing (> -15 dB),
        // widen up to ±1.5 bars (clamped to earliest...latest) to find a real gap.
        if placed.worstDB > p90 - 15 {
            let wideLo = max(earliest, target - 1.5 * bar)
            let wideHi = min(latest, target + 1.5 * bar)
            if let alt = placeCleanCut(stem, offset: offset, from: wideLo, to: wideHi, opening: opening, localP90: p90),
               alt.worstDB <= min(placed.worstDB - 4, p90 - 15) || (placed.worstDB > p90 - 10 && alt.worstDB <= placed.worstDB - 6) {
                placed = alt
            }
        }
        return min(latest, max(earliest, placed.time))
    }

    /// The breath's edge in the audio near `time` (master seconds, within
    /// `breathSnap`): taken out, where the voice first falls under its
    /// breath level (`TrackStructure.breathBelow` under its loud 10 ms
    /// frames around); let in, where it rises out of it again. nil: none.
    private static func breathEdge(_ stem: StemAudio, offset: Double, near time: Double, opening: Bool) -> Double? {
        let frame = TrackStructure.breathFrame, step = gapFrame
        let around = stride(from: time - 1, to: time + 1, by: frame).map { level(stem, at: $0 - offset, length: frame) }.sorted()
        guard around.count > 10 else { return nil }
        let quietBelow = around[(around.count - 1) * 9 / 10] - TrackStructure.breathBelow
        func quiet(_ t: Double) -> Bool { level(stem, at: t - offset, length: frame) < quietBelow }
        let times = Array(stride(from: time - breathSnap, through: time + breathSnap, by: step))
        // (The one nearest `time`: a gap between two words just before
        // the breath is no edge of it.)
        let edges = opening ? times.filter { quiet($0 - frame) && !quiet($0) } : times.filter { !quiet($0 - frame) && quiet($0) }
        return edges.min { abs($0 - time) < abs($1 - time) }
    }
    static let breathSnap = 0.05

    /// Mean square of `stem` over `length` seconds starting at `time`
    /// (seconds of the stem's own output), in dB.
    private static func level(_ stem: StemAudio, at time: Double, length: Double) -> Float {
        let sr = AudioIO.sampleRate
        let start = Int(time * sr), end = Int((time + length) * sr)
        guard start >= 0, end <= stem.count, end > start else { return -90 }
        var l: Float = 0, r: Float = 0
        vDSP_measqv(stem.left.pointer + start, 1, &l, vDSP_Length(end - start))
        vDSP_measqv(stem.right.pointer + start, 1, &r, vDSP_Length(end - start))
        return 10 * log10(max((l + r) / 2, 1e-9))
    }

    /// dB B's voice sings above A's where they change hands, as heard:
    /// A's last eight sung beats before it leaves at `out` against B's
    /// first eight after it opens at `vin` (master seconds), the median of
    /// each, each song at its set level (`trimA`, `trimB`). A beat counts
    /// as sung only within `sungWithin` dB of what that voice sings at in
    /// its song (`referenceA`, `referenceB`), and a bar's worth of such
    /// beats is needed on each side. nil where either hardly sings there.
    /// (Taken as sung within 15 dB of the loudest beats around the cut,
    /// what the stem held of a voice that wasn't singing yet (breath,
    /// bleed, the separation's leftovers) read as a quiet singer, and a
    /// real one was turned down to it.)
    static func step(a: StemAudio, offsetA: Double, out: Double, trimA: Double, referenceA: Float,
                     b: StemAudio, offsetB: Double, vin: Double, trimB: Double, referenceB: Float,
                     beat: Double) -> Double? {
        func sung(_ stem: StemAudio, _ offset: Double, _ reference: Float, from: Double, last: Bool) -> Float? {
            let heard = (0..<16).map { level(stem, at: from + Double($0) * beat - offset, length: beat) }
            // (Within `sungWithin` of what it sings at there, its loud
            // beats around the handover, not in its loudest part: against
            // the song's chorus, a verse sung softer kept only its loudest
            // beats and read several dB too loud, so a voice already
            // quieter than the last was turned down further.)
            let local = heard.sorted()[(heard.count - 1) * 9 / 10]
            guard local > -55 else { return nil }
            let beats = heard.filter { $0 > max(local - sungWithin, reference - 2 * sungWithin) }
            guard beats.count >= 4 else { return nil }
            let eight = (last ? Array(beats.suffix(8)) : Array(beats.prefix(8))).sorted()
            return eight[eight.count / 2]
        }
        guard let la = sung(a, offsetA, referenceA, from: out - 16 * beat, last: true),
              let lb = sung(b, offsetB, referenceB, from: vin, last: false) else { return nil }
        return Double(lb - la) + trimB - trimA
    }

    /// Peak 5 ms RMS inside the actual switch window (`[t - 30 ms, t + 20 ms]`
    /// when closing, `[t - 40 ms, t]` when opening) relative to the local ±2 bar
    /// 90th-percentile singing level (dB). Values above about −14 dB mean the
    /// singer is still actively vocalizing right across the cut.
    static func cutHotness(_ stem: StemAudio, offset: Double, at time: Double, opening: Bool, bar: Double) -> Float {
        let p90 = localFiveMsP90(stem, offset: offset, around: time, bar: bar)
        guard p90 > -55 else { return -90 }
        let before = opening ? 0.040 : TransitionBuilder.vocalRelease
        let after = opening ? 0.0 : 0.020
        let frame = 0.005
        var worst: Float = -120
        var t = time - before
        let end = time + after - frame
        while t <= end + 1e-6 {
            let db = level(stem, at: t - offset, length: frame)
            if db > worst { worst = db }
            t += gapFrame
        }
        return worst - p90
    }

    /// dB under what a voice sings at in its song that a beat of it still
    /// counts as singing for `step`.
    static let sungWithin: Float = 10

    /// The level a vocal sings at: its loud bars (90th percentile).
    static func reference(_ structure: TrackStructure?) -> Float? { structure?.vocalReference }

    /// No more than breath and bleed.
    static func quiet(_ db: Float, _ reference: Float) -> Bool { db < reference - quietBelow }

    /// dB under what a voice sings at that a sixteenth of it is silent
    /// (no more than breath and bleed), where a song's own voice doesn't
    /// breathe shallower (see `TrackStructure.quietBelow`).
    static let quietBelow: Float = 16

    /// `cut` on the audio that plays: master time and kind of the cut
    /// nearest `target`, no earlier than `earliest` and no later than
    /// `latest` (master seconds).
    /// - Parameter offset: master time of the stem's output frame 0.
    /// - Parameter bar: seconds to a bar where it plays.
    /// - Parameter lines: the song's structure and the sixteenth of the
    ///   song that plays at `target`, to cut between its lines (see
    ///   `turns` above).
    static func cut(_ stem: StemAudio, offset: Double, reference: Float, opening: Bool, target: Double,
                    earliest: Double, latest: Double, bar: Double,
                    lines: (song: TrackStructure, slot: Int, past: Double)? = nil) -> (time: Double, kind: Cut)? {
        let slot = bar / Double(slots)
        let turns: ((Int) -> Bool)? = lines.map { lines in
            opening ? { lines.song.partStart(at: lines.slot + $0) } : { lines.song.clauseEnd(at: lines.slot + $0) }
        }
        let inside: ((Int) -> Bool)? = lines.map { lines in
            opening ? { lines.song.midPart(at: lines.slot + $0) ?? false } : { lines.song.midSentence(at: lines.slot + $0) ?? false }
        }
        // (Words to the millisecond: from where `target` really is in the
        // song, not the sixteenth it's nearest.)
        let sung: ((Int) -> Bool)? = lines.map { lines in { lines.song.inWord(at: Double(lines.slot + $0) + lines.past) ?? false } }
        let between: ((Int) -> Bool)? = lines.map { lines in { lines.song.wordEdge(at: Double(lines.slot + $0) + lines.past) } }
        var heard: [Int: Float] = [:]
        func sixteenth(_ k: Int) -> Float {
            if let db = heard[k] { return db }
            let db = level(stem, at: target + Double(k) * slot - offset, length: slot)
            heard[k] = db
            return db
        }
        let from = Int(((earliest - target) / slot).rounded(.up)), through = Int(((latest - target) / slot).rounded(.down))
        // (Only in reach: the window is the caller's to keep. A word edge
        // up to a bar outside it let A's voice sing past the blend's end or
        // over B's landing on a cut, and B's open before its floor.)
        // (The song's breaths around, in sixteenths from the target.)
        let breaths = lines.map { lines -> [ClosedRange<Double>] in
            let origin = Double(lines.slot) + lines.past, pad = Double(breathReach + 2)
            return lines.song.breaths(from: origin + Double(from) - pad, to: origin + Double(through) + pad, origin: origin)
        } ?? []
        let quietBelow = lines?.song.quietBelow ?? Self.quietBelow
        let found = cut(opening: opening, from: from, through: through, reference: reference, turns: turns,
                        inside: inside, sung: sung, between: between, breaths: breaths, quietBelow: quietBelow, level: sixteenth)
        let local = from <= through ? Self.local(reference, from: from, through: through, level: sixteenth) : reference
        // (A moment of the song, in its sixteenths: where its words are.)
        let sungAt: ((Double) -> Bool)? = lines.map { lines in
            { lines.song.inWord(at: Double(lines.slot) + lines.past + ($0 - target) / slot) ?? false }
        }
        return found.map {
            let anchor = $0.at.map { target + $0 * slot } ?? (target + Double($0.slot) * slot)
            let p90 = localFiveMsP90(stem, offset: offset, around: anchor, bar: bar)
            // On a breath: place the entire closing release (`[t - 30 ms, t + 20 ms]`)
            // or opening margin (`[t - 40 ms, t]`) cleanly inside the real quiet
            // valley in the stem audio rather than right on the −15 dB edge.
            if let at = $0.at {
                let b = breaths.first { abs((opening ? $0.upperBound : $0.lowerBound) - at) < 1e-6 }
                let lo: Double
                let hi: Double
                if opening {
                    let bLo = b.map { max($0.lowerBound, at - 2.5) } ?? (at - 2.0)
                    lo = max(earliest, target + bLo * slot - 0.06)
                    hi = min(latest, target + at * slot + 0.06)
                } else {
                    let bHi = b.map { min($0.upperBound, at + 2.5) } ?? (at + 2.0)
                    lo = max(earliest, target + at * slot - 0.06)
                    hi = min(latest, target + bHi * slot + 0.06)
                }
                if var placed = placeCleanCut(stem, offset: offset, from: lo, to: hi, opening: opening, localP90: p90) {
                    if placed.worstDB > p90 - 15 {
                        let reachSlots = placed.worstDB > p90 - 10 ? 24.0 : 12.0
                        let wideLo = max(earliest, anchor - reachSlots * slot)
                        let wideHi = min(latest, anchor + reachSlots * slot)
                        if let alt = placeCleanCut(stem, offset: offset, from: wideLo, to: wideHi, opening: opening, localP90: p90),
                           alt.worstDB <= placed.worstDB - 4 || alt.worstDB <= p90 - 16
                               || (placed.worstDB > p90 - 10 && alt.worstDB <= placed.worstDB - 6) {
                            placed = alt
                        }
                    }
                    return (min(latest, max(earliest, placed.time)), $0.kind)
                }
                let edge = breathEdge(stem, offset: offset, near: anchor, opening: opening) ?? anchor
                let t = edge + (opening ? -TrackStructure.breathFrame / 2 : TransitionBuilder.vocalRelease)
                return (min(latest, max(earliest, t)), $0.kind)
            }
            // (Through sound: the sixteenth it shuts in, or the one before
            // it opens, isn't quiet.)
            let through = !(sixteenth(opening ? $0.slot - 1 : $0.slot) < local - quietBelow)
                && !(opening ? sixteenth($0.slot) - sixteenth($0.slot - 1) >= 10 : sixteenth($0.slot - 1) - sixteenth($0.slot) >= 10)
            let fromT = max(earliest, through ? anchor - Double(turnReach) * slot : anchor - (opening ? slot : slot / 2))
            let toT = min(latest, through ? anchor + Double(turnReach) * slot : anchor + (opening ? slot / 2 : slot))
            var t: Double
            var worstDB: Float
            if let placed = placeCleanCut(stem, offset: offset, from: fromT, to: toT, opening: opening,
                                          localP90: p90, sung: through ? nil : sungAt) {
                t = placed.time
                worstDB = placed.worstDB
            } else {
                t = refine(stem, offset: offset, at: anchor, slot: slot, opening: opening,
                           earliest: earliest, latest: latest, quiet: min(local, reference) - wordSilence, sung: sungAt,
                           reach: through ? turnReach : nil)
                worstDB = p90
            }
            // Acoustic trough safeguard: if the chosen switch window still lands
            // inside hot vocal energy (>-15 dB vs local 5 ms p90), widen locally
            // (±12 sixteenths, or ±24 if near full volume >-10 dB, strictly within
            // earliest...latest) and shift if a genuinely quiet valley is found.
            if worstDB > p90 - 15 {
                let reachSlots = worstDB > p90 - 10 ? 24.0 : 12.0
                let wideLo = max(earliest, t - reachSlots * slot)
                let wideHi = min(latest, t + reachSlots * slot)
                if let alt = placeCleanCut(stem, offset: offset, from: wideLo, to: wideHi, opening: opening, localP90: p90),
                   alt.worstDB <= min(worstDB - 4, p90 - 16) || alt.worstDB <= p90 - 18
                       || (worstDB > p90 - 10 && alt.worstDB <= worstDB - 6) {
                    t = alt.time
                }
            }
            // (Let in, past a fragment before the line: see `pastFragments`.)
            if opening {
                let e = (t - target) / slot
                let past = pastFragments(e, breaths: breaths, through: (latest - target) / slot) { a, b in
                    level(stem, at: target + a * slot - offset, length: max(TrackStructure.breathFrame, (b - a) * slot))
                }
                if past > e {
                    let pAnchor = target + past * slot
                    let pLo = max(earliest, pAnchor - 0.08)
                    let pHi = min(latest, pAnchor + 0.06)
                    if let placed = placeCleanCut(stem, offset: offset, from: pLo, to: pHi, opening: true, localP90: p90) {
                        return (min(latest, max(earliest, placed.time)), $0.kind)
                    }
                    return (min(latest, pAnchor - TrackStructure.breathFrame / 2), $0.kind)
                }
            }
            return (t, $0.kind)
        }
    }

    /// Whether the vocal is sounding in the beat starting at `time` (master
    /// seconds): more than breath and bleed.
    static func sounding(_ stem: StemAudio, offset: Double, reference: Float, at time: Double, beat: Double) -> Bool {
        !quiet(level(stem, at: time - offset, length: beat), reference)
    }
}

/// The showier moves the automatic planner may use. Turned off, a transition
/// falls back on its plainer build; the blend itself is planned the same.
struct AutoMoves: OptionSet, Hashable, Sendable {
    let rawValue: Int
    static let fakeouts = AutoMoves(rawValue: 1 << 0)
    static let vocalTeases = AutoMoves(rawValue: 1 << 1)
    static let gates = AutoMoves(rawValue: 1 << 2)
    static let turntable = AutoMoves(rawValue: 1 << 3)
    static let all: AutoMoves = [.fakeouts, .vocalTeases, .gates, .turntable]
    /// For the menu, in its order.
    static let named: [(name: String, move: AutoMoves)] = [
        ("Fake Drops", .fakeouts), ("Vocal Teases", .vocalTeases),
        ("Stutters, Chops, Juggles & FX", .gates), ("Vinyl Brakes & Spinbacks", .turntable),
    ]
}

/// Plans and renders a set from loaded tracks in a given order.
enum SetBuilder {
    /// Prints what each blend's plan said of the two grooves against what
    /// the audio said (passable-render --lock-log).
    nonisolated(unsafe) static var logLocks = false
    /// Default solo baseline (used by unit tests and placement helpers).
    static let minimumSoloSeconds = 30.0

    /// Unified adaptive club pacing: mid-energy grooves hold ~28–30 s so the
    /// crowd locks into the groove, tightening smoothly down to ~21–24 s on
    /// peak-time bangers so the dancefloor stays electrified with zero dead air.
    static func clubSoloSeconds(energy: Double) -> Double {
        max(20.0, min(32.0, 33.0 - 13.0 * energy))
    }

    /// Multiplier on B's chorus/drop hook landing bonus during placement.
    static let clubHookBoost: Float = 1.7

    /// Tasteful club move cadence: let smooth musical blends carry the set so
    /// big drop builds and signature stunts feel earned instead of repetitive.
    static let dropSpacing = 3
    static let fakeoutSpacing = 6
    static let teaseSpacing = 4
    static let turntableSpacing = 8
    static let mashupSpacing = 3

    /// The same in bars of a song.
    static func minimumSoloBars(_ grid: BeatGrid, seconds: Double = minimumSoloSeconds) -> Int {
        let floorBars = seconds <= 22 ? 6 : 8
        return max(floorBars, Int((seconds / grid.barSeconds).rounded(.up)))
    }

    /// Everything a transition is built from (see `build(previous:)`).
    struct BuildKey: Equatable {
        let a: URL, b: URL
        let analysisA: TrackAnalysis, analysisB: TrackAnalysis
        /// A's rendition; B's way in (its way out is the next transition's).
        let renditionA: TrackProcessor.MatchPlan
        let rateB: Double, rampStartB: Double, rampLengthB: Double
        let skip: Range<Int>?
        let plan: PairPlan
        let edit: TransitionEdit
        let isEdited: Bool
        let entryRange: ClosedRange<Int>
        let rateA: Double, barSeconds: Double
        let shiftA: Int
        let drops: Bool
        let dropSlot: Int
        let recentStyles: [TransitionBuilder.BuildStyle]
        let vinylBrake: Bool
        let spinback: Bool
        let acapellaBridge: Bool
        let allowFakeout: Bool
        let allowTease: Bool
        let allowTurntableDrop: Bool
        let moves: AutoMoves
    }

    /// A Stem Swap rolls into a drop from 8 bars up so tight club blends get
    /// full explosive drop builds too.
    static let dropMomentBars = 8

    /// Bars with nobody singing over a loop that make it not worth looping.
    static let loopVoicelessBars = 1.0

    /// dB under A's own level (as the automation predicts it, which reads
    /// shallower than the audio) that makes a bar of the blend a hole, and
    /// the mean dB holding A's melody has to win back to be worth it.
    static let melodyHoleDB: Float = 2
    static let melodyHoldGainDB: Float = 0.75

    /// - Parameters:
    ///   - edits: hand-shaped transitions, by pair.
    ///   - reuse: renditions from the last build, reused when their plan
    ///     still matches, so an edit re-renders only what it changed.
    ///   - previous: the set as last built. A transition planned from the
    ///     same two songs, at the same spot and tempo, is taken over from
    ///     it rather than measured again: a change to one transition (an
    ///     edit, a request) then builds in a
    ///     moment, whatever the set's length.
    ///   - unlocked: pairs whose grooves were predicted to lock and then,
    ///     measured on the audio that plays, didn't: planned without
    ///     counting on B's drums building in under A's (see the end).
    static func build(_ tracks: [(url: URL, loaded: TrackProcessor.Loaded)], edits: [PairKey: TransitionEdit] = [:],
                      reuse: [URL: TrackProcessor.Matched] = [:], previous: SetMix? = nil,
                      unlocked: Set<PairKey> = [], clashed: Set<PairKey> = [],
                      locked: Set<PairKey> = [], moves: AutoMoves = .all,
                      processor: TrackProcessor,
                      progress: @escaping @Sendable (String) -> Void) async throws -> SetMix {
        precondition(!tracks.isEmpty)
        let began = Date()
        // (What earlier builds learnt still holds for the same pairs, in
        // this run or before it.)
        let kept = SetMix.Learned.load()
        let unlocked = unlocked.union(previous?.learned.unlocked ?? []).union(kept.unlocked)
        let clashed = clashed.union(previous?.learned.clashed ?? []).union(kept.clashed)
        let locked = locked.union(previous?.learned.locked ?? []).union(kept.locked)
        let sr = AudioIO.sampleRate
        let first = tracks[0].loaded
        let s0 = first.analysis.structure
        let ref0 = s0?.referenceLoudness ?? -14
        // Open where the beat is going, not on a video's lead-in or a quiet
        // intro: the first four-bar run near the track's full level.
        let loud = s0?.loudness ?? []
        let startBar = loud.indices.first { i in
            i + 4 <= loud.count && loud[i..<(i + 4)].allSatisfy { $0 > ref0 - 8 }
        } ?? 0
        var transitions: [SetMix.Transition] = []
        // Where each track is back at its own tempo (its bars): transitions
        // out of it start no earlier, and automatic ones allow it some time
        // on its own first.
        // First every transition's plan, from the analyses alone: what B
        // has to be rendered as doesn't depend on any audio, so all the
        // renditions can then be made at once rather than one by one.
        struct Draft {
            let isEdited: Bool, byHand: Bool, skip: Range<Int>?, plan: PairPlan
            let entryRange: ClosedRange<Int>, edit: TransitionEdit
            /// The rates A and B play at through the blend, and a bar of it.
            let rateA: Double, rateB: Double, barSeconds: Double
        }
        var drafts: [Draft] = []
        // What each track is rendered as: its way in (B of one transition)
        // and its way out (A of the next).
        var plans = [TrackProcessor.MatchPlan(map: .constant(1), semitones: 0)]
        do {
            // Where each track is back at its own tempo (its bars):
            // transitions out of it start no earlier, and automatic ones
            // allow it some time on its own first.
            func soloSecondsFor(_ analysis: TrackAnalysis) -> Double {
                clubSoloSeconds(energy: SetOrdering.energy(analysis))
            }
            func soloBarsFor(_ analysis: TrackAnalysis) -> Int {
                minimumSoloBars(analysis.grid, seconds: soloSecondsFor(analysis))
            }
            var settledBar = startBar
            var soloBars = max(14, soloBarsFor(first.analysis))
            let hits = BeatAlign.attacks(of: tracks.map(\.loaded))
            // Semitones each track plays shifted by.
            var shifts = [0]
            var sinceMashup = mashupSpacing
            for k in 1..<tracks.count {
                if Task.isCancelled { throw CancellationError() }
                progress("Planning transitions (\(k) of \(tracks.count - 1))…")
                let a = tracks[k - 1].loaded, b = tracks[k].loaded
                let ga = a.analysis.grid, gb = b.analysis.grid
                let key = PairKey(from: tracks[k - 1].url, to: tracks[k].url)
                let isEdited = edits[key] != nil
                let barsA = ga.barCount(duration: a.analysis.duration)
                // A club edit: once A has the floor, jump over its verse and
                // breakdown to where it repeats the part it's in. Not the
                // opener's (its intro is the set's), not under a hand edit.
                let skip = isEdited || k == 1 ? nil
                    : a.analysis.structure?.skip(from: settledBar + 4, landingBy: barsA - 24)
                let lastBar = max(0, barsA - 1)
                let entryRange = min(settledBar, lastBar)...lastBar
                /// A Wash Out's bridge starts before its entry: not inside
                /// A's own way in.
                func inRange(_ edit: TransitionEdit) -> TransitionEdit {
                    var edit = edit
                    let bridge = edit.preset == .echoOut ? max(1, min(8, edit.bars)) : 0
                    edit.entryBar = min(max(edit.entryBar, min(entryRange.lowerBound + bridge, entryRange.upperBound)),
                                        entryRange.upperBound)
                    return edit
                }
                // Drawn by hand, it plays as drawn. Where only the spot,
                // preset, length or key were chosen, what happens there is
                // planned like any other transition, and written from the
                // audio below.
                let byHand = edits[key]?.byHand ?? false
                let chosen = edits[key].flatMap { $0.byHand ? nil : inRange($0) }
                func planned(loops: Bool) -> PairPlan {
                    PairPlan.make(a: a.analysis, b: b.analysis,
                                  entryRange: (settledBar + soloBars)...Int.max,
                                  aShift: shifts[k - 1], soloFrom: settledBar, skip: skip,
                                  drums: unlocked.contains(key) ? nil
                                      : hits[k - 1].flatMap { x in hits[k].map { (a: x, b: $0) } },
                                  fixed: chosen, clashing: clashed.contains(key),
                                  locking: locked.contains(key) && !unlocked.contains(key),
                                  loops: loops, allowMashup: sinceMashup >= mashupSpacing,
                                  targetSoloSeconds: soloSecondsFor(a.analysis),
                                  hookBoost: clubHookBoost, dropMinBars: dropMomentBars)
                }
                var plan = planned(loops: true)
                // A's voice leaves as its beat starts to loop: where B's
                // wouldn't arrive for 1.5 bars or more, nobody sings over
                // the loop. Played without one instead whenever the plain
                // blend still gives a solid overlap.
                if !byHand, chosen == nil, plan.placement.loopBars > 0,
                   let due = plan.placement.expectedVocalIn, due >= Self.loopVoicelessBars {
                    let plain = planned(loops: false)
                    if plain.preset != .echoOut,
                       (plain.placement.together ?? 0) >= min(4, plan.placement.together ?? 0) {
                        plan = plain
                    }
                }
                let edit = inRange(byHand ? edits[key]! : TransitionEdit(
                    entryBar: plan.placement.entryBar, cueBar: plan.placement.cueBar, preset: plan.preset,
                    bars: plan.bars, semitones: plan.semitones, lanes: [], byHand: false))
                sinceMashup = (edit.preset == .mashup || plan.placement.mashup) ? 0 : sinceMashup + 1
                // B's shift is the plan's: decided there from the notes that
                // overlap at the spot, and placed and priced as that.
                // The two meet at a tempo between theirs (or at A's, for a
                // small stretch): A glides there over its last bars alone,
                // and plays at it to its end.
                let pairRate = MixMath.rate(a: ga.bpm, b: gb.bpm)
                var share = edit.preset == .echoOut ? (a: 1.0, b: 1.0) : MixMath.shared(pairRate)
                var bar = ga.barSeconds / share.a
                let span = edit.preset == .echoOut ? 0 : edit.bars
                if share.a != 1 {
                    // (A loop repeats bars from before the entry: A is at
                    // the blend's tempo by where those start. A loop drawn
                    // over by hand is still in the edit's rolls.)
                    let drawn = edit.rolls.first { $0.side == .a && $0.seamless == true }
                    let back = byHand ? drawn.map { Int((($0.start - $0.anchor) / bar).rounded()) } ?? 0
                        : plan.placement.loopBack
                    let earliest = settledBar
                    let available = max(0, edit.entryBar - back - earliest)
                    let runUp = min(MixMath.glideBars(rate: share.a), available)
                    if runUp == 0 {
                        // Not enough room for A to glide smoothly before the
                        // blend/loop: avoid a 1-sample tempo jump on A by
                        // letting B carry the stretch instead.
                        share = (a: 1.0, b: pairRate)
                        bar = ga.barSeconds
                    } else {
                        let from = plans[k - 1].map.output(ga.downbeat(edit.entryBar - back - runUp) * sr)
                        // (As many output frames as play `runUp` bars of A while
                        // its rate goes from 1 to its share.)
                        let length = 2 * Double(runUp) * ga.barSeconds * sr / (1 + share.a)
                        plans[k - 1].map = plans[k - 1].map.exiting(at: from, length: length, rate: share.a)
                    }
                }
                // B glides home as the blend ends: every preset has A out
                // by then (at the blend's tempo it would drift off B's
                // gliding beat).
                let glideBars = edit.preset == .echoOut ? 0 : MixMath.glideBars(rate: share.b)
                let map = TimeMap.glide(rate: share.b,
                                        rampStart: (Double(span) * bar + gb.scaled(by: share.b).downbeat(edit.cueBar)) * sr,
                                        rampLength: Double(max(1, glideBars)) * bar * sr)
                plans.append(.init(map: map, semitones: edit.semitones))
                drafts.append(Draft(isEdited: isEdited, byHand: byHand, skip: skip, plan: plan, entryRange: entryRange,
                                    edit: edit, rateA: share.a, rateB: share.b, barSeconds: bar))
                shifts.append(edit.semitones)
                // (In B's own bars: two to a bar of the blend, or half of
                // one, where the songs are at half or double time.)
                let metre = edit.preset == .echoOut ? Metre() : Metre(a: ga, b: gb, cue: edit.cueBar)
                settledBar = edit.cueBar + metre.ownBars(span + glideBars)
                soloBars = soloBarsFor(b.analysis)
            }
        }

        // Every rendition not already at hand, a few at a time (each is
        // already spread over four cores, and holds a copy of its song).
        var renditions = reuse
        let jobs = tracks.indices.compactMap { i -> (url: URL, loaded: TrackProcessor.Loaded, plan: TrackProcessor.MatchPlan)? in
            let url = tracks[i].url
            if let r = renditions[url], r.plan.isSame(as: plans[i]) { return nil }
            return (url, tracks[i].loaded, plans[i])
        }
        TrackProcessor.mark("set: planned every transition", since: began)
        if !jobs.isEmpty {
            progress("Matching tempos (0 of \(jobs.count))…")
            var done = 0
            let width = max(1, min(3, ProcessInfo.processInfo.activeProcessorCount / 4))
            try await withThrowingTaskGroup(of: (URL, TrackProcessor.Matched).self) { group in
                var next = 0
                func start() {
                    let job = jobs[next]
                    next += 1
                    group.addTask { (job.url, try await match(job.loaded, plan: job.plan, processor: processor)) }
                }
                while next < min(width, jobs.count) { start() }
                for try await (url, matched) in group {
                    renditions[url] = matched
                    done += 1
                    progress("Matching tempos (\(done) of \(jobs.count))…")
                    if next < jobs.count { start() }
                }
            }
        }

        /// A track as it plays: rendered to its plan (the songs themselves
        /// where there's nothing to render).
        func rendition(_ i: Int) async throws -> TrackProcessor.Matched {
            if let cached = renditions[tracks[i].url], cached.plan.isSame(as: plans[i]) { return cached }
            return try await match(tracks[i].loaded, plan: plans[i], processor: processor)
        }
        TrackProcessor.mark("set: renditions ready", since: began)
        let opener = try await rendition(0)
        var planned = [SetMix.Track(url: tracks[0].url, loaded: first, map: plans[0].map,
                                    matched: plans[0].map.isIdentity ? nil : opener,
                                    offset: -first.analysis.grid.downbeat(startBar), envelopes: [:])]
        var shifts = [0]
        var sinceDrop = dropSpacing
        var dropIndex = 0
        var recentBuildStyles: [TransitionBuilder.BuildStyle] = []
        func rememberStyle(_ style: TransitionBuilder.BuildStyle) {
            recentBuildStyles.append(style)
            if recentBuildStyles.count > 2 { recentBuildStyles.removeFirst() }
        }
        var cutFxIndex = 0
        var sinceFakeout = fakeoutSpacing
        var sinceTease = teaseSpacing
        var sinceTurntable = turntableSpacing
        // Pairs planned for grooves that lock which turned out not to, and
        // for melodies that layer which turned out to clash.
        var broken: Set<PairKey> = [], clashing: Set<PairKey> = [], locking: Set<PairKey> = []

        for k in 1..<tracks.count {
            if Task.isCancelled { throw CancellationError() }
            progress("Building transitions (\(k) of \(tracks.count - 1))…")
            var a = planned[k - 1]
            let b = tracks[k].loaded
            let ga = a.loaded.analysis.grid, gb = b.analysis.grid
            let draft = drafts[k - 1]
            let isEdited = draft.isEdited, byHand = draft.byHand, plan = draft.plan, entryRange = draft.entryRange
            var skippedBars = 0
            if let skip = draft.skip, plan.placement.jumps, plan.placement.entryBar >= skip.upperBound {
                planned[k - 1].skip = (ga.downbeat(skip.lowerBound), ga.downbeat(skip.upperBound))
                a = planned[k - 1]
                skippedBars = skip.count
            }
            var edit = draft.edit
            // B as counted in the blend's bars (see `Metre`): what it plays
            // bar by bar through the blend is read off that.
            let metre = edit.preset == .echoOut ? Metre() : Metre(a: ga, b: gb, cue: edit.cueBar)
            let bCounted = b.analysis.counted(metre), cueCounted = metre.counted(edit.cueBar)
            // A bar of the blend: A's own, or shorter or longer where A has
            // come some of the way to B's tempo.
            let blendBar = draft.barSeconds

            // Editor time is the set's less a constant: A's own clock up
            // to where A starts for the blend's tempo (if it does), and
            // as it plays from there.
            let native = ga.downbeat(edit.entryBar)
            let start = a.master(native)
            let delta = start - native
            let span = edit.preset == .echoOut ? 0 : edit.bars
            let end = start + Double(span) * blendBar
            // Where A's stems sound from around its exit: placement keeps the
            // transition, and the bars heard before it, past any jump.
            let aOffset = a.stemOffset(at: start)
            // A's beat looped under the blend (see `TransitionBuilder.loop`):
            // everything heard of A's drums, bass line and melody from here
            // on is the loop, so that is what's measured, and the song's
            // bar-by-bar levels and notes are read the same way.
            let loop = byHand ? 0 : plan.placement.loopBars, loopBack = plan.placement.loopBack
            var aStems = a.stems, aPlays = aOffset
            if loop > 0 {
                aPlays = start - Double(loopBack) * blendBar
                aStems = looped(a.stems, offset: aOffset, from: start, back: Double(loopBack) * blendBar,
                                length: Double(loop) * blendBar, until: end + 4 * blendBar)
            }
            let saPlays = a.loaded.analysis.structure.map {
                loop > 0 ? $0.looped(from: edit.entryBar, bars: loop, back: loopBack, through: edit.entryBar + edit.bars + 12) : $0
            }
            let offset = start - gb.scaled(by: draft.rateB).downbeat(edit.cueBar)
            let map = plans[k].map
            let matched = try await rendition(k)
            // Tasteful club drop cadence: let smooth musical blends breathe between
            // big drop moments (`dropSpacing = 3`). Only an explicit Drop Swap can
            // fire sooner (`sinceDrop >= 2`), never back-to-back.
            let bEnergy = SetOrdering.energy(b.analysis)
            let canDropNow = (edit.preset == .dropSwap && sinceDrop >= 2)
                || (edit.bars >= dropMomentBars && sinceDrop >= dropSpacing)
            let drops = !byHand && plan.placement.dropMoment && edit.preset != .echoOut && canDropNow
            // Rotate tempo-jump Cut flavors across eligible Cuts:
            // Vinyl Brake → Turntable Spinback → Echo Lift Cut.
            let isCut = !byHand && edit.preset == .echoOut && edit.bars <= 1
            let cutStretch = MixMath.stretch(MixMath.rate(a: ga.bpm, b: gb.bpm))
            let aSingsAtCut = isCut && (a.stems[.vocals].flatMap { vA in
                VocalPhrasing.reference(a.loaded.analysis.structure).map { ref in
                    VocalPhrasing.sounding(vA, offset: aOffset, reference: ref,
                                           at: start - 0.5 * blendBar, beat: 0.5 * blendBar)
                }
            } ?? false)
            let cutEligible = isCut && cutStretch > 0.12 && !aSingsAtCut
            let vinylBrake = cutEligible && moves.contains(.turntable) && (cutFxIndex % 3 == 0)
            let spinback = cutEligible && moves.contains(.turntable) && (cutFxIndex % 3 == 1)
            let acapellaBridge = isCut && cutStretch > 0.12 && aSingsAtCut && edit.entryBar >= 4
            if cutEligible { cutFxIndex += 1 }
            let allowFakeout = drops && sinceFakeout >= fakeoutSpacing && moves.contains(.fakeouts)
            let allowTease = !byHand && sinceTease >= teaseSpacing && moves.contains(.vocalTeases)
            let allowTurntableDrop = drops && sinceTurntable >= turntableSpacing && moves.contains(.turntable)
            let buildKey = BuildKey(a: a.url, b: tracks[k].url, analysisA: a.loaded.analysis, analysisB: b.analysis,
                                    renditionA: plans[k - 1], rateB: map.rate, rampStartB: map.rampStart,
                                    rampLengthB: map.rampLength, skip: skippedBars > 0 ? draft.skip : nil, plan: plan,
                                    edit: draft.edit, isEdited: isEdited, entryRange: entryRange, rateA: draft.rateA,
                                    barSeconds: blendBar, shiftA: shifts[k - 1], drops: drops,
                                    dropSlot: drops ? dropIndex % 6 : -1,
                                    recentStyles: drops ? recentBuildStyles : [], vinylBrake: vinylBrake,
                                    spinback: spinback, acapellaBridge: acapellaBridge,
                                    allowFakeout: allowFakeout, allowTease: allowTease,
                                    allowTurntableDrop: allowTurntableDrop, moves: moves)
            if let previous, let old = previous.transitions.first(where: { $0.made?.key == buildKey }), let made = old.made,
               previous.tracks.indices.contains(old.to) {
                // Built before from exactly this: the same transition, at
                // wherever it now plays.
                let by = start - old.start
                let was = previous.tracks[old.to]
                var incoming = SetMix.Track(url: tracks[k].url, loaded: b, map: map, matched: matched, offset: was.offset + by,
                                            envelopes: was.incoming.envelopes.mapValues { $0.map { shift($0, by: by) } },
                                            rolls: was.incoming.rolls.map { $0.shifted(by: by) })
                incoming.incoming = (incoming.envelopes, incoming.rolls)
                for (stem, envelopes) in made.outgoing {
                    planned[k - 1].envelopes[stem] = merge(planned[k - 1].envelopes[stem], envelopes.map { shift($0, by: by) })
                }
                planned[k - 1].rolls += made.outgoingRolls.map { $0.shifted(by: by) }
                planned.append(incoming)
                transitions.append(old.moved(by: by, from: k - 1, to: k))
                shifts.append(old.edit.semitones)
                sinceDrop = byHand ? (old.edit.rolls.contains { $0.seamless != true } ? 0 : sinceDrop + 1)
                    : drops ? 0 : sinceDrop + 1
                if drops {
                    dropIndex += 1
                    if old.payoff.contains("fakeout drop") { rememberStyle(.fakeoutDrop); sinceFakeout = 0 }
                    else if old.payoff.contains("spinback into the drop") { rememberStyle(.spinbackDrop); sinceTurntable = 0 }
                    else if old.payoff.contains("vinyl brake into the drop") { rememberStyle(.brakeDrop); sinceTurntable = 0 }
                    else if old.payoff.contains("vocal chop into the drop") { rememberStyle(.vocalChop) }
                    else if old.payoff.contains("beat juggle into the drop") { rememberStyle(.beatJuggle) }
                    else if old.payoff.contains("echo freeze into the drop") { rememberStyle(.echoFreeze) }
                    else if old.payoff.contains("underwater filter slam into the drop") { rememberStyle(.filterSlam) }
                    else if old.payoff.contains("3/16 poly-roll into the drop") { rememberStyle(.polyRoll) }
                    else if old.payoff.contains("stutter gate into the drop") { rememberStyle(.stutterGate) }
                    else if old.payoff.contains("a cappella break into the drop") { rememberStyle(.acappellaBreak) }
                    else if old.payoff.contains("loop-halve into the drop") { rememberStyle(.loopHalve) }
                    else if old.payoff.contains("riser into the drop") { rememberStyle(.riser) }
                    else if old.payoff.contains("bass pull into the drop") { rememberStyle(.bassDrop) }
                    else if old.payoff.contains("roll into the drop") { rememberStyle(.snareRoll) }
                }
                if !old.payoff.contains("fakeout drop") { sinceFakeout += 1 }
                if !old.payoff.contains("spinback into the drop") && !old.payoff.contains("vinyl brake into the drop") {
                    sinceTurntable += 1
                }
                sinceTease = old.payoff.contains("vocal tease") ? 0 : sinceTease + 1
                continue
            }

            // Measured on the audio that plays: B's stretched drums against
            // A's. The glide may start a few ms off after the nudge; nobody
            // hears that, while re-stretching would cost a second render.
            var align = BeatAlign.Result(nudge: 0, lock: 1)
            if span > 0, let drumsA = aStems[.drums], let drumsB = matched.stems[.drums] {
                // Where the builder hands the drums over (its `sw`).
                let handover = TransitionBuilder.switchBar(edit.preset, bars: edit.bars, lowSwap: plan.placement.lowSwap)
                align = BeatAlign.nudge(a: drumsA, aOffset: aPlays, b: drumsB, bOffset: offset, from: start, to: end,
                                        split: byHand ? nil : start + handover * blendBar)
            }
            let nudge = align.nudge
            // Vocals hand over between lines, not mid-word.
            let keyA = a.loaded.analysis.key.transposed(by: shifts[k - 1]), keyB = b.analysis.key.transposed(by: edit.semitones)
            var keysClash = MixMath.keysClash(keyA, keyB)
            // Whether the melodies can layer is heard, not guessed from the
            // keys: the notes that will actually overlap decide, where
            // there are any, B as shifted. In two stretches, each judged on
            // what plays in it (see `AutoPlacement.melodyOverlap`): B's
            // melody on A's melody and bass line until the switch, then
            // A's melody on B's melody and bass line until it has dissolved.
            // B's bass line is out before the switch: counted there, it
            // vouched for a melody it wasn't playing under.
            if !byHand, span > 0, let otherA = aStems[.other], let otherB = matched.stems[.other] {
                let bar = blendBar
                let overlap = AutoPlacement.melodyOverlap(edit.preset, bars: edit.bars, lowSwap: plan.placement.lowSwap)
                /// How far from one scale the two are over `bars`, and how
                /// much their notes grate (see `Harmony.roughness`).
                func heard(_ bars: Range<Int>, _ partsA: [StemAudio?], _ partsB: [StemAudio?]) -> (clash: Float, rough: Float)? {
                    guard !bars.isEmpty,
                          let ca = Harmony.chroma(partsA.compactMap { $0 }, offset: aPlays,
                                                  from: start + Double(bars.lowerBound) * bar, to: start + Double(bars.upperBound) * bar),
                          let cb = Harmony.chroma(partsB.compactMap { $0 }, offset: offset + nudge,
                                                  from: start + Double(bars.lowerBound) * bar, to: start + Double(bars.upperBound) * bar)
                    else { return nil }
                    return (Harmony.clash(ca, cb), Harmony.roughness(ca, cb))
                }
                let both = [heard(overlap.before, [otherA, aStems[.bass]], [otherB]),
                            heard(overlap.after, [otherA], [otherB, matched.stems[.bass]])].compactMap { $0 }
                // No notes to compare: nothing to clash (as placement
                // judges it, see `AutoPlacement.notesClash`).
                // (How much the notes grate reads a little differently on
                // the audio than on the song's bars, and most stretches
                // are near the line: the blend was placed as layered or
                // swapped by the bars, and plays as placed unless the
                // audio is clearly over.)
                keysClash = plan.placement.notesClash == true
                    || AutoPlacement.tuningClash(a.loaded.analysis.tuningCents, b.analysis.tuningCents)
                    || both.contains { $0.clash > Harmony.tolerance(keyA, keyB) || $0.rough > Harmony.roughTolerance + 0.02 }
            } else if span == 0 {
                // A Wash Out never plays the two songs' notes together.
                keysClash = false
            }
            if !byHand, span > 0, keysClash, plan.placement.notesClash != true {
                clashing.insert(PairKey(from: a.url, to: tracks[k].url))
            }
            // The beats can sit at one lag and still not sit: one kit's hats
            // ahead of its clap, the other's on it, and no nudge closes
            // both. Which hits carry depends on what's heard (B's low end
            // killed, A's kit making room), so it's listened for: B's
            // drums layered under A's are rendered as the blend would
            // play them up to the swap, and if they flam there, they
            // aren't layered. B's beat then comes in whole on the switch.
            // Windows in which the two kits, rendered as they'd play before
            // the swap, were heard to hit together.
            var heardTogether = 0
            if !byHand, span > 0, align.grooves {
                let sw = TransitionBuilder.switchBar(edit.preset, bars: edit.bars, lowSwap: plan.placement.lowSwap)
                func written(room: Double, start: Double, bar: Double) -> TransitionBuilder.Made {
                    TransitionBuilder.make(edit.preset, lanes: Lane.allLanes(), start: start, barSeconds: bar, bars: edit.bars,
                                           vocalBar: max(edit.bars / 2, plan.placement.vocalHandoff), keysClash: keysClash,
                                           lowSwap: plan.placement.lowSwap, drumsLayer: true, drumsLinger: align.groovesAfter,
                                           dropMoment: plan.placement.dropMoment, room: room, loop: loop, loopBack: loopBack)
                }
                func lanes(room: Double, start: Double, bar: Double) -> [Lane] { written(room: room, start: start, bar: bar).lanes }
                var room = 0.0
                if edit.preset == .stemSwap, let sa = saPlays, let sb = bCounted.structure,
                   let pa = AutoPlacement.powers(sa, trim: Float(MixMath.trimDB(a.loaded.analysis))),
                   let pb = AutoPlacement.powers(sb, trim: Float(MixMath.trimDB(b.analysis))) {
                    let q = max(1, edit.bars / 4)
                    room = AutoPlacement.room(TransitionShape(lanes: lanes(room: 0, start: 0, bar: 1), preset: edit.preset, bars: edit.bars),
                                              a: pa, e: edit.entryBar, b: pb, c: cueCounted, from: q, to: max(q + 1, Int(sw)))
                }
                var outgoing = a
                var incoming = SetMix.Track(url: tracks[k].url, loaded: b, map: map, matched: matched, offset: offset + nudge,
                                            envelopes: [:])
                let trial = written(room: room, start: native, bar: blendBar)
                for lane in trial.lanes where lane.stem == .drums {
                    let shifted = lane.envelopes.map { shift($0, by: delta) }
                    if lane.side == .a {
                        outgoing.envelopes[.drums] = merge(outgoing.envelopes[.drums], shifted)
                    } else {
                        incoming.envelopes[.drums] = shifted
                    }
                }
                // (A's loop: its drums as they'll really play.)
                for roll in trial.rolls where roll.side == .a && roll.seamless == true {
                    outgoing.rolls.append(placed(roll, by: delta, on: a))
                }
                let pair = SetMix(tracks: [outgoing, incoming], transitions: [], length: end + 1)
                let frames = Int(Double(edit.bars) * blendBar * sr), swap = min(frames, Int(sw * blendBar * sr))
                func drums(_ track: Int) -> [Float] {
                    let renderer = MixRenderer(snapshot: pair.snapshot(masterGain: 1) { i, stem in i == track && stem == .drums })
                    renderer.setPositionImmediately(Int(start * sr))
                    var l = [Float](repeating: 0, count: frames), r = l
                    renderer.render(left: &l, right: &r, count: frames)
                    vDSP_vadd(l, 1, r, 1, &l, 1, vDSP_Length(frames))
                    return l
                }
                if frames > 0 {
                    let da = drums(0), db = drums(1)
                    // One stretch of the two hitting clearly apart is
                    // heard (there are only two or four to a blend).
                    let beforeA = Array(da[0..<swap]), beforeB = Array(db[0..<swap])
                    let before = BeatAlign.heardLags(a: beforeA, b: beforeB, window: 2 * blendBar)
                    if BeatAlign.flams(before) || BeatAlign.subdivisionClash(a: beforeA, b: beforeB, beatSeconds: blendBar / 4) {
                        align.topsSplit = true
                    }
                    heardTogether = before.count
                    // The same for A's drums playing on under B's after the
                    // swap: where they flam or drift there, they stop on it.
                    let after = BeatAlign.heardLags(a: Array(da[swap...]), b: Array(db[swap...]), window: 2 * blendBar)
                    if BeatAlign.flams(after) || BeatAlign.drifts(before + after) { align.lingerSplit = true }
                }
            }
            /// The sixteenth of each song that plays at master `t`, with
            /// its lines (see `VocalPhrasing.cut`): the blend's bars are
            /// the songs' own; a Wash Out's B plays at its own tempo.
            /// (And how far past that sixteenth `t` really is, in sixteenths.)
            func linesA(_ t: Double) -> (song: TrackStructure, slot: Int, past: Double)? {
                let exact = (t - start) / blendBar * Double(VocalPhrasing.slots)
                return a.loaded.analysis.structure.map {
                    ($0, VocalPhrasing.slots * edit.entryBar + Int(exact.rounded()), exact - exact.rounded())
                }
            }
            func linesB(_ t: Double) -> (song: TrackStructure, slot: Int, past: Double)? {
                let bar = span > 0 ? blendBar : gb.barSeconds
                let exact = (t - start) / bar * Double(VocalPhrasing.slots)
                return bCounted.structure.map {
                    ($0, VocalPhrasing.slots * cueCounted + Int(exact.rounded()), exact - exact.rounded())
                }
            }
            // Where the two whole kits don't sit (or weren't known to), B's
            // hats alone may: rendered as they'd play against A's, both
            // above 6 kHz, two clear windows that don't flam.
            var hats = false
            if !byHand, span > 0, edit.preset == .stemSwap, !align.grooves {
                heardTogether = 0
                let sw = TransitionBuilder.switchBar(edit.preset, bars: edit.bars, lowSwap: plan.placement.lowSwap)
                let trial = TransitionBuilder.make(edit.preset, lanes: Lane.allLanes(), start: native, barSeconds: blendBar,
                                                   bars: edit.bars, vocalBar: max(edit.bars / 2, plan.placement.vocalHandoff),
                                                   keysClash: keysClash, lowSwap: plan.placement.lowSwap, drumsLayer: false,
                                                   drumsLinger: false, dropMoment: plan.placement.dropMoment, loop: loop,
                                                   loopBack: loopBack, hats: true)
                var outgoing = a
                var incoming = SetMix.Track(url: tracks[k].url, loaded: b, map: map, matched: matched, offset: offset + nudge,
                                            envelopes: [:])
                for lane in trial.lanes where lane.stem == .drums {
                    let shifted = lane.envelopes.map { shift($0, by: delta) }
                    if lane.side == .a { outgoing.envelopes[.drums] = merge(outgoing.envelopes[.drums], shifted) }
                    else { incoming.envelopes[.drums] = shifted }
                }
                for roll in trial.rolls where roll.side == .a && roll.seamless == true {
                    outgoing.rolls.append(placed(roll, by: delta, on: a))
                }
                let pair = SetMix(tracks: [outgoing, incoming], transitions: [], length: end + 1)
                let frames = Int(min(sw, Double(edit.bars)) * blendBar * sr)
                /// A track's drums as they'd play, whole or above 6 kHz.
                func hiss(_ track: Int, whole: Bool = false) -> [Float] {
                    let renderer = MixRenderer(snapshot: pair.snapshot(masterGain: 1) { i, stem in i == track && stem == .drums })
                    renderer.setPositionImmediately(Int(start * sr))
                    var l = [Float](repeating: 0, count: frames), r = l
                    renderer.render(left: &l, right: &r, count: frames)
                    if whole {
                        vDSP_vadd(l, 1, r, 1, &l, 1, vDSP_Length(frames))
                        return l
                    }
                    var hp1 = Biquad(), hp2 = Biquad()
                    hp1.set(.highPass(frequency: 6000, q: 0.707), sampleRate: sr)
                    hp2.set(.highPass(frequency: 6000, q: 0.707), sampleRate: sr)
                    hp1.process(&l, &r, count: frames)
                    hp2.process(&l, &r, count: frames)
                    vDSP_vadd(l, 1, r, 1, &l, 1, vDSP_Length(frames))
                    return l
                }
                if frames > Int(4 * blendBar * sr) {
                    let lags = BeatAlign.heardLags(a: hiss(0), b: hiss(1), window: 2 * blendBar)
                    hats = lags.count >= 2 && !BeatAlign.flams(lags)
                    // And B's hats against all of A's kit, as it's heard:
                    // hats that sit with A's hats can still land off its
                    // snare where A's own hats do (34 ms, on two songs
                    // never seen before).
                    // (No window past 10 ms: hats are where a flam is
                    // heard first.)
                    if hats, BeatAlign.heardLags(a: hiss(0, whole: true), b: hiss(1, whole: true), window: 2 * blendBar)
                        .contains(where: { abs($0) > 0.010 }) {
                        hats = false
                    }
                }
            }
            if Self.logLocks, !byHand, span > 0, edit.preset != .echoOut {
                print(String(format: "LOCKLOG\t%d\t%@\t%d\t%d\t%.2f\t%d\t%.2f\t%d\t%d\t%d\t%@ → %@", plan.drumsLock ? 1 : 0,
                             plan.lockEvidence.map { String(format: "%.2f", $0) }.joined(separator: ","),
                             align.grooves ? 1 : 0, (align.votesBefore >= 2 && align.lockBefore > 0.8) ? 1 : 0,
                             align.lockBefore, align.votesBefore, align.lockAfter, align.votesAfter, align.topsSplit ? 1 : 0, heardTogether,
                             SongTitle.of(a.url), SongTitle.of(tracks[k].url)))
            }
            if !byHand, span > 0, plan.drumsLock, !align.grooves {
                broken.insert(PairKey(from: a.url, to: tracks[k].url))
            }
            // The other way round: placed for B's drums not building in,
            // and they sit with A's clearly on the audio. A blend placed
            // for that worst case may not be the best one there is.
            // (Shown by two windows of the kits' hits that agree, or heard:
            // the two rendered as they'd play, hitting together.)
            if !byHand, span > 0, edit.preset != .echoOut, !plan.drumsLock, align.grooves,
               (align.votesBefore >= 2 && align.lockBefore > 0.8) || heardTogether >= 1 {
                locking.insert(PairKey(from: a.url, to: tracks[k].url))
            }
            var vocalIn: Double?, vocalOut: Double?
            var mashup = false
            // Bar (from B's entry) before which B's vocal stays out.
            var vocalFloor = 0.0
            var vocalInKind: String?
            // What A's voice is taken out on ("line", "word"); nil: nothing
            // found to cut on (it's faded if it's singing there).
            var vocalOutKind: String?
            if !byHand, edit.preset == .echoOut {
                // A's voice floats on over the bridge and leaves on a
                // breath in its last bars; B's beat drops with its voice
                // open, or with it joining on its next word.
                // (On a cut it sings up to it, leaving on a line end in the
                // last `AutoPlacement.cutExitBack` bars: A's beat may ride on
                // alone after it.)
                let ahead = edit.bars <= 1 ? 0.0 : 1.0, back = edit.bars <= 1 ? AutoPlacement.cutExitBack : 3.0
                if let vocalsA = a.stems[.vocals], let ref = VocalPhrasing.reference(a.loaded.analysis.structure),
                   let cut = VocalPhrasing.cut(vocalsA, offset: aOffset, reference: ref, opening: false,
                                               target: start - ahead * blendBar, earliest: start - back * blendBar,
                                               latest: start, bar: blendBar, lines: linesA(start - ahead * blendBar)) {
                    vocalOut = (cut.time - start) / blendBar
                    vocalOutKind = cut.kind.rawValue
                }
                // B lands whole: its voice opens with its beat, or a beat
                // before on a pickup. It's never held back while B's song
                // plays and let in on a breath further on (heard as the
                // singer cutting in mid-verse).
                vocalIn = 0
                vocalInKind = "bar"
                if let vocalsB = matched.stems[.vocals], let ref = VocalPhrasing.reference(bCounted.structure),
                   let cut = VocalPhrasing.cut(vocalsB, offset: offset + nudge, reference: ref, opening: true, target: start,
                                               earliest: start - AutoPlacement.pickup * blendBar, latest: start,
                                               bar: blendBar, lines: linesB(start)) {
                    vocalIn = (cut.time - start) / blendBar
                    vocalInKind = cut.kind == .line ? "breath" : cut.kind.rawValue
                }
            }
            if !byHand, span > 0, let vocalsA = a.stems[.vocals], let vocalsB = matched.stems[.vocals] {
                let n = Double(edit.bars), bar = blendBar, beat = bar / 4
                let v = min(n, max(n / 2, Double(plan.placement.vocalHandoff)))
                let sw = TransitionBuilder.switchBar(edit.preset, bars: edit.bars, lowSwap: plan.placement.lowSwap)
                let refA = VocalPhrasing.reference(a.loaded.analysis.structure)
                if loop > 0 {
                    // A's voice goes as its beat starts to loop: on the last
                    // word of the part that ends there (or on the one).
                    let cut = refA.flatMap {
                        VocalPhrasing.cut(vocalsA, offset: aOffset, reference: $0, opening: false, target: start,
                                          earliest: start - AutoPlacement.loopExit.before * bar,
                                          latest: start + AutoPlacement.loopExit.after * bar, bar: bar, lines: linesA(start))
                    }
                    vocalOut = cut.map { ($0.time - start) / bar } ?? 0
                    vocalOutKind = cut?.kind.rawValue
                }
                // A mashup moment: B's vocal sings over A's beat from early
                // in the blend, where placement found it pays off. Only if
                // it can't go wrong as it plays: the grooves lock, B's line
                // starts clean in the window, and A's vocal (if any) has
                // finished a line by then.
                // B's voice has to sit on A's chords, as they play there.
                // Full club mashup preset (16–32 bars): B's vocal sings over A's
                // beat from the start into B's drop on `sw`. Verify chord fit on
                // actual audio; if it clashes, cleanly engage Drum-Bed mode.
                if edit.preset == .mashup {
                    if !keysClash,
                       !Harmony.fits([aStems[.other], aStems[.bass]].compactMap { $0 }, aOffset: aPlays,
                                     [vocalsB], bOffset: offset + nudge,
                                     from: start, to: start + sw * bar) {
                        keysClash = true
                    }
                    let earliestMash = start
                    let latestMash = start + (sw / 2) * bar
                    if let refB = VocalPhrasing.reference(bCounted.structure),
                       let entry = VocalPhrasing.cut(vocalsB, offset: offset + nudge, reference: refB, opening: true,
                                                     target: start, earliest: earliestMash,
                                                     latest: latestMash, bar: bar, lines: linesB(start)) {
                        vocalIn = (entry.time - start) / bar
                        vocalInKind = entry.kind == .line ? "breath" : entry.kind.rawValue
                    } else {
                        let cleanT = VocalPhrasing.cleanNear(vocalsB, offset: offset + nudge, opening: true,
                                                             target: start, earliest: earliestMash,
                                                             latest: latestMash, bar: bar)
                        vocalIn = (cleanT - start) / bar
                        vocalInKind = "bar"
                    }
                    if loop == 0, let refA {
                        let tin = start + (vocalIn ?? 0) * bar
                        // (Not before the blend begins, give or take a breath:
                        // A's voice gone before B is even heard is A's beat
                        // alone with nobody singing. With clean stems that
                        // read as an 11 dB hole the bar before B came in.)
                        if let exit = VocalPhrasing.cut(vocalsA, offset: aOffset, reference: refA, opening: false, target: tin,
                                                        earliest: max(tin - 2 * bar, start - 0.25 * bar), latest: tin,
                                                        bar: bar, lines: linesA(tin)) {
                            vocalOut = (exit.time - start) / bar
                            vocalOutKind = exit.kind.rawValue
                        } else {
                            vocalOut = vocalIn ?? 0
                        }
                    }
                    mashup = true
                } else if plan.placement.mashup, edit.preset == .stemSwap, !keysClash, align.grooves,
                   let refB = VocalPhrasing.reference(bCounted.structure),
                   Harmony.fits([aStems[.other], aStems[.bass]].compactMap { $0 }, aOffset: aPlays,
                                [vocalsB], bOffset: offset + nudge,
                                from: start + n / 4 * bar, to: start + n / 2 * bar) {
                    let window = TransitionBuilder.mashupWindow(bars: edit.bars)
                    if let entry = VocalPhrasing.cut(vocalsB, offset: offset + nudge, reference: refB, opening: true,
                                                     target: start + window.earliest * bar,
                                                     earliest: start + window.earliest * bar,
                                                     latest: start + window.latest * bar, bar: bar, lines: linesB(start + window.earliest * bar)), entry.kind == .line,
                       // B must actually start singing right after `entry.time` —
                       // never cut A's vocal early for a silent-intro "mashup".
                       VocalPhrasing.sounding(vocalsB, offset: offset + nudge, reference: refB, at: entry.time, beat: 0.75 * bar),
                       // (On the start of a part of B's, not a line in the middle of its verse.)
                       linesB(entry.time).map({ $0.song.midPart(at: $0.slot) != true }) ?? true {
                        let tin = entry.time
                        if let refA, loop == 0 {
                            // A's line has to end right before B's starts:
                            // cutting it bars early to fit B in is a hole,
                            // not a mashup.
                            if let exit = VocalPhrasing.cut(vocalsA, offset: aOffset, reference: refA, opening: false, target: tin,
                                                            earliest: tin - bar, latest: tin, bar: bar, lines: linesA(tin)), exit.kind == .line {
                                vocalIn = (tin - start) / bar
                                vocalOut = (exit.time - start) / bar
                                vocalOutKind = exit.kind.rawValue
                                mashup = true
                            }
                        } else {
                            vocalIn = (tin - start) / bar
                            mashup = true
                        }
                        if mashup { vocalInKind = "breath" }
                    }
                }
                /// Where B's voice really sings from once its channel opens
                /// at bar `opening` (which may be the pause before a line):
                /// looked for to the end of the blend, or four bars on.
                func sounds(from opening: Double) -> Double {
                    guard let refB = VocalPhrasing.reference(bCounted.structure) else { return opening }
                    var t = start + opening * bar
                    while t < start + max(opening + 4, n) * bar,
                          !VocalPhrasing.sounding(vocalsB, offset: offset + nudge, reference: refB, at: t, beat: beat) {
                        t += beat
                    }
                    return (t - start) / bar
                }
                /// A's voice can sing on over B's beat from the swap until
                /// bar `until`: its notes sit on B's chords there. Only over
                /// a beat it grooves with: a voice phrased against another
                /// groove sounds off time.
                func carries(until: Double) -> Bool {
                    loop == 0 && !keysClash && (align.grooves || hats || AutoPlacement.carryWithoutGroove) && until > sw
                        && Harmony.fits([vocalsA], aOffset: aOffset,
                                        [matched.stems[.other], matched.stems[.bass]].compactMap { $0 },
                                        bOffset: offset + nudge, from: start + sw * bar, to: start + min(until, n) * bar)
                }
                if !mashup {
                    if let ref = VocalPhrasing.reference(bCounted.structure) {
                        // Before the swap B's voice sings over A's beat and
                        // bass line: only where the grooves lock and it sits
                        // on A's chords (as a mashup must). Otherwise, and
                        // on clashing keys, it waits for the swap.
                        // (Over a beat it grooves with: the two kits lock, or
                        // B's hats were heard to sit with A's kit.)
                        func overA(from first: Double) -> Bool {
                            !keysClash && (align.grooves || hats) && sw > first
                                && Harmony.fits([aStems[.other], aStems[.bass]].compactMap { $0 }, aOffset: aPlays,
                                                [vocalsB], bOffset: offset + nudge,
                                                from: start + first * bar, to: start + sw * bar)
                        }
                        // Where B takes the low end before half-way (A's own
                        // beat left early), B has the floor from there: its
                        // voice may come in on its own beat.
                        // (Over A's beat looped, with A's voice gone, as
                        // early as its melody: a quarter in.)
                        // (Or where A's part ends a quarter in and B's begins
                        // there, as placement planned it.)
                        let q = Int(n) / 4
                        func edge(_ st: TrackStructure?, _ g: Int) -> Float {
                            guard let st else { return 0 }
                            let e = AutoPlacement.phrases(st, boundary: st.boundaryStrength()).edge
                            return g >= 0 && g < e.count ? e[g] : 0
                        }
                        let partsMeet = n >= 16 && edge(a.loaded.analysis.structure, edit.entryBar + q) >= 0.7
                            && edge(bCounted.structure, cueCounted + q) >= 0.7
                        let partStarts = loop > 0
                            && (edge(bCounted.structure, cueCounted) >= 0.4
                                || bCounted.structure?.midPart(at: VocalPhrasing.slots * cueCounted) != true)
                            && (bCounted.structure?.meanActivity(.vocals, bars: cueCounted..<(cueCounted + q)) ?? 0) > 0.3
                        let first = sw < n / 2 ? sw : partStarts && overA(from: 0) ? 0
                            : (loop > 0 || partsMeet) && n >= 16 && overA(from: n / 4) ? n / 4
                            : overA(from: n / 2) ? n / 2 : max(n / 2, sw)
                        vocalFloor = first
                        // Aim for the planned handoff while A still sings
                        // there, but never past the swap: A's voice leaves
                        // there (bar a cappella), so B's arrives there too.
                        // Where A has nothing to sing (or has had to leave on
                        // an early swap), B's next line from its floor.
                        let aSings = saPlays?.isActive(.vocals, bar: edit.entryBar + Int(first)) ?? true
                        let aim = aSings && first >= n / 2 ? min(max(v, first), max(first, sw)) : first
                        // On the breath before a line or, failing that,
                        // in the gap before a word, as near as it comes to
                        // where it's due: where its words were heard, on
                        // the start of a part, waiting for one to the end
                        // of the blend if it must (`AutoPlacement.entryLatest`);
                        // otherwise no more than a couple of bars past it.
                        // Singing straight through, it comes in on the bar
                        // (eased in below).
                        // (From half a bar before it's due where that's
                        // allowed: a line often starts with a pickup
                        // ahead of its bar.)
                        let aSingsAtAim = saPlays?.isActive(.vocals, bar: edit.entryBar + Int(aim)) ?? true
                        let alone = loop > 0 || keysClash || !aSingsAtAim
                        let earliestIn = start + max(0, aim - (keysClash ? 0 : 0.5)) * bar
                        let latestIn = start + AutoPlacement.entryLatest(bCounted.structure, aim: aim, bars: edit.bars, alone: alone) * bar
                        if let cut = VocalPhrasing.cut(vocalsB, offset: offset + nudge, reference: ref, opening: true,
                                                       target: start + aim * bar,
                                                       earliest: earliestIn,
                                                       latest: latestIn,
                                                       bar: bar, lines: linesB(start + aim * bar)) {
                            vocalIn = (cut.time - start) / bar
                            vocalInKind = cut.kind == .line ? "breath" : cut.kind.rawValue
                        } else {
                            let cleanT = VocalPhrasing.cleanNear(vocalsB, offset: offset + nudge, opening: true,
                                                                 target: start + aim * bar,
                                                                 earliest: earliestIn, latest: latestIn, bar: bar)
                            vocalIn = (cleanT - start) / bar
                        }
                    }
                    // A's vocal sings on over B's beat until B's own arrives
                    // (an a cappella over the new song: both are heard), if
                    // its notes sit on B's chords there; otherwise it leaves
                    // as B takes the low end. Where B's own comes in is
                    // where it really does: no line found, it opens on the
                    // bar the builder gives it (never before its floor).
                    // And not where B's channel opens (a pause) but where it
                    // really sings: A's voice isn't cut into a silence that
                    // lasts until B's next line.
                    let untilB = vocalIn.map(sounds(from:)) ?? max(v, vocalFloor.rounded(.up))
                    let acappella = carries(until: untilB)
                    // Otherwise A's voice leaves as B's arrives or B takes
                    // the low end, whichever is first: not at the bar B's
                    // was planned for when B's has been held back to the
                    // swap (beats that don't lock, notes that clash), which
                    // left bars with no voice at all. Clashing keys swap
                    // melodies and voices on the swap, so A's sings until
                    // then over nothing of B's in a key. Never past the
                    // swap unless it's an a cappella (B's beat is under it
                    // there), never before B has come in.
                    // On the end of a line if one ends within a couple of
                    // bars before: further back, a whole line of A's would
                    // go unsung with nobody singing instead, so it sings
                    // up to there and blends out (decided below).
                    // On the breath or the gap between words nearest to that,
                    // between two clauses of its words if one ends in reach:
                    // up to two bars before (`AutoPlacement.exitBack`), or a
                    // little after
                    // (to the end of a word that runs over the bar line)
                    // while B's isn't singing yet.
                    // (At the end of the phrase it's in rather than a bar or two
                    // into the next: see `AutoPlacement.phraseEnd`.)
                    let target = acappella ? untilB : (untilB > sw ? sw : AutoPlacement.phraseEnd(before: min(untilB, sw)))
                    if let refA, loop == 0 {
                        let after = acappella || keysClash ? 0 : target >= sw ? 0.5 : 2
                        // Couple A's backward search window to B's actual singing
                        // start while keeping at least a full bar of reach so real
                        // sentence/clause ends aren't clipped off.
                        let gapBudget = max(0.75, AutoPlacement.exitBack - max(0, untilB - target))
                        let earliestOut = start + max(0, target - min(AutoPlacement.exitBack, gapBudget)) * bar
                        let bTightCap = (vocalIn.map { untilB <= $0 + 0.125 ? $0 : untilB }) ?? untilB
                        // (A may finish its sentence over B's first words:
                        // AutoPlacement.voiceOverlap, never on clashing keys)
                        let ov = keysClash ? 0 : AutoPlacement.voiceOverlap
                        let latestOut = start + min(target + after + ov, max(target, untilB + ov), bTightCap + ov, n) * bar
                        let cut = VocalPhrasing.cut(vocalsA, offset: aOffset, reference: refA, opening: false,
                                                    target: start + target * bar,
                                                    earliest: earliestOut,
                                                    latest: max(earliestOut, latestOut), bar: bar, lines: linesA(start + target * bar))
                        if let cut {
                            vocalOut = (cut.time - start) / bar
                            vocalOutKind = cut.kind.rawValue
                        } else {
                            let fallbackBar = min(max(target.rounded(), 0), max(target, untilB), bTightCap, n)
                            let cleanT = VocalPhrasing.cleanNear(vocalsA, offset: aOffset, opening: false,
                                                                 target: start + fallbackBar * bar,
                                                                 earliest: earliestOut, latest: max(earliestOut, latestOut), bar: bar)
                            vocalOut = (cleanT - start) / bar
                            vocalOutKind = nil
                        }
                    }
                }
            }
            var payoff: [String] = []
            var room = 0.0
            var dropAt: Double?
            var dropDelayBars = 0.0
            var wantsAirSweep = false
            var realizedVocalOut: Double? = vocalOut
            var realizedVocalIn: Double? = vocalIn
            if !byHand {
                // Grooves that won't lock (a swung beat against a straight
                // one) aren't layered: A's beat plays on and B's drums come
                // in whole on the swap.
                let dropMoment = drops
                sinceDrop = dropMoment ? 0 : sinceDrop + 1
                let switchBar = TransitionBuilder.switchBar(edit.preset, bars: edit.bars, lowSwap: plan.placement.lowSwap)
                let rollBeat = dropMoment ? aStems[.drums].flatMap {
                    BeatAlign.snareBeat($0, offset: aPlays, barStart: start + (switchBar - 1) * blendBar,
                                        beat: blendBar / 4)
                } : nil
                // Choose a musical build style matched to the outgoing vocal,
                // snare clarity, and incoming drop energy — never repeating the
                // previous drop moment's style back to back.
                let buildStyle: TransitionBuilder.BuildStyle
                var vocalChopSource: (side: DeckSide, anchor: Double)?
                if !dropMoment {
                    buildStyle = .snareRoll
                } else {
                    let aSingsIntoDrop = edit.preset != .mashup && loop == 0 && (vocalOut ?? switchBar) >= switchBar - 0.5
                        && (a.stems[.vocals].flatMap { vA in
                            VocalPhrasing.reference(a.loaded.analysis.structure).map { ref in
                                VocalPhrasing.sounding(vA, offset: aOffset, reference: ref,
                                                       at: start + (switchBar - 1) * blendBar, beat: blendBar)
                            }
                        } ?? false)
                    let bSingsIntoDrop = edit.preset == .mashup
                        && (matched.stems[.vocals].flatMap { vB in
                            VocalPhrasing.reference(bCounted.structure).map { ref in
                                VocalPhrasing.sounding(vB, offset: offset + nudge, reference: ref,
                                                       at: start + (switchBar - 1) * blendBar, beat: blendBar)
                            }
                        } ?? false)
                    let bVocalHookAtDrop = (vocalIn ?? .infinity) <= switchBar + 0.25 && (bCounted.structure.map { sb in
                        let swBar = cueCounted + Int(switchBar.rounded())
                        return sb.meanActivity(.vocals, bars: swBar..<(swBar + 1)) >= 0.45
                            && sb.meanActivity(.other, bars: swBar..<(swBar + 1)) >= 0.30
                            && sb.meanLoudness(bars: swBar..<(swBar + 1)) >= sb.referenceLoudness - 3.8
                    } ?? false)
                    let canFakeout = allowFakeout && edit.bars >= 8 && switchBar + 2 <= Double(edit.bars) && bVocalHookAtDrop
                    // Vocal-chop stutter candidate: prefer B's iconic upcoming
                    // hook word (pulling A's vocal out cleanly at a line end
                    // before `switchBar - 1.0` if available), or chop A's own
                    // active word near `switchBar - 1.0`.
                    var bChopEarlyOut: (bar: Double, kind: String)?
                    if moves.contains(.gates), !keysClash, edit.bars >= 8, switchBar >= 4 {
                        if !bSingsIntoDrop, (vocalIn ?? switchBar) >= switchBar - 0.125,
                           let vocalsB = matched.stems[.vocals],
                           let refB = VocalPhrasing.reference(bCounted.structure) {
                            var aClear = !aSingsIntoDrop && (vocalOut ?? switchBar) <= switchBar - 1.0
                            if !aClear && loop == 0, let vocalsA = a.stems[.vocals],
                               let refA = VocalPhrasing.reference(a.loaded.analysis.structure) {
                                // Check if A has a clean line/word end between s-2 and s-1
                                // so B's upcoming hook word can stutter solo in s-1..s!
                                if let earlyCut = VocalPhrasing.cut(vocalsA, offset: aOffset, reference: refA, opening: false,
                                                                    target: start + (switchBar - 1.0) * blendBar,
                                                                    earliest: start + max(0, switchBar - 2.0) * blendBar,
                                                                    latest: start + (switchBar - 1.0) * blendBar,
                                                                    bar: blendBar, lines: linesA(start + (switchBar - 1.0) * blendBar)),
                                   earlyCut.kind == .line || earlyCut.kind == .word {
                                    bChopEarlyOut = ((earlyCut.time - start) / blendBar, earlyCut.kind.rawValue)
                                    aClear = true
                                }
                            }
                            if aClear {
                                var hookAt = max(switchBar, vocalIn ?? switchBar)
                                if let words = bCounted.structure?.wordSpans, words.count >= 2 {
                                    let slots = Double(VocalPhrasing.slots)
                                    let baseSlot = (Double(cueCounted) + hookAt) * slots
                                    for i in stride(from: 0, to: words.count - 1, by: 2) where words[i] >= baseSlot - 2 && words[i] <= baseSlot + 16 {
                                        hookAt = max(switchBar, words[i] / slots - Double(cueCounted))
                                        break
                                    }
                                }
                                if VocalPhrasing.sounding(vocalsB, offset: offset + nudge, reference: refB,
                                                          at: start + hookAt * blendBar, beat: 0.5 * blendBar) {
                                    vocalChopSource = (side: .b, anchor: hookAt)
                                }
                            }
                        }
                        if vocalChopSource == nil, !bSingsIntoDrop, loop == 0, (vocalOut ?? switchBar) >= switchBar - 0.5,
                           let vocalsA = a.stems[.vocals],
                           let refA = VocalPhrasing.reference(a.loaded.analysis.structure) {
                            var wordAt = switchBar - 1.0
                            if let words = a.loaded.analysis.structure?.wordSpans, words.count >= 2 {
                                let slots = Double(VocalPhrasing.slots)
                                let targetSlot = (Double(edit.entryBar) + switchBar - 1.0) * slots
                                for i in stride(from: 0, to: words.count - 1, by: 2) where words[i] >= targetSlot - 8 && words[i] <= targetSlot + 4 {
                                    wordAt = words[i] / slots - Double(edit.entryBar)
                                    break
                                }
                            }
                            if VocalPhrasing.sounding(vocalsA, offset: aOffset, reference: refA,
                                                      at: start + wordAt * blendBar, beat: 0.5 * blendBar) {
                                vocalChopSource = (side: .a, anchor: wordAt)
                            }
                        }
                    }
                    let aEnergy = SetOrdering.energy(a.loaded.analysis)
                    let canJuggle = moves.contains(.gates) && align.grooves && !keysClash && edit.bars >= 8
                        && switchBar >= 4 && !aSingsIntoDrop && !bSingsIntoDrop
                        && aEnergy >= 0.65 && bEnergy >= 0.70
                    // Backbone = clean, timeless musical DJ builds (bass pull,
                    // filter/reverb riser, a cappella break, underwater filter
                    // slam, echo freeze, snare roll). Flashier stunts (fakeout,
                    // vocal chop, beat juggle, turntable drops) are rare earned
                    // highlights rather than the default every drop.
                    let preferred: [TransitionBuilder.BuildStyle]
                    if aSingsIntoDrop || bSingsIntoDrop {
                        preferred = [.acappellaBreak, .riser, .bassDrop, .filterSlam, .echoFreeze, .snareRoll]
                    } else if rollBeat != nil {
                        preferred = [.bassDrop, .riser, .filterSlam, .echoFreeze, .snareRoll, .loopHalve, .polyRoll, .stutterGate]
                    } else {
                        preferred = [.bassDrop, .riser, .filterSlam, .echoFreeze, .loopHalve, .polyRoll, .stutterGate]
                    }
                    var usable = moves.contains(.gates) ? preferred
                        : preferred.filter { $0 != .stutterGate && $0 != .polyRoll && $0 != .vocalChop && $0 != .beatJuggle && $0 != .echoFreeze && $0 != .filterSlam }
                    if usable.isEmpty { usable = [.bassDrop, .riser, .snareRoll] }
                    let fresh = usable.filter { !recentBuildStyles.contains($0) }
                    let varied = fresh.isEmpty ? usable.filter { $0 != recentBuildStyles.last } : fresh
                    let pool = varied.isEmpty ? usable : varied
                    let canTurntableDrop = allowTurntableDrop && !aSingsIntoDrop && !bSingsIntoDrop
                        && (vocalOut ?? switchBar) <= switchBar - 0.5 && bEnergy >= 0.60
                    let slot = dropIndex % 6
                    if slot == 2 && canFakeout && !recentBuildStyles.contains(.fakeoutDrop) {
                        buildStyle = .fakeoutDrop
                    } else if slot == 4 && vocalChopSource != nil && vocalChopSource?.side == .b && !recentBuildStyles.contains(.vocalChop) {
                        buildStyle = .vocalChop
                    } else if slot == 5 && canTurntableDrop && !recentBuildStyles.contains(.spinbackDrop) && !recentBuildStyles.contains(.brakeDrop) {
                        buildStyle = (dropIndex % 2 == 0) ? .spinbackDrop : .brakeDrop
                    } else if slot == 3 && canJuggle && !recentBuildStyles.contains(.beatJuggle) {
                        buildStyle = .beatJuggle
                    } else {
                        let window = min(5, pool.count)
                        buildStyle = pool[dropIndex % window]
                    }
                    dropIndex += 1
                    // If we chose a B-hook vocal chop using an earlier clean line
                    // end in A, apply that exit now so A exits cleanly before B stutters.
                    if buildStyle == .vocalChop, vocalChopSource?.side == .b, let early = bChopEarlyOut {
                        vocalOut = early.bar
                        vocalOutKind = early.kind
                    }
                    rememberStyle(buildStyle)
                }
                sinceFakeout = (dropMoment && buildStyle == .fakeoutDrop) ? 0 : sinceFakeout + 1
                sinceTurntable = (dropMoment && (buildStyle == .spinbackDrop || buildStyle == .brakeDrop)) ? 0 : sinceTurntable + 1
                // Word-aligned ghost-hook vocal tease: on 8+ bar harmonic blends
                // where A's vocal is silent (or has already exited!) before the
                // swap and B has a singing hook landing near the swap whose notes
                // fit A's actual chords AT `teaseAt`, preview a complete word/phrase
                // (1–3 beats) of B's vocal through a radio filter + echo early.
                var vocalTease: (at: Double, from: Double, duration: Double)?
                if allowTease, !(dropMoment && buildStyle == .vocalChop && vocalChopSource?.side == .b),
                   edit.preset == .stemSwap || edit.preset == .dropSwap,
                   edit.bars >= 8, !keysClash, !mashup, switchBar >= 4,
                   let vocalsA = a.stems[.vocals], let vocalsB = matched.stems[.vocals],
                   let refA = VocalPhrasing.reference(a.loaded.analysis.structure),
                   let refB = VocalPhrasing.reference(bCounted.structure) {
                    var hookFrom = vocalIn ?? switchBar
                    // Advance past any leading breath at `vocalIn` onto the actual
                    // first sung word/sixteenth so the tease grabs real vocal audio.
                    let slotSec = blendBar / Double(VocalPhrasing.slots)
                    if let words = bCounted.structure?.wordSpans, words.count >= 2 {
                        let slots = Double(VocalPhrasing.slots)
                        let baseSlot = (Double(cueCounted) + hookFrom) * slots
                        for i in stride(from: 0, to: words.count - 1, by: 2) {
                            let ws = words[i]
                            if ws >= baseSlot - 0.5 && ws <= baseSlot + 8 {
                                hookFrom = max(hookFrom, ws / slots - Double(cueCounted))
                                break
                            }
                        }
                    } else {
                        var step = 0
                        while step < 8, !VocalPhrasing.sounding(vocalsB, offset: offset + nudge, reference: refB,
                                                                at: start + hookFrom * blendBar + Double(step) * slotSec,
                                                                beat: slotSec) { step += 1 }
                        hookFrom += Double(step) / Double(VocalPhrasing.slots)
                    }
                    let bSingsAtHook = VocalPhrasing.sounding(vocalsB, offset: offset + nudge, reference: refB,
                                                              at: start + hookFrom * blendBar,
                                                              beat: 0.5 * blendBar)
                    // Compare A's chords WHERE THE TEASE PLAYS (`teaseAt`) against
                    // B's vocal WHERE THE HOOK IS SAMPLED (`hookFrom`), checking both
                    // scale clash and note-against-note roughness.
                    func teaseFits(at teaseAt: Double) -> Bool {
                        let aMuted = vocalOut.map { teaseAt >= $0 + 0.125 } ?? false
                        if !aMuted, VocalPhrasing.sounding(vocalsA, offset: aOffset, reference: refA,
                                                           at: start + (teaseAt - 0.0625) * blendBar,
                                                           beat: 0.75 * blendBar) { return false }
                        guard let ca = Harmony.chroma([aStems[.other], aStems[.bass]].compactMap { $0 }, offset: aPlays,
                                                      from: start + teaseAt * blendBar, to: start + (teaseAt + 1) * blendBar),
                              let cb = Harmony.chroma([vocalsB], offset: offset + nudge,
                                                      from: start + hookFrom * blendBar, to: start + (hookFrom + 1) * blendBar)
                        else { return true }
                        return Harmony.fits(ca, cb) && Harmony.roughness(ca, cb) <= Harmony.roughTolerance
                    }
                    // Wherever A leaves a clean bar, nearest four before the swap.
                    let spot = [4.0, 3, 2, 5, 6].map { switchBar - $0 }.first {
                        $0 >= 0.5 && hookFrom >= $0 + 1.5 && teaseFits(at: $0)
                    }
                    if bSingsAtHook, let teaseAt = spot {
                        // Snap duration (0.25…0.75 bars) to a real word end in B so
                        // the ghost tease never slices mid-word.
                        var dur = 0.5
                        if let words = bCounted.structure?.wordSpans, words.count >= 2 {
                            let slots = Double(VocalPhrasing.slots)
                            let hookSlot = (Double(cueCounted) + hookFrom) * slots
                            var bestEnd: Double?
                            for i in stride(from: 0, to: words.count - 1, by: 2) {
                                let we = words[i + 1]
                                let spanBars = (we - hookSlot) / slots
                                if spanBars >= 0.25 && spanBars <= 0.75 {
                                    bestEnd = spanBars
                                } else if spanBars > 0.75 {
                                    break
                                }
                            }
                            if let snapped = bestEnd { dur = snapped }
                        }
                        vocalTease = (at: teaseAt, from: hookFrom, duration: dur)
                    }
                }
                sinceTease = vocalTease != nil ? 0 : sinceTease + 1
                // Adaptive vocal echo send: full (0.78) when A is actively
                // singing into its exit, gentler (0.45) when A already ends
                // into a 2+ beat natural pause so we don't amplify bleed.
                let vocalSend: Double = {
                    guard let vocalsA = a.stems[.vocals],
                          let refA = VocalPhrasing.reference(a.loaded.analysis.structure) else { return 0.78 }
                    let exitBar = vocalOut ?? (edit.preset == .echoOut ? -0.125 : switchBar)
                    let beat = blendBar / 4
                    let recent = VocalPhrasing.sounding(vocalsA, offset: aOffset, reference: refA,
                                                        at: start + exitBar * blendBar - 2 * beat, beat: 2 * beat)
                    return recent ? 0.78 : 0.45
                }()
                // Word-targeted vocal echo throw: find where the last sung
                // word before `vocalOut` begins so only that word echoes out.
                let vocalThrowStart: Double? = vocalOut.flatMap { outBar in
                    guard let words = a.loaded.analysis.structure?.wordSpans, words.count >= 2 else { return nil }
                    let slots = Double(VocalPhrasing.slots)
                    let exitSlot = Double(edit.entryBar) * slots + outBar * slots
                    var lastStart: Double?
                    for i in stride(from: 0, to: words.count - 1, by: 2) {
                        let ws = words[i], we = words[i + 1]
                        if ws < exitSlot - 0.5 && we <= exitSlot + 1.5 {
                            lastStart = ws
                        } else if ws >= exitSlot {
                            break
                        }
                    }
                    guard let ws = lastStart else { return nil }
                    let wordBar = (ws - Double(edit.entryBar) * slots) / slots
                    // Keep within 0.5 to 2 beats before exit.
                    return min(outBar - 0.125, max(outBar - 0.5, wordBar))
                }
                // During a mashup, pocket A's melody under B's vocal so A's
                // lead never fights B's singer.
                var mashupUnder = 0.0
                if mashup, let sa = saPlays, let sb = bCounted.structure,
                   let pa = AutoPlacement.powers(sa, trim: Float(MixMath.trimDB(a.loaded.analysis))),
                   let pb = AutoPlacement.powers(sb, trim: Float(MixMath.trimDB(b.analysis))) {
                    let from = Int((vocalIn ?? Double(edit.bars) / 4).rounded(.down))
                    mashupUnder = AutoPlacement.under(a: pb, e: cueCounted, b: pa, c: edit.entryBar,
                                                      from: max(0, from), to: max(from + 1, Int(switchBar.rounded(.up))))
                }
                var holdMelody = plan.placement.holdMelody
                var carryMelody = (plan.placement.carry || loop > 0) && !keysClash && !mashup
                func make(outFade: Double, inFade: Double, room: Double, start: Double? = nil,
                          barSeconds: Double? = nil, voiceStep: Double = 0,
                          underUntil: Double? = nil) -> TransitionBuilder.Made {
                    TransitionBuilder.make(edit.preset, lanes: Lane.allLanes(), start: start ?? ga.downbeat(edit.entryBar),
                                           barSeconds: barSeconds ?? blendBar, bars: edit.bars,
                                           vocalBar: mashup ? plan.placement.vocalHandoff
                                               : max(edit.bars / 2, plan.placement.vocalHandoff, Int(vocalFloor.rounded(.up))),
                                           keysClash: keysClash, lowSwap: plan.placement.lowSwap,
                                           drumsLayer: align.grooves, drumsLinger: align.groovesAfter,
                                           vocalIn: vocalIn, vocalOut: vocalOut,
                                           mashup: mashup, dropMoment: dropMoment, rollBeat: rollBeat,
                                           vocalOutFade: outFade, vocalInFade: inFade, room: room,
                                           carry: carryMelody, under: under,
                                           loop: loop, loopBack: loopBack, hats: hats, voiceStep: voiceStep,
                                           underUntil: underUntil, buildStyle: buildStyle,
                                           vocalThrowStart: vocalThrowStart, mashupUnder: mashupUnder,
                                           vocalSend: vocalSend, vinylBrake: vinylBrake, spinback: spinback,
                                           acapellaBridge: acapellaBridge, vocalTease: vocalTease,
                                           holdMelody: holdMelody, vocalChop: vocalChopSource)
                }
                // B's melody plays under A's voice for as long as A sings,
                // from the two songs' levels there, and steps up as the
                // voice leaves.
                var under = 0.0
                if (edit.preset == .stemSwap || edit.preset == .longBlend || edit.preset == .dropSwap), !keysClash, !mashup, let sa = saPlays,
                   let sb = bCounted.structure,
                   let pa = AutoPlacement.powers(sa, trim: Float(MixMath.trimDB(a.loaded.analysis))),
                   let pb = AutoPlacement.powers(sb, trim: Float(MixMath.trimDB(b.analysis))) {
                    let rawUnder = AutoPlacement.under(a: pa, e: edit.entryBar, b: pb, c: cueCounted, from: max(1, edit.bars / 4),
                                                       to: Int((vocalOut ?? switchBar).rounded(.up)))
                    under = carryMelody ? min(rawUnder, 4) : rawUnder
                }
                // Room for B: A's EQ gives way as much as B's parts need to
                // be heard, judged on the blend as it will play (B through
                // its entry filters, its drums in or not, A's voice on).
                if (edit.preset == .stemSwap || edit.preset == .longBlend), let sa = saPlays, let sb = bCounted.structure,
                   let pa = AutoPlacement.powers(sa, trim: Float(MixMath.trimDB(a.loaded.analysis))),
                   let pb = AutoPlacement.powers(sb, trim: Float(MixMath.trimDB(b.analysis))) {
                    let q = max(1, edit.bars / 4)
                    let plain = TransitionShape(lanes: make(outFade: 0, inFade: 0, room: 0, start: 0, barSeconds: 1).lanes,
                                                preset: edit.preset, bars: edit.bars)
                    room = AutoPlacement.room(plain, a: pa, e: edit.entryBar, b: pb, c: cueCounted, from: q,
                                              to: max(q + 1, Int(switchBar)))
                }
                // Post-placement clutter check: if the realized vocal/melody
                // timings (e.g. a mashup fallback or early vocal entry) still
                // stack 3+ leads for 2+ bars, let A's melody make way early
                // (`carryMelody`) whenever it reduces clutter without opening a dip.
                if edit.preset == .stemSwap, !keysClash, !mashup, !carryMelody, let sa = saPlays,
                   let sb = bCounted.structure,
                   let pa = AutoPlacement.powers(sa, trim: Float(MixMath.trimDB(a.loaded.analysis))),
                   let pb = AutoPlacement.powers(sb, trim: Float(MixMath.trimDB(b.analysis))) {
                    func evalCarry(_ enable: Bool) -> (busy: Int, minLevel: Float, together: Int) {
                        let prevCarry = carryMelody, prevUnder = under
                        carryMelody = enable
                        if enable { under = min(under, 4) }
                        let shape = TransitionShape(lanes: make(outFade: 0, inFade: 0, room: room, start: 0, barSeconds: 1).lanes,
                                                    preset: edit.preset, bars: edit.bars)
                        let range = shape.first..<shape.last
                        let busyCount = range.filter { shape.busy($0, a: pa, e: edit.entryBar, b: pb, c: cueCounted) }.count
                        let minLvl = range.map { shape.mixLevel($0, a: pa, e: edit.entryBar, b: pb, c: cueCounted) }.min() ?? 0
                        let tog = range.filter { shape.together($0, a: pa, e: edit.entryBar, b: pb, c: cueCounted) }.count
                        carryMelody = prevCarry; under = prevUnder
                        return (busyCount, minLvl, tog)
                    }
                    let plain = evalCarry(false)
                    if plain.busy >= 2 {
                        let carried = evalCarry(true)
                        if carried.busy < plain.busy, carried.minLevel >= plain.minLevel - 1.0,
                           carried.together >= min(plain.together, 4) {
                            carryMelody = true
                            under = min(under, 4)
                        }
                    }
                }
                // Both voices are cut, never faded: on a breath or between
                // two words wherever they have one near (found above), and
                // otherwise on the downbeat itself, the way a DJ takes a
                // voice out on the one with its last words thrown into the
                // echo, and opens the next on the one of its phrase. A voice
                // faded down through a sentence is a crossfade; a cut on the
                // beat is a decision.
                let bar = blendBar, beat = bar / 4
                // A's melody isn't let go before the swap where what B plays
                // there, through its filters, can't fill in for it: that was
                // the set's deepest dips. Judged on the automation itself,
                // with and without the hold.
                if edit.preset == .stemSwap, !keysClash, !mashup, let sa = saPlays, let sb = bCounted.structure,
                   let pa = AutoPlacement.powers(sa, trim: Float(MixMath.trimDB(a.loaded.analysis))),
                   let pb = AutoPlacement.powers(sb, trim: Float(MixMath.trimDB(b.analysis))) {
                    let from = Int(TransitionBuilder.melodyDissolve(.stemSwap, bars: edit.bars, switchAt: switchBar,
                                                                    carry: carryMelody).rounded(.down))
                    let to = Int(switchBar.rounded(.up))
                    if to > from {
                        func eval(hold: Bool) -> (levels: [Float], highLevels: [Float], busy: Int) {
                            holdMelody = hold
                            let shape = TransitionShape(lanes: make(outFade: 0, inFade: 0, room: room, start: 0, barSeconds: 1).lanes,
                                                        preset: edit.preset, bars: edit.bars)
                            let spanLo = max(from, shape.first)
                            let span = spanLo..<max(spanLo, min(to, shape.last))
                            let lvls = span.map { shape.mixLevel($0, a: pa, e: edit.entryBar, b: pb, c: cueCounted) }
                            let hLvls = span.map { shape.highLevel($0, a: pa, e: edit.entryBar, b: pb, c: cueCounted) }
                            let busyCount = (shape.first..<shape.last).filter {
                                shape.busy($0, a: pa, e: edit.entryBar, b: pb, c: cueCounted)
                            }.count
                            return (lvls, hLvls, busyCount)
                        }
                        let plain = eval(hold: false), held = eval(hold: true)
                        let before = (0..<max(1, from)).compactMap { k -> Float? in
                            let bar = edit.entryBar + k
                            guard bar < (pa[.drums]?.count ?? 0) else { return nil }
                            let power = StemKind.allCases.reduce(Float(0)) { $0 + (pa[$1]?[bar].high ?? 0) + (pa[$1]?[bar].low ?? 0) }
                            return 10 * log10(max(power, 1e-9))
                        }.max()
                        let beforeHigh = (0..<max(1, from)).compactMap { k -> Float? in
                            let bar = edit.entryBar + k
                            guard bar < (pa[.drums]?.count ?? 0) else { return nil }
                            let power = StemKind.allCases.reduce(Float(0)) { $0 + (pa[$1]?[bar].high ?? 0) }
                            return 10 * log10(max(power, 1e-9))
                        }.max()
                        if let lowPlain = plain.levels.min(), let lowHigh = plain.highLevels.min(),
                           let before, let beforeHigh, !plain.levels.isEmpty, plain.levels.count == held.levels.count {
                            let gain = zip(plain.levels, held.levels).reduce(Float(0)) { $0 + ($1.1 - $1.0) } / Float(plain.levels.count)
                            let highGain = zip(plain.highLevels, held.highLevels).reduce(Float(0)) { $0 + ($1.1 - $1.0) } / Float(plain.highLevels.count)
                            // Hold A's melody whenever it closes a real total or
                            // above-150-Hz dip without adding busy clutter.
                            let closesTotal = lowPlain < before - Self.melodyHoleDB && gain >= Self.melodyHoldGainDB
                            let closesHigh = lowHigh < beforeHigh - (Self.melodyHoleDB + 0.5) && highGain >= Self.melodyHoldGainDB
                            holdMelody = (closesTotal || closesHigh) && held.busy <= plain.busy
                        } else {
                            holdMelody = false
                        }
                    }
                }
                var made = make(outFade: 0, inFade: 0, room: room)
                // Acoustic hot-cut safeguard: if either realized vocal cut
                // still lands inside hot singing (no clean breath in reach, e.g.
                // continuous layered vocals), use a crisp musical fade into the
                // echo / onto the beat instead of guillotining a syllable.
                var outFade = 0.0, inFade = 0.0
                if let exit = made.vocalExit, let vocalsA = a.stems[.vocals] {
                    let hotOut = VocalPhrasing.cutHotness(vocalsA, offset: aOffset, at: start + exit * blendBar,
                                                          opening: false, bar: blendBar)
                    // (Never longer than the time A has sung in the blend:
                    // a fade can't start before bar 0.)
                    if hotOut > -14, exit > 0 { outFade = min(0.25, max(0.125, exit / 2), exit) }
                }
                if let entry = made.vocalEntry, let vocalsB = matched.stems[.vocals] {
                    let hotIn = VocalPhrasing.cutHotness(vocalsB, offset: offset + nudge, at: start + entry * blendBar,
                                                         opening: true, bar: blendBar)
                    if hotIn > -12 { inFade = 0.125 }
                }
                var voiceStep = 0.0, underUntil: Double?
                // The two voices met at one level where they change hands
                // (see `TransitionBuilder.voiceStep`), judged where the
                // builder put them.
                if let out = made.vocalExit, let vin = made.vocalEntry,
                   let vocalsA = a.stems[.vocals], let vocalsB = matched.stems[.vocals],
                   let refA = VocalPhrasing.reference(a.loaded.analysis.structure),
                   let refB = VocalPhrasing.reference(bCounted.structure),
                   let step = VocalPhrasing.step(a: vocalsA, offsetA: aOffset, out: start + out * blendBar,
                                                 trimA: MixMath.trimDB(a.loaded.analysis), referenceA: refA,
                                                 b: vocalsB, offsetB: offset + nudge, vin: start + vin * blendBar,
                                                 trimB: MixMath.trimDB(b.analysis), referenceB: refB,
                                                 beat: blendBar / 4) {
                    if TransitionBuilder.voiceMatch(abs(step)) != nil { voiceStep = step }
                }
                // Where A's voice stops bars before it's cut (its own pause),
                // B's melody needn't stay under it: from the bar after its
                // last sung beat.
                if under > 0.25, let exit = made.vocalExit, let vocalsA = a.stems[.vocals],
                   let refA = VocalPhrasing.reference(a.loaded.analysis.structure) {
                    var k = 0
                    while Double(k + 1) / 4 < exit,
                          !VocalPhrasing.sounding(vocalsA, offset: aOffset, reference: refA,
                                                  at: start + (exit - Double(k + 1) / 4) * bar, beat: beat) { k += 1 }
                    let lift = (exit - Double(k) / 4).rounded(.up)
                    if exit - lift >= 1 { underUntil = lift }
                }
                if voiceStep != 0 || underUntil != nil || outFade > 0 || inFade > 0 {
                    made = make(outFade: outFade, inFade: inFade, room: room, voiceStep: voiceStep, underUntil: underUntil)
                }
                realizedVocalOut = made.vocalExit
                realizedVocalIn = made.vocalEntry
                // (The builder may have moved the exit off the cut found: then
                // it's judged where it ended up.)
                let onCut = vocalOutKind != nil && made.vocalExit.map { abs($0 - (vocalOut ?? .infinity)) < 1e-6 } ?? false
                if let exit = made.vocalExit {
                    let singing = a.stems[.vocals].flatMap { vocalsA in
                        VocalPhrasing.reference(a.loaded.analysis.structure).map { ref in
                            VocalPhrasing.sounding(vocalsA, offset: aOffset, reference: ref, at: start + exit * bar, beat: beat / 2)
                        }
                    } ?? false
                    vocalOutKind = onCut ? vocalOutKind : singing ? "bar" : "line"
                } else {
                    vocalOutKind = nil
                }
                if let entry = made.vocalEntry, let vocalsB = matched.stems[.vocals],
                   let ref = VocalPhrasing.reference(bCounted.structure) {
                    let singing = VocalPhrasing.sounding(vocalsB, offset: offset + nudge, reference: ref,
                                                         at: start + entry * bar - beat / 2, beat: beat / 2)
                    vocalInKind = vocalInKind ?? (singing ? "bar" : "grid")
                } else {
                    vocalInKind = nil
                }
                edit.lanes = Self.snapHardSwitches(made.lanes, aStems: aStems, aOffset: aPlays,
                                                   bStems: matched.stems, bOffset: offset + nudge, delta: delta)
                edit.rolls = made.rolls
                // A's own drums dropping out before B's beat is in: A's last
                // bars of beat loop on over the gap (see `drumBridge`).
                // (Without, Can't Hold Us broke down a bar into its blend
                // with Pump It's beat three bars off: three bars of no beat.)
                if (edit.preset == .stemSwap || edit.preset == .mashup), loop == 0, let sa = saPlays,
                   let bridge = TransitionBuilder.drumBridge(a: sa, entry: edit.entryBar, b: bCounted.structure, cue: cueCounted,
                                                             bars: edit.bars, bDrumsFrom: align.grooves ? 0 : switchBar,
                                                             until: switchBar) {
                    let from = ga.downbeat(edit.entryBar) + Double(bridge.from) * blendBar - TransitionBuilder.loopLead
                    edit.rolls.append(Roll(side: .a, stem: .drums, start: from,
                                           end: ga.downbeat(edit.entryBar) + Double(bridge.to) * blendBar - TransitionBuilder.loopLead,
                                           anchor: ga.downbeat(edit.entryBar) + Double(bridge.source) * blendBar - TransitionBuilder.loopLead,
                                           length: Double(bridge.length) * blendBar,
                                           seamless: true))
                }
                payoff = plan.placement.payoff.filter { !$0.hasPrefix("mashup") && $0 != "roll into the drop" }
                if edit.preset == .mashup {
                    payoff.append(keysClash
                        ? "drum-bed mashup: B sings over A's beat"
                        : "club mashup: B sings over A's groove (\(edit.bars) bars)")
                } else if mashup {
                    payoff.append("mashup: B sings over A's beat")
                }
                if dropMoment {
                    let styleNote: String
                    switch buildStyle {
                    case .snareRoll: styleNote = "roll into the drop"
                    case .loopHalve: styleNote = "loop-halve into the drop"
                    case .riser: styleNote = "riser into the drop"
                    case .bassDrop: styleNote = "bass pull into the drop"
                    case .acappellaBreak: styleNote = "a cappella break into the drop"
                    case .fakeoutDrop: styleNote = "fakeout drop"
                    case .stutterGate: styleNote = "stutter gate into the drop"
                    case .polyRoll: styleNote = "3/16 poly-roll into the drop"
                    case .spinbackDrop: styleNote = "spinback into the drop"
                    case .brakeDrop: styleNote = "vinyl brake into the drop"
                    case .vocalChop: styleNote = "vocal chop into the drop"
                    case .beatJuggle: styleNote = "beat juggle into the drop"
                    case .echoFreeze: styleNote = "echo freeze into the drop"
                    case .filterSlam: styleNote = "underwater filter slam into the drop"
                    }
                    payoff.append(styleNote)
                    dropAt = start + switchBar * blendBar
                    dropDelayBars = buildStyle == .fakeoutDrop ? 1.0 : 0.0
                    switch buildStyle {
                    case .riser, .snareRoll, .loopHalve, .fakeoutDrop, .filterSlam:
                        wantsAirSweep = true
                    case .bassDrop, .acappellaBreak, .stutterGate, .polyRoll,
                         .spinbackDrop, .brakeDrop, .vocalChop, .beatJuggle, .echoFreeze:
                        wantsAirSweep = false
                    }
                }
                if vinylBrake { payoff.append("vinyl brake") }
                if spinback { payoff.append("spinback") }
                if acapellaBridge { payoff.append("a cappella tempo bridge") }
                if vocalTease != nil { payoff.append("vocal tease") }
                if plan.placement.carry && !keysClash && !mashup { payoff.append("A's beat carries B in") }
                if loop > 0 { payoff.append("A's beat loops under B") }
            } else {
                // A hand-shaped transition's roll counts too: the next
                // automatic one isn't a second in a row.
                sinceDrop = edit.rolls.contains { $0.seamless != true } ? 0 : sinceDrop + 1
            }
            var incoming = SetMix.Track(url: tracks[k].url, loaded: b, map: map, matched: matched, offset: offset + nudge,
                                        envelopes: [:])
            // (What it writes on the outgoing song is kept too, for the
            // next build to take over: see `Transition.made`.)
            var outgoing: [StemKind: [Envelope]] = [:], outgoingRolls: [Roll] = []
            for lane in edit.lanes {
                let shifted = lane.envelopes.map { shift($0, by: delta) }
                if lane.side == .a {
                    planned[k - 1].envelopes[lane.stem] = merge(planned[k - 1].envelopes[lane.stem], shifted)
                    outgoing[lane.stem] = shifted
                } else {
                    incoming.envelopes[lane.stem] = shifted
                }
            }
            for roll in edit.rolls {
                if roll.side == .a {
                    planned[k - 1].rolls.append(placed(roll, by: delta, on: a))
                    outgoingRolls.append(placed(roll, by: delta, on: a))
                } else {
                    incoming.rolls.append(roll.shifted(by: delta))
                }
            }
            incoming.incoming = (incoming.envelopes, incoming.rolls)
            let settled = map.hasGlide ? offset + nudge + map.rampEnd / sr : end
            planned.append(incoming)
            transitions.append(.init(from: k - 1, to: k, plan: plan, edit: edit, isEdited: isEdited, start: start,
                                     end: end, settled: settled, barSeconds: blendBar, delta: delta,
                                     entryRange: entryRange, nudge: nudge, grooveLock: align.lock, grooveLags: align.lags,
                                     drumsLayered: align.grooves, drumsLinger: align.groovesAfter, hatsLayered: hats,
                                     vocalOut: realizedVocalOut.map { start + $0 * blendBar },
                                     vocalIn: realizedVocalIn.map { start + $0 * blendBar }, payoff: payoff, dropAt: dropAt,
                                     dropDelayBars: dropDelayBars, wantsAirSweep: wantsAirSweep,
                                     vocalInKind: vocalInKind, vocalOutKind: vocalOutKind,
                                     skippedBars: skippedBars,
                                     melodiesClash: keysClash, room: room, loopBars: loop,
                                     made: .init(key: buildKey, outgoing: outgoing, outgoingRolls: outgoingRolls)))
            shifts.append(edit.semitones)
        }

        // A blend placed for B's drums building in under A's that then
        // don't (the two grooves don't sit on the audio as it plays) is a
        // blend placed for something else: both songs were to be heard
        // where now one is. Those pairs are planned again as what they
        // are, and the rest of the set is taken over as built.
        // So is one placed for two melodies layering that the audio says
        // clash (how much notes grate reads a little differently there).
        if !broken.isSubset(of: unlocked) || !clashing.isSubset(of: clashed) || !locking.isSubset(of: locked) {
            return try await build(tracks, edits: edits, reuse: renditions,
                                   previous: SetMix(tracks: planned, transitions: transitions, length: 0,
                                                    learned: .init(unlocked: unlocked, clashed: clashed, locked: locked)),
                                   unlocked: unlocked.union(broken), clashed: clashed.union(clashing),
                                   locked: locked.union(locking), moves: moves,
                                   processor: processor, progress: progress)
        }

        // The last record plays out to the end of its music, fading over the
        // final eight bars.
        let last = planned[planned.count - 1]
        let gl = last.loaded.analysis.grid
        let sl = last.loaded.analysis.structure
        let refL = sl?.referenceLoudness ?? -14
        let endBar = (sl?.loudness.lastIndex { $0 > refL - 12 }).map { $0 + 1 }
            ?? gl.barCount(duration: last.loaded.analysis.duration)
        let end = last.master(gl.downbeat(endBar))
        let fadeStart = last.master(gl.downbeat(max(0, endBar - 8)))
        for stem in StemKind.allCases {
            var env = planned[planned.count - 1].envelopes[stem] ?? Lane(side: .a, stem: stem).envelopes
            fadeOut(&env[LaneParameter.volume.rawValue], from: fadeStart, to: end)
            planned[planned.count - 1].envelopes[stem] = env
        }
        let learned = SetMix.Learned(unlocked: unlocked, clashed: clashed, locked: locked)
        SetMix.Learned.remember(learned)
        // (Again until nothing moves: an opening moved ahead of one attack
        // can find another just before it.)
        for k in planned.indices {
            var rounds = 0
            while rounds < 3, snapOpenings(&planned[k]) { rounds += 1 }
        }
        return SetMix(tracks: planned, transitions: transitions, length: end + 1, learned: learned)
    }

    /// Every hard opening of a part, as the song finally plays it (its way
    /// in and out, loops and bridges all written), moved just ahead of the
    /// attack it opens on, found in the part's own audio: the first 5 ms
    /// window back from the loudest one that's under a quarter of it, as
    /// `passable-render --steps` judges a switch. Each transition is
    /// snapped as it's built (`snapHardSwitches`), but what's written after
    /// moved some back onto hits (11 openings of 42 transitions chopped),
    /// and that skips the voice, whose first consonant a late opening cut.
    /// Only openings: a part closing is never cut short for it.
    @discardableResult
    static func snapOpenings(_ track: inout SetMix.Track) -> Bool {
        var changed = false
        let sr = AudioIO.sampleRate, ms = Int(sr / 1000)
        let volume = LaneParameter.volume.rawValue
        for stem in StemKind.allCases {
            guard var envelopes = track.envelopes[stem], envelopes.indices.contains(volume),
                  let audio = track.stems[stem], audio.count > 10 * ms else { continue }
            var pts = envelopes[volume].points
            guard pts.count >= 2 else { continue }
            func rms(_ from: Int, _ to: Int) -> Double {
                let lo = max(0, from), hi = min(audio.count, to)
                guard hi > lo else { return 0 }
                var sum = 0.0
                for f in lo..<hi {
                    let v = Double(audio.left.pointer[f] + audio.right.pointer[f]) * 0.5
                    sum += v * v
                }
                return sqrt(sum / Double(hi - lo))
            }
            var moves: [(at: Double, by: Double)] = []
            for j in pts.indices.dropFirst() {
                let a = pts[j - 1], b = pts[j]
                guard b.time - a.time < 0.02, b.value - a.value > 0.5 else { continue }
                let frame = Int(((b.time - track.stemOffset(at: b.time)) * sr).rounded())
                var best = -30, bestE = -1.0
                for d in -30...30 {
                    let e = rms(frame + d * ms, frame + (d + 5) * ms)
                    if e > bestE { bestE = e; best = d }
                }
                guard bestE > 1e-4 else { continue }
                var onset = best
                while onset > -40 && rms(frame + (onset - 1) * ms, frame + (onset + 4) * ms) > bestE * 0.25 { onset -= 1 }
                // (Sounding all through: inside a held note, not an attack.)
                guard onset > -40, onset < 0, best >= -2 else { continue }
                // (5 ms clear of it: the attack found is where it's a
                // quarter of its peak, and its first milliseconds before.)
                let by = max(-0.045, min(-0.002, Double(onset - 5) / 1000))
                let floor = j >= 2 ? pts[j - 2].time + 0.002 : -Double.infinity
                guard a.time + by > floor else { continue }
                moves.append((b.time, by))
                pts[j - 1].time += by
                pts[j].time += by
            }
            guard !moves.isEmpty else { continue }
            changed = true
            var moved = Envelope()
            for p in pts { moved.insert(p) }
            envelopes[volume] = moved
            // A filter or an EQ band switched as the part opened goes with it.
            for param in [LaneParameter.filter, .low, .mid, .high] where envelopes.indices.contains(param.rawValue) {
                var ep = envelopes[param.rawValue].points
                var any = false
                for k in ep.indices.dropFirst() {
                    guard ep[k].time - ep[k - 1].time <= 0.02, abs(ep[k].value - ep[k - 1].value) > 0.05,
                          let m = moves.first(where: { abs(ep[k].time - $0.at) < 0.004 }) else { continue }
                    let floor = k >= 2 ? ep[k - 2].time + 0.001 : -Double.infinity
                    guard ep[k - 1].time + m.by > floor else { continue }
                    ep[k - 1].time += m.by
                    ep[k].time += m.by
                    any = true
                }
                if any {
                    var e = Envelope()
                    for p in ep { e.insert(p) }
                    envelopes[param.rawValue] = e
                }
            }
            track.envelopes[stem] = envelopes
        }
        return changed
    }

    /// Snaps hard volume switches on drums, bass, and melody cleanly ahead of
    /// the actual transient onset in each stem's audio. Fixed `switchLead`
    /// (25 ms) still slices early-swelling 808s and swung hits (~30 % chopped);
    /// inspecting the real 5 ms RMS onset curve shifts each switch ramp just
    /// before the attack begins while preserving click-free ramp durations.
    private static func snapHardSwitches(_ lanes: [Lane], aStems: [StemKind: StemAudio], aOffset: Double,
                                         bStems: [StemKind: StemAudio], bOffset: Double, delta: Double) -> [Lane] {
        let sr = AudioIO.sampleRate
        let ms = Int(sr / 1000)
        var out = lanes
        for i in out.indices {
            let lane = out[i]
            guard lane.stem != .vocals else { continue }
            let stems = lane.side == .a ? aStems : bStems
            let offset = lane.side == .a ? aOffset : bOffset
            guard let audio = stems[lane.stem], audio.count > 10 * ms else { continue }
            var pts = lane[.volume].points
            guard pts.count >= 2 else { continue }

            func rms(_ from: Int, _ to: Int) -> Double {
                let lo = max(0, from), hi = min(audio.count, to)
                guard hi > lo else { return 0 }
                var sum = 0.0
                for f in lo..<hi {
                    let v = Double(audio.left.pointer[f] + audio.right.pointer[f]) * 0.5
                    sum += v * v
                }
                return sqrt(sum / Double(hi - lo))
            }

            var moved = false
            var shifts: [(origOpen: Double, delta: Double)] = []
            for j in pts.indices.dropFirst() {
                let a = pts[j - 1], b = pts[j]
                guard b.time - a.time <= 0.02, abs(b.value - a.value) > 0.45 else { continue }
                let opening = b.value > a.value
                let at = opening ? b.time : a.time
                let frame = Int(((at + delta - offset) * sr).rounded())
                var best = -30, bestE = -1.0
                for d in -30...30 {
                    let e = rms(frame + d * ms, frame + (d + 5) * ms)
                    if e > bestE { bestE = e; best = d }
                }
                guard bestE > 1e-4 else { continue }
                var onset = best
                while onset > -45 && rms(frame + (onset - 1) * ms, frame + (onset + 4) * ms) > bestE * 0.25 {
                    onset -= 1
                }
                let chopped = opening ? (onset < 0 && best >= -2) : (onset < 0 && best >= 0)
                guard chopped else { continue }
                let shiftSec = max(-0.042, min(-0.002, Double(onset - 2) / 1000.0))
                let floor = j >= 2 ? pts[j - 2].time + 0.002 : -Double.infinity
                guard a.time + shiftSec > floor else { continue }
                if opening { shifts.append((a.time, shiftSec)) }
                pts[j - 1].time += shiftSec
                pts[j].time += shiftSec
                moved = true
            }
            guard moved else { continue }
            out[i][.volume].removeAll()
            for p in pts { out[i][.volume].insert(p) }
            // Keep any filter/EQ switch that finished right as the lane opened
            // ahead of the newly shifted opening time so it still switches silently.
            if !shifts.isEmpty {
                for param in [LaneParameter.filter, .low, .mid, .high] {
                    var ep = out[i][param].points
                    var epMoved = false
                    for k in ep.indices.dropFirst() {
                        guard ep[k].time - ep[k - 1].time <= 0.02,
                              abs(ep[k].value - ep[k - 1].value) > 0.05 else { continue }
                        if let hit = shifts.first(where: { abs(ep[k].time - $0.origOpen) < 0.004 }) {
                            let floor = k >= 2 ? ep[k - 2].time + 0.001 : -Double.infinity
                            if ep[k - 1].time + hit.delta > floor {
                                ep[k - 1].time += hit.delta
                                ep[k].time += hit.delta
                                epMoved = true
                            }
                        }
                    }
                    if epMoved {
                        out[i][param].removeAll()
                        for p in ep { out[i][param].insert(p) }
                    }
                }
            }
        }
        return out
    }

    /// Fades a stem's volume to nothing by `end`, from `start` or from
    /// where its own automation is done, whichever is later, and from the
    /// level it has there. A short last song is still on its way in where
    /// its final bars begin (its vocal not yet let in): a fade starting
    /// there at full level put that point before the ones holding the stem
    /// back, which opened it from the song's first bar, over the song
    /// before.
    static func fadeOut(_ volume: inout Envelope, from start: Double, to end: Double) {
        let from = max(start, (volume.points.last?.time ?? -.infinity) + 0.002)
        guard from < end else { return }
        volume.insert(AutomationPoint(time: from, value: volume.value(at: from, default: 1), curve: .logarithmic))
        volume.insert(AutomationPoint(time: end, value: 0))
    }

    /// A roll of the outgoing track's, moved from the editor's clock to the
    /// set's. Past a jump the stems sound further on than set time says;
    /// the roll's loop has to be found there too.
    private static func placed(_ roll: Roll, by delta: Double, on track: SetMix.Track) -> Roll {
        var shifted = roll.shifted(by: delta)
        if let jump = track.skip, let at = track.skipAt, shifted.start >= at { shifted.anchor += jump.to - jump.from }
        return shifted
    }

    /// `stems` (drums, bass line, melody) as they sound when they loop from
    /// master `from` on, repeating the `length` seconds that start `back`
    /// seconds before it, up to master `until`: held in memory, frame 0 at
    /// master `from - back`. For measuring what will play; the mix itself
    /// loops the stems in place (see `Roll.seamless`).
    /// - Parameter offset: master time of the stems' own frame 0.
    private static func looped(_ stems: [StemKind: StemAudio], offset: Double, from: Double, back: Double,
                               length: Double, until: Double) -> [StemKind: StemAudio] {
        let sr = AudioIO.sampleRate
        let source = Int(((from - back - offset) * sr).rounded()), lead = Int((back * sr).rounded())
        let period = max(1, Int((length * sr).rounded())), count = lead + max(0, Int((until - from) * sr))
        var out = stems
        for stem in [StemKind.drums, .bass, .other] {
            guard let audio = stems[stem] else { continue }
            func copy(_ channel: MappedChannel) -> MappedChannel {
                MappedChannel(samples: (0..<count).map { i in
                    let j = source + (i < lead ? i : (i - lead) % period)
                    return j >= 0 && j < channel.count ? channel.pointer[j] : 0
                })
            }
            out[stem] = StemAudio(left: copy(audio.left), right: copy(audio.right))
        }
        return out
    }

    private static func shift(_ envelope: Envelope, by delta: Double) -> Envelope {
        var out = Envelope()
        for point in envelope.points {
            var q = point
            q.time += delta
            out.insert(q)
        }
        return out
    }

    /// A track's automation from its entry and its exit: the two never
    /// overlap in time, so the union of their points is both.
    private static func merge(_ existing: [Envelope]?, _ new: [Envelope]) -> [Envelope] {
        guard var result = existing else { return new }
        for p in LaneParameter.allCases {
            for point in new[p.rawValue].points { result[p.rawValue].insert(point) }
        }
        return result
    }

    private static func match(_ loaded: TrackProcessor.Loaded, plan: TrackProcessor.MatchPlan,
                              processor: TrackProcessor) async throws -> TrackProcessor.Matched {
        // (Called off with the build: a build started over this one, after
        // an edit or a request, doesn't wait behind renditions
        // nobody will hear.)
        let ticket = TrackProcessor.Ticket()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                processor.match(loaded, plan: plan, ticket: ticket) { continuation.resume(with: $0) }
            }
        } onCancel: {
            ticket.cancel()
        }
    }
}

enum Percentile {
    /// The value at `rank` of `values` sorted (what `values.sorted()[rank]`
    /// is), found without sorting them all: placement asks for it on every
    /// spot it tries. Reorders `values`.
    static func select(_ values: inout [Float], rank: Int) -> Float {
        precondition(values.indices.contains(rank))
        var lo = 0, hi = values.count - 1
        while lo < hi {
            let pivot = values[(lo + hi) / 2]
            var i = lo, j = hi
            while i <= j {
                while values[i] < pivot { i += 1 }
                while values[j] > pivot { j -= 1 }
                if i <= j { values.swapAt(i, j); i += 1; j -= 1 }
            }
            if rank <= j { hi = j } else if rank >= i { lo = i } else { break }
        }
        return values[rank]
    }
}
