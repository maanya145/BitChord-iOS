/*
 * Modeled on Orchard's own TrackAnalyzer (https://github.com/SFG5453/Orchard).
 * Phase 1 is the DSP-only pass (AutomixAnalyzer/analyzer/audio_analysis.cpp);
 * Phase 2 adds the Beat This! ONNX model (see BeatTracker) and Phase 3 the
 * open-unmix vocal mask (see VocalTracker), both over the head and tail of
 * the track, which is the only part a transition ever reads.
 *
 * Copyright (C) 2026 Kushagra Singh
 *
 * This program is free software: you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the
 * Free Software Foundation, either version 3 of the License, or (at your
 * option) any later version.
 *
 * This program is distributed in the hope that it will be useful, but
 * WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General
 * Public License for more details.
 *
 * You should have received a copy of the GNU General Public License along
 * with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import BitChordCore
import Foundation
import os

/// Produces ``TrackAnalysis`` for tracks that are about to be mixed, and hands it to
/// ``MixPlanner``.
///
/// ``analysis(for:)`` is called from the crossfade watcher every tick, so it never blocks or
/// computes: it returns what is already known, and an unanalysed track simply reads as no
/// evidence, which the planner answers with a plain fade.
///
/// Analysis runs one track at a time, off the caller's thread, in up to two passes per track:
/// a head-only pass over whatever opening of a still-downloading track is cached (beat grid and
/// entry points, provisional), and the whole-track pass once a complete copy exists (everything,
/// persisted to ``AutomixAnalysisStore``). A track playing off the device goes straight to the
/// whole-track pass.
///
/// iOS limits background CPU: analysis runs while the app is alive (the audio background mode
/// keeps it so during playback), at the priority ``AutomixAnalysisBudget`` asks for.
public final class TrackAnalyzer: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.music.bitchord", category: "Automix")

    /// What an unmeasured instant reads as: below ``TrackAnalysis/vocalActiveThreshold`` by design,
    /// so unmeasured material never reads as singing.
    static let neutralVocal = 0.2

    /// How many model windows cover the opening (what a song is mixed in on) and the ending (what
    /// it is mixed out on).
    static let headModelWindows = 2.0
    static let tailModelWindows = 3.0

    /// How far neighbouring model windows overlap, so a beat at the seam is seen from both sides.
    static let windowOverlapSeconds = 1.0

    /// How much more than the average-bitrate estimate of the opening window to insist on before
    /// decoding it: the container header, and an opening rarely at its own average bitrate.
    static let headBytesMargin = 1.35

    /// Floor under the computed threshold, and the whole requirement when the duration is unknown.
    /// Roughly fifteen seconds at 128 kbps.
    static let minHeadBytes: Int64 = 256 * 1024

    /// How much of the container's stated duration must actually decode before the whole-track
    /// pass is trusted. Not 1.0: a decoder legitimately comes up a frame or two short.
    static let minDecodedFraction = 0.95

    /// Refusals before a track is written off as truncated rather than still filling in.
    static let maxShortDecodeAttempts = 3

    /// Clean-slate retries per rendition. One: a second identical answer means the source is
    /// serving that file rather than the cache having mangled it.
    static let maxRenditionDiscards = 1

    /// How far two renditions' container durations may differ and still count as the same cut.
    static let renditionDurationTolerance = 1.0

    /// Stand-in bitrate (about 160 kbps) for a rendition whose length isn't recorded yet, used only
    /// to rank copies against each other.
    static let assumedBytesPerSecond = 20_000.0

    /// The least decoded audio a head-only tempo estimate may rest on: around 24 beats at 120 bpm.
    static let minHeadSeconds = 12.0

    /// How much more of the file has to be cached before the head is worth decoding again.
    static let headRetryGrowth: Int64 = 2

    private let renditions: AutomixRenditionProvider?
    private let store: AutomixAnalysisStore?
    private let catalogMatcher: AutomixCatalogMatcher?
    private let isStoppedProvider: @Sendable () -> Bool
    private let isHot: @Sendable () -> Bool
    private let budget: @Sendable () -> AutomixAnalysisBudget
    private let tracker: BeatTracker
    private let vocals: VocalTracker
    private let jobs = AutomixSerialJobs()
    private let workQueue = DispatchQueue(label: "com.music.bitchord.automix.analysis")

    private let lock = NSLock()
    private var results: [String: TrackAnalysis] = [:]
    private var running: Set<String> = []
    /// By playback URI, not track: the same add-on song is looked up or left alone depending on how
    /// its row came to be in the queue.
    private var sourceAnalysisURIs: [URL: URL] = [:]
    private var sourceResolutions: Set<URL> = []
    private var sourceResolutionAttempted: Set<URL> = []
    /// Tracks whose result came from the head pass and is waiting to be superseded.
    private var provisional: Set<String> = []
    /// Cached prefix size at the last head attempt on each *rendition* (not track: a track can
    /// move between copies, and a number belonging to one file must not refuse another).
    private var headAttempts: [String: Int64] = [:]
    private var headSkipLogged: Set<String> = []
    /// Whole-track refusals for decoding short, counted so a rendition still filling its holes
    /// gets a few more chances while a genuinely truncated one stops being re-decoded.
    private var shortDecodes: [String: Int] = [:]
    private var restoreAttempted: Set<String> = []
    /// Tracks with nothing to measure and no copy on its way: YouTube's couldn't be had, or there is
    /// none. Android has them wait for good. A later request can still find one.
    private var unreachable: Set<String> = []
    /// Renditions that decoded short despite the cache calling them complete, so the next attempt
    /// at the same track reaches for a *different* copy.
    private var badRenditions: Set<String> = []
    /// Copies already put through the whole-track pass. What reopens a written-off track is a copy
    /// nobody has read yet — a quality upgrade, or the head fetch the analyzer itself asked for.
    private var triedRenditions: Set<String> = []
    /// Clean-slate discards per rendition, so refuse-delete-refetch cannot loop.
    private var discarded: [String: Int] = [:]
    private var released = false

    /// - Parameters:
    ///   - renditions: the playback cache. Nil analyses local files only.
    ///   - store: where results persist across launches. Nil keeps them in memory.
    ///   - catalogMatcher: resolves source-backed URIs (`bitchord://source?...`) to a YouTube id.
    ///   - isStopped: read fresh at every entry point and between stages. While true, nothing is
    ///     started and work in flight is abandoned — a Listen Together party never mixes, so
    ///     measuring for it is pure cost.
    ///   - isHot: read on every request. While true, no new pass starts.
    ///   - budget: the analysis CPU budget, read per model session and per job.
    public init(
        renditions: AutomixRenditionProvider? = nil,
        store: AutomixAnalysisStore? = AutomixAnalysisStore(),
        catalogMatcher: AutomixCatalogMatcher? = nil,
        isStopped: @escaping @Sendable () -> Bool = { false },
        isHot: @escaping @Sendable () -> Bool = { TrackAnalyzer.deviceIsHot },
        budget: @escaping @Sendable () -> AutomixAnalysisBudget = { .balanced }
    ) {
        self.renditions = renditions
        self.store = store
        self.catalogMatcher = catalogMatcher
        self.isStoppedProvider = isStopped
        self.isHot = isHot
        self.budget = budget
        self.tracker = BeatTracker(threads: { budget().inferenceThreads })
        self.vocals = VocalTracker(threads: { budget().inferenceThreads })
    }

    init(
        renditions: AutomixRenditionProvider?,
        store: AutomixAnalysisStore?,
        catalogMatcher: AutomixCatalogMatcher?,
        isStopped: @escaping @Sendable () -> Bool,
        isHot: @escaping @Sendable () -> Bool = { false },
        budget: @escaping @Sendable () -> AutomixAnalysisBudget,
        beatModelURL: URL?,
        vocalModelURL: URL?
    ) {
        self.renditions = renditions
        self.store = store
        self.catalogMatcher = catalogMatcher
        self.isStoppedProvider = isStopped
        self.isHot = isHot
        self.budget = budget
        self.tracker = BeatTracker(modelURL: beatModelURL, threads: { budget().inferenceThreads })
        self.vocals = VocalTracker(modelURL: vocalModelURL, threads: { budget().inferenceThreads })
    }

    private var stopped: Bool { isStoppedProvider() || withLock { released } }

    /// Whether the system has asked apps to shed load; see ``request(trackId:uri:durationSeconds:)``.
    public static var deviceIsHot: Bool {
        ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: - Reading

    /// What is known about `trackId` right now: never a computation, never a block. An empty
    /// analysis for anything not yet finished, which the planner reads as no evidence.
    public func analysis(for trackId: String) -> TrackAnalysis {
        withLock { results[trackId] } ?? TrackAnalysis(trackId: trackId)
    }

    /// True once `trackId` has a result, including a failure.
    public func isAnalysed(_ trackId: String) -> Bool { withLock { results[trackId] != nil } }

    /// True while a decode and inference for `trackId` is actually in flight — the difference
    /// between something being wrong and something simply taking the seconds it takes.
    public func isAnalysing(_ trackId: String) -> Bool { withLock { running.contains(trackId) } }

    /// Where `trackId` stands, for stats for nerds and the scrubber marker.
    public func state(of trackId: String) -> AutomixAnalysisState {
        withLock {
            let state = AutomixAnalysisState.of(results[trackId] ?? TrackAnalysis(trackId: trackId), running: running.contains(trackId))
            return state == .waiting && unreachable.contains(trackId) ? .failed : state
        }
    }

    /// Waits until every job queued so far has finished. For callers that want a result now
    /// rather than on a later tick, and for tests.
    public func waitUntilIdle() async { await jobs.drain() }

    // MARK: - Requesting

    /// Queues `trackId` (playing at `uri`) for analysis if it is not already done or in flight.
    /// Cheap to call repeatedly; callers re-request as caching progresses.
    ///
    /// A track with enough of a head cached gets the head pass first — beat grid only, over the
    /// opening window, which is all the incoming side of a transition is read for — because a
    /// track only finishes downloading once it is already playing, so waiting for the whole file
    /// is what left the incoming track of every transition unanalysed. That result is provisional
    /// and is replaced by the whole-track pass as soon as the remaining bytes arrive.
    public func request(trackId: String, uri: URL, durationSeconds: Double) {
        if trackId.isBlank { return }
        // Before anything else this would spend: resolving a source URI alone can put a catalogue
        // match on the network for a track that will never be mixed.
        if stopped { return }
        if isAnalysing(trackId) { return }
        // A pass is tens of seconds of decoding and inference, and on a device already throttled
        // it is the load that keeps it hot. Restoring a stored result costs nothing; anything
        // unmeasured gets a plain crossfade and is asked for again on a later tick. A pass
        // already running finishes.
        if isHot() {
            restoreOnce(trackId)
            return
        }
        // Queued before the cache is even consulted, and before the source is resolved, so a track
        // measured in an earlier session short-circuits the whole path rather than being re-earned
        // from evicted audio, even when its catalogue match is offline or missing.
        restoreOnce(trackId)
        guard let analysisURI = analysisURI(for: trackId, playbackURI: uri) else {
            withLock { if sourceResolutionAttempted.contains(uri) { unreachable.insert(trackId) } else { unreachable.remove(trackId) } }
            return
        }

        let local = AutomixLocalAudioSource.isLocal(analysisURI)
        // Complete *and* not already written off: a copy that decoded to nothing is not a copy
        // worth routing to. Not asked of a local file, which is whole from the first tick.
        let measurable = local ? [] : measurableRenditions(of: analysisURI)
        let complete = measurable.filter(\.isComplete)
        let usableComplete = local || !complete.isEmpty

        let (recorded, isProvisional, untried) = withLock { () -> (TrackAnalysis?, Bool, Bool) in
            let untried = local
                ? !triedRenditions.contains(analysisURI.absoluteString)
                : complete.contains { !triedRenditions.contains($0.key) }
            return (results[trackId], provisional.contains(trackId), untried)
        }
        // Two things are worth superseding: a provisional head result, and a recorded failure once
        // a copy nobody has read yet turns up. Re-deciding a failure against the renditions that
        // produced it would spend the decode again for the same answer.
        let supersedable: Bool
        if let recorded {
            supersedable = isProvisional ? usableComplete : (!recorded.isUsable && untried)
        } else {
            supersedable = false
        }
        if recorded != nil && !supersedable {
            // A provisional result is a placeholder; what supersedes it is bytes, and nothing else
            // ever asks for the rest.
            if isProvisional && !usableComplete { renditions?.requestAnalysisHead(for: analysisURI) }
            return
        }
        // The strike count belongs to the attempt that was given up on; a reopened track starts level.
        if let recorded, !recorded.isUsable { _ = withLock { shortDecodes.removeValue(forKey: trackId) } }

        // One head attempt per growth step. Skipped for a local file: the head pass exists to get
        // ahead of a download, and there is no download.
        let headRendition = usableComplete ? nil : headWorthTrying(trackId: trackId, uri: analysisURI, durationSeconds: durationSeconds)
        if !usableComplete && headRendition == nil {
            // Nothing on disk worth decoding, so ask for something.
            // Its copy is another cut, won't decode or won't come, and the one being played isn't
            // arriving either.
            let videoId = analysisURI.automixQueryParameter("v")
            let failed = isYouTubeCopyRuledOut(analysisURI) && !measurable.contains { $0.key != videoId }
            withLock { if failed { unreachable.insert(trackId) } else { unreachable.remove(trackId) } }
            renditions?.requestAnalysisHead(for: analysisURI)
            return
        }
        guard withLock({
            unreachable.remove(trackId)
            return running.insert(trackId).inserted
        }) else { return }

        jobs.enqueue { [self] in
            await runPass(
                trackId: trackId,
                uri: analysisURI,
                durationSeconds: durationSeconds,
                usableComplete: usableComplete,
                headRendition: headRendition
            )
        }
    }

    private func runPass(
        trackId: String,
        uri: URL,
        durationSeconds: Double,
        usableComplete: Bool,
        headRendition: AutomixRendition?
    ) async {
        defer {
            let idle = withLock { () -> Bool in
                running.remove(trackId)
                return running.isEmpty
            }
            // The sessions hold a parsed graph and its buffers for as long as they are open,
            // which a backgrounded music player cannot justify between transitions.
            if idle {
                tracker.release()
                vocals.release()
            }
        }
        // A stored result restored after this was queued makes the pass redundant; a provisional
        // one is exempt, since superseding it is the point.
        let skip = withLock { () -> Bool in
            guard let landed = results[trackId] else { return false }
            return landed.isUsable && !provisional.contains(trackId)
        }
        if skip || stopped { return }

        if usableComplete {
            let outcome = await analyze(trackId: trackId, uri: uri, durationSeconds: durationSeconds)
            if let whole = outcome.analysis {
                withLock {
                    results[trackId] = whole
                    provisional.remove(trackId)
                    shortDecodes.removeValue(forKey: trackId)
                    restoreAttempted.insert(trackId)
                }
                // Only the whole-track pass is persisted: a head result is deliberately partial.
                store?.save(trackId, whole)
            } else if outcome.decodedShort {
                withLock {
                    let strikes = (shortDecodes[trackId] ?? 0) + 1
                    shortDecodes[trackId] = strikes
                    guard strikes >= Self.maxShortDecodeAttempts else { return }
                    TrackLog.w("Automix", "Giving up on \(trackId) after \(Self.maxShortDecodeAttempts) short decodes", about: trackId)
                    // A provisional head result already published stays: partial beats empty.
                    if !provisional.contains(trackId) {
                        results[trackId] = TrackAnalysis(status: TrackAnalysis.statusReady, trackId: trackId, duration: durationSeconds)
                    }
                }
            }
        } else if let headRendition,
                  let head = await analyzeHead(trackId: trackId, uri: uri, durationSeconds: durationSeconds, rendition: headRendition) {
            // Marked before it is published, so a reader can never see a provisional result that is
            // not flagged as one.
            withLock {
                provisional.insert(trackId)
                results[trackId] = head
            }
        }
    }

    /// Looks `trackId` up on disk, once per session, off the caller's thread.
    private func restoreOnce(_ trackId: String) {
        let first = withLock { () -> Bool in
            if results[trackId] != nil { return false }
            return restoreAttempted.insert(trackId).inserted
        }
        guard first, let store else { return }
        jobs.enqueue { [self] in
            guard let stored = store.load(trackId) else { return }
            TrackLog.d("Automix", "Restored analysis for \(trackId): bpm=\(stored.bpm) conf=\(stored.beatConfidence)", about: trackId)
            withLock {
                if results[trackId] == nil { results[trackId] = stored }
            }
        }
    }

    // MARK: - Choosing a copy

    /// The copies `uri`'s recording may be measured from: YouTube's own, as on Android, or the one
    /// being played once YouTube's is ruled out. Another service's copy can run seconds shorter than
    /// YouTube's; Android then never measures the song, though the copy that is heard is right there.
    private func measurableRenditions(of uri: URL) -> [AutomixRendition] {
        guard let renditions else { return [] }
        let videoId = uri.automixQueryParameter("v")
        let bad = withLock { badRenditions }
        let own = isYouTubeCopyRuledOut(uri) ? renditions.cacheKey(of: uri) : nil
        return renditions.renditions(of: uri).filter {
            !bad.contains($0.key)
                && (AutomixAnalysisSource.isCanonicalYouTubeRendition(videoId: videoId, cacheKey: $0.key) || $0.key == own)
        }
    }

    /// Whether YouTube's copy of `uri` can't be measured: it turned out to be another cut, or
    /// undecodable, or YouTube won't hand it over (a VPN or DNS filter can make it refuse most songs).
    /// A refusal is asked again now and then, so it can end.
    private func isYouTubeCopyRuledOut(_ uri: URL) -> Bool {
        guard let videoId = uri.automixQueryParameter("v") else { return false }
        return withLock { badRenditions.contains(videoId) } || renditions?.analysisHeadFailed(for: uri) == true
    }

    /// Whether enough of `uri`'s head is on disk to be worth a decode, claiming the attempt if so.
    ///
    /// The byte threshold is derived from the rendition's own average bitrate where the duration
    /// is known, because "twelve seconds of audio" is a wildly different number of bytes at 96 kbps
    /// and at lossless. An attempt is allowed again only when the cached prefix has doubled since
    /// the last one, so a track gets a handful of tries spread across its download.
    private func headWorthTrying(trackId: String, uri: URL, durationSeconds: Double) -> AutomixRendition? {
        let attempts = withLock { headAttempts }
        // Across every rendition of the recording, with the growth guard applied as a filter
        // rather than to the winner, so a refused best candidate does not end the search.
        let candidate = measurableRenditions(of: uri)
            .filter { $0.cachedPrefix > 0 }
            .filter { rendition in
                guard let previous = attempts[rendition.key] else { return true }
                return rendition.cachedPrefix >= previous * Self.headRetryGrowth
            }
            // Most *audio*, not most bytes: renditions differ in bitrate.
            .max { headSeconds(of: $0, durationSeconds: durationSeconds) < headSeconds(of: $1, durationSeconds: durationSeconds) }
        guard let candidate else { return nil }

        let prefix = candidate.cachedPrefix
        let total = candidate.contentLength
        let needed: Int64
        if durationSeconds.isFinite && durationSeconds > Self.minHeadSeconds && total > 0 {
            let bytesPerSecond = Double(total) / durationSeconds
            needed = min(max(Int64(Self.minHeadSeconds * bytesPerSecond * Self.headBytesMargin), Self.minHeadBytes), total)
        } else {
            needed = Self.minHeadBytes
        }
        if prefix < needed {
            let firstTime = withLock { headSkipLogged.insert("\(trackId)@\(candidate.key)").inserted }
            if firstTime {
                TrackLog.d("Automix", "Head pass for \(trackId) waiting: \(prefix / 1024)kB cached of \(needed / 1024)kB needed (rendition \(candidate.key))", about: trackId)
            }
            return nil
        }
        withLock { headAttempts[candidate.key] = prefix }
        return candidate
    }

    /// Roughly how many seconds of audio a rendition's cached prefix holds. The assumed bitrate
    /// stands in where the length isn't known — which is precisely the case for a head just
    /// fetched with a bounded request.
    private func headSeconds(of rendition: AutomixRendition, durationSeconds: Double) -> Double {
        if rendition.contentLength > 0 && durationSeconds.isFinite && durationSeconds > 0 {
            return Double(rendition.cachedPrefix) * durationSeconds / Double(rendition.contentLength)
        }
        return Double(rendition.cachedPrefix) / Self.assumedBytesPerSecond
    }

    /// Picks which rendition to analyse: the lightest one that is both complete and the same cut
    /// as the track being played. The duration check is what makes sharing safe: a `#alt` copy
    /// can be a radio edit, and a beat grid borrowed across that would put every anchor seconds out.
    private func chooseRendition(trackId: String, uri: URL, durationSeconds: Double) async -> AutomixRendition? {
        guard let renditions else { return nil }
        let complete = measurableRenditions(of: uri).filter(\.isComplete)
        if complete.isEmpty { return nil }

        let own = renditions.cacheKey(of: uri)
        guard durationSeconds.isFinite && durationSeconds > 0 else {
            // Without a length to check a sibling against, only the player's own copy can be
            // trusted — or the only copy there is, since one copy is not a choice between cuts.
            if let mine = complete.first(where: { $0.key == own }) { return mine }
            if complete.count == 1 {
                TrackLog.d("Automix", "Analysing \(trackId) from its only cached rendition \(complete[0].key); no duration to check it against", about: trackId)
                return complete[0]
            }
            return nil
        }

        let ownIsTheOneLeft = isYouTubeCopyRuledOut(uri)
        for candidate in complete {
            // What is being heard can't be the wrong cut, whatever length the catalogue states.
            if ownIsTheOneLeft, candidate.key == own { return candidate }
            guard let length = await AutomixAudioDecoder.containerDuration(of: candidate.fileURL), length > 0 else {
                // Complete, so no more bytes are coming to make its header readable.
                _ = withLock { badRenditions.insert(candidate.key) }
                continue
            }
            if abs(length - durationSeconds) > Self.renditionDurationTolerance {
                TrackLog.d("Automix", "Rendition \(candidate.key) rejected for \(trackId): \(length)s against \(durationSeconds)s expected", about: trackId)
                // Written off rather than merely skipped: the length is a property of the file, so
                // every later tick would read the same header and reach the same answer.
                _ = withLock { badRenditions.insert(candidate.key) }
                continue
            }
            if candidate.key != own {
                TrackLog.d("Automix", "Analysing \(trackId) from lighter rendition \(candidate.key)", about: trackId)
            }
            return candidate
        }
        return nil
    }

    /// Where a whole-track pass reads its audio from, and the identity the retry bookkeeping keys
    /// off. `rendition` nil means a local file: exactly one copy, and not ours to delete.
    private struct Copy {
        var key: String
        var rendition: AutomixRendition?
        var url: URL
    }

    private func copyToRead(trackId: String, uri: URL, durationSeconds: Double) async -> Copy? {
        if AutomixLocalAudioSource.isLocal(uri) {
            // An unreadable file is still returned as a copy: its key is what marks the file as
            // tried, so it is not re-checked on every tick. Decoding it simply comes back empty.
            if !AutomixLocalAudioSource.isReadable(uri) {
                Self.logger.debug("Cannot open \(uri.lastPathComponent, privacy: .private) for analysis")
            }
            return Copy(key: uri.absoluteString, rendition: nil, url: uri)
        }
        guard let rendition = await chooseRendition(trackId: trackId, uri: uri, durationSeconds: durationSeconds) else { return nil }
        return Copy(key: rendition.key, rendition: rendition, url: rendition.fileURL)
    }

    /// Source-backed playback URIs (JioSaavn, add-ons) carry the same identity hints as a YouTube
    /// item. Resolve that identity once, then keep playback on its original URI while analysis
    /// reads the separately pinned YouTube entry.
    private func analysisURI(for trackId: String, playbackURI: URL) -> URL? {
        if playbackURI.automixQueryParameter("v") != nil || playbackURI.host != "source" { return playbackURI }
        let claim = withLock { () -> URL?? in
            if let resolved = sourceAnalysisURIs[playbackURI] { return .some(resolved) }
            if sourceResolutionAttempted.contains(playbackURI) { return .some(nil) }
            if !sourceResolutions.insert(playbackURI).inserted { return .some(nil) }
            return nil
        }
        if let answered = claim { return answered }
        guard let catalogMatcher else {
            withLock {
                sourceResolutionAttempted.insert(playbackURI)
                sourceResolutions.remove(playbackURI)
            }
            return nil
        }
        Task.detached(priority: .utility) { [self] in
            let videoId = await catalogMatcher.youTubeVideoId(forSourceURI: playbackURI)
            withLock {
                if let videoId, let resolved = URL(string: AutomixAnalysisSource.opusURI(videoId: videoId)) {
                    sourceAnalysisURIs[playbackURI] = resolved
                }
                sourceResolutionAttempted.insert(playbackURI)
                sourceResolutions.remove(playbackURI)
            }
            if let videoId {
                TrackLog.d("Automix", "Automix analysis for \(trackId) will use YouTube \(videoId)", about: trackId)
            } else {
                TrackLog.d("Automix", "No YouTube match for Automix analysis of \(trackId)", about: trackId)
            }
        }
        return nil
    }

    // MARK: - Passes

    /// The opening window only: a beat grid, and only the fields that describe an *entry* — where
    /// the file starts making sound, the pickup, the end of the intro, the mix-in candidates.
    ///
    /// Everything describing the rest of the track (content end, outro, mix-out anchors, the energy
    /// curve and so the vocal mask) is dropped: over a 30 s head that pass does not fail, it answers
    /// confidently about a track that is mostly missing, and the planner could not tell.
    private func analyzeHead(
        trackId: String,
        uri: URL,
        durationSeconds: Double,
        rendition: AutomixRendition
    ) async -> TrackAnalysis? {
        // A sibling rendition can be a different cut. A header that will not parse yet is not held
        // against the rendition — more bytes may fix it — but a length that disagrees is.
        if durationSeconds.isFinite && durationSeconds > 0, rendition.key != renditions?.cacheKey(of: uri) {
            guard let length = await AutomixAudioDecoder.containerDuration(of: rendition.fileURL), length > 0 else {
                TrackLog.d("Automix", "Head rendition \(rendition.key) for \(trackId) has no readable duration yet", about: trackId)
                return nil
            }
            if abs(length - durationSeconds) > Self.renditionDurationTolerance {
                TrackLog.d("Automix", "Head rendition \(rendition.key) rejected for \(trackId): \(length)s against \(durationSeconds)s expected", about: trackId)
                // A part-downloaded file that states no length only ever reads short.
                if rendition.isComplete || length > durationSeconds { _ = withLock { badRenditions.insert(rendition.key) } }
                return nil
            }
        }

        guard let head = await region(rendition.fileURL, from: 0, to: BeatTracker.windowSeconds, features: nil, deriveFeatures: true) else {
            if !stopped { TrackLog.d("Automix", "Head pass for \(trackId) could not decode rendition \(rendition.key)", about: trackId) }
            return nil
        }
        // What was decoded, not what was asked for: a tempo read off a few seconds is a much more
        // credulous measurement, and the planner cannot see the difference.
        if head.seconds < Self.minHeadSeconds {
            TrackLog.d("Automix", "Head pass for \(trackId) decoded only \(head.seconds)s; too short", about: trackId)
            return nil
        }
        let grid = head.grid
        let entry = head.features
        if grid == nil && entry == nil { return nil }

        TrackLog.d("Automix", "Analysed head of \(trackId): bpm=\(grid?.bpm ?? entry?.bpm ?? 0) conf=\(grid?.beatConfidence ?? entry?.beatConfidence ?? 0) over \(head.seconds)s", about: trackId)

        return TrackAnalysis(
            status: TrackAnalysis.statusReady,
            trackId: trackId,
            duration: durationSeconds,
            bpm: grid?.bpm ?? entry?.bpm ?? 0,
            beatInterval: grid?.beatInterval ?? entry?.beatInterval ?? 0,
            beatConfidence: grid?.beatConfidence ?? entry?.beatConfidence ?? 0,
            downbeats: grid?.downbeats ?? entry?.downbeats ?? [],
            firstBeat: grid?.firstBeat ?? entry?.firstBeat ?? 0,
            key: entry?.key ?? "",
            keyConfidence: entry?.keyConfidence ?? 0,
            audibleStartTime: entry?.audibleStartTime,
            pickupTime: entry?.pickupTime,
            introEndTime: entry?.introEndTime ?? 0,
            mixInTime: entry?.mixInTime ?? 0,
            mixInCandidates: entry?.mixInCandidates ?? [],
            headBeats: grid.map { BeatSide(beats: $0.beats, downbeats: $0.downbeats, bpm: $0.bpm, confidence: $0.beatConfidence) },
            levelWindows: head.levelWindow.map { [$0] } ?? []
        )
    }

    /// What a whole-track pass came back with. `decodedShort` separates "this copy is broken,
    /// strike it" from "there was no copy to read", which are counted very differently.
    private struct WholeTrack {
        var analysis: TrackAnalysis?
        var decodedShort = false
    }

    private struct Structural {
        var features: TrackFeatures.Features?
        var decodedShort = false
    }

    /// Decodes the whole track and reduces it to DSP features. Everything it decodes is dead by
    /// the time it returns, which is the point of it being a function of its own.
    private func structure(trackId: String, uri: URL, copy: Copy, effectiveDuration: Double) async -> Structural {
        let abort: @Sendable () -> Bool = { [weak self] in self?.stopped ?? true }
        guard let pcm = await AutomixLocalAudioSource.withAccess(to: copy.url, {
            await AutomixAudioDecoder.decodeMono(copy.url, from: 0, to: effectiveDuration, abort: abort)
        }) else { return Structural() }

        // A decode that stops early is indistinguishable, downstream, from a track that goes
        // quiet: the analyzer reads the difference as trailing silence and puts the mix-out anchor
        // where the bytes ran out, and the track is faded out minutes early. Refused outright,
        // because a missing analysis degrades to a plain crossfade and a wrong one does not.
        let decodedSeconds = pcm.durationSeconds
        if decodedSeconds < effectiveDuration * Self.minDecodedFraction {
            TrackLog.w("Automix", "Analysis of \(trackId) refused: \(copy.key) decoded \(decodedSeconds)s of a \(effectiveDuration)s container — \(copy.rendition != nil ? "cached with holes?" : "truncated file?")", about: trackId)
            // Both halves are about renditions. A local file has no sibling to route to and is not
            // ours to delete; the three-strike count is the whole bound there.
            if let rendition = copy.rendition {
                let discardsSoFar = withLock { () -> Int in
                    badRenditions.insert(rendition.key)
                    return discarded[rendition.key] ?? 0
                }
                // Thrown off disk, not merely remembered: a file the cache calls complete will
                // never be rewritten, so only deleting it lets a clean copy be fetched.
                if rendition.isComplete && discardsSoFar < Self.maxRenditionDiscards,
                   renditions?.discardBadRendition(for: uri, key: rendition.key) == true {
                    // Every memory of that copy goes with the bytes, or the clean replacement
                    // would be filtered straight back out.
                    withLock {
                        discarded[rendition.key, default: 0] += 1
                        badRenditions.remove(rendition.key)
                        triedRenditions.remove(rendition.key)
                        shortDecodes.removeValue(forKey: trackId)
                    }
                }
            }
            return Structural(decodedShort: true)
        }

        let features = await onWorker { () -> TrackFeatures.Features? in
            let samples: [Float]?
            if abs(pcm.sampleRate - TrackFeatures.sampleRate) > 1 {
                samples = AutomixResampler.resample(pcm.samples, from: pcm.sampleRate, to: TrackFeatures.sampleRate)
            } else {
                samples = pcm.samples
            }
            return samples.flatMap { TrackFeatures.analyze($0, durationSeconds: effectiveDuration) }
        }
        return Structural(features: features)
    }

    /// The whole-track pass. A nil analysis means "not now, try again".
    private func analyze(trackId: String, uri: URL, durationSeconds: Double) async -> WholeTrack {
        guard let copy = await copyToRead(trackId: trackId, uri: uri, durationSeconds: durationSeconds) else {
            return WholeTrack()
        }
        // Recorded before the outcome is known: what this gates is whether a written-off track is
        // worth reopening, and that is only ever "yes" for a copy that has not been read yet.
        _ = withLock { triedRenditions.insert(copy.key) }

        // With YouTube's copy ruled out this is the one being heard, and its own length is the song's.
        var effectiveDuration = copy.rendition != nil && isYouTubeCopyRuledOut(uri) ? 0 : durationSeconds
        if !effectiveDuration.isFinite || effectiveDuration <= 0 {
            effectiveDuration = await AutomixLocalAudioSource.withAccess(to: copy.url) {
                await AutomixAudioDecoder.containerDuration(of: copy.url)
            } ?? 0
        }
        if effectiveDuration <= 0 {
            TrackLog.d("Automix", "Skipping \(trackId): \(copy.key) has no readable duration", about: trackId)
            return WholeTrack(analysis: empty(trackId, 0))
        }

        // Pass 1 (DSP): the whole track at the analyzer's low rate — the energy curve, phrase
        // structure and mix-out anchor all read the tail, not just a window of it.
        let structural = await structure(trackId: trackId, uri: uri, copy: copy, effectiveDuration: effectiveDuration)
        // Read *before* the two lines below: an abort comes back as a decode that produced
        // nothing, and that is exactly what they would record as "cannot be analysed".
        if stopped { return WholeTrack() }
        if structural.decodedShort { return WholeTrack(decodedShort: true) }
        guard let features = structural.features else { return WholeTrack(analysis: empty(trackId, effectiveDuration)) }

        // Pass 2 (models): the beat grid and the vocals over the opening and the ending only. A
        // transition reads the tail of the outgoing track and the head of the incoming one, and a
        // track is both of those at different moments; the middle is never decoded for this.
        let span = modelWindowSeconds
        let overlap = Self.windowOverlapSeconds
        // Spans the windows tile exactly, overlaps included: one window more is a whole extra pass
        // of both models.
        let headEnd = min(effectiveDuration, Self.headModelWindows * span - (Self.headModelWindows - 1) * overlap)
        let tailStart = max(0, effectiveDuration - (Self.tailModelWindows * span - (Self.tailModelWindows - 1) * overlap))
        var regions: [Region] = []
        for window in Self.modelWindows(headEnd: headEnd, tailStart: tailStart, duration: effectiveDuration, span: span) {
            // An abort leaves a window missing, which is indistinguishable from one the models found
            // nothing in; a result assembled from a half-finished analysis is worse than none.
            if stopped { return WholeTrack() }
            if let region = await region(copy.url, from: window.lowerBound, to: window.upperBound, features: features) {
                regions.append(region)
            }
        }
        if stopped { return WholeTrack() }

        let beats = Self.seamBeats(regions)
        let headSide = Self.beatSide(beats, from: 0, to: headEnd)
        let tailSide = Self.beatSide(beats, from: tailStart, to: effectiveDuration)
        // The tail governs where the outgoing track is mixed out, so it takes precedence; the head
        // is what a track uses when it is the *incoming* side of a different transition.
        let leading = tailSide ?? headSide

        TrackLog.d("Automix", "Analysed \(trackId): bpm=\(leading?.bpm ?? features.bpm) conf=\(leading?.confidence ?? features.beatConfidence) key=\(features.key) (\(features.keyConfidence)) contentEnd=\(features.contentEndTime) windows=\(regions.count) vocalMask=\(regions.contains { $0.vocalMask != nil } ? "model" : "dsp")", about: trackId)

        var downbeats = (headSide?.downbeats ?? []) + (tailSide?.downbeats ?? [])
        if downbeats.isEmpty { downbeats = features.downbeats }
        return WholeTrack(analysis: TrackAnalysis(
            status: TrackAnalysis.statusReady,
            trackId: trackId,
            duration: effectiveDuration,
            bpm: leading?.bpm ?? features.bpm,
            beatInterval: leading.map { 60 / $0.bpm } ?? features.beatInterval,
            beatConfidence: leading?.confidence ?? features.beatConfidence,
            downbeats: downbeats.sorted(),
            phraseBoundaries: features.phraseBoundaries,
            firstBeat: headSide?.beats.first ?? features.firstBeat,
            key: features.key,
            keyConfidence: features.keyConfidence,
            audibleStartTime: features.audibleStartTime,
            pickupTime: features.pickupTime,
            introEndTime: features.introEndTime,
            contentEndTime: features.contentEndTime > 0 ? features.contentEndTime : effectiveDuration,
            outroStartTime: features.outroStartTime,
            mixInTime: features.mixInTime,
            mixOutTime: features.mixOutTime,
            mixInCandidates: features.mixInCandidates,
            mixOutCandidates: features.mixOutCandidates,
            energyCurve: features.energyCurve,
            lowEnergyCurve: features.lowEnergyCurve,
            // The model's mask where it ran, the DSP heuristic's where it didn't: an absent mask and
            // a neutral one read identically, so a failed model pass would otherwise silently
            // discard the estimate the DSP pass already had.
            vocalActivityMask: Self.mergeMasks(size: features.energyCurve.count, regions.compactMap(\.vocalMask))
                ?? features.vocalActivityMask.map(TrackAnalysis.heuristicVocalOnModelScale),
            vocalProbability: features.vocalProbability,
            headBeats: headSide,
            tailBeats: tailSide,
            vocalWindows: regions.compactMap(\.vocalWindow),
            levelWindows: regions.compactMap(\.levelWindow)
        ))
    }

    /// Everything a decoded region contributes, once its audio has been let go of.
    struct Region {
        var grid: BeatTracker.Grid?
        var vocalMask: [Double]?
        /// What was actually decoded, which for a partially cached file is not what was asked for.
        var seconds: Double
        var features: TrackFeatures.Features?
        /// Where the decode really began.
        var start = 0.0
        /// The vocal model's raw output over this window.
        var vocalWindow: CurveWindow?
        var levelWindow: CurveWindow?
    }

    /// Seconds of audio one model window covers: the vocal model's fixed input, the shorter of the
    /// two models', so one window is exactly one inference of each.
    private var modelWindowSeconds: Double { vocals.isConfigured ? Self.vocalWindowSeconds : BeatTracker.windowSeconds }

    /// Two frames of margin absorb the ±1 sample a rate conversion can land on.
    private static let vocalWindowSeconds =
        Double(VocalTracker.fixedFrames - 2) * Double(VocalSpectrogram.hop) / VocalSpectrogram.sampleRate

    /// The windows the models run over: the opening up to `headEnd` and the ending from `tailStart`,
    /// each at most `span` long and overlapping its neighbour. A short track, where the two spans
    /// meet, is covered once.
    static func modelWindows(headEnd: Double, tailStart: Double, duration: Double, span: Double) -> [Range<Double>] {
        let spans: [Range<Double>] = tailStart <= headEnd ? [0 ..< duration] : [0 ..< headEnd, tailStart ..< duration]
        return spans.flatMap { part -> [Range<Double>] in
            let (from, to) = (part.lowerBound, part.upperBound)
            let length = to - from
            if length < 1 { return [] }
            if length <= span { return [from ..< to] }
            // As few windows as cover the span with at least the overlap between neighbours, spread
            // evenly from its start to its end.
            let count = Int(((length - windowOverlapSeconds) / (span - windowOverlapSeconds) - 1e-6).rounded(.up))
            let stride = (length - span) / Double(count - 1)
            return (0 ..< count).map { index in
                let start = from + Double(index) * stride
                return start ..< min(to, start + span)
            }
        }
    }

    /// One beat list across the windows: at each overlap, the earlier window's beats before its
    /// midpoint and the later one's after it. `bpm` is unset; ``beatSide(_:from:to:)`` measures it.
    static func seamBeats(_ regions: [Region]) -> BeatSide {
        let graded = regions.compactMap { region in region.grid.map { (region, $0) } }.sorted { $0.0.start < $1.0.start }
        var all = BeatSide(beats: [], downbeats: [], bpm: 0, confidence: 0)
        var weighted = 0.0
        for (index, (region, grid)) in graded.enumerated() {
            let end = region.start + region.seconds
            var from = -Double.infinity, until = Double.infinity
            if index > 0 {
                let previous = graded[index - 1].0
                let seam = (previous.start + previous.seconds + region.start) / 2
                if seam > region.start { from = seam }
            }
            if index + 1 < graded.count {
                let seam = (end + graded[index + 1].0.start) / 2
                if seam < end { until = seam }
            }
            let kept = grid.beats.filter { $0 >= from && $0 < until }
            all.beats += kept
            all.downbeats += grid.downbeats.filter { $0 >= from && $0 < until }
            weighted += grid.beatConfidence * Double(kept.count)
        }
        if !all.beats.isEmpty { all.confidence = weighted / Double(all.beats.count) }
        all.beats.sort()
        all.downbeats.sort()
        return all
    }

    /// The model's grid over `from...to`, or nil where it found too few beats there.
    static func beatSide(_ all: BeatSide, from: Double, to: Double) -> BeatSide? {
        let beats = all.beats.filter { $0 >= from && $0 <= to }
        let bpm = BeatTracker.tempoFromBeats(beats)
        guard bpm > 0 else { return nil }
        return BeatSide(beats: beats, downbeats: all.downbeats.filter { $0 >= from && $0 <= to }, bpm: bpm, confidence: all.confidence)
    }

    /// Decodes one stereo region and runs both models over it, returning only their results. The
    /// extractor can start slightly before what was asked for, so the region's real start is what
    /// beat times are stated against.
    private func region(
        _ url: URL,
        from start: Double,
        to end: Double,
        features: TrackFeatures.Features?,
        deriveFeatures: Bool = false
    ) async -> Region? {
        let abort: @Sendable () -> Bool = { [weak self] in self?.stopped ?? true }
        guard let stereo = await AutomixLocalAudioSource.withAccess(to: url, {
            await AutomixAudioDecoder.decodeStereo(url, from: start, to: end, abort: abort)
        }) else {
            TrackLog.d("Automix", "Region [\(start), \(end)) would not open")
            return nil
        }
        if Double(stereo.left.count) < stereo.sampleRate {
            TrackLog.d("Automix", "Region [\(start), \(end)) decoded \(stereo.left.count) frames; too few")
            return nil
        }
        let seconds = stereo.durationSeconds
        let tracker = self.tracker
        let vocals = self.vocals
        return await onWorker { () -> Region in
            // The full-rate mono downmix is the largest single allocation here and is read exactly
            // twice, so both of its readers are fed inside one scope that releases it.
            let (forModel, derived) = Self.regionInputs(
                stereo,
                seconds: seconds,
                deriveFeatures: deriveFeatures,
                modelInput: tracker.isConfigured
            )
            let start = stereo.startSeconds
            let vocalWindow = features == nil ? nil : Self.vocalWindow(stereo, vocals: vocals)
            return Region(
                grid: forModel.flatMap { tracker.track($0, offsetSeconds: start) },
                vocalMask: vocalWindow.flatMap { Self.vocalMask($0, over: features?.energyCurve ?? []) },
                seconds: seconds,
                features: derived,
                start: start,
                vocalWindow: vocalWindow,
                // Every region, the head pass's included: it is what says where a song's sound
                // really starts, and it costs one pass over the samples.
                levelWindow: Self.levelWindow(left: stereo.left, right: stereo.right, sampleRate: stereo.sampleRate, start: start)
            )
        }
    }

    private static func regionInputs(
        _ stereo: AutomixAudioDecoder.StereoPCM,
        seconds: Double,
        deriveFeatures: Bool,
        modelInput: Bool
    ) -> (forModel: [Float]?, derived: TrackFeatures.Features?) {
        var mono = [Float](repeating: 0, count: stereo.left.count)
        for index in mono.indices { mono[index] = (stereo.left[index] + stereo.right[index]) * 0.5 }
        // Not made at all without a beat model to read it: the resample is a full pass over the
        // window at the source rate.
        let forModel: [Float]?
        if !modelInput {
            forModel = nil
        } else if abs(stereo.sampleRate - MelSpectrogram.sampleRate) > 1 {
            forModel = AutomixResampler.resample(mono, from: stereo.sampleRate, to: MelSpectrogram.sampleRate)
        } else {
            forModel = mono
        }
        var derived: TrackFeatures.Features?
        if deriveFeatures {
            let forFeatures = abs(stereo.sampleRate - TrackFeatures.sampleRate) > 1
                ? AutomixResampler.resample(mono, from: stereo.sampleRate, to: TrackFeatures.sampleRate)
                : mono
            derived = forFeatures.flatMap { TrackFeatures.analyze($0, durationSeconds: seconds) }
        }
        return (forModel, derived)
    }

    /// The level over a region, in frames of 1 / ``CurveWindow/levelFrameRate`` seconds. Every
    /// fourth sample: plenty for a level, and a quarter of the reads.
    static func levelWindow(left: [Float], right: [Float], sampleRate: Double, start: Double) -> CurveWindow? {
        let frame = Int(sampleRate / CurveWindow.levelFrameRate)
        guard frame > 0, left.count >= frame else { return nil }
        let values = (0 ..< left.count / frame).map { index -> Float in
            var sum = 0.0, count = 0.0
            for sample in stride(from: index * frame, to: (index + 1) * frame, by: 4) {
                let mixed = Double((left[sample] + right[sample]) * 0.5)
                sum += mixed * mixed
                count += 1
            }
            return Float(CurveWindow.level(fromRMS: (sum / count).squareRoot()))
        }
        return CurveWindow(startTime: start, frameRate: CurveWindow.levelFrameRate, values: values)
    }

    /// The vocal model's output over a region. The model refuses anything wider than its graph, so
    /// a region that came back a little long is trimmed.
    private static func vocalWindow(_ stereo: AutomixAudioDecoder.StereoPCM, vocals: VocalTracker) -> CurveWindow? {
        // Asked before the channels are copied and resampled.
        guard vocals.isConfigured else { return nil }
        let count = min(Int(vocalWindowSeconds * stereo.sampleRate), stereo.left.count, stereo.right.count)
        guard count > 0,
              let values = vocals.track(left: Array(stereo.left[..<count]), right: Array(stereo.right[..<count]), sampleRate: stereo.sampleRate)
        else { return nil }
        return CurveWindow(startTime: stereo.startSeconds, frameRate: VocalSpectrogram.frameRate, values: values)
    }

    /// A vocal-presence value for every point on the energy curve, filled only where the model
    /// actually ran. Everywhere else stays at ``neutralVocal``.
    static func vocalMask(_ window: CurveWindow, over curve: [EnergySample]) -> [Double]? {
        if curve.isEmpty { return nil }
        return curve.map { sample in
            let frame = Int((sample.time - window.startTime) * window.frameRate)
            return sample.time >= window.startTime && window.values.indices.contains(frame) ? Double(window.values[frame]) : neutralVocal
        }
    }

    /// Overlays every window's mask onto one full-length curve, or nil when none ran, which the
    /// caller answers by keeping the DSP heuristic.
    static func mergeMasks(size: Int, _ masks: [[Double]]) -> [Double]? {
        if size <= 0 || masks.isEmpty { return nil }
        var merged = [Double](repeating: neutralVocal, count: size)
        for source in masks {
            for index in merged.indices where index < source.count && source[index] != neutralVocal {
                merged[index] = source[index]
            }
        }
        return merged
    }

    /// Recorded ready-but-empty so a track that cannot be decoded is not retried every tick.
    private func empty(_ trackId: String, _ durationSeconds: Double) -> TrackAnalysis {
        TrackAnalysis(status: TrackAnalysis.statusReady, trackId: trackId, duration: durationSeconds)
    }

    /// Runs CPU-heavy synchronous work (the C++ analyzer, the models) on the analysis queue at the
    /// budget's priority, keeping it off Swift's cooperative pool.
    private func onWorker<T>(_ body: @escaping () -> T) async -> T {
        let qos = budget().qos
        let work = UncheckedSendable(body)
        return await withCheckedContinuation { continuation in
            workQueue.async(qos: qos) {
                continuation.resume(returning: UncheckedSendable(work.value()).value)
            }
        }
    }

    // MARK: - The mix view

    /// A three-band waveform of `start..<end` seconds of `trackId`, read off the copy its analysis
    /// measured, or nil when there is no such copy to read. Decodes that stretch only, and stops when
    /// its task is cancelled.
    public func mixWaveform(
        trackId: String, uri: URL, durationSeconds: Double, from start: Double, to end: Double
    ) async -> MixWaveform.Bands? {
        // Not `analysisURI(for:playbackURI:)`: that starts a catalogue search, and this only wants
        // what analysis already settled on.
        let isResolved = uri.automixQueryParameter("v") != nil || uri.host != "source"
        guard !stopped, let uri = isResolved ? uri : withLock({ sourceAnalysisURIs[uri] }) else { return nil }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let abort: @Sendable () -> Bool = { [weak self] in self?.stopped ?? true || cancelled.withLock { $0 } }
        return await withTaskCancellationHandler {
            let whole = await copyToRead(trackId: trackId, uri: uri, durationSeconds: durationSeconds)
            guard let copy = whole ?? openingCopy(trackId: trackId, uri: uri, until: end, durationSeconds: durationSeconds), !abort() else { return nil }
            let read = await AutomixLocalAudioSource.withAccess(to: copy.url) {
                await MixWaveform.read(copy.url, from: start, to: end, abort: abort)
            }
            guard let read else { return nil }
            // The opening of a song still downloading: a wave that stops partway would read as silence.
            if whole == nil, read.decodedTo < end - Self.windowOverlapSeconds { return nil }
            return read.bands
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// The part-downloaded copy a head pass measured `trackId` from, once it should reach `end`.
    private func openingCopy(trackId: String, uri: URL, until end: Double, durationSeconds: Double) -> Copy? {
        guard withLock({ provisional.contains(trackId) }) else { return nil }
        return measurableRenditions(of: uri)
            .first { headSeconds(of: $0, durationSeconds: durationSeconds) >= end }
            .map { Copy(key: $0.key, rendition: $0, url: $0.fileURL) }
    }

    /// Stops everything: queued work is dropped, work in flight is abandoned at its next check,
    /// and every model session and bookkeeping set is released.
    public func release() {
        withLock {
            released = true
            // A job dropped with the queue never reaches the defer that would clear its entry.
            running.removeAll()
            sourceAnalysisURIs.removeAll()
            sourceResolutions.removeAll()
            sourceResolutionAttempted.removeAll()
            headAttempts.removeAll()
            headSkipLogged.removeAll()
            provisional.removeAll()
            restoreAttempted.removeAll()
            unreachable.removeAll()
            shortDecodes.removeAll()
            badRenditions.removeAll()
            triedRenditions.removeAll()
            discarded.removeAll()
        }
        jobs.close()
        tracker.release()
        vocals.release()
    }
}

/// A single-consumer queue of async jobs: Android's single-threaded executor, for work that has
/// to await (asset loading) between its synchronous stages.
final class AutomixSerialJobs: @unchecked Sendable {
    typealias Job = @Sendable () async -> Void

    /// A drain marker is not work: it resolves whether or not the queue was closed, or a caller
    /// waiting on it is stranded.
    private enum Item: Sendable {
        case work(Job)
        case marker(CheckedContinuation<Void, Never>)
    }

    private final class Closed: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }

    private let continuation: AsyncStream<Item>.Continuation
    private let closed = Closed()

    init() {
        let (stream, continuation) = AsyncStream<Item>.makeStream()
        self.continuation = continuation
        let closed = closed
        Task.detached(priority: .utility) {
            for await item in stream {
                switch item {
                case .work(let job): if !closed.isSet { await job() }
                case .marker(let done): done.resume()
                }
            }
        }
    }

    func enqueue(_ job: @escaping Job) {
        continuation.yield(.work(job))
    }

    /// Returns once every job enqueued before this call has run or, if the queue is closed first,
    /// been dropped (or at once if it is already closed).
    func drain() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            if case .terminated = continuation.yield(.marker(done)) { done.resume() }
        }
    }

    /// Drops everything not yet started. A job already running is not interrupted; it stops at
    /// its own next check.
    func close() {
        closed.set()
        continuation.finish()
    }

    deinit { close() }
}
