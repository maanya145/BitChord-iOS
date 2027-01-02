import AudioDSP
import BitChordCore
import XCTest
@testable import Playback

private let fadeOut = [MixKey(0, 1), MixKey(1, 0, .cos)]
private let fadeIn = [MixKey(0, 0), MixKey(1, 1, .sin)]

/// 8 s from 14 s into the outgoing track, the incoming one cued at 30 s.
private func mix(
    outgoing: MixLanes = [.gain: fadeOut, .low: [MixKey(0, 0), MixKey(1, -12)], .lowPass: [MixKey(0, 20_000), MixKey(1, 300)]],
    incoming: MixLanes = [.gain: fadeIn, .low: [MixKey(0, -12), MixKey(1, 0)], .highPass: [MixKey(0, 800), MixKey(1, 20)]],
    incomingStart: Double = 0,
    handoff: Double = 0.5,
    echoSeconds: TimeInterval = 0,
    beats: TransitionSpec.Beats? = nil,
    isRealMix: Bool = true
) -> TransitionSpec {
    TransitionSpec(
        startTime: 14, overlap: 8, incomingCueTime: 30, outgoing: outgoing, incoming: incoming,
        incomingStart: incomingStart, handoff: handoff, echoSeconds: echoSeconds, beats: beats, isRealMix: isRealMix, markerVisible: true
    )
}

@MainActor
final class AutomixHandoffTests: XCTestCase {
    func testTheSessionMovesAtTheHandoffAndBothTracksPlayOn() {
        let blend = FakeBlend(mix())
        XCTAssertEqual(blend.controller.phase, .fading)
        XCTAssertTrue(blend.into.isPlaying)
        XCTAssertTrue(blend.host.mixInProgress)

        blend.play(3.9)
        XCTAssertEqual(blend.host.handoffs, 0, "still the outgoing song's half")
        XCTAssertTrue(blend.host.active === blend.out)

        blend.play(0.2)
        XCTAssertEqual(blend.host.handoffs, 1)
        XCTAssertTrue(blend.host.active === blend.into)
        XCTAssertEqual(blend.controller.phase, .fading)
        XCTAssertTrue(blend.out.isPlaying, "the outgoing song is faded out, not cut")
        XCTAssertGreaterThan(blend.out.volume, 0.3)
        XCTAssertTrue(blend.host.mixInProgress)

        blend.play(4.2)
        XCTAssertEqual(blend.controller.phase, .idle)
        XCTAssertEqual(blend.host.handoffs, 1)
        XCTAssertEqual(blend.into.volume, 1)
        XCTAssertEqual(blend.into.effects, .open)
        XCTAssertEqual(blend.out.retiredCount, 1)
        XCTAssertEqual(blend.into.retiredCount, 0)
        XCTAssertFalse(blend.host.mixInProgress)
    }

    func testAPauseBeforeTheHandoffParksBothTracks() {
        let blend = FakeBlend(mix())
        blend.play(2)
        blend.out.playWhenReady = false
        blend.controller.syncTransport()
        XCTAssertFalse(blend.into.playWhenReady)
        let volumes = (blend.out.volume, blend.into.volume)
        blend.play(30)
        XCTAssertEqual(blend.controller.phase, .fading)
        XCTAssertEqual(blend.host.handoffs, 0)
        XCTAssertEqual(blend.out.volume, volumes.0)
        XCTAssertEqual(blend.into.volume, volumes.1)

        blend.out.playWhenReady = true
        blend.play(2.2)
        XCTAssertEqual(blend.host.handoffs, 1)
    }

    func testAnIncomingTrackThatStartsLateIsSilentUntilThen() {
        let blend = FakeBlend(mix(incoming: [.gain: [MixKey(0, 0), MixKey(0.5, 0), MixKey(0.6, 1)]], incomingStart: 0.5, handoff: 0.55))
        blend.play(3.9)
        XCTAssertFalse(blend.into.playWhenReady)
        XCTAssertEqual(blend.into.position, 30, "it waits at its cue")
        XCTAssertEqual(blend.into.volume, 0)
        XCTAssertEqual(blend.out.volume, Float(cos(0.4875 * Double.pi / 2)), accuracy: 0.01, "while the outgoing track fades on its own")

        blend.play(0.2)
        XCTAssertTrue(blend.into.isPlaying)
        XCTAssertGreaterThan(blend.into.volume, 0)
        XCTAssertEqual(blend.host.handoffs, 0)
        blend.play(0.5)
        XCTAssertEqual(blend.host.handoffs, 1)

        blend.play(3.1)
        XCTAssertEqual(blend.controller.phase, .fading, "it gets the second half, not a whole transition of its own")
        blend.play(0.6)
        XCTAssertEqual(blend.controller.phase, .idle)
    }

    func testAnEchoOutRingsOnPastTheBlendWithTheSongItselfGone() {
        let blend = FakeBlend(mix(
            outgoing: [.gain: [MixKey(0, 1), MixKey(0.5, 1), MixKey(0.6, 0)], .echo: [MixKey(0.4, 0), MixKey(0.5, 1), MixKey(0.8, 1), MixKey(1, 0)]],
            echoSeconds: 0.5
        ))
        blend.play(8.2)
        XCTAssertEqual(blend.controller.phase, .fading, "five repeats, half a second apart, follow the last beat")
        XCTAssertEqual(blend.out.volume, blend.into.volume, accuracy: 0.001, "the repeats are heard through the fader, as open as the new song's")
        XCTAssertGreaterThan(blend.into.volume, 0.7, "which leaves them a little room and no more")
        XCTAssertLessThan(blend.into.volume, 0.8)
        XCTAssertEqual(blend.out.effects.echo?.dry ?? 1, 0, accuracy: 0.001, "but nothing of the song")
        XCTAssertEqual(blend.controller.blend?.progress, 1)

        blend.play(2)
        XCTAssertEqual(blend.controller.phase, .fading)
        blend.play(0.5)
        XCTAssertEqual(blend.controller.phase, .idle)
        XCTAssertEqual(blend.out.volumeWhenOpened, 0, "opening the echo brings the song back, so the fader goes first")
        XCTAssertEqual(blend.out.retiredCount, 1)
    }

    /// A lossless track played untouched has no echo to leave through: its fader has to do it.
    func testAnEchoOutOnATrackWithNoProcessingFadesInstead() {
        let spec = mix(outgoing: [.gain: [MixKey(0, 1), MixKey(0.5, 1), MixKey(0.6, 0)], .echo: [MixKey(0.4, 0), MixKey(0.5, 1)]], echoSeconds: 0.5)
        let blend = FakeBlend(spec)
        blend.out.rendersEffects = false
        blend.play(5.6)
        XCTAssertEqual(blend.controller.phase, .fading)
        XCTAssertEqual(blend.out.volume, 0, accuracy: 0.001)
    }

    func testTheSessionMovesBeforeTheOutgoingTrackRunsOut() {
        let blend = FakeBlend(mix(handoff: 1), outgoingLength: 18)
        blend.play(3.5)
        XCTAssertEqual(blend.host.handoffs, 0)
        blend.play(0.2)
        XCTAssertEqual(blend.host.handoffs, 1)
        XCTAssertFalse(blend.out.hasEnded, "moved while the outgoing deck still plays, not once it has stopped")
        blend.play(0.5)
        XCTAssertEqual(blend.controller.phase, .idle)
        XCTAssertTrue(blend.into.isPlaying)
        XCTAssertEqual(blend.into.volume, 1)
    }

    /// The outgoing track stops short of the length it claimed, before the handoff.
    func testAnOutgoingTrackEndingEarlyMovesOnToTheOneAlreadyHeard() {
        let blend = FakeBlend(mix())
        blend.play(1)
        blend.out.hasEnded = true
        XCTAssertTrue(blend.controller.onActiveEnded(), "the engine has nothing left to advance to")
        XCTAssertEqual(blend.host.handoffs, 1)
        blend.play(0.03)
        XCTAssertEqual(blend.controller.phase, .fading)
        XCTAssertLessThan(blend.into.volume, 0.3, "it goes on rising from where it was, not straight to full")
        blend.play(7.1)
        XCTAssertEqual(blend.controller.phase, .idle)
        XCTAssertEqual(blend.host.handoffs, 1)
        XCTAssertTrue(blend.into.isPlaying)
        XCTAssertEqual(blend.into.volume, 1)
        XCTAssertEqual(blend.into.effects, .open)
    }

    func testAnOutgoingTrackEndingWhileTheNextIsStillLoadingIsTheEnginesToMoveOn() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        host.deckA.position = 24
        controller.tick()
        XCTAssertEqual(controller.phase, .arming)
        XCTAssertFalse(controller.onActiveEnded())
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.handoffs, 0)
    }

    /// The incoming track stops arriving and the blend parks, but the outgoing one still ends.
    func testAStalledIncomingTrackDoesNotCutTheOutgoingOneOffLoud() {
        let blend = FakeBlend(mix(), outgoingLength: 22)
        blend.play(2)
        blend.into.knownDuration = nil
        for _ in 0..<198 {
            blend.host.now += 0.03
            blend.out.position += 0.03
            blend.controller.tick()
        }
        XCTAssertEqual(blend.out.position, 21.94, accuracy: 0.05)
        XCTAssertLessThan(blend.out.volume, 0.15)
        XCTAssertEqual(blend.host.handoffs, 1)
    }

    /// The echo's repeats are as much part of what is heard as the song they follow.
    func testAnEchoLeavesHeadroomForItsRepeats() {
        let blend = FakeBlend(mix(
            outgoing: [.gain: [MixKey(0, 1), MixKey(0.5, 1), MixKey(0.6, 0)], .echo: [MixKey(0.4, 0), MixKey(0.5, 1), MixKey(1, 1)]],
            incoming: [.gain: [MixKey(0, 0), MixKey(0.5, 1)]], echoSeconds: 0.5
        ))
        blend.play(6)
        XCTAssertEqual(blend.into.volume, 1 / 1.5, accuracy: 0.01, "the song is gone, its repeats at half are not")
    }

    /// Two full mixes over each other: with both faders up, their peaks would add up past full scale.
    func testBothFadersUpLeaveHeadroom() {
        let blend = FakeBlend(mix(outgoing: [.gain: [MixKey(0, 1), MixKey(0.7, 1), MixKey(1, 0)]], incoming: [.gain: [MixKey(0, 0), MixKey(0.3, 1)]]))
        blend.play(4)
        XCTAssertEqual(blend.out.volume, 0.5, accuracy: 0.001)
        XCTAssertEqual(blend.into.volume, 0.5, accuracy: 0.001)
        blend.play(3.6)
        XCTAssertEqual(blend.controller.phase, .fading)
        XCTAssertLessThanOrEqual(blend.out.volume + blend.into.volume, 1.0001)
        XCTAssertGreaterThan(blend.into.volume, 0.8, "the room is given back as the outgoing track leaves")
    }
}

/// The incoming track of a beat match is started on the outgoing one's beat, by the host clock. The
/// outgoing song beats twice a second from 0:00, so the planned 14 s is a beat.
@MainActor
final class AutomixBeatStartTests: XCTestCase {
    private func blend(incomingBeat: TimeInterval = 30, readyAt: TimeInterval = 13.62, startsInStep: Bool = true, beats: Bool = true) -> FakeBlend {
        func grid(_ first: TimeInterval) -> BeatGrid { BeatGrid(beat: 0.5, downbeats: [], firstBeat: first) }
        return FakeBlend(mix(beats: beats ? .init(outgoing: grid(0), incoming: grid(incomingBeat)) : nil), readyAt: readyAt, startsInStep: startsInStep)
    }

    func testItIsStartedAheadOfTheBeatToBeHeardOnIt() throws {
        let blend = blend()
        XCTAssertEqual(try XCTUnwrap(blend.into.startedInStepAt), 14, accuracy: 0.001)
        blend.play(4.5)
        XCTAssertEqual(blend.into.position, 30 + blend.out.position - 14, accuracy: 0.04)
        XCTAssertEqual(blend.host.handoffs, 1)
    }

    func testAGridThatIsOffThePlannedPointMovesTheStartOntoTheBeat() throws {
        // Cued 60 ms past its own beat, it starts that much after the outgoing one's.
        XCTAssertEqual(try XCTUnwrap(blend(incomingBeat: 29.94).into.startedInStepAt), 14.06, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(blend(incomingBeat: 30.06).into.startedInStepAt), 13.94, accuracy: 0.001)
    }

    func testATrackThatIsReadyLateWaitsForTheNextBeat() throws {
        XCTAssertEqual(try XCTUnwrap(blend(readyAt: 14.2).into.startedInStepAt), 14.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(blend(readyAt: 14.4).into.startedInStepAt), 15, accuracy: 0.001, "too close to schedule in")
    }

    func testAStartThatCannotBeScheduledStillPlays() {
        let blend = blend(readyAt: 14, startsInStep: false)
        XCTAssertTrue(blend.into.isPlaying)
        blend.play(8.1)
        XCTAssertEqual(blend.controller.phase, .idle)
    }

    func testABlendOffTheBeatStartsWhereItWasPlanned() {
        let early = blend(beats: false)
        XCTAssertFalse(early.into.playWhenReady)
        early.play(0.42)
        XCTAssertTrue(early.into.isPlaying)
        XCTAssertNil(early.into.startedInStepAt)
    }
}

@MainActor
final class AutomixInterruptionTests: XCTestCase {
    private struct Interruption {
        let name: String
        let act: @MainActor (FakeBlend) -> Void
    }

    private let everywhere = [
        Interruption(name: "skip") { $0.controller.onSkipRequested() },
        Interruption(name: "seek") { $0.controller.onSeek(to: 3) },
        Interruption(name: "error") { $0.controller.onError() },
    ]

    /// Before the handoff the listener is still on the outgoing song: that is the one that stays.
    func testBeforeTheHandoffTheOutgoingTrackStays() {
        let interruptions = everywhere + [
            Interruption(name: "queue change") { $0.controller.onUpcomingChanged(to: "three") },
            Interruption(name: "incoming track failed") { $0.controller.onArmFailed(itemID: "two") },
            Interruption(name: "Automix off") { $0.host.automixActive = false; $0.controller.tick() },
            Interruption(name: "party started") { $0.host.transitionsSuspended = true; $0.controller.tick() },
        ]
        for interruption in interruptions {
            let name = interruption.name
            let blend = FakeBlend(mix())
            blend.play(2)
            XCTAssertNotEqual(blend.out.effects, .open, name)
            let leaving = blend.into.volume
            blend.planner.spec = nil

            interruption.act(blend)
            XCTAssertEqual(blend.controller.phase, .bailing, name)
            XCTAssertEqual(blend.out.volume, 1, name)
            XCTAssertEqual(blend.out.effects, .open, name)
            XCTAssertNil(blend.controller.blend, name)
            XCTAssertFalse(blend.host.mixInProgress, name)
            blend.play(0.06)
            XCTAssertEqual(blend.into.volume, leaving * Float(cos(Double.pi / 4)), accuracy: 0.001, "\(name): ramped away, no click")

            blend.play(0.12)
            XCTAssertEqual(blend.controller.phase, .idle, name)
            XCTAssertEqual(blend.host.handoffs, 0, name)
            XCTAssertTrue(blend.out.isPlaying, name)
            XCTAssertEqual(blend.out.volume, 1, name)
            XCTAssertEqual(blend.out.retiredCount, 0, name)
            XCTAssertEqual(blend.into.retiredCount, 1, name)
        }
    }

    func testAfterTheHandoffTheIncomingTrackStays() {
        for interruption in everywhere {
            let name = interruption.name
            let blend = FakeBlend(mix())
            blend.play(5)
            XCTAssertEqual(blend.host.handoffs, 1, name)
            XCTAssertNotEqual(blend.into.effects, .open, name)

            interruption.act(blend)
            XCTAssertEqual(blend.controller.phase, .bailing, name)
            XCTAssertEqual(blend.into.volume, 1, name)
            XCTAssertEqual(blend.into.effects, .open, name)
            XCTAssertNotEqual(blend.out.effects, .open, "\(name): opened while heard, an echo would bring the song back")

            blend.play(0.18)
            XCTAssertEqual(blend.controller.phase, .idle, name)
            XCTAssertTrue(blend.into.isPlaying, name)
            XCTAssertEqual(blend.into.volume, 1, name)
            XCTAssertEqual(blend.into.retiredCount, 0, name)
            XCTAssertEqual(blend.out.retiredCount, 1, name)
            XCTAssertEqual(blend.out.volumeWhenOpened, 0, name)
        }
    }

    func testAQueueChangeAfterTheHandoffLeavesTheBlendAlone() {
        let blend = FakeBlend(mix())
        blend.play(5)
        blend.host.upcoming = FakeCrossfadeHost.item("three", duration: 30)
        blend.controller.onUpcomingChanged(to: "three")
        blend.play(1)
        XCTAssertEqual(blend.controller.phase, .fading, "what follows the incoming track doesn't matter to this one")
    }

    /// Nothing of the incoming track has sounded, so there is nothing to ramp away.
    func testAnInterruptionBeforeALateIncomingTrackStartsJustDropsIt() {
        let blend = FakeBlend(mix(incomingStart: 0.5, handoff: 0.55))
        blend.play(2)
        blend.planner.spec = nil
        blend.controller.onSkipRequested()
        XCTAssertEqual(blend.controller.phase, .idle)
        XCTAssertEqual(blend.out.volume, 1)
        XCTAssertEqual(blend.out.effects, .open)
        XCTAssertEqual(blend.out.retiredCount, 0)
        XCTAssertEqual(blend.into.retiredCount, 1)
        XCTAssertFalse(blend.into.playWhenReady)
    }
}

@MainActor
final class AutomixReadoutTests: XCTestCase {
    func testTheReadoutFollowsBothSongsThroughTheBlend() throws {
        let blend = FakeBlend(mix())
        blend.play(2)
        var readout = try XCTUnwrap(blend.controller.blend)
        XCTAssertEqual(readout.progress, 0.25, accuracy: 0.01)
        XCTAssertFalse(readout.handedOff)
        XCTAssertEqual(readout.outgoingPosition, 16, accuracy: 0.05)
        XCTAssertEqual(readout.incomingPosition, 32, accuracy: 0.05)
        XCTAssertEqual(readout.spec, blend.planner.spec)

        blend.play(4)
        readout = try XCTUnwrap(blend.controller.blend)
        XCTAssertEqual(readout.progress, 0.75, accuracy: 0.01)
        XCTAssertTrue(readout.handedOff)
        XCTAssertEqual(readout.outgoingPosition, 20, accuracy: 0.05, "still the outgoing song's, though the session has moved")
        XCTAssertEqual(readout.incomingPosition, 36, accuracy: 0.05)

        blend.play(2.2)
        XCTAssertNil(blend.controller.blend)
    }

    func testTheReadoutRunsOnTheOutgoingSongUntilALateOneStarts() {
        let blend = FakeBlend(mix(incomingStart: 0.5, handoff: 0.55))
        blend.play(2)
        XCTAssertEqual(blend.controller.blend?.progress ?? 0, 0.25, accuracy: 0.01)
        blend.play(4)
        XCTAssertEqual(blend.controller.blend?.progress ?? 0, 0.75, accuracy: 0.01)
    }

    func testAPlainFadeHasNoReadout() {
        let automix = FakeBlend(mix(isRealMix: false))
        automix.play(2)
        XCTAssertEqual(automix.controller.phase, .fading)
        XCTAssertNil(automix.controller.blend)
        XCTAssertFalse(automix.host.mixInProgress)

        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        XCTAssertNil(controller.blend)
        host.deckA.position = 20
        controller.tick()
        host.deckB.isReadyToPlay = true
        XCTAssertNil(controller.blend, "nothing is heard while it loads")
        host.deckA.position = 24
        controller.tick()
        XCTAssertEqual(controller.phase, .fading)
        XCTAssertNil(controller.blend)
    }
}

@MainActor
final class AutomixPlanningTests: XCTestCase {
    /// The controller doesn't own its host.
    private var hosts: [FakeCrossfadeHost] = []

    /// Automix on, 12 s into the outgoing track: close enough to load the next one, were it playing.
    private func automix(playing: Bool, spec: TransitionSpec? = mix()) -> (FakeCrossfadeHost, StubPlanner, CrossfadeController) {
        let host = FakeCrossfadeHost.playing()
        hosts.append(host)
        let planner = StubPlanner(spec: spec)
        host.automixActive = true
        host.planner = planner
        host.deckA.playWhenReady = playing
        host.deckA.position = 12
        return (host, planner, CrossfadeController(host: host))
    }

    func testAPausedTrackIsMarkedAsSoonAsItsPairIsMeasured() {
        let (host, planner, controller) = automix(playing: false, spec: nil)
        planner.isMeasuring = true
        XCTAssertEqual(controller.tick(), CrossfadeController.pausedStep)
        XCTAssertNil(host.window)
        XCTAssertTrue(controller.marksWhilePaused, "asked again until the pair is measured")

        planner.spec = mix()
        planner.isMeasuring = false
        controller.tick()
        XCTAssertEqual(host.window?.start ?? 0, 14.0 / 30, accuracy: 0.0001)
        XCTAssertEqual(host.window?.end ?? 0, 22.0 / 30, accuracy: 0.0001)
        XCTAssertFalse(controller.marksWhilePaused, "and a paused player goes quiet after that")
        XCTAssertTrue(host.armed.isEmpty, "a paused track loads nothing")
    }

    func testWhatCanMoveAPausedMarkerAsksForItAgain() {
        let changes: [(String, @MainActor (CrossfadeController) -> Void)] = [
            ("seek", { $0.onSeek(to: 5) }),
            ("queue change", { $0.onUpcomingChanged(to: "three") }),
            ("setting", { $0.onSettingsChanged() }),
            ("new song", { $0.onItemBecameCurrent() }),
        ]
        for (name, change) in changes {
            let (_, _, controller) = automix(playing: false)
            controller.tick()
            XCTAssertFalse(controller.marksWhilePaused, name)
            change(controller)
            XCTAssertTrue(controller.marksWhilePaused, name)
        }
    }

    func testAPausedTrackWithNothingToMarkStopsAsking() {
        let changes: [(String, (FakeCrossfadeHost) -> Void)] = [
            ("Automix off", { $0.automixActive = false }),
            ("party", { $0.transitionsSuspended = true }),
            ("nothing queued", { $0.upcoming = nil }),
            ("repeat one", { $0.upcoming = $0.current }),
            ("video", { $0.upcoming = FakeCrossfadeHost.item("clip", videoOrigin: true) }),
        ]
        for (name, change) in changes {
            let (host, planner, controller) = automix(playing: false)
            planner.isMeasuring = true
            change(host)
            controller.tick()
            XCTAssertFalse(controller.marksWhilePaused, name)
            XCTAssertTrue(planner.contexts.isEmpty, name)
        }
        let (host, _, controller) = automix(playing: false)
        host.currentEnd = nil
        controller.tick()
        XCTAssertTrue(controller.marksWhilePaused, "a length still loading is worth waiting for")
    }

    func testRepeatOneStillMeasuresWhatFollowsTheLoop() {
        let (host, planner, controller) = automix(playing: true)
        host.upcoming = host.current
        controller.tick()
        XCTAssertEqual(planner.preparedAfterLoop.map(\.id), ["one"])
        XCTAssertEqual(planner.preparedAfterLoop.first?.duration, 30)
        XCTAssertTrue(planner.contexts.isEmpty, "nothing is planned for a track into itself")
        XCTAssertEqual(controller.phase, .idle)

        host.automixActive = false
        controller.tick()
        XCTAssertEqual(planner.preparedAfterLoop.count, 1)
    }

    func testThePlannerHearsWhereTheListenerMovedToInThisSong() {
        let (_, planner, controller) = automix(playing: true, spec: nil)
        controller.tick()
        XCTAssertNil(planner.contexts.last?.seekedTo)
        controller.onSeek(to: 12)
        controller.tick()
        XCTAssertEqual(planner.contexts.last?.seekedTo, 12)
        controller.onItemBecameCurrent()
        controller.tick()
        XCTAssertNil(planner.contexts.last?.seekedTo, "the next song starts with none")
    }
}
