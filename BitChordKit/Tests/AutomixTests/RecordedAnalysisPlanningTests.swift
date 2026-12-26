import XCTest
@testable import Automix

/// The planner over analyses of real songs, recorded by ``AutomixLiveTests`` (SoundHelix songs 1
/// and 2, analysed with both models) and loaded through the store's own file format.
final class RecordedAnalysisPlanningTests: XCTestCase {

    private func recorded(_ id: String) throws -> TrackAnalysis {
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/\(id).analysis", withExtension: "json"))
        let directory = try SyntheticAudio.temporaryDirectory(for: self)
        try FileManager.default.copyItem(at: fixture, to: directory.appendingPathComponent(AutomixAnalysisStore.fileName(for: id)))
        return try XCTUnwrap(AutomixAnalysisStore(directory: directory).load(id))
    }

    func testRecordedAnalysesLoadThroughTheStore() throws {
        let first = try recorded("soundhelix-song-1")
        let second = try recorded("soundhelix-song-2")
        for analysis in [first, second] {
            XCTAssertTrue(analysis.isUsable)
            XCTAssertEqual(analysis.vocalActivityMask.count, analysis.energyCurve.count)
            XCTAssertEqual(analysis.lowEnergyCurve.count, analysis.energyCurve.count)
            XCTAssertLessThan(analysis.contentEndTime, analysis.duration)
            XCTAssertEqual(analysis.downbeats, analysis.downbeats.sorted())
        }
        XCTAssertEqual(second.key, "B♭ minor", "accidentals survive analysis, the bridge and the store")
    }

    func testTwoRealSongsAreMixedNearTheEndIntoTheNextSongsIntro() throws {
        let outgoing = try recorded("soundhelix-song-1")
        let incoming = try recorded("soundhelix-song-2")
        let plan = MixPlanner.plan(MixPlanInput(
            out: outgoing, into: incoming, outID: outgoing.trackId, inID: incoming.trackId,
            outDuration: outgoing.duration, inDuration: incoming.duration, earliest: 30
        ))
        print("RECORDED \(plan.summary) out=\(plan.mixOut) in=\(plan.mixIn) length=\(plan.duration) rate=\(plan.rate) \(plan.facts)")
        XCTAssertTrue(plan.facts.haveAnalysis)
        XCTAssertNotEqual(plan.style.id, .seam)
        // The grids cover only the first song's opening and its end; the blend sits at the end, not
        // back at the last downbeat the model found five minutes earlier.
        XCTAssertGreaterThanOrEqual(plan.mixOut, 0.75 * outgoing.duration)
        XCTAssertLessThanOrEqual(plan.mixOut + plan.duration, outgoing.duration)
        XCTAssertLessThanOrEqual(plan.duration, 20)
        XCTAssertLessThan(plan.mixIn, incoming.duration / 2)
        XCTAssertTrue(plan.rate == 1 || MixPlanner.stretchAllowed(plan.rate))
    }
}
