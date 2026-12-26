import Automix
import BitChordCore
import Foundation
import Observation
import Playback

/// What the mix view shows: the blend in flight or the next planned one, and both songs' waves (port
/// of CrossfadeController.kt's `prefetchMixWaves` and MixViewPopup.kt's `MixViewOverlay`).
///
/// Works only between ``open()`` and ``close()``. A wave costs a decode, so one is read only while
/// someone is looking, and only once its song is measured.
@MainActor
@Observable
final class MixViewModel {
    /// The blend in flight or, between blends, the next planned one. Keeps a finished blend's last
    /// frame.
    private(set) var transition: MixTransition?
    private(set) var outgoingWave: MixWaveState = .loading
    private(set) var incomingWave: MixWaveState = .loading
    /// 2.5 s without a transition to show: the view closes with "No Automix transition coming up".
    private(set) var isUnavailable = false

    private enum Showing { case nothing, planned, live, finished }
    private enum Side: CaseIterable { case outgoing, incoming }

    /// The stretch of a song to read, a little wider than its deck: the plan can still shift.
    private struct Stretch {
        var deck: MixTransition.Deck
        var from: TimeInterval
        var to: TimeInterval

        func isCovered(by wave: MixWave) -> Bool {
            wave.from <= from + MixViewModel.pad + 0.05 && wave.to >= to - MixViewModel.pad - 0.05
        }
    }

    private static let step: Duration = .milliseconds(250)
    private static let patience: TimeInterval = 2.5
    private static let retryAfter: TimeInterval = 5
    private static let pad: TimeInterval = 3

    @ObservationIgnored private let player: PlayerController
    @ObservationIgnored private let blend: @MainActor () -> BlendReadout?
    @ObservationIgnored private let now: @MainActor () -> TimeInterval
    @ObservationIgnored private var showing = Showing.nothing
    @ObservationIgnored private var openedAt: TimeInterval = 0
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var waves: [Side: MixWave] = [:]
    @ObservationIgnored private var failedAt: [Side: TimeInterval] = [:]

    init(
        player: PlayerController,
        blend: (@MainActor () -> BlendReadout?)? = nil,
        now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.player = player
        self.blend = blend ?? { [player] in player.blend }
        self.now = now
    }

    /// 0...1 through the blend in flight, 1 on a finished blend's last frame, nil for a planned one.
    /// Read per frame.
    func progress() -> Double? {
        if let blend = blend(), let pair = player.automix?.pairStatus, shows(pair) { return min(max(blend.progress, 0), 1) }
        return showing == .live || showing == .finished ? 1 : nil
    }

    /// The view appeared.
    func open() {
        guard loop == nil else { return }
        openedAt = now()
        isUnavailable = false
        refresh()
        loop = Task { [weak self] in
            while true {
                try? await Task.sleep(for: Self.step)
                guard !Task.isCancelled, let self else { return }
                self.refresh()
            }
        }
    }

    /// It went away: all decoding stops and the waves are dropped.
    func close() {
        loop?.cancel()
        loop = nil
        dropWaves()
        transition = nil
        showing = .nothing
    }

    // MARK: The transition

    /// One step while the view is open.
    private func refresh() {
        if let planner = player.automix {
            if blend() != nil, let pair = planner.pairStatus {
                // Laid out once: an analysis refined mid-blend doesn't move the picture.
                if showing != .live || !shows(pair) { show(pair, by: planner, as: .live) }
            } else if showing == .live {
                showing = .finished
            } else if showing != .finished, let pair = plannedPair(by: planner) {
                show(pair, by: planner, as: .planned)
            }
        }
        updateWaves()
        if transition == nil, now() - openedAt >= Self.patience { isUnavailable = true }
    }

    /// The planner's pair, while it is still what plays now and next. It keeps the last one it was
    /// asked about, also after the queue changed, a party started or Automix went off.
    private func plannedPair(by planner: AutomixTransitionPlanner) -> AutomixPairStatus? {
        guard !planner.isOff, let pair = planner.pairStatus,
              let current = player.engine.currentItem, let next = player.engine.upcomingItem, next.id != current.id,
              current.song?.videoId == pair.currentId, next.song?.videoId == pair.nextId else { return nil }
        return pair
    }

    private func shows(_ pair: AutomixPairStatus) -> Bool {
        transition?.outgoing.song.videoId == pair.currentId && transition?.incoming.song.videoId == pair.nextId
    }

    private func show(_ pair: AutomixPairStatus, by planner: AutomixTransitionPlanner, as showing: Showing) {
        if !shows(pair) { dropWaves() }
        self.showing = showing
        let laidOut = MixTransition(
            pair: pair, outgoing: planner.analyzer.analysis(for: pair.currentId),
            incoming: planner.analyzer.analysis(for: pair.nextId), isLive: showing == .live
        )
        if transition != laidOut { transition = laidOut }
    }

    // MARK: The waves

    private func dropWaves() {
        reading?.cancel()
        reading = nil
        waves = [:]
        failedAt = [:]
        outgoingWave = .loading
        incomingWave = .loading
    }

    /// Reads whichever waves are missing, one after the other, and publishes where both stand.
    private func updateWaves() {
        guard let transition else { return }
        let missing = Side.allCases.filter { side in
            let stretch = Self.stretch(side, of: transition)
            // A blend under way waits for nothing: whatever can be read is.
            guard showing != .planned || stretch.deck.bpm != nil else { return false }
            if let failed = failedAt[side], now() - failed < Self.retryAfter { return false }
            return waves[side].map { !stretch.isCovered(by: $0) } ?? true
        }
        if reading == nil, !missing.isEmpty, let analyzer = player.automix?.analyzer {
            let stretches = missing.map { ($0, Self.stretch($0, of: transition)) }
            for side in missing { failedAt[side] = nil }
            reading = Task { [weak self] in
                for (side, stretch) in stretches {
                    let wave = await Self.read(stretch, by: analyzer)
                    guard !Task.isCancelled, let self else { return }
                    self.waves[side] = wave
                    self.failedAt[side] = wave == nil ? self.now() : nil
                    self.publish(loading: stretches.map(\.0).filter { self.waves[$0] == nil && self.failedAt[$0] == nil })
                }
                self?.reading = nil
            }
        }
        publish(loading: missing)
    }

    private func publish(loading: [Side]) {
        guard let transition else { return }
        func state(_ side: Side, _ deck: MixTransition.Deck) -> MixWaveState {
            if let wave = waves[side] { return .ready(wave) }
            return deck.isAnalysing || loading.contains(side) ? .loading : .unavailable
        }
        let outgoing = state(.outgoing, transition.outgoing), incoming = state(.incoming, transition.incoming)
        if outgoingWave != outgoing { outgoingWave = outgoing }
        if incomingWave != incoming { incomingWave = incoming }
    }

    private static func stretch(_ side: Side, of transition: MixTransition) -> Stretch {
        let deck = side == .outgoing ? transition.outgoing : transition.incoming
        return Stretch(deck: deck, from: max(deck.from - pad, 0), to: deck.to + pad)
    }

    private static func read(_ stretch: Stretch, by analyzer: AutomixAnalysisProviding) async -> MixWave? {
        let song = stretch.deck.song
        return await analyzer.mixWaveform(
            trackId: song.videoId, uri: AutomixTransitionPlanner.analysisURI(for: song),
            durationSeconds: stretch.deck.duration, from: stretch.from, to: stretch.to
        ).map { MixWave(from: stretch.from, to: stretch.to, low: $0.low, mid: $0.mid, high: $0.high) }
    }
}
