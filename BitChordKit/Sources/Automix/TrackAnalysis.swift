/*
 * Ported from Orchard (https://github.com/SFG5453/Orchard).
 *
 * Copyright (C) 2026 SFG545 (original Orchard implementation)
 * Copyright (C) 2026 Kushagra Singh (BitChord adaptation)
 *
 * Orchard's original source is licensed under the GNU Affero General Public
 * License, version 3 or later. Per AGPLv3 section 13, this file is combined
 * here into BitChord -- a work licensed under the GNU General Public
 * License, version 3 or later -- and remains itself governed by the AGPLv3
 * as part of that combination.
 *
 * This program is distributed in the hope that it will be useful, but
 * WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero
 * General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import Foundation

/// Stored offline analysis for one track, in that track's own timeline seconds.
///
/// This is the contract between ``TrackAnalyzer`` and ``MixPlanner``. Nothing here is PCM: the
/// planner reads these fields and their confidences, and never touches audio. Every field is
/// optional, because the planner degrades on missing evidence rather than requiring it; an
/// all-defaults instance is a legitimate input that simply plans a plain crossfade.
///
/// The DSP pass (see `AutomixAnalyzer`) fills every whole-track field; the Beat This! and
/// open-unmix model passes refine the beat grid and the vocal mask where they run, and add the
/// curves and grids over the song's opening and end.
public struct TrackAnalysis: Sendable, Equatable {
    public static let statusReady = "ready"

    /// Blank means "no status was reported", which counts as ready. Any other value must be
    /// ``statusReady`` for the planner to trust the rest of the fields.
    public var status: String
    /// Guards against a stale analysis being paired with the wrong track.
    public var trackId: String
    public var duration: Double

    public var bpm: Double
    /// Seconds per beat. Redundant with ``bpm``, but the analyzer measures it directly and it
    /// survives tempo drift better, so it is preferred wherever both are available.
    public var beatInterval: Double
    /// How far the beat grid can be trusted, 0...1. A catalog tempo lookup merges in at 0, so a
    /// metadata BPM alone can never authorize beat-matching.
    public var beatConfidence: Double
    public var downbeats: [Double]
    public var phraseBoundaries: [Double]
    public var firstBeat: Double

    public var key: String
    public var keyConfidence: Double

    /// Where the file starts making sound, and where the first musical event lands.
    public var audibleStartTime: Double?
    public var pickupTime: Double?
    public var introEndTime: Double
    /// Where the content actually ends, excluding trailing silence.
    public var contentEndTime: Double
    public var outroStartTime: Double

    public var mixInTime: Double
    public var mixOutTime: Double
    public var mixInCandidates: [MixCandidate]
    public var mixOutCandidates: [MixCandidate]

    public var energyCurve: [EnergySample]
    /// Low-band energy, present only when the analyzer ran a band split. Drives the bass swap.
    public var lowEnergyCurve: [EnergySample]
    /// Per-sample vocal activity, indexed against ``energyCurve`` sample times. Empty, or any
    /// length other than the energy curve's, means "no evidence", which never blocks a
    /// transition.
    public var vocalActivityMask: [Double]
    /// Whole-track vocal likelihood, distinct from the per-sample ``vocalActivityMask``.
    public var vocalProbability: Double

    /// Beat This!'s grid over the opening (what the song is mixed *in* on) and over its last minute
    /// (what it is mixed *out* on), kept apart. One grid cannot fit both: a breakdown that comes back
    /// half a beat off breaks any single fit. Nil where the model found too few beats there.
    public var headBeats: BeatSide?
    public var tailBeats: BeatSide?
    /// The vocal model's own output over each window it ran on. Unlike ``vocalActivityMask`` this
    /// says where nothing was measured, which must not be read as instrumental.
    public var vocalWindows: [CurveWindow]
    /// The level over the same windows: fine enough to judge one bar's loudness, which the 240-point
    /// ``energyCurve`` is not.
    public var levelWindows: [CurveWindow]

    public init(
        status: String = "",
        trackId: String = "",
        duration: Double = 0,
        bpm: Double = 0,
        beatInterval: Double = 0,
        beatConfidence: Double = 0,
        downbeats: [Double] = [],
        phraseBoundaries: [Double] = [],
        firstBeat: Double = 0,
        key: String = "",
        keyConfidence: Double = 0,
        audibleStartTime: Double? = nil,
        pickupTime: Double? = nil,
        introEndTime: Double = 0,
        contentEndTime: Double = 0,
        outroStartTime: Double = 0,
        mixInTime: Double = 0,
        mixOutTime: Double = 0,
        mixInCandidates: [MixCandidate] = [],
        mixOutCandidates: [MixCandidate] = [],
        energyCurve: [EnergySample] = [],
        lowEnergyCurve: [EnergySample] = [],
        vocalActivityMask: [Double] = [],
        vocalProbability: Double = 0,
        headBeats: BeatSide? = nil,
        tailBeats: BeatSide? = nil,
        vocalWindows: [CurveWindow] = [],
        levelWindows: [CurveWindow] = []
    ) {
        self.status = status
        self.trackId = trackId
        self.duration = duration
        self.bpm = bpm
        self.beatInterval = beatInterval
        self.beatConfidence = beatConfidence
        self.downbeats = downbeats
        self.phraseBoundaries = phraseBoundaries
        self.firstBeat = firstBeat
        self.key = key
        self.keyConfidence = keyConfidence
        self.audibleStartTime = audibleStartTime
        self.pickupTime = pickupTime
        self.introEndTime = introEndTime
        self.contentEndTime = contentEndTime
        self.outroStartTime = outroStartTime
        self.mixInTime = mixInTime
        self.mixOutTime = mixOutTime
        self.mixInCandidates = mixInCandidates
        self.mixOutCandidates = mixOutCandidates
        self.energyCurve = energyCurve
        self.lowEnergyCurve = lowEnergyCurve
        self.vocalActivityMask = vocalActivityMask
        self.vocalProbability = vocalProbability
        self.headBeats = headBeats
        self.tailBeats = tailBeats
        self.vocalWindows = vocalWindows
        self.levelWindows = levelWindows
    }

    /// Whether this analysis actually describes a track, as opposed to standing in for one that
    /// has not been analysed or could not be.
    ///
    /// Both no-analysis states have to be excluded, and they look different: a track nothing has
    /// looked at yet has a blank ``status``, while one whose decode failed is recorded
    /// ``statusReady`` with every field at its default so it is not retried forever. A zero
    /// ``bpm`` is what separates the second from a real result.
    public var isUsable: Bool { status == Self.statusReady && bpm > 0 }

    /// A vocal value above this counts as singing. Measured on the open-unmix output: a clear chorus
    /// reads 0.57–0.71, a soft verse over the music 0.2–0.4, an instrumental break 0.02–0.15.
    static let vocalActiveThreshold = 0.25

    /// The DSP heuristic's vocal value, moved onto the model's scale: its own decision boundary (0.6,
    /// where it was tuned) lands on ``vocalActiveThreshold``, linearly on either side, so it decides
    /// exactly what it used to.
    static func heuristicVocalOnModelScale(_ value: Double) -> Double {
        guard value.isFinite else { return value }
        let tuned = 0.6
        let v = value.coerced(0, 1)
        if v < tuned { return v / tuned * vocalActiveThreshold }
        return vocalActiveThreshold + (v - tuned) / (1 - tuned) * (1 - vocalActiveThreshold)
    }
}

/// One point on an energy curve. `energy` is in whatever scale the analyzer chose.
public struct EnergySample: Sendable, Equatable, Hashable {
    public var time: Double
    public var energy: Double

    public init(time: Double, energy: Double) {
        self.time = time
        self.energy = energy
    }
}

/// A candidate point for a transition to enter or leave on. `score` is the analyzer's own
/// confidence; `type` is what it recognized (`pickup`, `intro_drop`, `main_drop`, `phrase`,
/// `energy_cliff`, `outro_start`, `content_end`, ...), and carries its own weight in ranking.
public struct MixCandidate: Sendable, Equatable, Hashable {
    public var time: Double
    public var score: Double
    public var type: String

    public init(time: Double, score: Double, type: String) {
        self.time = time
        self.score = score
        self.type = type
    }
}

/// The model's beats over one stretch of a track, in its own seconds.
public struct BeatSide: Sendable, Equatable {
    public var beats: [Double]
    public var downbeats: [Double]
    /// The tempo across them.
    public var bpm: Double
    /// The grid's confidence, 0...1.
    public var confidence: Double

    public init(beats: [Double], downbeats: [Double], bpm: Double, confidence: Double) {
        self.beats = beats
        self.downbeats = downbeats
        self.bpm = bpm
        self.confidence = confidence
    }
}

/// One curve over one analysed window: `values` at `frameRate` per second from `startTime` (track
/// seconds). The vocal model's output, or the level.
public struct CurveWindow: Sendable, Equatable {
    public var startTime: Double
    public var frameRate: Double
    public var values: [Float]

    public init(startTime: Double, frameRate: Double, values: [Float]) {
        self.startTime = startTime
        self.frameRate = frameRate
        self.values = values
    }

    public var endTime: Double { startTime + Double(values.count) / frameRate }

    /// Frames per second of ``TrackAnalysis/levelWindows``.
    static let levelFrameRate = 10.0

    /// A level window's value for an RMS: -60...0 dBFS onto 0...1, so hundredths are 0.6 dB steps.
    static func level(fromRMS rms: Double) -> Double {
        rms <= 1e-3 ? 0 : ((20 * log10(rms) + 60) / 60).coerced(0, 1)
    }
}

// MARK: - Numeric helpers

extension Double {
    /// Non-finite guard: `NaN` and `Infinity` read as zero.
    var orZero: Double { isFinite ? self : 0 }

    /// Kotlin's `coerceIn`: pinned into `lower...upper`.
    func coerced(_ lower: Double, _ upper: Double) -> Double { Swift.max(lower, Swift.min(upper, self)) }
}

extension Optional where Wrapped == Double {
    var orZero: Double { self?.orZero ?? 0 }
}

extension String {
    /// Kotlin's `isBlank`: empty or whitespace only.
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}

/// Where one track stands in Automix's analysis, for stats for nerds and the scrubber marker.
///
/// The three no-result states are kept apart because they call for different reactions:
/// ``waiting`` resolves itself once bytes arrive, ``analysing`` resolves itself in a few seconds,
/// and ``failed`` never resolves at all. From outside they look identical, which is precisely why
/// the line has to say which.
public enum AutomixAnalysisState: String, Sendable, Equatable, CaseIterable {
    /// Nothing in flight and no result — usually waiting on bytes to arrive.
    case waiting
    /// Decode and inference running now; a result is a few seconds away.
    case analysing
    /// Measured, with a tempo the planner can actually use.
    case analysed
    /// Measured off the track's opening, with the whole-track pass running now to replace those
    /// numbers with better ones. Its own state because it is genuinely both: already usable, and
    /// about to move.
    case refining
    /// Tried and came back with nothing usable — a decode error, or audio that yielded no tempo.
    case failed

    /// Whether the incoming side of a transition has enough to enter on: a head-only result
    /// measures exactly what the incoming side is read for.
    public var isMeasuredEnoughToEnterOn: Bool { self == .analysed || self == .refining }

    /// Derives a track's state from what the analyzer knows about it.
    ///
    /// Usable first, and a pass in flight *second*: a track measured off its opening reads as
    /// analysed, then finishes caching and has the whole-track pass run over it; reporting
    /// "analysing" throughout that would read as having gone backwards.
    public static func of(_ analysis: TrackAnalysis, running: Bool) -> AutomixAnalysisState {
        if analysis.isUsable { return running ? .refining : .analysed }
        if running { return .analysing }
        // A recorded-but-unusable result is the analyzer saying it tried and will not try again;
        // a track nothing has looked at yet has no status at all.
        if analysis.status == TrackAnalysis.statusReady { return .failed }
        return .waiting
    }
}
