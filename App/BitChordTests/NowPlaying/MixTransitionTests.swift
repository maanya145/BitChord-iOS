import Automix
import BitChordCore
import XCTest
@testable import BitChord

/// A planned blend laid out for the mix view.
@MainActor
final class MixTransitionTests: XCTestCase {
    private let first = Song(videoId: "mixOut00001", title: "Out", artist: "A")
    private let second = Song(videoId: "mixIn000001", title: "In", artist: "B")

    private func analysis(bpm: Double, key: String, downbeats: [Double] = []) -> TrackAnalysis {
        TrackAnalysis(status: TrackAnalysis.statusReady, duration: 200, bpm: bpm, downbeats: downbeats, key: key)
    }

    /// 180...196 s of a 120 bpm song into 10 s of the next, which runs 5% fast.
    private func pair(
        _ style: MixStyleID, next: AutomixAnalysisState = .analysed, length: Double = 16, beat: Double? = 0.5, rate: Double = 1.05
    ) -> AutomixPairStatus {
        var plan = MixPlanner.plan(MixPlanInput(
            out: TrackAnalysis(), into: TrackAnalysis(), outID: first.videoId, inID: second.videoId,
            outDuration: 200, inDuration: 0, earliest: 0
        ))
        plan.decision.style = .of(style)
        plan.mixOut = 180
        plan.duration = length
        plan.mixIn = 10
        plan.rate = rate
        plan.beatSeconds = beat
        return AutomixPairStatus(currentSong: first, nextSong: second, current: .analysed, next: next, plan: plan, currentDuration: 201, nextDuration: 0)
    }

    func testABlendIsPlacedInBothSongsWithItsBeatsAndFaders() {
        let mix = MixTransition(
            pair: pair(.bassSwap),
            outgoing: analysis(bpm: 120, key: "A minor", downbeats: [177.2, 179.2, 181.2]), incoming: analysis(bpm: 114.3, key: "E♭ major")
        )
        XCTAssertEqual([mix.outStart, mix.outEnd, mix.inStart], [180, 196, 10])
        XCTAssertEqual(mix.inEnd, 26.8, accuracy: 1e-9, "the next song covers more of itself, sped up")
        XCTAssertEqual(mix.outgoing.from, 176.16, accuracy: 1e-9)
        XCTAssertEqual(mix.outgoing.to, 199.84, accuracy: 1e-9)
        XCTAssertEqual(mix.incoming.from, 5.968, accuracy: 1e-9)
        XCTAssertEqual(mix.incoming.to, 30.832, accuracy: 1e-9)
        XCTAssertEqual(mix.outgoing.bpm, 120)
        XCTAssertEqual(mix.outgoing.key, "8A")
        XCTAssertEqual(mix.incoming.key, "5B")
        XCTAssertEqual(mix.outgoing.duration, 201)
        XCTAssertEqual(mix.incoming.duration, 200, "the analysis knows the length the queue doesn't")

        XCTAssertEqual(mix.beats, 32)
        XCTAssertEqual(mix.beatMarks.count, 32)
        XCTAssertEqual(mix.beatMarks.first ?? 0, 0.2 / 16, accuracy: 1e-9, "counted from the downbeat at 179.2")
        XCTAssertEqual(mix.fadeOut.count, 64)
        XCTAssertEqual(mix.fadeIn.count, 64)
        XCTAssertEqual([mix.fadeOut[0], mix.fadeIn[0]], [1, 0])
        XCTAssertEqual(mix.fadeOut[63], 0, accuracy: 1e-9)
        XCTAssertEqual(mix.fadeIn[63], 1, accuracy: 1e-9)
        XCTAssertEqual(mix.bassSwapAt, 0.5)
    }

    func testAnEchoOutKeepsSoundingAfterItsFaderCloses() {
        let mix = MixTransition(
            pair: pair(.echoOut, length: 8, rate: 1), outgoing: analysis(bpm: 120, key: ""), incoming: analysis(bpm: 90, key: "")
        )
        // The fader closes at 0.65; the repeats start at half level and lose 60% every half second.
        XCTAssertEqual(mix.fadeOut[41], 0.5 * pow(0.4, (41.0 / 63 - 0.65) * 8 / 0.5), accuracy: 1e-6)
        XCTAssertEqual(mix.fadeOut[63], 0.5 * pow(0.4, 0.35 * 8 / 0.5), accuracy: 1e-6)
        XCTAssertNil(mix.bassSwapAt)
    }

    func testASongStillBeingMeasuredIsFlaggedAndHasNoNumbers() {
        let status = pair(.crossfade, next: .analysing, beat: nil)
        let mix = MixTransition(pair: status, outgoing: analysis(bpm: 120, key: "A minor"), incoming: TrackAnalysis())
        XCTAssertFalse(mix.outgoing.isAnalysing)
        XCTAssertTrue(mix.incoming.isAnalysing)
        XCTAssertNil(mix.incoming.bpm)
        XCTAssertNil(mix.incoming.key)
        XCTAssertEqual(mix.beats, 0)
        XCTAssertTrue(mix.beatMarks.isEmpty)

        let live = MixTransition(pair: status, outgoing: analysis(bpm: 120, key: "A minor"), incoming: TrackAnalysis(), isLive: true)
        XCTAssertFalse(live.incoming.isAnalysing, "a blend under way waits for no measurement")
    }

    func testAGaplessJoinIsStillWideEnoughToDraw() {
        let mix = MixTransition(pair: pair(.seam, length: 0.08, beat: nil), outgoing: TrackAnalysis(), incoming: TrackAnalysis())
        XCTAssertEqual(mix.outEnd - mix.outStart, 0.5, accuracy: 1e-9)
        XCTAssertNil(mix.lengthLabel, "not \"1 sec\"")
    }
}
