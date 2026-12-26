import AudioDSP
import Automix
import BitChordCore
import Foundation

// Lays a planned blend out for the mix view (port of CrossfadeController.kt's `publishMixPreview` and
// `publishMixView`).

extension MixTransition {
    /// Points each fader line is sampled at.
    private static let faderPoints = 64
    /// The shortest blend the view draws; a gapless join has next to no length of its own.
    private static let shortest: TimeInterval = 0.5
    /// How loud the echo's repeats come back, and each against the one before (as the echo plays them).
    private static let echoLevel = 0.5
    private static let echoDecay = 0.4

    /// `isLive` is a blend already under way: neither song is waited for any more.
    init(pair: AutomixPairStatus, outgoing: TrackAnalysis, incoming: TrackAnalysis, isLive: Bool = false) {
        let plan = pair.plan
        let outStart = plan.mixOut
        let outEnd = max(plan.mixOut + plan.duration, outStart + Self.shortest)
        let span = outEnd - outStart
        let inStart = plan.mixIn
        let inEnd = inStart + span * plan.rate

        func deck(_ song: Song, _ state: AutomixAnalysisState, _ analysis: TrackAnalysis, duration: TimeInterval, from: TimeInterval, to: TimeInterval) -> Deck {
            let isAnalysing = !isLive && (state == .waiting || state == .analysing)
            let isMeasured = !isAnalysing && analysis.isUsable
            return Deck(
                song: song,
                bpm: isMeasured ? analysis.bpm : nil,
                key: isMeasured ? MixPlanner.camelotCode(analysis.key) : nil,
                duration: duration > 0 ? duration : analysis.duration,
                from: from - (to - from) * Self.context,
                to: to + (to - from) * Self.context,
                isAnalysing: isAnalysing
            )
        }
        self.outgoing = deck(pair.currentSong, pair.current, outgoing, duration: pair.currentDuration, from: outStart, to: outEnd)
        self.incoming = deck(pair.nextSong, pair.next, incoming, duration: pair.nextDuration, from: inStart, to: inEnd)
        self.outStart = outStart
        self.outEnd = outEnd
        self.inStart = inStart
        self.inEnd = inEnd

        let beat = self.outgoing.bpm == nil ? 0 : plan.beatSeconds ?? 0
        beats = beat > 0 ? Int((span / beat).rounded()) : 0
        beatMarks = Self.beatMarks(downbeats: outgoing.downbeats, from: outStart, to: outEnd, beat: beat)

        let points = (0..<Self.faderPoints).map { Double($0) / Double(Self.faderPoints - 1) }
        fadeOut = points.map { Self.outgoingLevel(plan, at: $0) }
        fadeIn = points.map { min(max(plan.style.into.value(.gain, at: $0), 0), 1) }
        bassSwapAt = plan.style.bassSwapAt
    }

    /// The beats inside the blend, counted from the last downbeat before it so they fall where the
    /// song's do.
    private static func beatMarks(downbeats: [Double], from start: TimeInterval, to end: TimeInterval, beat: TimeInterval) -> [Double] {
        guard beat > 0 else { return [] }
        let anchor = downbeats.last { $0 <= start } ?? start
        let first = anchor + ((start - anchor) / beat).rounded(.up) * beat
        return stride(from: first, through: end + 1e-6, by: beat).map { min(($0 - start) / (end - start), 1) }
    }

    /// How loud the outgoing song is at `progress`: its fader or, leaving through the echo, the louder
    /// of the song itself and its repeats.
    private static func outgoingLevel(_ plan: MixPlan, at progress: Double) -> Double {
        let lanes = plan.style.out
        let dry = min(max(lanes.value(.gain, at: progress), 0), 1)
        guard plan.echoSeconds > 0, let closes = lanes[.echo]?.last?.at else { return dry }
        let send = min(max(lanes.value(.echo, at: progress), 0), 1)
        let ringing = (progress - closes) * plan.duration * plan.rate
        let tail = ringing > 0 ? echoLevel * pow(echoDecay, ringing / plan.echoSeconds) : 0
        return max(dry, echoLevel * send, tail)
    }
}
