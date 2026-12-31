import AVFoundation
import XCTest
@testable import Playback

/// A quality upgrade's swap moves the track onto another copy of the same recording while it plays
/// (``AudioPlayerEngine/replaceCurrent(with:)``). Where the copy stands when the crossover begins is
/// the whole of whether the listener hears a moment twice (behind the playhead) or misses one (ahead).
@MainActor
final class UpgradeSwapTests: EngineTestCase {
    /// Plays a track, swaps another copy of it in, and answers how that copy stood against the
    /// playing one as the crossover began.
    private func swap(copyHasTap: Bool) async throws -> (skew: TimeInterval, inStep: Bool) {
        let current = try tone(20, frequency: 440, name: "swap-current-\(copyHasTap)")
        let better = PlayableItem.file(try ToneFile.tone(20, frequency: 660, in: directory, name: "swap-better-\(copyHasTap)"),
                                       id: "swap-better-\(copyHasTap)")
        let h = harness(queue: [current])
        h.engine.load(current, playWhenReady: true)
        await waitUntil("playing", timeout: 10) { h.engine.isPlaying && h.engine.position > 0.5 }
        // A lossless copy runs with no processing tap where the lossy one has one, so the two decks
        // take different times to sound once told to play.
        let standby: PlaybackDeckID = h.engine.activeDeckID == .a ? .b : .a
        h.processors[standby]?.alters = copyHasTap

        h.engine.replaceCurrent(with: better)
        await waitUntil("the copy is swapped in", timeout: 20) { h.engine.currentItem?.id == better.id }
        return try XCTUnwrap(h.engine.lastSwap, "the swap cut over instead of crossing over")
    }

    func testTheCopyIsStartedInStepWithThePlayingOneWhenItHasNoTap() async throws {
        let landed = try await swap(copyHasTap: false)
        XCTAssertTrue(landed.inStep, "the copy was started by the host clock")
        XCTAssertEqual(landed.skew, 0, accuracy: 0.04, "the copy began \(Int(landed.skew * 1_000)) ms off the playhead (negative: a repeat)")
    }

    func testTheCopyIsStartedInStepWithThePlayingOneWhenItHasATap() async throws {
        let landed = try await swap(copyHasTap: true)
        XCTAssertTrue(landed.inStep, "the copy was started by the host clock")
        XCTAssertEqual(landed.skew, 0, accuracy: 0.04, "the copy began \(Int(landed.skew * 1_000)) ms off the playhead (negative: a repeat)")
    }

    /// An upgrade that arrives while the song is on its way back from a blend's speed. Changing the
    /// playing copy's speed is a hole in the sound; the better copy comes in at the right one anyway.
    func testAnUpgradeDuringTheReturnFromABlendsSpeedLeavesThePlayingCopyAlone() async throws {
        let current = try tone(20, frequency: 440, name: "swap-stretched")
        let better = PlayableItem.file(try ToneFile.tone(20, frequency: 660, in: directory, name: "swap-stretched-better"), id: "swap-stretched-better")
        let h = harness(queue: [current])
        h.engine.load(current, playWhenReady: true)
        await waitUntil("playing", timeout: 10) { h.engine.isPlaying && h.engine.position > 0.5 }
        let stretched = h.engine.active
        stretched.rate = 1.1
        h.engine.settleRate()

        h.engine.replaceCurrent(with: better)
        XCTAssertEqual(stretched.rate, 1.1, accuracy: 0.001, "not touched while it is heard")
        await waitUntil("the copy is swapped in", timeout: 20) { h.engine.currentItem?.id == better.id }
        XCTAssertEqual(try XCTUnwrap(h.engine.lastSwap, "cut, not crossed over").skew, 0, accuracy: 0.04)
        XCTAssertEqual(h.engine.active.rate, 1)
    }

    /// A copy whose server never answers used to hold the standby deck, and every crossfade with
    /// it, until the open gave up on its own; and then the swap cut over to it, trading sound for
    /// silence. The open is bounded by the swap's deadline, and the playing copy carries on.
    /// (Case from Omi773's fork of BitChord-iOS.)
    func testACopyThatNeverOpensIsDroppedAtTheDeadlineAndThePlayingCopyCarriesOn() async throws {
        let current = try tone(30, frequency: 440, name: "swap-stalled-current")
        let url = try XCTUnwrap(current.fileURL)
        // Deaf to cancellation, as an AVFoundation load can be.
        let stalled = PlayableItem(id: "swap-stalled-copy", title: "Stalled copy", artist: "Test Artist", duration: 30,
                                   source: .asset {
                                       await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                                           DispatchQueue.global().asyncAfter(deadline: .now() + 25) { done.resume() }
                                       }
                                       return AVURLAsset(url: url)
                                   })
        let h = harness(queue: [current])
        h.engine.load(current, playWhenReady: true)
        await waitUntil("playing", timeout: 10) { h.engine.isPlaying && h.engine.position > 0.5 }
        let before = h.engine.position

        h.engine.replaceCurrent(with: stalled, dropIfStillOpening: true)
        XCTAssertTrue(h.engine.transitionsSuspended, "the swap holds the standby deck while the copy opens")
        await waitUntil("the swap gives up", timeout: 12) { !h.engine.transitionsSuspended }

        XCTAssertEqual(h.engine.currentItem?.id, current.id, "it cut over to a copy that never opened")
        XCTAssertEqual(h.engine.active.current?.item.id, current.id)
        XCTAssertTrue(h.engine.isPlaying)
        XCTAssertGreaterThan(h.engine.position, before + 5, "the playing copy carried on while the other opened")
    }
}
