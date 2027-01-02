import Automix
import BitChordCore
import Foundation
import Observation
import Playback
import Sources

// Ports the Automix half of playback/CrossfadeController.kt (`considerSmartTransition`,
// `requestAnalysisAround`, `publishAnalysisState`) and PlaybackService.kt's analyzer wiring: the
// engine asks for a transition every idle tick, this answers with Automix's plan as the engine's
// plain-data TransitionSpec, and asks the analyzer for both sides of the pair as it goes.

/// What the planner reads from the analyzer. ``TrackAnalyzer`` in the app; recorded analyses in
/// tests.
@MainActor
protocol AutomixAnalysisProviding: AnyObject {
    func analysis(for trackId: String) -> TrackAnalysis
    func state(of trackId: String) -> AutomixAnalysisState
    func request(trackId: String, uri: URL, durationSeconds: Double)
    /// A stretch of the song as three bands, for the mix view; nil when its audio can't be read.
    func mixWaveform(trackId: String, uri: URL, durationSeconds: Double, from start: Double, to end: Double) async -> MixWaveform.Bands?
}

extension AutomixAnalysisProviding {
    func mixWaveform(trackId: String, uri: URL, durationSeconds: Double, from start: Double, to end: Double) async -> MixWaveform.Bands? { nil }
}

extension TrackAnalyzer: AutomixAnalysisProviding {}

/// Where the current Automix pair stands: what stats for nerds, the scrubber and the mix view read.
struct AutomixPairStatus: Equatable {
    var currentSong: Song
    var nextSong: Song
    var current: AutomixAnalysisState
    var next: AutomixAnalysisState
    var plan: MixPlan
    /// Both songs' lengths as planned with, in seconds; 0 when unknown.
    var currentDuration: TimeInterval
    var nextDuration: TimeInterval

    var currentId: String { currentSong.videoId }
    var nextId: String { nextSong.videoId }

    /// Measured far enough for the plan to stand still. The outgoing song needs its whole-track pass
    /// (a head-only result has no mix-out anchors, so the window would slide once it lands); of the
    /// incoming one the plan only reads what a head pass measures.
    var isMeasured: Bool { current == .analysed && (next == .analysed || next == .refining) }
}

/// Automix's planner behind Playback's ``TransitionPlanning``.
///
/// Before analysis lands, or when the evidence supports nothing better, the planner answers with a
/// plain equal-power fade — the crossfade stays the floor. A join it wants gapless is no transition
/// at all here: the engine's queue plays those without a gap by itself. A pair involving a video row
/// never reaches here.
@MainActor
@Observable
final class AutomixTransitionPlanner: TransitionPlanning {
    /// The analyzer, created on first use: its model sessions are only worth loading once Automix
    /// is actually asked for a transition.
    @ObservationIgnored private let makeAnalyzer: @MainActor () -> AutomixAnalysisProviding
    @ObservationIgnored private var analyzerStorage: AutomixAnalysisProviding?
    /// True while nothing should be measured (a Listen Together party, Automix off).
    @ObservationIgnored private let isStopped: @MainActor () -> Bool

    /// "Mix album tracks": whether two songs in a row from one album blend too.
    @ObservationIgnored var mixesAlbumTracks: @MainActor () -> Bool = { false }
    /// Whether the next song's stream is in hand. A marker drawn before that can still move.
    @ObservationIgnored var isNextStreamReady: @MainActor () -> Bool = { true }
    /// The song after the one on repeat.
    @ObservationIgnored var songAfterLoop: @MainActor () -> Song? = { nil }

    /// The pair the engine last asked about, published only when it changes.
    private(set) var pairStatus: AutomixPairStatus?
    @ObservationIgnored private var lastVerdict = ""

    init(isStopped: @escaping @MainActor () -> Bool = { false }, analyzer: @escaping @MainActor () -> AutomixAnalysisProviding) {
        self.isStopped = isStopped
        makeAnalyzer = analyzer
    }

    var analyzer: AutomixAnalysisProviding {
        if let analyzerStorage { return analyzerStorage }
        let made = makeAnalyzer()
        analyzerStorage = made
        return made
    }

    /// Whether anything is planned and measured at all right now.
    var isOff: Bool { isStopped() }

    /// Whether the analyzer has been created (tests; the app releases nothing before that).
    var hasAnalyzer: Bool { analyzerStorage != nil }

    // MARK: TransitionPlanning

    func transitionSpec(for context: TransitionContext) -> TransitionSpec? {
        guard let outgoing = context.outgoing.song, let incoming = context.incoming.song else {
            return Self.fallbackSpec(context)
        }
        let incomingDuration = context.incomingDuration ?? Self.catalogueSeconds(incoming) ?? 0
        request(outgoing, duration: context.duration)
        request(incoming, duration: incomingDuration)
        let current = analyzer.analysis(for: outgoing.videoId)
        let next = analyzer.analysis(for: incoming.videoId)
        var input = MixPlanInput(
            out: current, into: next, outID: outgoing.videoId, inID: incoming.videoId,
            outDuration: context.duration, inDuration: incomingDuration, earliest: context.position + Self.planLead
        )
        var plan = MixPlanner.plan(input)
        input.seamReason = seamReason(context, from: outgoing, to: incoming, mixOut: plan.mixOut)
        if input.seamReason != nil { plan = MixPlanner.plan(input) }
        let status = AutomixPairStatus(
            currentSong: outgoing, nextSong: incoming,
            current: analyzer.state(of: outgoing.videoId), next: analyzer.state(of: incoming.videoId),
            plan: plan, currentDuration: context.duration, nextDuration: incomingDuration
        )
        if pairStatus != status { pairStatus = status }
        log(plan, from: outgoing.videoId, to: incoming.videoId, current: current, next: next)
        return Self.spec(for: plan, from: current, to: next, markable: status.isMeasured && isNextStreamReady())
    }

    var isMeasuring: Bool {
        guard let pairStatus, !isStopped() else { return false }
        let settled: Set<AutomixAnalysisState> = [.analysed, .failed]
        return !settled.contains(pairStatus.current) || !settled.contains(pairStatus.next) || !isNextStreamReady()
    }

    func prepareAfterLoop(of item: PlayableItem, duration: TimeInterval) {
        guard let current = item.song, let next = songAfterLoop(), !next.isVideoOrigin, !next.isVideo else { return }
        request(current, duration: duration)
        request(next, duration: Self.catalogueSeconds(next) ?? 0)
    }

    /// Every tick: a no-op once analysed or in flight, and how a song that finishes caching mid-song
    /// gets picked up.
    private func request(_ song: Song, duration: TimeInterval) {
        guard !isStopped() else { return }
        analyzer.request(trackId: song.videoId, uri: Self.analysisURI(for: song), durationSeconds: duration)
    }

    /// A blend is planned at least this far ahead of the playhead.
    private static let planLead: TimeInterval = 1
    /// A seek that leaves less of the song than this, or lands this close before its mix, joins
    /// gapless instead of rushing a blend.
    private static let seekTooLate: TimeInterval = 10
    private static let seekGuard: TimeInterval = 10.5

    /// Why the coming join has to be gapless whatever the analysis says, or nil.
    private func seamReason(_ context: TransitionContext, from outgoing: Song, to incoming: Song, mixOut: TimeInterval) -> String? {
        if !mixesAlbumTracks(), Self.sameAlbum(outgoing, incoming) { return "same album: gapless, as the album runs" }
        guard let sought = context.seekedTo else { return nil }
        if context.duration > 0, context.duration - sought < Self.seekTooLate { return "seeked too near the end: gapless" }
        if sought < mixOut, mixOut < sought + Self.seekGuard - 1e-6 { return "seeked just before the mix: gapless" }
        return nil
    }

    /// By the album's id as well as its name, which Android goes by alone: one album credits its songs
    /// to different line-ups.
    static func sameAlbum(_ a: Song, _ b: Song) -> Bool {
        if let id = a.albumId, !id.isEmpty, id == b.albumId { return true }
        func key(_ text: String?) -> String { (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return !key(a.albumName).isEmpty && key(a.albumName) == key(b.albumName) && key(a.artist) == key(b.artist)
    }

    /// The engine's spec for a plan, or nil for a gapless join.
    static func spec(for plan: MixPlan, from current: TrackAnalysis, to next: TrackAnalysis, markable: Bool) -> TransitionSpec? {
        let style = plan.style
        guard style.id != .seam, plan.duration > 0 else { return nil }
        var beats: TransitionSpec.Beats?
        if style.beatMatched, let outgoing = beatGrid(current), let incoming = beatGrid(next) {
            beats = .init(outgoing: outgoing, incoming: incoming)
        }
        return TransitionSpec(
            startTime: plan.mixOut,
            overlap: plan.duration,
            incomingCueTime: plan.mixIn,
            incomingRate: plan.rate,
            outgoing: style.out,
            incoming: style.into,
            incomingStart: style.inStartsAt,
            // Where the incoming song takes the bass, or the middle; never before it is heard.
            handoff: max(style.bassSwapAt ?? 0.5, style.inStartsAt + 0.05),
            echoSeconds: plan.echoSeconds,
            beats: beats,
            isRealMix: style.id != .crossfade || plan.mixIn > 0 || plan.rate != 1,
            markerVisible: markable
        )
    }

    /// The song's beats for holding two songs in phase: the measured interval where it agrees with the
    /// tempo, counted within the bars its downbeats bound.
    static func beatGrid(_ analysis: TrackAnalysis) -> BeatGrid? {
        guard analysis.bpm > 0 else { return nil }
        let beat = 60 / analysis.bpm
        let measured = analysis.beatInterval
        return BeatGrid(
            beat: abs(measured - beat) < beat * 0.25 ? measured : beat,
            downbeats: analysis.downbeats,
            firstBeat: analysis.firstBeat
        )
    }

    /// A row without a song (never the case for queue items): the plain fade.
    private static func fallbackSpec(_ context: TransitionContext) -> TransitionSpec? {
        let fade = min(8, context.duration / 3)
        return fade > 0 ? .crossfade(endingAt: context.duration, overlap: fade) : nil
    }

    // MARK: Identity

    /// The URI the analyzer reads a row by: a device file as itself; a source-backed row as a
    /// `bitchord://source?…` URI carrying what the catalogue match needs (the analyzer resolves it
    /// to YouTube's copy, since analysis always reads YouTube's own rendition); anything else as
    /// YouTube's watch URI.
    static func analysisURI(for song: Song) -> URL {
        if let local = PlaybackSourceFactory.localFileURL(of: song) { return local }
        if SourceRegistry.parseTrackKey(song.videoId) != nil {
            var components = URLComponents()
            components.scheme = "bitchord"
            components.host = "source"
            components.queryItems = [
                URLQueryItem(name: "id", value: song.videoId),
                URLQueryItem(name: "title", value: song.title),
                URLQueryItem(name: "artist", value: song.artist),
                URLQueryItem(name: "d", value: song.durationMillis > 0 ? String(song.durationMillis / 1_000) : nil),
                URLQueryItem(name: "album", value: song.albumName),
                URLQueryItem(name: "explicit", value: song.isExplicit.map { $0 ? "1" : "0" }),
                URLQueryItem(name: "replacesVideo", value: song.replacesVideo ? "1" : "0"),
            ]
            if let url = components.url { return url }
        }
        return URL(string: "bitchord://watch?v=\(song.videoId)")!
    }

    static func catalogueSeconds(_ song: Song) -> Double? {
        song.durationMillis > 0 ? Double(song.durationMillis) / 1_000 : nil
    }

    /// One line per distinct verdict rather than one per tick (as Android logged it).
    private func log(_ plan: MixPlan, from: String, to: String, current: TrackAnalysis, next: TrackAnalysis) {
        let verdict = String(format: "%@|out=%.2f|length=%.2f|cue=%.2f|rate=%.4f|bars=%d", plan.summary, plan.mixOut, plan.duration, plan.mixIn, plan.rate, plan.bars ?? 0)
        guard verdict != lastVerdict else { return }
        lastVerdict = verdict
        DebugLog.d("Automix", "plan \(from)->\(to): \(verdict) bpm=\(current.bpm)/\(next.bpm) conf=\(current.beatConfidence)/\(next.beatConfidence)")
    }
}

/// A source-backed row's YouTube twin, so its analysis reads YouTube's copy (Android's
/// `TrackAnalyzer.youtubeVideoIdFor`, over the same search and matcher AutoPlay's seed uses).
struct AutomixYouTubeMatcher: AutomixCatalogMatcher {
    let search: @Sendable (String) async throws -> [Song]
    /// Whether a configured source is an add-on. A song picked from one is not looked up: that would
    /// put a YouTube search and its audio on the network for a song chosen for not being YouTube's. It
    /// is measured from the add-on's own copy.
    /// One the music-only preference put in a YouTube video's place was not chosen, and is looked up.
    var isAddon: @Sendable (String) -> Bool = { _ in false }

    func youTubeVideoId(forSourceURI sourceURI: URL) async -> String? {
        let items = URLComponents(url: sourceURI, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let title = value("title"), !title.isEmpty else { return nil }
        if let source = value("id").flatMap(SourceRegistry.parseTrackKey), isAddon(source.configId),
           value("replacesVideo") != "1" { return nil }
        let target = TrackMatcher.Target(title, value("artist") ?? "", durationSec: value("d").flatMap(Int.init),
                                         album: value("album"), isExplicit: value("explicit").map { $0 == "1" })
        for query in TrackMatcher.queries(target) {
            if let match = TrackMatcher.best((try? await search(query)) ?? [], target) { return match.videoId }
        }
        return nil
    }
}

extension AutomixAnalysisBudget {
    /// The listener's Automix performance setting as the analyzer's CPU budget.
    init(_ mode: AutomixPerformanceMode) {
        switch mode {
        case .efficient: self = .efficient
        case .balanced: self = .balanced
        case .performance: self = .performance
        }
    }
}
