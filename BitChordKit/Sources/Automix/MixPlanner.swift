/*
 * Plans the mix between two songs from their analysis: Beat This!'s grids at
 * the opening and the end, the open-unmix vocal curve, energy, key, and where
 * the sound starts and stops. It reads the pair (PairFacts), lets MixStrategy
 * pick a style, and times it: where the outgoing song leaves, where the
 * incoming one comes in, how long, at what rate. Pure: no audio here.
 *
 * Ported from BitChord for Android's MixPlanner.kt, so both mix a pair the
 * same way.
 *
 * Copyright (C) 2026 Kushagra Singh
 *
 * This program is free software: you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the Free
 * Software Foundation, either version 3 of the License, or (at your option)
 * any later version.
 */

import Foundation

/// A constant beat grid, in one song's own seconds.
struct MixGrid: Sendable, Equatable {
    static let beatsPerBar = 4.0
    static let beatsPerPhrase = 32.0 // 8 bars

    var beatSeconds: Double
    var downbeat: Double
    var bpm: Double
    /// 0...1: Beat This!'s 0.35–0.95 scale mapped so 0.55 (beat-matchable) lands at 0.33.
    var confidence: Double

    var barSeconds: Double { beatSeconds * Self.beatsPerBar }
    var phraseSeconds: Double { beatSeconds * Self.beatsPerPhrase }

    func phrase(atOrBefore t: Double) -> Double { downbeat + ((t - downbeat) / phraseSeconds).rounded(.down) * phraseSeconds }
    func phrase(atOrAfter t: Double) -> Double { downbeat + ((t - downbeat) / phraseSeconds).rounded(.up) * phraseSeconds }
    func bar(atOrAfter t: Double) -> Double { downbeat + ((t - downbeat) / barSeconds).rounded(.up) * barSeconds }
}

public struct MixPlanInput: Sendable {
    /// The outgoing song's analysis; an unusable one plans as a song with no grid.
    public var out: TrackAnalysis
    /// The incoming song's analysis, or an unusable one.
    public var into: TrackAnalysis
    public var outID: String
    public var inID: String
    /// Both songs' lengths as their players know them, in seconds (0 when unknown).
    public var outDuration: Double
    public var inDuration: Double
    /// The earliest outgoing position a blend can start at.
    public var earliest: Double
    /// The longest blend, in bars.
    public var maxBars: Int
    /// Set to make this join gapless whatever the analysis says (the same album, a late seek).
    public var seamReason: String?

    public init(
        out: TrackAnalysis, into: TrackAnalysis, outID: String, inID: String,
        outDuration: Double, inDuration: Double, earliest: Double, maxBars: Int = 16, seamReason: String? = nil
    ) {
        self.out = out
        self.into = into
        self.outID = outID
        self.inID = inID
        self.outDuration = outDuration
        self.inDuration = inDuration
        self.earliest = earliest
        self.maxBars = maxBars
        self.seamReason = seamReason
    }
}

public struct MixPlan: Sendable, Equatable {
    /// How many times an echo repeats before it is inaudible: how long the outgoing song is kept
    /// after its echo send closes.
    public static let echoRepeats = 5.0
    /// The longest echo time; a slow song's beat is halved until it fits.
    static let maxEchoSeconds = 1.0

    public var style: MixStyle { decision.style }
    public var decision: MixDecision
    public var facts: PairFacts
    /// Outgoing position at the blend's start.
    public var mixOut: Double
    /// Incoming position when it starts playing.
    public var mixIn: Double
    /// Blend length, in outgoing seconds.
    public var duration: Double
    /// The incoming song's rate through the blend.
    public var rate = 1.0
    /// Outgoing bars the blend spans, and the outgoing beat in seconds, for a style on the grid.
    public var bars: Int?
    public var beatSeconds: Double?

    /// The echo's delay for a style that echoes out: one beat of the outgoing song. 0 for none.
    public var echoSeconds: Double {
        guard style.echoes, let beatSeconds, beatSeconds > 0 else { return 0 }
        var delay = beatSeconds
        while delay > Self.maxEchoSeconds { delay /= 2 }
        return delay
    }

    /// "bass swap by groove: one tempo, keys and vocals clear", for the log.
    public var summary: String {
        "\(style.name) by \(decision.strategy): \(decision.why)" + (decision.substitute.map { " (\($0))" } ?? "")
    }
}

public enum MixPlanner {
    /// Below this a beat lock is more likely confidently wrong than right: a clean crossfade beats a
    /// bad beat match.
    static let minGridConfidence = 0.2

    /// No blend runs longer than this, nor a quarter of the outgoing song.
    private static let fadeCapSeconds = 20.0
    private static let fadeCapShare = 0.25

    /// Quieter than this under a song's loudest moment is silence.
    private static let silenceDecibels = 45.0

    /// How near a song's start (or end) a level curve has to reach to say where its sound starts (or ends).
    private static let levelEdgeSeconds = 0.25

    /// No blend starts before this share of the outgoing song: a mix belongs in its last quarter. The
    /// analyzer's outro can fall mid-song, at any drop in energy, and anchored there the blend ran in
    /// the middle of the song.
    private static let lastPartShare = 0.75

    /// A blend ends this far before the outgoing song's audible end.
    private static let endGuardSeconds = 0.3

    /// Blend lengths, in bars, a blend on the grid is rounded down to.
    private static let barSteps = [16, 8, 4, 2, 1]

    /// The key confidence from which a key is believed.
    private static let keyConfident = 0.25

    /// A stretch the vocal curve calls sung this much of is sung.
    private static let sungEnough = 0.3

    /// Beat confidence under which a song is too loose for a groove mix.
    private static let softBeatConfidence = 0.5

    /// An incoming song at this share of its peak energy where it comes in starts strong.
    private static let strongEntry = 0.8

    /// Distances are scored over this many seconds.
    private static let scoreSpanSeconds = 15.0

    /// The incoming song never starts this close to its own mix-out.
    private static let inTailGuardSeconds = 15.0

    /// The tempo gap a beat match may close: the next song slowed at most 10%, sped up at most 25%.
    private static let maxSlowDown = 0.1
    private static let maxSpeedUp = 0.25

    // MARK: Tempo and grids

    /// `rate` is outgoing BPM over incoming BPM.
    static func stretchAllowed(_ rate: Double) -> Bool {
        rate >= 1 ? rate - 1 <= maxSpeedUp : 1 - rate <= maxSlowDown
    }

    /// Long overlaps on a shaky grid are mush, so weaker grids get shorter blends.
    static func effectiveBlendBars(_ requested: Int, _ outConfidence: Double, _ inConfidence: Double) -> Int {
        let confidence = min(outConfidence, inConfidence)
        if confidence >= 0.6 { return requested }
        return min(requested, confidence >= 0.45 ? 8 : 4)
    }

    /// Folds half and double time so the stretch stays near 1 (64 against 128 BPM still beat-locks).
    private static func foldRate(_ raw: Double) -> Double {
        [raw / 2, raw * 2].reduce(raw) { abs($1 - 1) < abs($0 - 1) ? $1 : $0 }
    }

    private static func mapConfidence(_ raw: Double) -> Double { ((raw - 0.35) / 0.6).coerced(0, 1) }

    /// The grid a song is mixed out on (its end) or in on (its opening), or its whole-track grid
    /// where the model gave no such side; nil when it can't be trusted.
    private static func usableGrid(_ a: TrackAnalysis, outgoing: Bool) -> MixGrid? {
        guard a.isUsable else { return nil }
        var grid: MixGrid?
        if let side = outgoing ? a.tailBeats : a.headBeats, side.bpm > 0,
           let downbeat = side.downbeats.first ?? side.beats.first {
            grid = MixGrid(beatSeconds: 60 / side.bpm, downbeat: downbeat, bpm: side.bpm, confidence: mapConfidence(side.confidence))
        } else if a.beatInterval > 0 {
            grid = MixGrid(
                beatSeconds: a.beatInterval, downbeat: a.downbeats.first ?? a.firstBeat,
                bpm: 60 / a.beatInterval, confidence: mapConfidence(a.beatConfidence)
            )
        }
        return grid.flatMap { $0.confidence >= minGridConfidence ? $0 : nil }
    }

    // MARK: Energy, sound and singing

    /// A song's energy as a share of its peak, over 16-beat windows.
    private struct EnergyReader {
        private let window: Double
        private let means: [Double?]
        private let peak: Double
        private let curve: [EnergySample]

        init(_ a: TrackAnalysis, _ grid: MixGrid?) {
            curve = a.energyCurve
            window = grid.map { $0.beatSeconds * 16 } ?? 4
            var sums: [Int: (sum: Double, count: Double)] = [:]
            for sample in curve where sample.time >= 0 {
                let entry = sums[wholeNumber(sample.time / window)] ?? (0, 0)
                sums[wholeNumber(sample.time / window)] = (entry.sum + sample.energy, entry.count + 1)
            }
            let last = max(0, wholeNumber((curve.last?.time ?? 0) / window))
            means = (0...min(last, 100_000)).map { index in sums[index].map { $0.sum / $0.count } }
            peak = means.compactMap { $0 }.max() ?? 0
        }

        func at(_ t: Double) -> Double {
            guard peak > 0 else { return 0.5 }
            let index = min(max(wholeNumber((t / window).rounded(.down)), 0), means.count - 1)
            let here = means[index] ?? curve.min { abs($0.time - t) < abs($1.time - t) }?.energy ?? 0
            return (here / peak).coerced(0, 1)
        }
    }

    /// Where a song's sound really starts: its first moment within ``silenceDecibels`` of its
    /// loudest. Only real silence is skipped; a soft intro is part of the song, and the analyzer's
    /// own audible start (where the music turns sustained and loud) cut those off. Nil when no level
    /// curve covers the opening.
    static func soundStart(_ a: TrackAnalysis) -> Double? {
        guard let floor = silenceFloor(a),
              let head = a.levelWindows.first(where: { $0.startTime <= levelEdgeSeconds }),
              let first = head.values.firstIndex(where: { $0 > 0 && Double($0) >= floor })
        else { return nil }
        return head.startTime + Double(first) / head.frameRate
    }

    /// Where a song's sound really ends. Nil without a level curve over the end.
    static func soundEnd(_ a: TrackAnalysis, duration: Double) -> Double? {
        guard let floor = silenceFloor(a),
              let tail = a.levelWindows.last(where: { $0.endTime >= duration - levelEdgeSeconds }),
              let last = tail.values.lastIndex(where: { $0 > 0 && Double($0) >= floor })
        else { return nil }
        return min(duration, tail.startTime + Double(last + 1) / tail.frameRate)
    }

    /// The level (``CurveWindow/level(fromRMS:)``) ``silenceDecibels`` under the song's loudest frame.
    private static func silenceFloor(_ a: TrackAnalysis) -> Double? {
        guard let peak = a.levelWindows.compactMap({ $0.values.max() }).max(), peak > 0 else { return nil }
        return Double(peak) - silenceDecibels / 60
    }

    /// Share of `from..<to` the vocal curves call sung, or nil where they cover under 80% of it.
    static func sungShare(_ windows: [CurveWindow], from: Double, to: Double) -> Double? {
        guard to > from else { return nil }
        var sung = 0
        var count = 0
        var covered = 0.0
        for window in windows {
            let a = max(0, wholeNumber(((from - window.startTime) * window.frameRate).rounded(.up)))
            let b = min(window.values.count, wholeNumber(((to - window.startTime) * window.frameRate).rounded(.down)))
            guard b > a else { continue }
            sung += window.values[a..<b].count { Double($0) > TrackAnalysis.vocalActiveThreshold }
            count += b - a
            covered += Double(b - a) / window.frameRate
        }
        return count > 0 && covered >= (to - from) * 0.8 ? Double(sung) / Double(count) : nil
    }

    // MARK: Keys

    /// A key's place on the Camelot wheel: "A minor" is 8A, `(8, minor)`.
    struct CamelotKey: Sendable, Equatable {
        var number: Int
        var minor: Bool
    }

    private static let pitches = [
        "C": 0, "C♯": 1, "C#": 1, "D♭": 1, "Db": 1, "D": 2, "D♯": 3, "D#": 3, "E♭": 3, "Eb": 3,
        "E": 4, "F": 5, "F♯": 6, "F#": 6, "G♭": 6, "Gb": 6, "G": 7, "G♯": 8, "G#": 8,
        "A♭": 8, "Ab": 8, "A": 9, "A♯": 10, "A#": 10, "B♭": 10, "Bb": 10, "B": 11,
    ]

    /// A key as DJs write it, "8A" for "A minor", or nil for one that can't be read.
    public static func camelotCode(_ key: String) -> String? {
        camelot(key).map { "\($0.number)\($0.minor ? "A" : "B")" }
    }

    static func camelot(_ key: String) -> CamelotKey? {
        let parts = key.split(separator: " ")
        guard parts.count >= 2, let pitch = pitches[String(parts[0])] else { return nil }
        let minor: Bool
        switch parts[1].lowercased() {
        case "minor": minor = true
        case "major": minor = false
        default: return nil
        }
        let major = minor ? (pitch + 3) % 12 : pitch
        return CamelotKey(number: (7 * major + 7) % 12 + 1, minor: minor)
    }

    /// Whether two keys clash: more than two steps apart on the wheel, or major against a minor that
    /// isn't its relative.
    static func clash(_ a: CamelotKey, _ b: CamelotKey) -> Bool {
        let steps = min((a.number - b.number + 12) % 12, (b.number - a.number + 12) % 12)
        return steps > (a.minor == b.minor ? 2 : 0)
    }

    // MARK: The plan

    /// Never start the incoming song at or past its own mix-out window (short songs, long quiet
    /// intros), which would chain straight into the next one.
    private static func clampMixIn(_ mixIn: Double, _ into: TrackAnalysis, blend: Double, duration: Double) -> Double {
        let safe = max(0, mixIn)
        guard duration > 0 else { return safe }
        let outro = into.outroStartTime > 0 && into.outroStartTime <= duration ? into.outroStartTime : duration
        return min(safe, max(0, outro - blend - inTailGuardSeconds))
    }

    /// The outgoing song's natural exit: the phrase that ends a blend of `blend` seconds at its outro,
    /// inside its sound. An outro found before `lastPart` is a dip mid-song and not the end: the blend
    /// then rides into the sound's end instead.
    private static func naturalExit(
        _ out: TrackAnalysis, _ grid: MixGrid, audibleEnd: Double, blend: Double, lastPart: Double
    ) -> Double {
        let outro = min(out.outroStartTime >= lastPart ? out.outroStartTime : audibleEnd, audibleEnd)
        return max(0, min(grid.phrase(atOrBefore: outro - blend), grid.phrase(atOrBefore: audibleEnd - blend - grid.barSeconds)))
    }

    /// The incoming song's natural entry: `span` before the phrase where it reaches full energy, never
    /// before its first downbeat.
    private static func naturalEntry(_ into: TrackAnalysis, _ grid: MixGrid, span: Double) -> Double {
        max(grid.downbeat, grid.phrase(atOrAfter: max(into.introEndTime, grid.downbeat)) - span)
    }

    /// What both songs are read for once, whatever style they get.
    private struct Pair {
        let input: MixPlanInput
        let haveAnalysis: Bool
        let inDuration: Double
        let audibleEnd: Double
        let inStart: Double
        let lastPart: Double
        let earliest: Double
        let fadeCap: Double
        let runway: Double
        let outGrid: MixGrid?
        let inGrid: MixGrid?
        let rate: Double

        var out: TrackAnalysis { input.out }
        var into: TrackAnalysis { input.into }
        /// Where a blend has to be over.
        var end: Double { audibleEnd - endGuardSeconds }
        var barsAvailable: Int { outGrid.map { wholeNumber(min(runway, fadeCap) / $0.barSeconds) } ?? 0 }

        init(_ input: MixPlanInput) {
            func length(_ known: Double, _ measured: Double) -> Double { known.isFinite && known > 0 ? known : measured }
            let out = input.out
            let into = input.into
            self.input = input
            haveAnalysis = out.isUsable && into.isUsable
            let outDuration = length(input.outDuration, out.duration)
            inDuration = length(input.inDuration, into.duration)
            var end = outDuration
            if out.isUsable { end = soundEnd(out, duration: outDuration) ?? (out.contentEndTime > 1 ? out.contentEndTime : outDuration) }
            audibleEnd = min(outDuration, end)
            inStart = into.isUsable ? max(0, soundStart(into) ?? into.audibleStartTime.orZero) : 0
            // The last quarter, but never past the sound itself on a song with a long silent tail.
            lastPart = min(lastPartShare * outDuration, max(0, audibleEnd - endGuardSeconds))
            earliest = max(0, input.earliest.orZero, lastPart)
            fadeCap = min(fadeCapSeconds, fadeCapShare * outDuration)
            runway = max(0, audibleEnd - endGuardSeconds - earliest)
            outGrid = usableGrid(out, outgoing: true)
            inGrid = haveAnalysis ? usableGrid(into, outgoing: false) : nil
            if let outGrid, let inGrid { rate = foldRate(outGrid.bpm / inGrid.bpm) } else { rate = 1 }
        }

        func sung(outgoingFrom from: Double, for seconds: Double) -> Double {
            sungShare(out.vocalWindows, from: from, to: from + seconds) ?? 0
        }

        func sung(incomingFrom from: Double, for seconds: Double) -> Double {
            haveAnalysis ? sungShare(into.vocalWindows, from: from, to: from + seconds) ?? 0 : 0
        }

        func clampMixIn(_ mixIn: Double, blend: Double) -> Double {
            MixPlanner.clampMixIn(mixIn, into, blend: blend, duration: inDuration)
        }
    }

    private static func facts(of pair: Pair) -> PairFacts {
        // The natural stretches an 8-bar blend would cover.
        let out = pair.out
        let into = pair.into
        let outSpan = pair.outGrid.map { 8 * $0.barSeconds } ?? 10
        let inSpan = pair.inGrid.map { 8 * $0.barSeconds } ?? 10
        let exit = pair.outGrid.map {
            naturalExit(out, $0, audibleEnd: pair.audibleEnd, blend: outSpan, lastPart: pair.lastPart)
        } ?? max(0, pair.audibleEnd - 10)
        let entry = pair.inGrid.map { naturalEntry(into, $0, span: inSpan) } ?? pair.inStart
        let outSung = pair.sung(outgoingFrom: exit, for: pair.outGrid == nil ? pair.audibleEnd - exit : outSpan)
        let inSung = pair.sung(incomingFrom: entry, for: inSpan)

        var keysClash = false
        if pair.haveAnalysis, out.keyConfidence >= keyConfident, into.keyConfidence >= keyConfident,
           let outKey = camelot(out.key), let inKey = camelot(into.key) {
            keysClash = clash(outKey, inKey)
        }
        let loose = [out.tailBeats, into.headBeats].contains { ($0?.confidence ?? 1) < softBeatConfidence }
        return PairFacts(
            haveAnalysis: pair.haveAnalysis,
            outGrid: pair.outGrid != nil,
            beatLocked: pair.outGrid != nil && pair.inGrid != nil && stretchAllowed(pair.rate),
            keysClash: keysClash,
            vocalClash: outSung > sungEnough && inSung > sungEnough,
            soft: pair.haveAnalysis && loose,
            strongEntry: pair.haveAnalysis && EnergyReader(into, pair.inGrid).at(entry) >= strongEntry,
            runwaySeconds: pair.runway,
            barsAvailable: pair.barsAvailable,
            outID: pair.input.outID,
            inID: pair.input.inID
        )
    }

    public static func plan(_ input: MixPlanInput) -> MixPlan {
        let pair = Pair(input)
        let facts = facts(of: pair)
        var decision = input.seamReason.map {
            MixDecision(style: .seam, selected: .seam, strategy: "seam", why: $0)
        } ?? MixStrategy.select(facts)

        if decision.style.id == .seam {
            // The next song starts as this one's sound ends.
            let length = MixStyle.seam.seconds ?? 0
            return MixPlan(
                decision: decision, facts: facts,
                mixOut: max(pair.earliest, pair.audibleEnd - length),
                mixIn: pair.clampMixIn(pair.inStart, blend: length),
                duration: length
            )
        }

        if decision.style.onGrid {
            if let outGrid = pair.outGrid, let plan = planOnGrid(pair, outGrid, decision, facts) { return plan }
            let why = pair.outGrid == nil ? "no-grid" : "no-room"
            decision.substitute = "\(why) \(decision.style.id.rawValue) → crossfade"
            decision.style = .crossfade
        }

        // Off the grid: a blend timed in seconds, into the audible end.
        let duration = max(0.5, min(decision.style.seconds ?? 8, pair.fadeCap, pair.runway))
        return MixPlan(
            decision: decision, facts: facts,
            mixOut: max(pair.earliest, pair.end - duration),
            mixIn: pair.clampMixIn(pair.inStart, blend: duration),
            duration: duration
        )
    }

    /// A style on the outgoing song's bars; nil when not even one bar fits.
    private static func planOnGrid(_ pair: Pair, _ outGrid: MixGrid, _ decision: MixDecision, _ facts: PairFacts) -> MixPlan? {
        let style = decision.style
        let inGrid = pair.inGrid
        var cap = min(style.bars ?? 8, pair.input.maxBars, pair.barsAvailable)
        if style.beatMatched { cap = min(cap, effectiveBlendBars(cap, outGrid.confidence, inGrid?.confidence ?? 0)) }
        var bars = barSteps.first { $0 <= cap } ?? 0
        var blend = Double(bars) * outGrid.barSeconds

        // Exits: the natural one first, then whole phrases around it that still fit.
        let anchor = naturalExit(pair.out, outGrid, audibleEnd: pair.audibleEnd, blend: blend, lastPart: pair.lastPart)
        var exits = [0.0, -1, 1, -2, 2]
            .map { anchor + $0 * outGrid.phraseSeconds }
            .filter { $0 >= 0 && $0 >= pair.earliest - 1e-6 && $0 <= pair.end - blend + 1e-6 }
        if exits.isEmpty {
            // Past the natural point: the next downbeat, the blend shortened to the bars still left.
            let next = outGrid.bar(atOrAfter: pair.earliest)
            let room = wholeNumber(((pair.end - next) / outGrid.barSeconds).rounded(.down))
            bars = barSteps.first { $0 <= min(bars, room) } ?? 0
            blend = Double(bars) * outGrid.barSeconds
            exits = [next]
        }
        guard bars > 0 else { return nil }

        // Entries: beat-matched, the phrase before the incoming song's full energy and the phrases
        // around it; otherwise its first downbeat, at its own tempo.
        let rate = style.beatMatched ? pair.rate : 1
        let inSpan = style.beatMatched ? blend * rate : blend * (1 - style.inStartsAt)
        var inAnchor = inGrid?.downbeat ?? pair.inStart
        var entries = [inAnchor]
        if style.beatMatched, let inGrid {
            inAnchor = naturalEntry(pair.into, inGrid, span: inSpan)
            entries = [inAnchor, inAnchor - inGrid.phraseSeconds, inAnchor + inGrid.phraseSeconds, inGrid.downbeat]
                .filter { $0 >= inGrid.downbeat - 1e-6 }
        }

        let outEnergy = EnergyReader(pair.out, outGrid)
        let inEnergy = EnergyReader(pair.into, inGrid)
        var best = (exit: exits[0], entry: entries[0], score: -Double.infinity)
        for exit in exits {
            let outSung = pair.sung(outgoingFrom: exit, for: blend)
            for entry in entries {
                let score = 0.6 * (1 - abs(outEnergy.at(exit) - inEnergy.at(entry)))
                    - 0.25 * min(1, abs(exit - anchor) / scoreSpanSeconds)
                    - 0.15 * min(1, abs(entry - inAnchor) / scoreSpanSeconds)
                    - 0.4 * outSung * pair.sung(incomingFrom: entry, for: inSpan)
                if score > best.score + 1e-9 { best = (exit, entry, score) }
            }
        }

        var mixIn = pair.clampMixIn(best.entry, blend: inSpan)
        if mixIn < best.entry, let inGrid {
            // Pulled earlier for a short song: back by whole phrases (or bars), so the beats keep their phase.
            let over = best.entry - mixIn
            let earlier = [inGrid.phraseSeconds, inGrid.barSeconds].map { best.entry - (over / $0).rounded(.up) * $0 }
            mixIn = earlier.first { $0 >= 0 } ?? mixIn
        }
        return MixPlan(
            decision: decision, facts: facts, mixOut: best.exit, mixIn: mixIn, duration: blend, rate: rate,
            bars: bars, beatSeconds: outGrid.beatSeconds
        )
    }
}

/// `Int(_:)` for numbers a broken file could make enormous or NaN, on which `Int(_:)` traps.
private func wholeNumber(_ value: Double) -> Int { value.isFinite ? Int(value.coerced(-1e9, 1e9)) : 0 }
