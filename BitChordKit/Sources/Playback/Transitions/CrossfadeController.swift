import AudioDSP
import BitChordCore
import Foundation

/// What the controller needs of a deck. The engine's ``PlaybackDeck`` is one; the tests drive fakes.
@MainActor
protocol TransitionDeck: AnyObject {
    var volume: Float { get set }
    /// Position in the deck's current item, seconds.
    var position: TimeInterval { get }
    /// The current item's length, when known.
    var knownDuration: TimeInterval? { get }
    var playWhenReady: Bool { get set }
    var isPlaying: Bool { get }
    /// Loaded and buffered at its position (Media3's `STATE_READY`).
    var isReadyToPlay: Bool { get }
    /// Stopped at the end of its item (`STATE_ENDED`).
    var hasEnded: Bool { get }
    /// Nothing loaded, or it failed (`STATE_IDLE`).
    var isIdle: Bool { get }
    /// Whether ``setTransitionEffects(_:)`` is heard: false for a track played with no processing.
    var rendersEffects: Bool { get }
    func setTransitionEffects(_ effects: TransitionEffects)
    /// Starts this paused deck so that it is heard at the moment `other` is heard at `otherTime`.
    /// False, with nothing started, when that can't be scheduled `margin` seconds ahead.
    func start(inStepWith other: TransitionDeck, at otherTime: TimeInterval, margin: TimeInterval) -> Bool
}

/// What the controller needs of the engine that owns it.
@MainActor
protocol CrossfadeHost: AnyObject {
    /// The deck the session is on right now. Swaps with the standby at every handoff.
    var activeTransitionDeck: TransitionDeck { get }
    /// The idle deck the next transition loads the incoming track onto.
    var standbyTransitionDeck: TransitionDeck { get }
    var transitionCurrentItem: PlayableItem? { get }
    var transitionUpcomingItem: PlayableItem? { get }
    /// Where the current item ends, allowing for a silent outro that skip silence trims.
    var transitionCurrentEnd: TimeInterval? { get }
    var transitionUpcomingDuration: TimeInterval? { get }
    /// The listener's crossfade length in seconds; 0 is off.
    var crossfadeSeconds: TimeInterval { get }
    var automixActive: Bool { get }
    var transitionPlanner: TransitionPlanning? { get }
    /// True in a Listen Together party or while a version swap owns the standby deck.
    var transitionsSuspended: Bool { get }
    var sleepsAfterCurrentTrack: Bool { get }
    var playbackSpeed: Float { get }
    var now: TimeInterval { get }

    /// Loads `item` onto the standby deck at `cue`, silent and paused, at `rate`.
    func armIncoming(_ item: PlayableItem, cue: TimeInterval, rate: Float)
    /// ``CrossfadeController/blendsNext`` changed: whether the session deck may run on by itself.
    func updateAdvancePolicy()
    /// Moves the session onto the standby deck, which has just started the incoming track, and
    /// stops the outgoing deck advancing into it by itself.
    func handOffToStandby()
    /// Empties a deck and resets its volume, rate and effects.
    func retire(_ deck: TransitionDeck)
    /// The sleep timer's fade-out finished: pause and disarm the timer.
    func finishSleepFade(on deck: TransitionDeck)
    func transitionStateChanged(isTransitioning: Bool)
    func mixInProgressChanged(_ inProgress: Bool)
    func transitionWindowChanged(_ window: TransitionWindow?)
}

/// A real crossfade: two tracks audible at once, the outgoing one falling as the incoming one rises
/// (port of the Android `CrossfadeController`).
///
/// ## Two decks, and which plays what
///
/// One player renders one item at a time, so at a track boundary the only gains available are 1 (no
/// fade) or 0 (silence). Overlap needs a second decoder. The two decks are peers: at any instant one
/// *is* the session and the other is idle, and they swap roles at every transition. To arm a
/// transition the standby is loaded with the **incoming** track, cued and silent. Loading the
/// incoming (never the outgoing) track on the standby means the two players never hold the same
/// audio, so there is nothing to align and no instant of audio rendered twice.
///
/// ## The handoff
///
/// Finishing the swap is a role change, not a seek: nothing is re-buffered. A plain crossfade does it
/// as the incoming track's first note sounds. An Automix blend can run for sixteen seconds, so it
/// waits for ``TransitionSpec/handoff``: the point where the incoming track takes the bass, or the
/// middle. The queue, the metadata and the lock screen flip there, to the song that is now the louder.
/// From then on the outgoing deck is the idle one, still audible, being faded out.
///
/// ## Rules
///
/// - Crossfade is a property of tracks *running out*. A skip or a seek drops any blend in flight:
///   the point of pressing next is to stop hearing the current track.
/// - A pause parks the fade where it stands, because progress is read off the tracks' positions
///   rather than a clock, and the other deck follows the session's play/pause every tick.
/// - The fade is capped at a third of either track, so a long crossfade into a short track tightens
///   rather than swallowing it.
/// - Repeat-one never crossfades a track into itself; a Listen Together party never crossfades
///   (every member would start the next song at a different moment).
/// - With "sleep after this track" armed there is no next track: the outgoing one fades to silence
///   over the same span and pauses.
@MainActor
final class CrossfadeController {
    enum Phase: Equatable {
        /// Nothing in flight; watching for the next transition.
        case idle
        /// The standby is loading the incoming track at its cue. Silent and uncommitted.
        case arming
        /// Incoming rising on one deck, outgoing falling on the other.
        case fading
        /// The sleep timer is due at this track's end: fading it to silence with nothing to follow.
        case sleepFade
        /// Something interrupted the fade; the track the session is not on is being ramped away.
        case bailing
    }

    /// Ramp used when a fade is interrupted, so an interruption has no click in it.
    static let bailDuration: TimeInterval = 0.12
    /// Head start the standby gets to open the incoming track and buffer to its cue.
    static let armLead: TimeInterval = 4
    /// Longest a transition waits on an incoming track that won't become ready; past this the queue
    /// moves on plainly — a missed crossfade rather than a broken one.
    static let armTimeout: TimeInterval = 12
    /// Nearer the current track's end than this, a session deck that may run on is left to: it can
    /// already be rendering its queued copy (seen from 7 s ahead on macOS, 10 s on an iPad).
    static let claimLead: TimeInterval = 20
    /// Nearer the end than this, a deck told to stop there isn't told to run on: the player may not
    /// take it in time. The engine moves it on when it stops.
    static let releaseLead: TimeInterval = 2
    /// Automix's overlap before analysis lands, when the listener has no crossfade length set.
    static let defaultSmartFallback: TimeInterval = 6
    /// Where ``startLatency`` starts before anything has been measured: what an `AVPlayer` with a
    /// post-effects tap measures on a Mac.
    static let initialStartLatency: TimeInterval = 0.25
    /// An Automix blend hands over at the latest this long before the outgoing track runs out.
    static let handoffGuard: TimeInterval = 0.4
    /// How far ahead of its beat the incoming track of a beat match is started, so that the start can
    /// be scheduled; and the least that leaves.
    static let beatLead: TimeInterval = 0.4
    static let beatMargin: TimeInterval = 0.1
    /// Beats further apart than this share of one are no timing error.
    static let furthestBeat = 0.3
    /// A measurement above this is a stall (the incoming deck buffering), not output latency.
    static let maxStartLatency: TimeInterval = 0.6

    /// Tick cadence while paused with the marker still to place: see ``marksWhilePaused``.
    static let pausedStep: TimeInterval = 1

    /// Tick cadence per phase: arming only waits on a buffer; a fade steps its gains every 30 ms.
    static func step(for phase: Phase) -> TimeInterval {
        switch phase {
        case .idle: return 0.25
        case .arming: return 0.04
        case .fading, .sleepFade: return 0.03
        case .bailing: return 0.015
        }
    }

    private(set) var phase: Phase = .idle
    /// Whether the next track comes in on the standby, so the session deck must stop at its item's
    /// end rather than run on into its queued copy.
    ///
    /// A queue player that may run on starts rendering the queued item seconds before the current one
    /// ends, and from then on each change of its volume restarts the current item's sound: 313 ms of
    /// silence a time (measured on macOS, AAC and FLAC; heard on an iPad in every crossfade). Stopping
    /// it at the handoff is too late and cuts the sound itself. Told well ahead, the player leaves the
    /// queued copy alone, and the copy is still there for a skip or a blend that doesn't come off.
    private(set) var blendsNext = true
    /// Whether a paused deck still needs ticks: its marker comes out of the plan, and the planner is
    /// still measuring the pair. A song restored paused, or paused before its first tick, would
    /// otherwise show a bare scrubber with both tracks analysed.
    private(set) var marksWhilePaused = true
    private unowned let host: CrossfadeHost

    /// The deck the transition began on — the one being left. Held explicitly because the handoff
    /// moves it out from under the "active" name halfway through the fade.
    private var outgoing: TransitionDeck?
    /// The deck carrying the arriving track. Becomes the session at the handoff.
    private var incoming: TransitionDeck?
    /// Whether the incoming track is playing yet: an echo out brings it in partway.
    private var incomingStarted = false
    /// Whether the handoff has happened, which decides who owns what if the transition is unwound.
    private var handedOff = false
    private var spec = TransitionSpec(startTime: 0, overlap: 0)
    /// Which setting armed this transition, so switching the *other* one off isn't read as the fade
    /// being turned off (an Automix transition normally runs with the crossfade length at zero).
    private var smart = false
    private var armedItemID: String?
    /// The row whose arm failed. It isn't armed again: the engine would reopen the same failed asset,
    /// which fails at once, every tick. Cleared by a new current item, or another row arming.
    private var failedArmID: String?
    private var armDeadline: TimeInterval = 0
    private var bailStartedAt: TimeInterval = 0
    private var bailFromGain: Float = 0
    private var sleepFadeLength: TimeInterval = 0
    private var sleepFadeStartPosition: TimeInterval = 0
    private var sleepFadeStartGain: Float = 1
    private var settledAt: TimeInterval?
    /// Where the listener last moved the playhead to in the current item.
    private var seekedTo: TimeInterval?
    /// When the incoming deck was told to play, and whether its start latency has been measured yet
    /// for this transition.
    private var fadeStartedAt: TimeInterval = 0
    private var latencyMeasured = true
    /// Where the incoming deck stood when it was told to play: the spec's cue, or past it when the
    /// engine opened the track past a silent intro.
    private var fadeCue: TimeInterval = 0
    /// How much of the incoming track the whole transition covers.
    private var fadeSpan: TimeInterval = 0
    /// The listener's speed when the transition was armed; a change waits for its end.
    private var armedSpeed: Float = 1
    /// Whether the incoming track was started on the outgoing one's beat, by the host clock.
    private var startedOnBeat = false
    private var beatsChecked = false
    /// Where the outgoing deck stops: its trimmed end, not the plan's, which can already be behind
    /// a playhead moved past an early mix-out.
    private var outgoingEnd: TimeInterval?

    /// How long a deck told to play takes to be *heard*, in seconds of wall time: the fade is started
    /// this much early so the incoming track sounds at the planned point rather than after it.
    ///
    /// ExoPlayer starts a prepared player within a few milliseconds, so the Android controller never
    /// needed this. `AVPlayer` with a processing tap does not: it renders the tap ahead and reports
    /// the position of what is audible, which on a Mac runs about a quarter of a second behind
    /// `play()`. Uncompensated, the outgoing track reaches its end with the incoming one still well
    /// short of full volume. Measured on every transition (see ``driveFade()``) and smoothed; the
    /// engine seeds it, and it stays 0 for a host that never measures one.
    var startLatency: TimeInterval = 0

    init(host: CrossfadeHost) {
        self.host = host
    }

    var isTransitioning: Bool { phase != .idle }

    /// The item on the standby, while the session is still on the other deck.
    var armedIncomingID: String? { phase == .arming || phase == .fading && !handedOff ? armedItemID : nil }

    /// How long since the last transition finished, or nil if none has. For callers (a mid-track
    /// quality swap) that must stay off the session deck for a moment *after* a blend as well.
    func timeSinceTransition() -> TimeInterval? {
        settledAt.map { host.now - $0 }
    }

    /// The Automix blend being heard, or nil outside one and through a plain fade. Read off the decks
    /// when asked for, so a view can follow it every frame without the engine publishing one.
    var blend: BlendReadout? {
        guard phase == .fading, smart, spec.isRealMix, let outgoing, let incoming else { return nil }
        let outPosition = outgoing.position
        return BlendReadout(
            spec: spec, progress: min(heard(outgoingAt: outPosition, incoming), 1), handedOff: handedOff,
            outgoingPosition: outPosition, incomingPosition: incoming.position
        )
    }

    /// The spec in flight (tests and diagnostics).
    var currentSpec: TransitionSpec? { phase == .idle ? nil : spec }

    // MARK: - Entry points

    /// A new current item, before its next one is queued: decided from the settings alone until the
    /// first tick has looked at the pair.
    func onItemBecameCurrent() {
        seekedTo = nil
        failedArmID = nil
        marksWhilePaused = true
        blendsNext = isSwitchedOn
        host.updateAdvancePolicy()
    }

    /// Crossfade or Automix was switched. Decided now rather than on the next tick: a paused track has
    /// none, and can be sought to its last seconds, too late to decide, before it plays again.
    func onSettingsChanged() {
        marksWhilePaused = true
        expectBlend(isSwitchedOn)
    }

    private var isSwitchedOn: Bool {
        (host.automixActive || host.crossfadeSeconds > 0) && !host.transitionsSuspended
    }

    /// A skip the listener asked for: drop any blend in flight and get out of the way. Called
    /// before the skip is carried out, so the outgoing track is already on its way down.
    func onSkipRequested() {
        if phase != .idle { bail() }
    }

    /// The listener moved the playhead. No half-finished crossfade survives that.
    func onSeek(to time: TimeInterval) {
        seekedTo = time
        marksWhilePaused = true
        if phase != .idle { bail() }
    }

    /// The session deck failed.
    func onError() {
        if phase != .idle { bail() }
    }

    /// What follows the current item changed. A transition armed for the old next item is loading
    /// the wrong track now; once handed off, the queue beyond the incoming track is irrelevant.
    func onUpcomingChanged(to id: String?) {
        marksWhilePaused = true
        if armedIncomingID != nil, id != armedItemID { bail() }
    }

    /// The session deck moved on by itself while a transition was being armed: the standby never
    /// got ready in time and the queue went on plainly.
    func onActiveAdvanced() {
        if armedIncomingID != nil { bail() }
    }

    /// The session deck stopped at the end of its item. True when the incoming track was already
    /// blending in: the session moves to it, and nothing else has to follow.
    func onActiveEnded() -> Bool {
        guard phase == .fading, !handedOff else {
            onActiveAdvanced()
            return false
        }
        handOff()
        return true
    }

    /// Loading the incoming track failed; there is nothing to fade up.
    func onArmFailed(itemID: String) {
        guard armedIncomingID == itemID else { return }
        failedArmID = itemID
        bail()
    }

    /// The sleep timer is gone — spent by the track ending before the fade-out did, or turned off.
    /// A fade-out in flight hands the deck back at full volume now rather than on the next tick, so
    /// the track the engine has just cued (paused) can't start turned down.
    func onSleepTimerCleared() {
        guard phase == .sleepFade else { return }
        outgoing?.volume = 1
        outgoing = nil
        phase = .idle
        host.transitionStateChanged(isTransitioning: false)
    }

    /// Mirrors the session's play/pause onto the other audible deck. Run every tick, and at once
    /// when the engine changes transport, so audio-session interruptions, the sleep timer and the
    /// pause button all take the other half of a blend with them.
    func syncTransport() {
        guard phase == .fading || phase == .bailing, incomingStarted, let outgoing, let incoming else { return }
        let (session, other) = handedOff ? (incoming, outgoing) : (outgoing, incoming)
        if other.playWhenReady != session.playWhenReady { other.playWhenReady = session.playWhenReady }
    }

    /// Advances the state machine. Returns how long to wait before the next tick.
    @discardableResult
    func tick() -> TimeInterval {
        syncTransport()
        switch phase {
        case .idle:
            considerAutoTransition()
        case .arming: driveArming()
        case .fading: driveFade()
        case .sleepFade: driveSleepFade()
        case .bailing: driveBail()
        }
        return phase == .idle && !host.activeTransitionDeck.playWhenReady ? Self.pausedStep : Self.step(for: phase)
    }

    /// Stops everything and hands the session deck back at full volume.
    func release() {
        if phase != .idle { finish() }
        host.activeTransitionDeck.volume = 1
        host.activeTransitionDeck.setTransitionEffects(.open)
    }

    // MARK: - Planning

    private func considerAutoTransition() {
        let active = host.activeTransitionDeck
        // Only Automix marks a window; one it drew before being switched off would otherwise stay,
        // and a paused deck is exactly when it is switched off with no tick getting past the next line.
        if !host.automixActive { host.transitionWindowChanged(nil) }
        guard active.isPlaying else { return markWhilePaused(active) }
        marksWhilePaused = true
        if host.transitionsSuspended {
            expectBlend(false)
            host.transitionWindowChanged(nil)
            host.mixInProgressChanged(false)
            return
        }
        guard let current = host.transitionCurrentItem, let upcoming = host.transitionUpcomingItem else {
            host.transitionWindowChanged(nil)
            return
        }
        guard let end = host.transitionCurrentEnd, end > 0 else { return }
        // Repeat-one would crossfade the track into itself. What follows the loop is still what plays
        // the moment it comes off, so its analysis isn't left until then.
        if upcoming.id == current.id {
            expectBlend(false)
            host.transitionWindowChanged(nil)
            if host.automixActive, !current.isVideoOrigin { host.transitionPlanner?.prepareAfterLoop(of: current, duration: end) }
            return
        }
        if host.automixActive {
            considerSmartTransition(current: current, upcoming: upcoming, end: end)
            return
        }
        let configured = host.crossfadeSeconds
        let fade = Self.fadeLength(configured: configured, duration: end)
        let blends = expectBlend(fade > 0)
        guard fade > 0 else { return }
        let remaining = end - active.position
        if host.sleepsAfterCurrentTrack {
            // No next track to fade into: run the same fade against silence. No arm lead, since
            // nothing is buffering.
            guard remaining <= fade else { return }
            beginSleepFadeOut(fade)
            return
        }
        // Arm early: the standby has to open the incoming track and buffer to its cue before the
        // fade is due, not start then.
        guard blends, remaining <= fade + Self.armLead else { return }
        begin(.crossfade(endingAt: end, overlap: fade), smart: false, incoming: upcoming)
    }

    private func considerSmartTransition(current: PlayableItem, upcoming: PlayableItem, end: TimeInterval) {
        // Automix's analysis and cueing never apply to either side of a video row.
        if current.isVideoOrigin || upcoming.isVideoOrigin {
            expectBlend(false)
            host.transitionWindowChanged(nil)
            host.mixInProgressChanged(false)
            return
        }
        let active = host.activeTransitionDeck
        let planned: TransitionSpec?
        if let planner = host.transitionPlanner {
            planned = planner.transitionSpec(for: context(current, upcoming, end: end))
        } else {
            // No planner wired: a plain fade.
            let fade = Self.fadeLength(configured: host.crossfadeSeconds > 0 ? host.crossfadeSeconds : Self.defaultSmartFallback, duration: end)
            planned = fade > 0 ? .crossfade(endingAt: end, overlap: fade) : nil
        }
        let blends = expectBlend((planned?.overlap ?? 0) > 0)
        guard let spec = planned else {
            host.transitionWindowChanged(nil)
            return
        }
        host.transitionWindowChanged(blends ? window(of: spec, end: end) : nil)
        guard spec.overlap > 0 else { return }
        let remaining = spec.startTime - active.position
        if host.sleepsAfterCurrentTrack {
            guard remaining <= 0 else { return }
            beginSleepFadeOut(spec.overlap)
            return
        }
        // Same arm-ahead margin, measured against the plan's own start: an analysed mix-out point
        // can sit well before the file ends.
        guard blends, remaining <= Self.armLead else { return }
        begin(spec, smart: true, incoming: upcoming)
    }

    private func context(_ current: PlayableItem, _ upcoming: PlayableItem, end: TimeInterval) -> TransitionContext {
        TransitionContext(
            outgoing: current,
            incoming: upcoming,
            position: host.activeTransitionDeck.position,
            duration: end,
            incomingDuration: host.transitionUpcomingDuration,
            seekedTo: seekedTo
        )
    }

    private func window(of spec: TransitionSpec, end: TimeInterval) -> TransitionWindow? {
        guard spec.markerVisible else { return nil }
        return TransitionWindow(start: min(max(spec.startTime / end, 0), 1), end: min(max(spec.endTime / end, 0), 1))
    }

    /// Plans for the scrubber's marker alone: nothing is armed, and whatever would clear the marker
    /// while playing is left for the playing path to decide.
    private func markWhilePaused(_ active: TransitionDeck) {
        guard host.automixActive, let planner = host.transitionPlanner, !host.transitionsSuspended,
              let current = host.transitionCurrentItem, let upcoming = host.transitionUpcomingItem,
              upcoming.id != current.id, !current.isVideoOrigin, !upcoming.isVideoOrigin else {
            marksWhilePaused = false
            return
        }
        // Not loaded yet: asked again on the next tick.
        guard let end = host.transitionCurrentEnd, end > 0 else { return }
        let spec = planner.transitionSpec(for: context(current, upcoming, end: end))
        marksWhilePaused = planner.isMeasuring
        host.transitionWindowChanged(blendsNext ? spec.flatMap { window(of: $0, end: end) } : nil)
    }

    /// Sets ``blendsNext`` while there is still time to, and answers what it then is.
    @discardableResult
    private func expectBlend(_ expected: Bool) -> Bool {
        guard expected != blendsNext else { return expected }
        let remaining = host.transitionCurrentEnd.map { $0 - host.activeTransitionDeck.position } ?? .infinity
        guard remaining >= (expected ? Self.claimLead : Self.releaseLead) else { return blendsNext }
        PlaybackLog.debug("the next track \(expected ? "will blend in" : "follows gaplessly") (\(String(format: "%.1f", remaining))s left)")
        blendsNext = expected
        host.updateAdvancePolicy()
        return expected
    }

    /// The configured length, kept off tracks too short to spend it on: a fade that swallows a
    /// third of a song stops being a transition and starts being the arrangement.
    static func fadeLength(configured: TimeInterval, duration: TimeInterval?) -> TimeInterval {
        guard let duration, duration > 0 else { return configured }
        return max(min(configured, duration / 3), 0)
    }

    // MARK: - Transition lifecycle

    /// Loads the standby with the incoming track at the cue, silent. Nothing is committed: a skip,
    /// a queue edit or a pause during arming costs only the standby's decoder.
    private func begin(_ spec: TransitionSpec, smart: Bool, incoming item: PlayableItem) {
        let out = host.activeTransitionDeck
        let into = host.standbyTransitionDeck
        guard out !== into, item.id != failedArmID else { return }
        failedArmID = nil
        self.spec = spec
        self.smart = smart
        armedItemID = item.id
        armDeadline = host.now + Self.armTimeout
        handedOff = false
        incomingStarted = false
        outgoing = out
        incoming = into
        armedSpeed = host.playbackSpeed
        PlaybackLog.debug(
            "arm \(smart ? "smart" : "standard") fade=\(spec.overlap)s start=\(spec.startTime)s cue=\(spec.incomingCueTime)s rate=\(spec.incomingRate) at=\(out.position)s",
            about: item.trackID
        )
        phase = .arming
        host.transitionStateChanged(isTransitioning: true)
        host.armIncoming(item, cue: spec.incomingCueTime, rate: blendRate)
        // In place before its first sample is rendered, with nothing to glide from.
        into.setTransitionEffects(spec.effects(outgoing: false, at: spec.incomingStart))
    }

    /// The incoming deck's speed: the beatmatch stretch stacked on the listener's.
    private var blendRate: Float { armedSpeed * Float(spec.incomingRate) }

    /// How far the outgoing track gets while a deck told to play is not heard yet.
    private var startLead: TimeInterval { startLatency * Double(max(armedSpeed, 0)) }

    /// How far ahead of where the incoming track is due the outgoing one is when it is started.
    private var incomingLead: TimeInterval {
        spec.beats == nil ? startLead : max(startLead, Self.beatLead * Double(max(armedSpeed, 0)))
    }

    /// Waits for the standby to be ready at its cue and for the outgoing track to reach the fade.
    private func driveArming() {
        guard let out = outgoing, let into = incoming else { return bail() }
        guard stillWorthFading() else { return bail() }
        // Paused while armed: the transition is no longer imminent, and holding a prepared decoder
        // open against a stopped player is worse than arming again on resume.
        guard out.playWhenReady else { return bail() }
        let ready = into.isReadyToPlay
        // Armed again on the next tick, on a new plan further on: a song that opened slowly gets its mix.
        if host.now > armDeadline, !ready { return bail() }
        let lead = spec.incomingStart <= 0 ? incomingLead : startLead
        let atFadePoint = spec.endTime <= 0 || spec.endTime - out.position <= spec.overlap + lead
        guard atFadePoint, ready else { return }
        startFade()
    }

    /// Starts the transition: the outgoing track's side of it, and the incoming track unless its
    /// style brings it in later.
    private func startFade() {
        fadeSpan = spec.overlap * spec.incomingRate
        outgoingEnd = host.transitionCurrentEnd
        latencyMeasured = true
        startedOnBeat = false
        beatsChecked = false
        // Fading before the host hears of it: the handoff asks the queue what follows the incoming
        // track, and that answer arriving while this still read as arming would bail the very
        // transition it completes — snapping the incoming track to full volume for a tick.
        phase = .fading
        if spec.incomingStart <= 0 { startIncoming() }
        if spec.handoff <= 0 { handOff() }
        host.mixInProgressChanged(smart && spec.isRealMix)
        // The transition is under way, so a window drawn on the scrubber is stale.
        host.transitionWindowChanged(nil)
    }

    private func startIncoming() {
        guard !incomingStarted, let into = incoming else { return }
        incomingStarted = true
        into.volume = Float(spec.incoming.value(.gain, at: spec.incomingStart))
        fadeCue = into.position
        if let out = outgoing, out.playWhenReady, let beat = nextSharedBeat(out, into) {
            startedOnBeat = into.start(inStepWith: out, at: beat, margin: Self.beatMargin)
        }
        if !startedOnBeat { into.playWhenReady = outgoing?.playWhenReady ?? true }
        fadeStartedAt = host.now
        latencyMeasured = false
    }

    /// Where in the outgoing track to start the incoming one for their beats to fall together: the
    /// planned point, moved by whatever the grids say it is off, or as many beats later as it takes to
    /// still be ahead of the playhead.
    ///
    /// Android rides the tempo through the blend instead, nudging the incoming track until the beats
    /// meet. `AVPlayer` stops for 30 to 120 ms at each change of rate, whatever the time-pitch
    /// algorithm (measured), which is more than the error a nudge would fix, so here the two are put
    /// together once, at the start.
    private func nextSharedBeat(_ out: TransitionDeck, _ into: TransitionDeck) -> TimeInterval? {
        let planned = spec.startTime + spec.incomingStart * spec.overlap
        guard let beats = spec.beats, let place = beats.outgoing.place(at: planned) else { return nil }
        let error = Self.beatError(beats, outgoingAt: planned, incomingAt: into.position, rate: spec.incomingRate) ?? 0
        let at = planned + error / spec.incomingRate
        let earliest = out.position + 1.5 * Self.beatMargin * Double(armedSpeed)
        return at + max(((earliest - at) / place.beat).rounded(.up), 0) * place.beat
    }

    /// Moves the session onto the incoming track.
    private func handOff() {
        guard !handedOff else { return }
        startIncoming()
        handedOff = true
        host.handOffToStandby()
    }

    /// The transition proper, driven off the tracks' positions so a pause parks it: the incoming one's
    /// once it plays, the outgoing one's before.
    private func driveFade() {
        guard let out = outgoing, let into = incoming else { return bail() }
        if !handedOff, !stillWorthFading() || out.isIdle { return bail() }
        let outPosition = out.position
        if !incomingStarted, outPosition + incomingLead >= spec.startTime + spec.incomingStart * spec.overlap { startIncoming() }

        let elapsed = incomingStarted ? max(into.position - fadeCue, 0) : 0
        if !latencyMeasured, elapsed > 0 {
            latencyMeasured = true
            if !startedOnBeat { measureStartLatency(contentElapsed: elapsed) }
            // A late start (slow preroll, Bluetooth latency, or seeking into the fade)
            // leaves less audio to blend. Measure once when the incoming clock moves,
            // converting the remaining outgoing seconds to the incoming deck's time.
            if let end = outgoingEnd, end > 0 {
                let available = elapsed + max(end - outPosition, 0) * spec.incomingRate
                fadeSpan = min(fadeSpan, available / (1 - spec.incomingStart))
            }
        }
        let span = blendSpan(into)
        let heard = heard(outgoingAt: outPosition, into)
        let progress = min(heard, 1)

        setGains(heard, outgoingLeft: (outgoingEnd ?? .infinity) - outPosition)
        rideEffects(heard, lead: startLatency * Double(blendRate) / span)
        checkBeats(progress)

        if !handedOff, heard >= spec.handoff || (outgoingEnd ?? .infinity) - outPosition <= Self.handoffGuard || out.hasEnded {
            handOff()
        }
        let switchedOff = smart ? !host.automixActive : host.crossfadeSeconds <= 0
        // The outgoing track running out isn't the end of it: it can come early, and the incoming
        // fader still has its way to go. Only its echo has nothing left to ring on.
        let over = out.hasEnded || out.isIdle ? 1 : finishAt(span: span)
        if heard >= over || switchedOff {
            finish()
        }
    }

    /// How much of the incoming track the transition covers, kept to a third of what it has left.
    /// Measured from the cue, not from zero: a track cued at 0:45 is not 45 s into its fade.
    private func blendSpan(_ into: TransitionDeck) -> TimeInterval {
        let cap = incomingStarted ? into.knownDuration.map { max($0 - fadeCue, 0) / 3 } ?? .infinity : .infinity
        return max(min(fadeSpan, cap), 0.001)
    }

    /// How far through the transition what is heard is; past 1 while an echo's repeats ring on.
    private func heard(outgoingAt position: TimeInterval, _ into: TransitionDeck) -> Double {
        guard incomingStarted else {
            return min(max((position - spec.startTime) / max(spec.overlap, 0.001), 0), spec.incomingStart)
        }
        return spec.incomingStart + max(into.position - fadeCue, 0) / blendSpan(into)
    }

    /// Where the transition is over: its end, or past it when the outgoing track's last repeats are
    /// still ringing.
    private func finishAt(span: TimeInterval) -> Double {
        guard spec.echoes, outgoing?.rendersEffects == true, let closes = spec.outgoing[.echo]?.last?.at else { return 1 }
        return max(1, closes + Self.echoRepeats * spec.echoSeconds * spec.incomingRate / span)
    }

    /// How loud the echo's repeats are: with its send while that is open, dying away after.
    private func echoLevel(_ heard: Double) -> Double {
        let wet = Double(TransitionFilterProcessor.echoWet)
        let closes = spec.outgoing[.echo]?.last?.at ?? 1
        guard heard > closes, let into = incoming else { return wet * spec.outgoing.value(.echo, at: heard) }
        let repeats = (heard - closes) * blendSpan(into) / spec.incomingRate / spec.echoSeconds
        return wet * pow(Double(TransitionFilterProcessor.echoFeedback), repeats)
    }

    /// How many times an echo repeats before it is inaudible.
    private static let echoRepeats = 5.0

    private func setGains(_ heard: Double, outgoingLeft: TimeInterval) {
        guard let out = outgoing, let into = incoming else { return }
        let progress = min(heard, 1)
        let rise = spec.incoming.value(.gain, at: progress)
        let fall = spec.outgoing.value(.gain, at: progress)
        let echoes = spec.echoes && out.rendersEffects
        // Automix lays two full mixes over each other for many bars, and their peaks add up. A plain
        // crossfade keeps its equal power: trimmed as well, it would dip in the middle.
        let level = out.hasEnded || out.isIdle ? 0 : echoes ? max(fall, echoLevel(heard)) : fall
        let headroom = smart ? 1 / max(1, rise + level) : 1
        // Gone before its last sample, even with the blend parked on a stalled incoming track.
        let tail = smart ? min(max(outgoingLeft / Self.handoffGuard, 0), 1) : 1
        into.volume = Float(incomingStarted ? rise * headroom : 0)
        out.volume = Float((echoes ? 1 : fall) * headroom * tail)
    }

    /// The first tick the incoming track is heard: how much of the wall time since `play()` its
    /// position does not account for is the latency.
    private func measureStartLatency(contentElapsed: TimeInterval) {
        let rate = Double(blendRate)
        guard rate > 0 else { return }
        let measured = (host.now - fadeStartedAt) - contentElapsed / rate
        guard measured.isFinite else { return }
        PlaybackLog.debug("fade first movement: incoming=\(contentElapsed)s rate=\(rate) estimated startup=\(measured)s")
        let clamped = min(max(measured, 0), Self.maxStartLatency)
        startLatency = startLatency > 0 ? (startLatency + clamped) / 2 : clamped
    }

    /// A deck's effects are rendered ahead of what is heard by the time a deck takes to sound, so
    /// each is aimed at where the transition will be by then.
    private func rideEffects(_ heard: Double, lead: Double) {
        let ahead = min(heard + lead, 1)
        incoming?.setTransitionEffects(spec.effects(outgoing: false, at: incomingStarted ? ahead : spec.incomingStart))
        outgoing?.setTransitionEffects(spec.effects(outgoing: true, at: ahead))
    }

    // MARK: - Tempo

    /// Notes in the log how far apart the beats landed, once per blend: the first thing to read when a
    /// beat match is heard to stumble.
    private func checkBeats(_ progress: Double) {
        guard !beatsChecked, progress > 0.3, let beats = spec.beats, let out = outgoing, let into = incoming,
              out.isPlaying, into.isPlaying else { return }
        beatsChecked = true
        let error = Self.beatError(beats, outgoingAt: out.position, incomingAt: into.position, rate: spec.incomingRate)
        PlaybackLog.debug("beats \(error.map { "\(Int(($0 * 1_000).rounded())) ms" } ?? "too far") apart, "
            + (startedOnBeat ? "started on the beat" : "started by the measured latency"))
    }

    /// How far the incoming beat is ahead of the outgoing one (behind when negative), in the incoming
    /// track's seconds; nil when they are too far apart for that to be a timing error. Wrapped to the
    /// shorter beat, so a track counted at half or double time still locks on the shared pulse.
    static func beatError(_ beats: TransitionSpec.Beats, outgoingAt: TimeInterval, incomingAt: TimeInterval, rate: Double) -> Double? {
        guard let out = beats.outgoing.place(at: outgoingAt), let into = beats.incoming.place(at: incomingAt) else { return nil }
        let period = min(out.beat, into.beat / rate)
        let error = (into.since / rate - out.since).remainder(dividingBy: period)
        return abs(error) <= period * Self.furthestBeat ? error * rate : nil
    }

    // MARK: - Endings

    /// Fades the track playing now to silence over `fade` and pauses — the span a real transition
    /// would have spent on this side of the blend. Deliberately not ``begin`` with no incoming
    /// track: preparing a second decoder only to throw it away is the work this exists to skip.
    private func beginSleepFadeOut(_ fade: TimeInterval) {
        let out = host.activeTransitionDeck
        sleepFadeLength = max(fade, 0.001)
        sleepFadeStartPosition = out.position
        sleepFadeStartGain = out.volume
        outgoing = out
        incoming = nil
        handedOff = false
        PlaybackLog.debug("sleep timer due: fading out over \(fade)s instead of transitioning")
        phase = .sleepFade
        host.transitionStateChanged(isTransitioning: true)
    }

    private func driveSleepFade() {
        guard let out = outgoing else { return finishSleepFade() }
        // The timer was turned off mid-fade: hand the track back at full volume.
        guard host.sleepsAfterCurrentTrack else {
            out.volume = 1
            outgoing = nil
            phase = .idle
            host.transitionStateChanged(isTransitioning: false)
            return
        }
        let elapsed = max(out.position - sleepFadeStartPosition, 0)
        let progress = min(max(elapsed / sleepFadeLength, 0), 1)
        out.volume = sleepFadeStartGain * Self.fall(progress)
        if progress >= 1 || out.hasEnded || out.isIdle {
            finishSleepFade()
        }
    }

    /// The equal-power fall.
    private static func fall(_ progress: Double) -> Float { Float(MixLanes.equalPowerOut.value(.gain, at: progress)) }

    private func finishSleepFade() {
        let out = outgoing
        outgoing = nil
        phase = .idle
        if let out { host.finishSleepFade(on: out) }
        host.transitionStateChanged(isTransitioning: false)
    }

    /// The deck the session is not on.
    private var leaving: TransitionDeck? { handedOff ? outgoing : incoming }

    private func driveBail() {
        let progress = (host.now - bailStartedAt) / Self.bailDuration
        guard progress < 1, let leaving else { return finish() }
        leaving.volume = bailFromGain * Self.fall(progress)
    }

    /// Abandons whatever is in flight. While the incoming track is silent the standby is a scratch
    /// deck: just retire it. Once both are heard, the session stays on the deck it is on, and the
    /// other track is taken away gracefully.
    private func bail() {
        guard phase != .idle, phase != .bailing else { return }
        PlaybackLog.debug("bail from \(phase)")
        host.mixInProgressChanged(false)
        guard incomingStarted, let staying = handedOff ? incoming : outgoing else { return finish() }
        // Glided open rather than snapped (the processor glides): a bail can catch a bass swap
        // mid-handover with this track's low end lifted out. The other one keeps what it leaves
        // through: opened, an echo would bring the track itself back.
        staying.setTransitionEffects(.open)
        staying.volume = 1
        bailFromGain = leaving?.volume ?? 0
        bailStartedAt = host.now
        phase = .bailing
    }

    private func finish() {
        if phase != .idle { settledAt = host.now }
        host.mixInProgressChanged(false)
        // Silent first: an echo's `dry` is what took this track away, and opening brings it back.
        leaving?.volume = 0
        incoming?.setTransitionEffects(.open)
        outgoing?.setTransitionEffects(.open)
        if handedOff {
            if let incoming {
                // Still at the beat match's tempo: the host takes it off once it hears of the end.
                // Android walks it back a small step per beat; here each step would stop the sound
                // for a moment (see ``nextSharedBeat(_:_:)``).
                incoming.volume = 1
            }
            if let outgoing { host.retire(outgoing) }
        } else {
            outgoing?.volume = 1
            if let incoming { host.retire(incoming) }
        }
        outgoing = nil
        incoming = nil
        handedOff = false
        incomingStarted = false
        armedItemID = nil
        phase = .idle
        host.transitionStateChanged(isTransitioning: false)
    }

    /// Still a next track to go on to, and still switched on by whichever setting armed this one.
    private func stillWorthFading() -> Bool {
        let stillOn = smart ? host.automixActive : host.crossfadeSeconds > 0
        return stillOn && !host.transitionsSuspended && !host.sleepsAfterCurrentTrack && host.transitionUpcomingItem?.id == armedItemID
    }
}
