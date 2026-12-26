import AudioDSP
import Foundation

// The plain-data description of one transition the engine executes: when it starts, how long the
// two tracks overlap, and what each deck does over it, as lanes (gain, EQ, filters, echo).
//
// A standard crossfade is one of these (see `TransitionSpec.crossfade`); an Automix plan is another,
// built by the Automix module from its analysis and handed over through `TransitionPlanning`. The
// engine does not know which it is running — the same executor (CrossfadeController) drives both,
// which is how the Android CrossfadeController ran standard and Smart transitions through one path.

/// A track's beats, for holding two tracks in phase through a blend.
public struct BeatGrid: Hashable, Sendable {
    /// Seconds per beat.
    public var beat: TimeInterval
    public var downbeats: [TimeInterval]
    public var firstBeat: TimeInterval

    public init(beat: TimeInterval, downbeats: [TimeInterval], firstBeat: TimeInterval) {
        self.beat = beat
        self.downbeats = downbeats
        self.firstBeat = firstBeat
    }

    /// How long ago the last beat fell at `position`, and how long that beat is. Beats are counted
    /// within the bar the downbeats bound, not off one interval from the first beat, so a track that
    /// drifts reads its own local beat and not one that slid minutes ago.
    public func place(at position: TimeInterval) -> (since: TimeInterval, beat: TimeInterval)? {
        guard beat > 0, beat.isFinite, position.isFinite else { return nil }
        let next = downbeats.partitioningIndex { $0 > position }
        let origin = next > 0 ? downbeats[next - 1] : firstBeat
        var local = beat
        if next > 0, next < downbeats.count {
            // Up to eight beats is a bar. Longer is a stretch the analyzer found no downbeat in, and
            // dividing it up would invent a tempo.
            let beats = ((downbeats[next] - origin) / beat).rounded()
            if (1...8).contains(beats) { local = (downbeats[next] - origin) / beats }
        }
        let since = (position - origin).truncatingRemainder(dividingBy: local)
        return (since < 0 ? since + local : since, local)
    }
}

private extension Array {
    /// The first index whose element satisfies `predicate`, in an array where all that do come last.
    func partitioningIndex(where predicate: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if predicate(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// One transition, in the outgoing track's own timeline.
public struct TransitionSpec: Hashable, Sendable {
    /// Where in the outgoing track the transition starts, in seconds.
    public var startTime: TimeInterval
    /// How long it lasts, in seconds of the outgoing track.
    public var overlap: TimeInterval
    /// Where the incoming track is cued: 0 for a plain crossfade, an analysed mix-in point for
    /// Automix. The incoming deck *opens* there rather than seeking, so the cue costs nothing.
    public var incomingCueTime: TimeInterval
    /// Tempo stretch applied to the incoming track for the transition, stacked on the listener's
    /// playback speed and eased off again afterwards. 1 is none.
    public var incomingRate: Double
    /// What each deck does over the transition.
    public var outgoing: MixLanes
    public var incoming: MixLanes
    /// Where in the transition (0...0.9) the incoming track starts playing.
    public var incomingStart: Double
    /// Where in it the session moves to the incoming track, with the queue, the metadata and the
    /// lock screen: 0 for as it starts.
    public var handoff: Double
    /// The delay of the echo the outgoing track leaves through; 0 for none.
    public var echoSeconds: TimeInterval
    /// Both tracks' beats, to hold them in phase; nil when they aren't on one tempo.
    public var beats: Beats?
    /// Whether this does something a plain crossfade could not, which lights the scrubber up.
    public var isRealMix: Bool
    /// Whether the UI may draw this transition's window on the scrubber.
    public var markerVisible: Bool

    public struct Beats: Hashable, Sendable {
        public var outgoing: BeatGrid
        public var incoming: BeatGrid

        public init(outgoing: BeatGrid, incoming: BeatGrid) {
            self.outgoing = outgoing
            self.incoming = incoming
        }
    }

    public init(
        startTime: TimeInterval,
        overlap: TimeInterval,
        incomingCueTime: TimeInterval = 0,
        incomingRate: Double = 1,
        outgoing: MixLanes = .equalPowerOut,
        incoming: MixLanes = .equalPowerIn,
        incomingStart: Double = 0,
        handoff: Double = 0,
        echoSeconds: TimeInterval = 0,
        beats: Beats? = nil,
        isRealMix: Bool = false,
        markerVisible: Bool = false
    ) {
        self.startTime = startTime
        self.overlap = overlap
        self.incomingCueTime = max(incomingCueTime, 0)
        self.incomingRate = incomingRate > 0 ? incomingRate : 1
        self.outgoing = outgoing
        self.incoming = incoming
        self.incomingStart = min(max(incomingStart, 0), 0.9)
        self.handoff = min(max(handoff, 0), 1)
        self.echoSeconds = echoSeconds
        self.beats = beats
        self.isRealMix = isRealMix
        self.markerVisible = markerVisible
    }

    /// Where the outgoing track's part of the transition ends.
    public var endTime: TimeInterval { startTime + overlap }

    /// The standard crossfade: equal-power, unfiltered, the incoming track from its first frame,
    /// timed so the fade ends exactly as the outgoing track does.
    public static func crossfade(endingAt end: TimeInterval, overlap: TimeInterval) -> TransitionSpec {
        TransitionSpec(startTime: end - overlap, overlap: overlap)
    }

    /// Whether the outgoing track leaves through the echo.
    var echoes: Bool { echoSeconds > 0 && outgoing[.echo] != nil }

    /// Where the echo is first engaged: the key its send starts rising from.
    var echoStart: Double {
        guard let keys = outgoing[.echo], let rise = keys.firstIndex(where: { $0.value > 0 }) else { return 1 }
        return keys[max(rise - 1, 0)].at
    }

    /// What a deck goes out through at `progress`. The echo's repeats are heard through the fader
    /// too, so an echo out leaves the fader up and takes the track itself away with the echo's `dry`.
    func effects(outgoing isOutgoing: Bool, at progress: Double) -> TransitionEffects {
        let lanes = isOutgoing ? outgoing : incoming
        func value(_ lane: MixLane) -> Float { Float(lanes.value(lane, at: progress)) }
        return TransitionEffects(
            lowPassHz: value(.lowPass), highPassHz: value(.highPass),
            lowDb: value(.low), midDb: value(.mid), highDb: value(.high),
            echo: isOutgoing && echoes && progress >= echoStart
                ? .init(delaySeconds: Float(echoSeconds), send: value(.echo), dry: value(.gain)) : nil
        )
    }
}

/// A blend as it stands this instant: what the mix view's playhead and the seek bar's beat read.
public struct BlendReadout: Hashable, Sendable {
    public var spec: TransitionSpec
    /// How far through the transition it is, 0...1.
    public var progress: Double
    /// Whether the session has moved to the incoming track yet.
    public var handedOff: Bool
    /// Both tracks' positions in their own timelines, in seconds.
    public var outgoingPosition: TimeInterval
    public var incomingPosition: TimeInterval

    public init(spec: TransitionSpec, progress: Double, handedOff: Bool, outgoingPosition: TimeInterval, incomingPosition: TimeInterval) {
        self.spec = spec
        self.progress = progress
        self.handedOff = handedOff
        self.outgoingPosition = outgoingPosition
        self.incomingPosition = incomingPosition
    }
}

/// What a planner is asked about, every idle tick while a transition could be planned.
public struct TransitionContext: Sendable {
    public var outgoing: PlayableItem
    public var incoming: PlayableItem
    /// The outgoing track's position and length, in seconds.
    public var position: TimeInterval
    public var duration: TimeInterval
    /// The incoming track's length, when known (decoder, or the catalogue's figure).
    public var incomingDuration: TimeInterval?
    /// Where in the outgoing track the listener last moved the playhead to, if they did.
    public var seekedTo: TimeInterval?

    public init(
        outgoing: PlayableItem,
        incoming: PlayableItem,
        position: TimeInterval,
        duration: TimeInterval,
        incomingDuration: TimeInterval?,
        seekedTo: TimeInterval? = nil
    ) {
        self.outgoing = outgoing
        self.incoming = incoming
        self.position = position
        self.duration = duration
        self.incomingDuration = incomingDuration
        self.seekedTo = seekedTo
    }
}

/// Plans Automix transitions. The Automix module implements this; the engine asks it on every idle
/// tick (four times a second) while Automix is on and the current pair can transition, so it must
/// be cheap — the Android planner ran on the same cadence.
///
/// Returning nil means "no transition for this pair right now" (blocked, or not enough evidence to
/// place one): the tracks then change gaplessly.
@MainActor
public protocol TransitionPlanning: AnyObject {
    func transitionSpec(for context: TransitionContext) -> TransitionSpec?
    /// Whether the pair last asked about may still get a better answer.
    var isMeasuring: Bool { get }
    /// `item` is on repeat: nothing is planned, but what follows the loop can already be measured.
    func prepareAfterLoop(of item: PlayableItem, duration: TimeInterval)
}

public extension TransitionPlanning {
    var isMeasuring: Bool { false }
    func prepareAfterLoop(of item: PlayableItem, duration: TimeInterval) {}
}
