import Automix
import BitChordCore
import Playback
import XCTest
@testable import BitChord

/// The mix view's data over its life: what it reads, when, and what it lets go of. Two or three songs
/// sit paused in a real engine, which asks Automix's planner about them as it does in the app.
@MainActor
final class MixViewModelTests: XCTestCase {
    /// An analyzer whose measurements and waves the test hands out.
    private final class Analyses: AutomixAnalysisProviding {
        var measured: Set<String> = []
        var failing: Set<String> = []
        /// Reads never finish until this is off, or they are cancelled.
        var isStuck = false
        private(set) var reads: [String] = []

        func analysis(for trackId: String) -> TrackAnalysis {
            guard measured.contains(trackId) else { return TrackAnalysis(trackId: trackId) }
            return TrackAnalysis(status: TrackAnalysis.statusReady, trackId: trackId, duration: 30, bpm: 120, beatInterval: 0.5,
                                 beatConfidence: 0.9, downbeats: stride(from: 0, to: 30, by: 2).map { $0 }, key: "A minor")
        }

        func state(of trackId: String) -> AutomixAnalysisState { measured.contains(trackId) ? .analysed : .analysing }
        func request(trackId: String, uri: URL, durationSeconds: Double) {}

        func mixWaveform(trackId: String, uri: URL, durationSeconds: Double, from start: Double, to end: Double) async -> MixWaveform.Bands? {
            reads.append(trackId)
            while isStuck, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            return failing.contains(trackId) ? nil : MixWaveform.Bands(low: [1], mid: [0.5], high: [0.2])
        }
    }

    private var harness: PlayerHarness!
    private var analyses: Analyses!
    private var planner: AutomixTransitionPlanner!
    private var songs: [Song] = []
    private var isStopped = false
    private var blend: BlendReadout?
    private var clock: TimeInterval = 100

    /// Loads the songs, waits until Automix has planned the first two, and pauses.
    private func makeModel(measured: Set<Int> = [0, 1]) async throws -> MixViewModel {
        let settings = makeTestSettings()
        harness = PlayerHarness(test: self, settings: settings)
        analyses = Analyses()
        songs = try (0..<3).map { try harness.song("mixView000\($0)", seconds: 30) }
        analyses.measured = Set(measured.map { songs[$0].videoId })
        planner = AutomixTransitionPlanner(isStopped: { [unowned self] in isStopped }) { [analyses] in analyses! }
        harness.engine.transitionPlanner = planner
        harness.player.automix = planner
        settings.smartFadeEnabled = true
        harness.player.play(songs, startAt: 0)
        await waitUntil("the pair is planned") { self.planner.pairStatus?.nextId == self.songs[1].videoId }
        harness.player.pause()
        let model = MixViewModel(player: harness.player, blend: { [unowned self] in blend }, now: { [unowned self] in clock })
        addTeardownBlock { @MainActor in model.close() }
        return model
    }

    /// Asks for the plan again, as the engine does on its next tick.
    private func replan() {
        let engine = harness.engine
        guard let current = engine.currentItem, let next = engine.upcomingItem else { return XCTFail("nothing loaded") }
        _ = planner.transitionSpec(for: TransitionContext(outgoing: current, incoming: next, position: 0, duration: 30, incomingDuration: 30))
    }

    private func isReady(_ wave: MixWaveState) -> Bool {
        if case .ready = wave { return true }
        return false
    }

    func testWavesAreReadWhileTheViewIsOpenAndOnlyForMeasuredSongs() async throws {
        let model = try await makeModel(measured: [0])
        XCTAssertTrue(analyses.reads.isEmpty, "nobody is looking")

        model.open()
        XCTAssertEqual(model.transition?.outgoing.song.videoId, songs[0].videoId)
        XCTAssertEqual(model.transition?.incoming.isAnalysing, true)
        XCTAssertNil(model.progress(), "planned, not under way")
        await waitUntil("the measured song's wave") { self.isReady(model.outgoingWave) }
        XCTAssertEqual(model.incomingWave, .loading)
        XCTAssertEqual(analyses.reads, [songs[0].videoId])

        analyses.measured.insert(songs[1].videoId)
        replan()
        await waitUntil("the other wave, once measured") { self.isReady(model.incomingWave) }
        XCTAssertEqual(model.transition?.incoming.bpm, 120)
        XCTAssertEqual(analyses.reads.last, songs[1].videoId)

        model.close()
        analyses.isStuck = true
        model.open()
        XCTAssertTrue(isReady(model.outgoingWave) && isReady(model.incomingWave), "opened again, both are there at once")
        try await Task.sleep(for: .milliseconds(600)) // Two steps in which nothing may be read.
        XCTAssertEqual(analyses.reads.count, 2)
    }

    func testClosingTheViewLetsItsReadsFinishForTheNextTime() async throws {
        let model = try await makeModel()
        analyses.isStuck = true
        model.open()
        await waitUntil("a read is under way") { self.analyses.reads.count == 1 }
        model.close()
        analyses.isStuck = false
        await waitUntil("the other song's read") { self.analyses.reads.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        analyses.isStuck = true
        model.open()
        XCTAssertTrue(isReady(model.outgoingWave) && isReady(model.incomingWave), "opened again, both are there at once")
        XCTAssertEqual(analyses.reads.count, 2)
    }

    func testAnotherNextSongLeavesThePlayingSongsWave() async throws {
        let model = try await makeModel(measured: [0, 1, 2])
        model.open()
        await waitUntil("both waves") { self.isReady(model.outgoingWave) && self.isReady(model.incomingWave) }
        analyses.isStuck = true
        _ = harness.player.remove(at: 1)
        replan()
        await waitUntil("the new pair") { model.transition?.incoming.song.videoId == self.songs[2].videoId }
        XCTAssertTrue(isReady(model.outgoingWave), "the same song, the same wave")
        XCTAssertEqual(model.incomingWave, .loading)
    }

    func testAFailedReadIsTriedAgainAfterFiveSeconds() async throws {
        let model = try await makeModel()
        analyses.failing = [songs[0].videoId]
        model.open()
        await waitUntil("the other wave") { self.isReady(model.incomingWave) }
        XCTAssertEqual(model.outgoingWave, .unavailable)
        analyses.failing = []
        clock += 4.9
        try await Task.sleep(for: .milliseconds(600)) // Two steps in which nothing may be read.
        XCTAssertEqual(analyses.reads.count, 2)

        clock += 0.2
        await waitUntil("the second try") { self.isReady(model.outgoingWave) }
        XCTAssertEqual(analyses.reads.count, 3)
    }

    func testAFinishedBlendKeepsItsLastFrame() async throws {
        let model = try await makeModel()
        let spec = TransitionSpec(startTime: 20, overlap: 4, isRealMix: true)
        blend = BlendReadout(spec: spec, progress: 0.4, handedOff: true, outgoingPosition: 21.6, incomingPosition: 1.6)
        model.open()
        XCTAssertEqual(model.progress(), 0.4)
        let frame = try XCTUnwrap(model.transition)

        blend = nil
        XCTAssertEqual(model.progress(), 1)
        analyses.measured = []
        replan()
        try await Task.sleep(for: .milliseconds(600)) // Two steps in which the plan may not take over.
        XCTAssertEqual(model.transition, frame, "a new plan doesn't replace what just played")
        XCTAssertEqual(model.progress(), 1)
    }

    func testTheNextPairDropsTheOldWaves() async throws {
        let model = try await makeModel(measured: [0, 1, 2])
        model.open()
        await waitUntil("both waves") { self.isReady(model.outgoingWave) && self.isReady(model.incomingWave) }
        analyses.isStuck = true
        _ = harness.player.next()
        await waitUntil("the next pair") { model.transition?.outgoing.song.videoId == self.songs[1].videoId }
        XCTAssertEqual([model.outgoingWave, model.incomingWave], [.loading, .loading])
        analyses.isStuck = false
        await waitUntil("its own waves") { self.isReady(model.outgoingWave) && self.isReady(model.incomingWave) }
        XCTAssertEqual(analyses.reads.suffix(2), [songs[1].videoId, songs[2].videoId])
    }

    func testAPlanThatNoLongerHoldsIsLetGo() async throws {
        let model = try await makeModel()
        model.open()
        XCTAssertNotNil(model.transition)
        isStopped = true
        clock += 1.4
        try await Task.sleep(for: .milliseconds(600)) // Two steps: a moment between two plans is no reason.
        XCTAssertNotNil(model.transition)
        clock += 0.2
        await waitUntil("the old plan is gone") { model.transition == nil }
        XCTAssertFalse(model.isUnavailable)
        clock += 2.5
        await waitUntil("the view is told") { model.isUnavailable }
    }

    func testWithNothingComingUpTheViewIsToldSo() async throws {
        let model = try await makeModel()
        isStopped = true // Automix off, a party or karaoke: the last plan no longer holds.
        model.open()
        XCTAssertNil(model.transition)
        XCTAssertFalse(model.isUnavailable)
        clock += 2.5
        await waitUntil("the view is told") { model.isUnavailable }
    }
}
