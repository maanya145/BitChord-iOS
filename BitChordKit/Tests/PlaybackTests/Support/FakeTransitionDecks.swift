import AudioDSP
import BitChordCore
import Foundation
@testable import Playback

/// A deck whose position, readiness and end state the test sets by hand.
@MainActor
final class FakeDeck: TransitionDeck {
    let name: String
    var volume: Float = 1
    var position: TimeInterval = 0
    var knownDuration: TimeInterval?
    var playWhenReady = false
    var isReadyToPlay = false
    var hasEnded = false
    var isIdle = false
    var rate: Float = 1
    var rendersEffects = true
    var effects = TransitionEffects.open
    /// How loud the deck was when its effects were last opened: an echo's dry signal comes back then.
    var volumeWhenOpened: Float?
    /// What ``start(inStepWith:at:margin:)`` answers, and where on the other deck it was last told to.
    var startsInStep = false
    var startedInStepAt: TimeInterval?
    var retiredCount = 0
    var loadedItemID: String?
    var loadedCue: TimeInterval?

    init(name: String) {
        self.name = name
    }

    var isPlaying: Bool { playWhenReady && !hasEnded && !isIdle }

    func setTransitionEffects(_ effects: TransitionEffects) {
        if effects == .open, self.effects != .open { volumeWhenOpened = volume }
        self.effects = effects
    }

    func start(inStepWith other: TransitionDeck, at otherTime: TimeInterval, margin: TimeInterval) -> Bool {
        guard startsInStep else { return false }
        startedInStepAt = otherTime
        playWhenReady = true
        return true
    }
}

/// Plays the engine's part for the controller: two fake decks, a queue of two items and a clock.
@MainActor
final class FakeCrossfadeHost: CrossfadeHost {
    var deckA = FakeDeck(name: "A")
    var deckB = FakeDeck(name: "B")
    lazy var active: FakeDeck = deckA
    lazy var standby: FakeDeck = deckB
    var current: PlayableItem?
    var upcoming: PlayableItem?
    var currentEnd: TimeInterval?
    var upcomingDuration: TimeInterval?
    var crossfadeSeconds: TimeInterval = 6
    var automixActive = false
    var planner: TransitionPlanning?
    var transitionsSuspended = false
    var sleepsAfterCurrentTrack = false
    var playbackSpeed: Float = 1
    var now: TimeInterval = 100

    var armed: [(item: PlayableItem, cue: TimeInterval, rate: Float)] = []
    var handoffs = 0
    var advancePolicyUpdates = 0
    var sleepFadesFinished = 0
    var transitioning = false
    var mixInProgress = false
    var window: TransitionWindow?
    var windowUpdates = 0

    var activeTransitionDeck: TransitionDeck { active }
    var standbyTransitionDeck: TransitionDeck { standby }
    var transitionCurrentItem: PlayableItem? { current }
    var transitionUpcomingItem: PlayableItem? { upcoming }
    var transitionCurrentEnd: TimeInterval? { currentEnd }
    var transitionUpcomingDuration: TimeInterval? { upcomingDuration }
    var transitionPlanner: TransitionPlanning? { planner }

    func armIncoming(_ item: PlayableItem, cue: TimeInterval, rate: Float) {
        armed.append((item, cue, rate))
        standby.loadedItemID = item.id
        standby.loadedCue = cue
        standby.position = cue
        standby.volume = 0
        standby.rate = rate
        standby.playWhenReady = false
        standby.knownDuration = upcomingDuration
    }

    func updateAdvancePolicy() {
        advancePolicyUpdates += 1
    }

    func handOffToStandby() {
        handoffs += 1
        swap(&active, &standby)
        current = upcoming
        currentEnd = active.knownDuration
        upcoming = nil
    }

    func retire(_ deck: TransitionDeck) {
        guard let deck = deck as? FakeDeck else { return }
        deck.retiredCount += 1
        deck.playWhenReady = false
        deck.volume = 1
        deck.rate = playbackSpeed
        deck.loadedItemID = nil
        deck.hasEnded = false
        deck.isReadyToPlay = false
    }

    func finishSleepFade(on deck: TransitionDeck) {
        sleepFadesFinished += 1
        deck.playWhenReady = false
        deck.volume = 1
        sleepsAfterCurrentTrack = false
    }

    func transitionStateChanged(isTransitioning: Bool) {
        transitioning = isTransitioning
        if !isTransitioning { active.rate = playbackSpeed }
    }

    func mixInProgressChanged(_ inProgress: Bool) {
        mixInProgress = inProgress
    }

    func transitionWindowChanged(_ window: TransitionWindow?) {
        self.window = window
        windowUpdates += 1
    }

    static func item(_ id: String, duration: TimeInterval? = nil, videoOrigin: Bool = false) -> PlayableItem {
        PlayableItem(id: id, title: id, artist: "Artist", duration: duration, source: .file(URL(fileURLWithPath: "/tmp/\(id).caf")), isVideoOrigin: videoOrigin)
    }

    /// A host mid-way through a 30 s track, playing, with a 30 s track queued after it.
    static func playing(duration: TimeInterval = 30, incoming: TimeInterval = 30) -> FakeCrossfadeHost {
        let host = FakeCrossfadeHost()
        host.current = item("one", duration: duration)
        host.upcoming = item("two", duration: incoming)
        host.currentEnd = duration
        host.upcomingDuration = incoming
        host.deckA.knownDuration = duration
        host.deckA.playWhenReady = true
        return host
    }
}

/// An Automix blend from 14 s into a 30 s track, just started, with a clock that moves both decks.
@MainActor
final class FakeBlend {
    let host: FakeCrossfadeHost
    let controller: CrossfadeController
    let planner: StubPlanner

    var out: FakeDeck { host.deckA }
    var into: FakeDeck { host.deckB }

    /// The incoming track is ready with the outgoing one at `readyAt`, or where the blend starts.
    init(_ spec: TransitionSpec, outgoingLength: TimeInterval = 30, readyAt: TimeInterval? = nil, startsInStep: Bool = false) {
        host = .playing(duration: outgoingLength, incoming: 200)
        planner = StubPlanner(spec: spec)
        host.automixActive = true
        host.crossfadeSeconds = 0
        host.planner = planner
        controller = CrossfadeController(host: host)
        host.deckA.position = spec.startTime - CrossfadeController.armLead
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckB.startsInStep = startsInStep
        host.deckA.position = readyAt ?? spec.startTime
        controller.tick()
    }

    /// Plays on for `seconds`, ticking as the engine does.
    func play(_ seconds: TimeInterval) {
        for _ in 0..<Int((seconds / 0.03).rounded()) {
            host.now += 0.03
            for deck in [host.deckA, host.deckB] where deck.isPlaying && host.deckA.position >= deck.startedInStepAt ?? 0 {
                deck.position += 0.03 * Double(deck.rate)
                if let length = deck.knownDuration, deck.position >= length {
                    deck.position = length
                    deck.hasEnded = true
                }
            }
            controller.tick()
        }
    }
}

/// Returns the spec it was given, and records what it was asked.
@MainActor
final class StubPlanner: TransitionPlanning {
    var spec: TransitionSpec?
    var contexts: [TransitionContext] = []
    var isMeasuring = false
    var preparedAfterLoop: [(id: String, duration: TimeInterval)] = []

    init(spec: TransitionSpec?) {
        self.spec = spec
    }

    func transitionSpec(for context: TransitionContext) -> TransitionSpec? {
        contexts.append(context)
        return spec
    }

    func prepareAfterLoop(of item: PlayableItem, duration: TimeInterval) {
        preparedAfterLoop.append((item.id, duration))
    }
}
