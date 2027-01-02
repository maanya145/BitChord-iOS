// Streaming pure-Swift WebM (Opus) to Fragmented MP4 remuxer feeding AudioStreamCache and AVPlayer.

import BitChordCore
import Foundation

/// Wraps an upstream HTTP byte source and transparently remuxes WebM Opus streams (`audio/webm`)
/// into a deterministic fragmented MP4 (`ftyp` + `moov`(`Opus`/`dOps`/`mvex`) + `sidx` + fixed-slot
/// `moof`/`mdat`/`free` fragments) so `AVPlayer` and `AVAssetReader` decode Opus natively via
/// AudioToolbox while `AudioStreamCache` stores and seeks valid `.mp4` bytes.
///
/// Non-WebM streams (for example AAC `.m4a` fallbacks or FLAC) pass straight through to `upstream`
/// unchanged.
public final class WebMToFMP4AudioSource: AudioRangeDataSource, @unchecked Sendable {
    private let keyForLogs: AudioCacheKey?
    private let upstream: any AudioRangeDataSource
    private let coordinator: Coordinator

    public init(upstream: any AudioRangeDataSource, key: AudioCacheKey? = nil) {
        self.upstream = upstream
        self.keyForLogs = key
        self.coordinator = Coordinator(upstream: upstream, key: key)
    }

    public var maxRangeBytes: Int64 { .max }

    public var requiresYouTubeDurationFix: Bool {
        // Remuxed fMP4 sets mvhd/tkhd/mdhd durations to 0 directly, so AVFoundation never doubles length.
        coordinator.syncRequiresYouTubeDurationFix()
    }

    public var knownDuration: TimeInterval? {
        coordinator.syncKnownDuration() ?? upstream.knownDuration
    }

    public var cacheOrigin: StreamOrigin? { upstream.cacheOrigin }
    public var isCacheable: Bool { upstream.isCacheable }

    public var statedContentLength: Int64? {
        coordinator.syncStatedContentLength()
    }

    public func expectContentLength(_ length: Int64?) {
        coordinator.setExpectedRemuxedLength(length)
    }

    public func contentInfo() async throws -> AudioContentInfo {
        switch try await coordinator.prepare() {
        case .passthrough(let info):
            return info
        case .remuxed(let plan):
            return AudioContentInfo(
                contentLength: plan.totalLength,
                mimeType: "audio/mp4",
                contentType: AudioContentType.mpeg4Audio
            )
        }
    }

    public func read(_ range: Range<Int64>) async throws -> Data {
        var out = Data()
        for try await piece in stream(range) {
            out.append(piece)
        }
        return out
    }

    public func stream(_ range: Range<Int64>) -> AsyncThrowingStream<Data, Error> {
        let coordinator = self.coordinator
        let upstream = self.upstream
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let prepared = try await coordinator.prepare()
                    switch prepared {
                    case .passthrough:
                        for try await piece in upstream.stream(range) {
                            try Task.checkCancellation()
                            continuation.yield(piece)
                        }
                    case .remuxed(let plan):
                        let clamped = range.clamped(to: 0..<plan.totalLength)
                        var cursor = clamped.lowerBound
                        let headerCount = Int64(plan.header.count)
                        if cursor < headerCount {
                            let end = min(clamped.upperBound, headerCount)
                            continuation.yield(plan.header.subdata(in: Int(cursor)..<Int(end)))
                            cursor = end
                        }
                        guard cursor < clamped.upperBound,
                              let lastSlot = plan.slotIndex(containing: clamped.upperBound - 1) else { break }
                        // The clusters lie back to back, so the run is read as one stream, which the
                        // upstream splits into its own large ranges. One request per cluster (about ten
                        // seconds of sound) made AVPlayer, which reads every fragment before it starts,
                        // wait for some forty round trips.
                        var clusters: AsyncThrowingStream<Data, Error>.Iterator?
                        var buffered = Data()
                        while cursor < clamped.upperBound {
                            try Task.checkCancellation()
                            guard let slotIndex = plan.slotIndex(containing: cursor) else { break }
                            let slot = plan.slots[slotIndex]
                            let fragment: Data
                            // Only the first can be one built before: a read that starts inside the
                            // fragment the last one stopped in.
                            if clusters == nil, let built = await coordinator.builtFragment(at: slotIndex) {
                                fragment = built
                            } else {
                                var iterator = clusters
                                    ?? upstream.stream(slot.webmRange.lowerBound..<plan.slots[lastSlot].webmRange.upperBound).makeAsyncIterator()
                                let needed = slot.webmRange.count
                                while buffered.count < needed {
                                    guard let piece = try await iterator.next() else {
                                        // A cancelled read ends the stream the same way.
                                        try Task.checkCancellation()
                                        throw AudioCacheError.badResponse("WebM ended inside cluster \(slot.sequenceNumber)")
                                    }
                                    buffered.append(piece)
                                }
                                clusters = iterator
                                fragment = try await coordinator.buildFragment(at: slotIndex, from: buffered.subdata(in: 0..<needed), plan: plan)
                                buffered.removeSubrange(0..<needed)
                            }
                            try Task.checkCancellation()
                            let localStart = Int(cursor - slot.mp4Offset)
                            let end = min(clamped.upperBound, slot.mp4Offset + slot.mp4Length)
                            let localEnd = Int(end - slot.mp4Offset)
                            if localStart < localEnd, localEnd <= fragment.count {
                                let slice = (localStart == 0 && localEnd == fragment.count)
                                    ? fragment
                                    : fragment.subdata(in: localStart..<localEnd)
                                continuation.yield(slice)
                            }
                            cursor = end
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - Coordinator

extension WebMToFMP4AudioSource {
    enum Prepared: Sendable {
        case passthrough(AudioContentInfo)
        case remuxed(OpusFMP4Plan)
    }

    private actor Coordinator {
        private final class SyncState: @unchecked Sendable {
            private let lock = NSLock()
            private var expectedRemuxedLength: Int64?
            private var cachedKnownDuration: TimeInterval?
            private var cachedRemuxedLength: Int64?
            private var cachedPassthrough = false

            func setExpectedLength(_ length: Int64?) -> Bool {
                lock.withLock {
                    expectedRemuxedLength = length
                    return cachedPassthrough
                }
            }

            func expectedLength() -> Int64? {
                lock.withLock { expectedRemuxedLength }
            }

            func requiresYouTubeDurationFix(upstream: any AudioRangeDataSource) -> Bool {
                lock.withLock {
                    if cachedRemuxedLength != nil { return false }
                    return cachedPassthrough ? upstream.requiresYouTubeDurationFix : false
                }
            }

            func knownDuration() -> TimeInterval? {
                lock.withLock { cachedKnownDuration }
            }

            func statedContentLength(upstream: any AudioRangeDataSource) -> Int64? {
                lock.withLock {
                    if let cachedRemuxedLength { return cachedRemuxedLength }
                    return cachedPassthrough ? upstream.statedContentLength : nil
                }
            }

            func markRemuxed(totalLength: Int64, durationSeconds: TimeInterval) {
                lock.withLock {
                    cachedRemuxedLength = totalLength
                    cachedKnownDuration = durationSeconds
                    cachedPassthrough = false
                }
            }

            func markPassthrough(knownDuration: TimeInterval?) -> Int64? {
                lock.withLock {
                    cachedPassthrough = true
                    cachedKnownDuration = knownDuration
                    return expectedRemuxedLength
                }
            }
        }

        private let upstream: any AudioRangeDataSource
        private let key: AudioCacheKey?
        private let syncState = SyncState()

        private var prepared: Prepared?
        private var prepareTask: Task<Prepared, Error>?
        private var fragmentCache: [Int: Data] = [:]
        private var fragmentOrder: [Int] = []
        private static let maxCachedFragments = 3

        init(upstream: any AudioRangeDataSource, key: AudioCacheKey?) {
            self.upstream = upstream
            self.key = key
        }

        nonisolated func setExpectedRemuxedLength(_ length: Int64?) {
            if syncState.setExpectedLength(length) {
                upstream.expectContentLength(length)
            } else {
                // Keep raw WebM expected length unset here; HTTPAudioSource validates its own clen across refreshes.
                upstream.expectContentLength(nil)
            }
        }

        nonisolated func syncRequiresYouTubeDurationFix() -> Bool {
            syncState.requiresYouTubeDurationFix(upstream: upstream)
        }

        nonisolated func syncKnownDuration() -> TimeInterval? {
            syncState.knownDuration()
        }

        nonisolated func syncStatedContentLength() -> Int64? {
            syncState.statedContentLength(upstream: upstream)
        }

        func prepare() async throws -> Prepared {
            if let prepared { return prepared }
            if let running = prepareTask { return try await running.value }
            let task = Task { try await self.buildPrepared() }
            prepareTask = task
            do {
                let result = try await task.value
                prepared = result
                prepareTask = nil
                return result
            } catch {
                prepareTask = nil
                throw error
            }
        }

        func builtFragment(at index: Int) -> Data? {
            guard let cached = fragmentCache[index] else { return nil }
            touchFragment(index)
            return cached
        }

        private func buildPrepared() async throws -> Prepared {
            let info = try await upstream.contentInfo()
            let uti = info.contentType ?? AudioContentType.uti(mimeType: info.mimeType)
            let isWebMMime = uti == AudioContentType.webm || (info.mimeType?.lowercased().contains("webm") == true)

            let probeEnd = min(info.contentLength, 32 * 1_024)
            guard isWebMMime || probeEnd >= 4 else {
                return markPassthrough(info)
            }

            if !isWebMMime && uti == nil {
                let sniff = try await upstream.read(0..<min(info.contentLength, 16))
                if AudioContentType.sniff(sniff) != AudioContentType.webm {
                    return markPassthrough(info)
                }
            } else if !isWebMMime {
                return markPassthrough(info)
            }

            let opening = try await upstream.read(0..<probeEnd)
            let parsed = try await WebMParser.parseMetadata(
                opening: opening,
                totalLength: info.contentLength,
                readRange: { [upstream] range in
                    try await upstream.read(range)
                }
            )
            let plan = try OpusFMP4Muxer.buildPlan(metadata: parsed, totalWebMLength: info.contentLength)
            if let expected = syncState.expectedLength(), expected != plan.totalLength {
                throw AudioCacheError.contentChanged(
                    key: key ?? AudioCacheKey(rawValue: "webm"),
                    expected: expected,
                    actual: plan.totalLength
                )
            }
            syncState.markRemuxed(totalLength: plan.totalLength, durationSeconds: plan.durationSeconds)
            TrackLog.d(
                AudioCacheStore.category,
                "WebM Opus -> fMP4 ready: \(plan.slots.count) fragments, \(String(format: "%.2f", plan.durationSeconds))s, \(plan.totalLength) bytes",
                about: key?.trackID
            )
            return .remuxed(plan)
        }

        private func markPassthrough(_ info: AudioContentInfo) -> Prepared {
            if let expected = syncState.markPassthrough(knownDuration: upstream.knownDuration) {
                upstream.expectContentLength(expected)
            }
            return .passthrough(info)
        }

        func buildFragment(at index: Int, from raw: Data, plan: OpusFMP4Plan) throws -> Data {
            let slot = plan.slots[index]
            let frames = try WebMParser.parseClusterFrames(
                raw,
                opusTrackNumber: plan.opusTrackNumber,
                timestampScaleNs: plan.timestampScaleNs
            )
            guard !frames.isEmpty else {
                throw AudioCacheError.badResponse("WebM cluster \(slot.sequenceNumber) holds no Opus packets")
            }
            let fragment = try OpusFMP4Muxer.buildFragment(slot: slot, frames: frames)
            storeFragment(fragment, at: index)
            return fragment
        }

        private func touchFragment(_ index: Int) {
            fragmentOrder.removeAll { $0 == index }
            fragmentOrder.append(index)
        }

        private func storeFragment(_ data: Data, at index: Int) {
            fragmentCache[index] = data
            touchFragment(index)
            while fragmentOrder.count > Self.maxCachedFragments {
                let evicted = fragmentOrder.removeFirst()
                fragmentCache.removeValue(forKey: evicted)
            }
        }
    }
}

// MARK: - EBML & WebM Parser

enum WebMParser {
    private enum ID {
        static let ebml: UInt32 = 0x1A45DFA3
        static let segment: UInt32 = 0x18538067
        static let seekHead: UInt32 = 0x114D9B74
        static let seek: UInt32 = 0x4DBB
        static let seekID: UInt32 = 0x53AB
        static let seekPosition: UInt32 = 0x53AC
        static let info: UInt32 = 0x1549A966
        static let timestampScale: UInt32 = 0x2AD7B1
        static let duration: UInt32 = 0x4489
        static let tracks: UInt32 = 0x1654AE6B
        static let trackEntry: UInt32 = 0xAE
        static let trackNumber: UInt32 = 0xD7
        static let trackType: UInt32 = 0x83
        static let codecID: UInt32 = 0x86
        static let codecPrivate: UInt32 = 0x63A2
        static let codecDelay: UInt32 = 0x56AA
        static let audio: UInt32 = 0xE1
        static let samplingFrequency: UInt32 = 0xB5
        static let channels: UInt32 = 0x9F
        static let cues: UInt32 = 0x1C53BB6B
        static let cuePoint: UInt32 = 0xBB
        static let cueTime: UInt32 = 0xB3
        static let cueTrackPositions: UInt32 = 0xB7
        static let cueTrack: UInt32 = 0xF7
        static let cueClusterPosition: UInt32 = 0xF1
        static let cluster: UInt32 = 0x1F43B675
        static let simpleBlock: UInt32 = 0xA3
        static let blockGroup: UInt32 = 0xA0
        static let block: UInt32 = 0xA1
        static let blockDuration: UInt32 = 0x9B
    }

    struct Metadata: Sendable {
        var segmentDataOffset: Int64
        var timestampScaleNs: UInt64
        var durationSeconds: TimeInterval
        var opusTrackNumber: UInt64
        var channels: UInt8
        var preSkip: UInt16
        var inputSampleRate: UInt32
        var outputGain: Int16
        var channelMappingFamily: UInt8
        var mappingTable: Data
        var cues: [Cue]
    }

    struct Cue: Sendable {
        var timeTicks: UInt64
        var clusterFileOffset: Int64
    }

    struct OpusFrame: Sendable {
        var data: Data
        var sampleCount: UInt32
    }

    private struct TrackCandidate {
        var number: UInt64 = 0
        var type: UInt64 = 0
        var codecID = ""
        var codecPrivate = Data()
        var codecDelayNs: UInt64 = 0
        var sampleRate: Double = 48_000
        var channels: UInt8 = 2
    }

    static func parseMetadata(
        opening: Data,
        totalLength: Int64,
        readRange: (Range<Int64>) async throws -> Data
    ) async throws -> Metadata {
        var cursor = 0
        guard let ebml = readElementHeader(in: opening, at: cursor), ebml.id == ID.ebml, !ebml.unknownSize else {
            throw AudioCacheError.badResponse("Missing WebM EBML header")
        }
        cursor = ebml.dataStart + Int(ebml.size)
        guard let segment = readElementHeader(in: opening, at: cursor), segment.id == ID.segment else {
            throw AudioCacheError.badResponse("Missing WebM Segment")
        }
        let segDataOffset = Int64(segment.dataStart)
        let segEnd = segment.unknownSize ? totalLength : min(totalLength, segDataOffset + segment.size)

        var seekPositions: [UInt32: Int64] = [:]
        var timestampScaleNs: UInt64 = 1_000_000
        var rawDuration: Double = 0
        var track: TrackCandidate?
        var cues: [Cue] = []

        var pos = segment.dataStart
        while pos < opening.count && Int64(pos) < segEnd {
            guard let child = readElementHeader(in: opening, at: pos) else { break }
            if child.id == ID.cluster { break }
            let childEnd = child.unknownSize ? segEnd : Int64(child.dataStart) + child.size
            if childEnd <= Int64(opening.count) {
                let slice = opening.subdata(in: child.dataStart..<Int(childEnd))
                switch child.id {
                case ID.seekHead:
                    parseSeekHead(slice, into: &seekPositions)
                case ID.info:
                    (timestampScaleNs, rawDuration) = parseInfo(slice, defaultScale: timestampScaleNs)
                case ID.tracks:
                    track = parseOpusTrack(slice)
                case ID.cues:
                    cues = parseCues(slice, segmentDataOffset: segDataOffset, wantedTrack: track?.number)
                default:
                    break
                }
            } else if child.id == ID.cues || child.id == ID.info || child.id == ID.tracks {
                let fullEnd = min(totalLength, childEnd)
                let slice = try await readElementPayload(start: child.dataStart, end: Int(fullEnd), readRange: readRange)
                switch child.id {
                case ID.info:
                    (timestampScaleNs, rawDuration) = parseInfo(slice, defaultScale: timestampScaleNs)
                case ID.tracks:
                    track = parseOpusTrack(slice)
                case ID.cues:
                    cues = parseCues(slice, segmentDataOffset: segDataOffset, wantedTrack: track?.number)
                default:
                    break
                }
            }
            guard !child.unknownSize else { break }
            pos = Int(childEnd)
        }

        if track == nil, let tracksRel = seekPositions[ID.tracks] {
            let slice = try await fetchElementAt(offset: segDataOffset + tracksRel, totalLength: totalLength, readRange: readRange)
            track = parseOpusTrack(slice)
        }
        if rawDuration <= 0, let infoRel = seekPositions[ID.info] {
            let slice = try await fetchElementAt(offset: segDataOffset + infoRel, totalLength: totalLength, readRange: readRange)
            (timestampScaleNs, rawDuration) = parseInfo(slice, defaultScale: timestampScaleNs)
        }
        if cues.isEmpty, let cuesRel = seekPositions[ID.cues] {
            let slice = try await fetchElementAt(offset: segDataOffset + cuesRel, totalLength: totalLength, readRange: readRange)
            cues = parseCues(slice, segmentDataOffset: segDataOffset, wantedTrack: track?.number)
        }

        guard let track else {
            throw AudioCacheError.badResponse("WebM stream contains no Opus audio track")
        }
        guard !cues.isEmpty else {
            throw AudioCacheError.badResponse("WebM stream has no Cues seek table")
        }

        let opusHead = try parseOpusHead(track.codecPrivate, fallbackTrack: track)
        let durationSeconds = rawDuration > 0
            ? (rawDuration * Double(timestampScaleNs) / 1_000_000_000.0)
            : Double(cues.last!.timeTicks) * Double(timestampScaleNs) / 1_000_000_000.0

        return Metadata(
            segmentDataOffset: segDataOffset,
            timestampScaleNs: timestampScaleNs,
            durationSeconds: durationSeconds,
            opusTrackNumber: track.number,
            channels: opusHead.channels,
            preSkip: opusHead.preSkip,
            inputSampleRate: opusHead.inputSampleRate,
            outputGain: opusHead.outputGain,
            channelMappingFamily: opusHead.channelMappingFamily,
            mappingTable: opusHead.mappingTable,
            cues: cues.sorted { $0.clusterFileOffset < $1.clusterFileOffset }
        )
    }

    static func parseClusterFrames(
        _ data: Data,
        opusTrackNumber: UInt64,
        timestampScaleNs: UInt64
    ) throws -> [OpusFrame] {
        guard let cluster = readElementHeader(in: data, at: 0), cluster.id == ID.cluster else {
            throw AudioCacheError.badResponse("Expected WebM Cluster element")
        }
        let clusterEnd = cluster.unknownSize ? data.count : min(data.count, cluster.dataStart + Int(cluster.size))
        var pos = cluster.dataStart
        var frames: [OpusFrame] = []
        frames.reserveCapacity(512)

        while pos < clusterEnd {
            guard let child = readElementHeader(in: data, at: pos) else { break }
            let end = child.unknownSize ? clusterEnd : min(clusterEnd, child.dataStart + Int(child.size))
            switch child.id {
            case ID.simpleBlock:
                let payload = data.subdata(in: child.dataStart..<end)
                extractBlockFrames(payload, trackNumber: opusTrackNumber, blockDurationTicks: nil, into: &frames)
            case ID.blockGroup:
                var blockPayload: Data?
                var blockDuration: UInt64?
                var gp = child.dataStart
                while gp < end {
                    guard let gc = readElementHeader(in: data, at: gp) else { break }
                    let ge = gc.unknownSize ? end : min(end, gc.dataStart + Int(gc.size))
                    if gc.id == ID.block {
                        blockPayload = data.subdata(in: gc.dataStart..<ge)
                    } else if gc.id == ID.blockDuration {
                        blockDuration = readUnsignedInt(in: data.subdata(in: gc.dataStart..<ge))
                    }
                    guard !gc.unknownSize else { break }
                    gp = ge
                }
                if let blockPayload {
                    let durationSamples = blockDuration.map { ticks -> UInt32 in
                        let samples = (Double(ticks) * Double(timestampScaleNs) / 1_000_000_000.0) * 48_000.0
                        return UInt32(max(1, Int(samples.rounded())))
                    }
                    extractBlockFrames(blockPayload, trackNumber: opusTrackNumber, blockDurationTicks: durationSamples, into: &frames)
                }
            default:
                break
            }
            guard !child.unknownSize else { break }
            pos = end
        }
        return frames
    }

    // MARK: - Element Parsing Helpers

    private static func readElementPayload(
        start: Int,
        end: Int,
        readRange: (Range<Int64>) async throws -> Data
    ) async throws -> Data {
        try await readRange(Int64(start)..<Int64(end))
    }

    private static func fetchElementAt(
        offset: Int64,
        totalLength: Int64,
        readRange: (Range<Int64>) async throws -> Data
    ) async throws -> Data {
        let initialEnd = min(totalLength, offset + 65_536)
        guard initialEnd > offset else { throw AudioCacheError.badResponse("Invalid SeekHead offset") }
        let chunk = try await readRange(offset..<initialEnd)
        guard let hdr = readElementHeader(in: chunk, at: 0), !hdr.unknownSize else {
            throw AudioCacheError.badResponse("Malformed WebM element at SeekHead target")
        }
        let neededEnd = offset + Int64(hdr.dataStart) + hdr.size
        if neededEnd <= initialEnd {
            return chunk.subdata(in: hdr.dataStart..<Int(neededEnd - offset))
        }
        let bodyStart = offset + Int64(hdr.dataStart)
        return try await readRange(bodyStart..<min(totalLength, neededEnd))
    }

    private static func parseSeekHead(_ data: Data, into positions: inout [UInt32: Int64]) {
        var pos = 0
        while pos < data.count {
            guard let child = readElementHeader(in: data, at: pos), !child.unknownSize else { break }
            let end = min(data.count, child.dataStart + Int(child.size))
            if child.id == ID.seek {
                var idVal: UInt32?
                var posVal: Int64?
                var sp = child.dataStart
                while sp < end {
                    guard let sc = readElementHeader(in: data, at: sp), !sc.unknownSize else { break }
                    let se = min(end, sc.dataStart + Int(sc.size))
                    let payload = data.subdata(in: sc.dataStart..<se)
                    if sc.id == ID.seekID {
                        idVal = UInt32(truncatingIfNeeded: readUnsignedInt(in: payload))
                    } else if sc.id == ID.seekPosition {
                        posVal = Int64(readUnsignedInt(in: payload))
                    }
                    sp = se
                }
                if let idVal, let posVal { positions[idVal] = posVal }
            }
            pos = end
        }
    }

    private static func parseInfo(_ data: Data, defaultScale: UInt64) -> (UInt64, Double) {
        var scale = defaultScale
        var duration = 0.0
        var pos = 0
        while pos < data.count {
            guard let child = readElementHeader(in: data, at: pos), !child.unknownSize else { break }
            let end = min(data.count, child.dataStart + Int(child.size))
            let payload = data.subdata(in: child.dataStart..<end)
            if child.id == ID.timestampScale {
                scale = max(1, readUnsignedInt(in: payload))
            } else if child.id == ID.duration {
                duration = readFloat(in: payload) ?? duration
            }
            pos = end
        }
        return (scale, duration)
    }

    private static func parseOpusTrack(_ data: Data) -> TrackCandidate? {
        var pos = 0
        while pos < data.count {
            guard let child = readElementHeader(in: data, at: pos), !child.unknownSize else { break }
            let end = min(data.count, child.dataStart + Int(child.size))
            if child.id == ID.trackEntry {
                var track = TrackCandidate()
                var tp = child.dataStart
                while tp < end {
                    guard let tc = readElementHeader(in: data, at: tp), !tc.unknownSize else { break }
                    let te = min(end, tc.dataStart + Int(tc.size))
                    let payload = data.subdata(in: tc.dataStart..<te)
                    switch tc.id {
                    case ID.trackNumber: track.number = readUnsignedInt(in: payload)
                    case ID.trackType: track.type = readUnsignedInt(in: payload)
                    case ID.codecID: track.codecID = String(decoding: payload, as: UTF8.self)
                    case ID.codecPrivate: track.codecPrivate = payload
                    case ID.codecDelay: track.codecDelayNs = readUnsignedInt(in: payload)
                    case ID.audio:
                        var ap = tc.dataStart
                        while ap < te {
                            guard let ac = readElementHeader(in: data, at: ap), !ac.unknownSize else { break }
                            let ae = min(te, ac.dataStart + Int(ac.size))
                            let apay = data.subdata(in: ac.dataStart..<ae)
                            if ac.id == ID.samplingFrequency, let sr = readFloat(in: apay) { track.sampleRate = sr }
                            if ac.id == ID.channels { track.channels = UInt8(clamping: readUnsignedInt(in: apay)) }
                            ap = ae
                        }
                    default:
                        break
                    }
                    tp = te
                }
                if track.codecID == "A_OPUS" && track.number > 0 {
                    return track
                }
            }
            pos = end
        }
        return nil
    }

    private static func parseCues(_ data: Data, segmentDataOffset: Int64, wantedTrack: UInt64?) -> [Cue] {
        var cues: [Cue] = []
        var pos = 0
        while pos < data.count {
            guard let child = readElementHeader(in: data, at: pos), !child.unknownSize else { break }
            let end = min(data.count, child.dataStart + Int(child.size))
            if child.id == ID.cuePoint {
                var cueTime: UInt64?
                var clusterPos: Int64?
                var cp = child.dataStart
                while cp < end {
                    guard let cc = readElementHeader(in: data, at: cp), !cc.unknownSize else { break }
                    let ce = min(end, cc.dataStart + Int(cc.size))
                    if cc.id == ID.cueTime {
                        cueTime = readUnsignedInt(in: data.subdata(in: cc.dataStart..<ce))
                    } else if cc.id == ID.cueTrackPositions {
                        var trackNum: UInt64?
                        var cPos: Int64?
                        var tp = cc.dataStart
                        while tp < ce {
                            guard let tc = readElementHeader(in: data, at: tp), !tc.unknownSize else { break }
                            let te = min(ce, tc.dataStart + Int(tc.size))
                            let payload = data.subdata(in: tc.dataStart..<te)
                            if tc.id == ID.cueTrack { trackNum = readUnsignedInt(in: payload) }
                            if tc.id == ID.cueClusterPosition { cPos = Int64(readUnsignedInt(in: payload)) }
                            tp = te
                        }
                        if wantedTrack == nil || trackNum == nil || trackNum == wantedTrack {
                            clusterPos = cPos
                        }
                    }
                    cp = ce
                }
                if let cueTime, let clusterPos {
                    cues.append(Cue(timeTicks: cueTime, clusterFileOffset: segmentDataOffset + clusterPos))
                }
            }
            pos = end
        }
        return cues
    }

    private static func parseOpusHead(
        _ codecPrivate: Data,
        fallbackTrack: TrackCandidate
    ) throws -> (channels: UInt8, preSkip: UInt16, inputSampleRate: UInt32, outputGain: Int16, channelMappingFamily: UInt8, mappingTable: Data) {
        if codecPrivate.count >= 19, codecPrivate.prefix(8) == Data("OpusHead".utf8) {
            let channels = codecPrivate[9] > 0 ? codecPrivate[9] : fallbackTrack.channels
            let headPreSkip = UInt16(codecPrivate[10]) | (UInt16(codecPrivate[11]) << 8)
            let delayPreSkip = fallbackTrack.codecDelayNs > 0
                ? UInt16(clamping: (fallbackTrack.codecDelayNs * 48_000) / 1_000_000_000)
                : 0
            let preSkip = headPreSkip > 0 ? headPreSkip : delayPreSkip
            let rawSR = UInt32(codecPrivate[12])
                | (UInt32(codecPrivate[13]) << 8)
                | (UInt32(codecPrivate[14]) << 16)
                | (UInt32(codecPrivate[15]) << 24)
            let inputSampleRate = rawSR > 0 ? rawSR : 48_000
            let rawGain = UInt16(codecPrivate[16]) | (UInt16(codecPrivate[17]) << 8)
            let outputGain = Int16(bitPattern: rawGain)
            let family = codecPrivate[18]
            let tail = codecPrivate.count > 19 ? codecPrivate.subdata(in: 19..<codecPrivate.count) : Data()
            return (channels, preSkip, inputSampleRate, outputGain, family, tail)
        }
        guard fallbackTrack.channels > 0 else {
            throw AudioCacheError.badResponse("Invalid WebM Opus CodecPrivate header")
        }
        let preSkip = fallbackTrack.codecDelayNs > 0
            ? UInt16(clamping: (fallbackTrack.codecDelayNs * 48_000) / 1_000_000_000)
            : 312
        return (fallbackTrack.channels, preSkip, 48_000, 0, 0, Data())
    }

    private static func extractBlockFrames(
        _ payload: Data,
        trackNumber: UInt64,
        blockDurationTicks: UInt32?,
        into out: inout [OpusFrame]
    ) {
        guard let trackVint = readVINT(in: payload, at: 0, keepMarker: false), trackVint.value == trackNumber else { return }
        let headerAfterTrack = trackVint.next
        guard headerAfterTrack + 3 <= payload.count else { return }
        let flags = payload[headerAfterTrack + 2]
        let lacing = (flags >> 1) & 0x03
        var cursor = headerAfterTrack + 3

        let packets: [Data]
        switch lacing {
        case 0:
            packets = cursor < payload.count ? [payload.subdata(in: cursor..<payload.count)] : []
        case 1:
            guard cursor < payload.count else { return }
            let frameCount = Int(payload[cursor]) + 1
            cursor += 1
            var sizes: [Int] = []
            sizes.reserveCapacity(frameCount)
            for _ in 0..<(frameCount - 1) {
                var sum = 0
                while cursor < payload.count {
                    let byte = Int(payload[cursor])
                    cursor += 1
                    sum += byte
                    if byte < 255 { break }
                }
                sizes.append(sum)
            }
            var sliced: [Data] = []
            for size in sizes {
                let next = min(payload.count, cursor + size)
                if cursor < next { sliced.append(payload.subdata(in: cursor..<next)) }
                cursor = next
            }
            if cursor < payload.count { sliced.append(payload.subdata(in: cursor..<payload.count)) }
            packets = sliced
        case 2:
            guard cursor < payload.count else { return }
            let frameCount = Int(payload[cursor]) + 1
            cursor += 1
            let remaining = max(0, payload.count - cursor)
            guard frameCount > 0, remaining > 0 else { return }
            let frameSize = remaining / frameCount
            var sliced: [Data] = []
            for i in 0..<frameCount {
                let start = cursor + i * frameSize
                let end = (i == frameCount - 1) ? payload.count : (start + frameSize)
                if start < end { sliced.append(payload.subdata(in: start..<end)) }
            }
            packets = sliced
        case 3:
            guard cursor < payload.count else { return }
            let frameCount = Int(payload[cursor]) + 1
            cursor += 1
            guard let first = readVINT(in: payload, at: cursor, keepMarker: false) else { return }
            cursor = first.next
            var sizes = [Int(first.value)]
            var prev = Int64(first.value)
            for _ in 1..<(frameCount - 1) {
                guard let delta = readSignedVINT(in: payload, at: cursor) else { return }
                cursor = delta.next
                prev += delta.value
                sizes.append(max(0, Int(prev)))
            }
            var sliced: [Data] = []
            for size in sizes {
                let next = min(payload.count, cursor + size)
                if cursor < next { sliced.append(payload.subdata(in: cursor..<next)) }
                cursor = next
            }
            if cursor < payload.count { sliced.append(payload.subdata(in: cursor..<payload.count)) }
            packets = sliced
        default:
            packets = []
        }

        guard !packets.isEmpty else { return }
        for (idx, packet) in packets.enumerated() where !packet.isEmpty {
            let inferred = opusPacketSampleCount(packet)
            let sampleCount: UInt32
            if let blockDurationTicks, packets.count == 1, blockDurationTicks > 0, idx == 0 {
                sampleCount = blockDurationTicks
            } else {
                sampleCount = inferred
            }
            out.append(OpusFrame(data: packet, sampleCount: sampleCount))
        }
    }

    /// Per RFC 6716 §3.1: reads exact 48 kHz PCM duration from an Opus packet's TOC byte.
    static func opusPacketSampleCount(_ packet: Data) -> UInt32 {
        guard let toc = packet.first else { return 960 }
        let config = Int(toc >> 3)
        let frameSamples: Int
        if config < 12 {
            switch config % 4 {
            case 0: frameSamples = 480
            case 1: frameSamples = 960
            case 2: frameSamples = 1920
            default: frameSamples = 2880
            }
        } else if config < 16 {
            frameSamples = (config % 2 == 0) ? 480 : 960
        } else {
            switch config % 4 {
            case 0: frameSamples = 120
            case 1: frameSamples = 240
            case 2: frameSamples = 480
            default: frameSamples = 960
            }
        }
        let code = toc & 0x03
        let frameCount: Int
        switch code {
        case 0: frameCount = 1
        case 1, 2: frameCount = 2
        default:
            frameCount = packet.count >= 2 ? max(1, Int(packet[1] & 0x3F)) : 1
        }
        return UInt32(frameCount * frameSamples)
    }

    // MARK: - Low-level EBML Primitives

    private static func readElementHeader(
        in data: Data,
        at offset: Int
    ) -> (id: UInt32, size: Int64, unknownSize: Bool, dataStart: Int)? {
        guard let idVint = readVINT(in: data, at: offset, keepMarker: true), idVint.length <= 4,
              let sizeVint = readVINT(in: data, at: idVint.next, keepMarker: false) else {
            return nil
        }
        let unknownMask = (UInt64(1) << (7 * sizeVint.length)) - 1
        let isUnknown = sizeVint.value == unknownMask
        return (UInt32(truncatingIfNeeded: idVint.value), Int64(sizeVint.value), isUnknown, sizeVint.next)
    }

    private static func readVINT(
        in data: Data,
        at offset: Int,
        keepMarker: Bool
    ) -> (value: UInt64, length: Int, next: Int)? {
        guard offset >= 0, offset < data.count else { return nil }
        let first = data[offset]
        guard first != 0 else { return nil }
        let length = first.leadingZeroBitCount + 1
        guard length <= 8, offset + length <= data.count else { return nil }
        let mask: UInt8 = keepMarker ? 0xFF : UInt8(0xFF >> length)
        var value = UInt64(first & mask)
        for i in 1..<length {
            value = (value << 8) | UInt64(data[offset + i])
        }
        return (value, length, offset + length)
    }

    private static func readSignedVINT(in data: Data, at offset: Int) -> (value: Int64, next: Int)? {
        guard let unsigned = readVINT(in: data, at: offset, keepMarker: false) else { return nil }
        let bias = Int64((UInt64(1) << (7 * unsigned.length - 1)) - 1)
        return (Int64(unsigned.value) - bias, unsigned.next)
    }

    private static func readUnsignedInt(in data: Data) -> UInt64 {
        var result: UInt64 = 0
        for byte in data.prefix(8) {
            result = (result << 8) | UInt64(byte)
        }
        return result
    }

    private static func readFloat(in data: Data) -> Double? {
        if data.count == 4 {
            let bits = UInt32(data[0]) << 24 | UInt32(data[1]) << 16 | UInt32(data[2]) << 8 | UInt32(data[3])
            return Double(Float32(bitPattern: bits))
        }
        if data.count == 8 {
            let bits = readUnsignedInt(in: data)
            return Float64(bitPattern: bits)
        }
        return nil
    }
}

// MARK: - Fragmented MP4 Muxer

struct OpusFMP4Plan: Sendable {
    struct Slot: Sendable {
        var sequenceNumber: UInt32
        var webmRange: Range<Int64>
        var mp4Offset: Int64
        var mp4Length: Int64
        var tfdtTicks: UInt64
        var durationTicks: UInt32
    }

    var header: Data
    var slots: [Slot]
    var totalLength: Int64
    var durationSeconds: TimeInterval
    var opusTrackNumber: UInt64
    var timestampScaleNs: UInt64

    func slotIndex(containing mp4Offset: Int64) -> Int? {
        var low = 0
        var high = slots.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let slot = slots[mid]
            if mp4Offset < slot.mp4Offset {
                high = mid - 1
            } else if mp4Offset >= slot.mp4Offset + slot.mp4Length {
                low = mid + 1
            } else {
                return mid
            }
        }
        return nil
    }
}

enum OpusFMP4Muxer {
    private static let mp4Timescale: UInt32 = 48_000

    static func buildPlan(metadata: WebMParser.Metadata, totalWebMLength: Int64) throws -> OpusFMP4Plan {
        let cues = metadata.cues
        let scaleFactor = Double(metadata.timestampScaleNs) / 1_000_000_000.0
        let totalTicksRaw = (metadata.durationSeconds * Double(mp4Timescale)).rounded()
        let totalTicks = UInt64(max(960.0, totalTicksRaw))

        let cueTicks: [UInt64] = cues.map { cue in
            let secs = Double(cue.timeTicks) * scaleFactor
            let raw = (secs * Double(mp4Timescale)).rounded()
            let snapped = (raw / 960.0).rounded() * 960.0
            let chosen = abs(raw - snapped) <= 96.0 ? snapped : raw
            return UInt64(max(0.0, chosen))
        }

        var draftSlots: [(webmRange: Range<Int64>, tfdt: UInt64, durTicks: UInt32, length: Int64)] = []
        draftSlots.reserveCapacity(cues.count)
        for index in cues.indices {
            let webmStart = cues[index].clusterFileOffset
            let webmEnd = (index + 1 < cues.count) ? cues[index + 1].clusterFileOffset : totalWebMLength
            guard webmEnd > webmStart else {
                throw AudioCacheError.badResponse("Invalid WebM cluster byte range in Cues")
            }
            let tfdt = cueTicks[index]
            let nextTicks: UInt64 = (index + 1 < cues.count)
                ? max(tfdt + 960, cueTicks[index + 1])
                : max(tfdt + 960, totalTicks)
            let durTicks = UInt32(clamping: nextTicks - tfdt)
            let clusterMs = max(20.0, Double(durTicks) / 48.0)
            let estMaxFrames = max(64, Int64(ceil(clusterMs / 10.0)) + 32)
            let rawLen = webmEnd - webmStart
            let slotLength = rawLen + 1024 + estMaxFrames * 8
            draftSlots.append((webmStart..<webmEnd, tfdt, durTicks, slotLength))
        }

        let dOps = buildDOpsBox(metadata: metadata)
        let presentationTicks = UInt32(clamping: max(Int64(960), Int64(totalTicks) - Int64(metadata.preSkip)))
        let initSegment = buildInitSegment(
            channels: UInt16(metadata.channels),
            dOps: dOps,
            preSkip: metadata.preSkip,
            presentationTicks: presentationTicks
        )
        let sidx = buildSidxBox(entries: draftSlots.map { (UInt32($0.length), $0.durTicks) })
        let header = initSegment + sidx

        var cursor = Int64(header.count)
        var slots: [OpusFMP4Plan.Slot] = []
        slots.reserveCapacity(draftSlots.count)
        for (idx, draft) in draftSlots.enumerated() {
            slots.append(OpusFMP4Plan.Slot(
                sequenceNumber: UInt32(idx + 1),
                webmRange: draft.webmRange,
                mp4Offset: cursor,
                mp4Length: draft.length,
                tfdtTicks: draft.tfdt,
                durationTicks: draft.durTicks
            ))
            cursor += draft.length
        }

        return OpusFMP4Plan(
            header: header,
            slots: slots,
            totalLength: cursor,
            durationSeconds: Double(presentationTicks) / Double(mp4Timescale),
            opusTrackNumber: metadata.opusTrackNumber,
            timestampScaleNs: metadata.timestampScaleNs
        )
    }

    static func buildFragment(slot: OpusFMP4Plan.Slot, frames: [WebMParser.OpusFrame]) throws -> Data {
        var mdatPayload = Data()
        let totalPayloadBytes = frames.reduce(0) { $0 + $1.data.count }
        mdatPayload.reserveCapacity(totalPayloadBytes)
        for frame in frames {
            mdatPayload.append(frame.data)
        }

        let firstDuration = frames[0].sampleCount
        let uniformDuration = frames.allSatisfy { $0.sampleCount == firstDuration }

        let mfhd = fullBox("mfhd", version: 0, flags: 0, payload: be32(slot.sequenceNumber))
        let tfhdPayload = uniformDuration
            ? (be32(1) + be32(firstDuration))
            : be32(1)
        let tfhdFlags: UInt32 = uniformDuration ? 0x020008 : 0x020000
        let tfhd = fullBox("tfhd", version: 0, flags: tfhdFlags, payload: tfhdPayload)
        let tfdt = fullBox("tfdt", version: 1, flags: 0, payload: be64(slot.tfdtTicks))

        var trunEntries = Data()
        trunEntries.reserveCapacity(frames.count * (uniformDuration ? 4 : 8))
        for frame in frames {
            if !uniformDuration {
                trunEntries.append(be32(frame.sampleCount))
            }
            trunEntries.append(be32(UInt32(frame.data.count)))
        }

        let trunFlags: UInt32 = uniformDuration ? 0x000201 : 0x000301
        let trunHeaderPlaceholder = fullBox("trun", version: 0, flags: trunFlags, payload: be32(UInt32(frames.count)) + be32(0) + trunEntries)
        let moofSize = box("moof", payload: mfhd + box("traf", payload: tfhd + tfdt + trunHeaderPlaceholder)).count
        let dataOffset = UInt32(moofSize + 8)
        let trun = fullBox("trun", version: 0, flags: trunFlags, payload: be32(UInt32(frames.count)) + be32(dataOffset) + trunEntries)
        let moof = box("moof", payload: mfhd + box("traf", payload: tfhd + tfdt + trun))

        let rawMdatCount = 8 + mdatPayload.count
        let remainder = Int(slot.mp4Length) - moof.count - rawMdatCount
        guard remainder >= 0 else {
            throw AudioCacheError.badResponse("Remuxed fragment \(slot.sequenceNumber) exceeded fixed slot (\(moof.count + rawMdatCount) > \(slot.mp4Length))")
        }

        var fragment = Data()
        fragment.reserveCapacity(Int(slot.mp4Length))
        fragment.append(moof)
        if remainder > 0 && remainder < 8 {
            // An ISO free box needs at least 8 bytes; absorb 1-7 tail bytes inside mdat (outside trun sample spans).
            fragment.append(box("mdat", payload: mdatPayload + Data(count: remainder)))
        } else {
            fragment.append(box("mdat", payload: mdatPayload))
            if remainder >= 8 {
                fragment.append(box("free", payload: Data(count: remainder - 8)))
            }
        }
        return fragment
    }

    // MARK: - Init & Box Builders

    private static func buildDOpsBox(metadata: WebMParser.Metadata) -> Data {
        var payload = Data()
        payload.append(0) // dOps Version 0 per ISO BMFF Opus spec
        payload.append(metadata.channels)
        payload.append(be16(metadata.preSkip))
        payload.append(be32(metadata.inputSampleRate))
        payload.append(be16(UInt16(bitPattern: metadata.outputGain)))
        payload.append(metadata.channelMappingFamily)
        payload.append(metadata.mappingTable)
        return box("dOps", payload: payload)
    }

    private static func buildInitSegment(channels: UInt16, dOps: Data, preSkip: UInt16, presentationTicks: UInt32) -> Data {
        let ftyp = box("ftyp", payload: Data("iso5".utf8) + be32(0x00000200) + Data("iso6mp41".utf8))

        var opusEntryPayload = Data(count: 6)
        opusEntryPayload.append(be16(1))
        opusEntryPayload.append(Data(count: 8))
        opusEntryPayload.append(be16(channels))
        opusEntryPayload.append(be16(16))
        opusEntryPayload.append(Data(count: 4))
        opusEntryPayload.append(be32(mp4Timescale << 16))
        opusEntryPayload.append(dOps)
        let opusEntry = box("Opus", payload: opusEntryPayload)

        let stsd = fullBox("stsd", version: 0, flags: 0, payload: be32(1) + opusEntry)
        let stts = fullBox("stts", version: 0, flags: 0, payload: be32(0))
        let stsc = fullBox("stsc", version: 0, flags: 0, payload: be32(0))
        let stsz = fullBox("stsz", version: 0, flags: 0, payload: be32(0) + be32(0))
        let stco = fullBox("stco", version: 0, flags: 0, payload: be32(0))
        let stbl = box("stbl", payload: stsd + stts + stsc + stsz + stco)

        let urlBox = fullBox("url ", version: 0, flags: 1, payload: Data())
        let dinf = box("dinf", payload: fullBox("dref", version: 0, flags: 0, payload: be32(1) + urlBox))
        let minf = box("minf", payload: fullBox("smhd", version: 0, flags: 0, payload: Data(count: 4)) + dinf + stbl)

        var hdlrPayload = Data(count: 4)
        hdlrPayload.append(Data("soun".utf8))
        hdlrPayload.append(Data(count: 12))
        hdlrPayload.append(Data("SoundHandler\0".utf8))
        let hdlr = fullBox("hdlr", version: 0, flags: 0, payload: hdlrPayload)

        var mdhdPayload = Data(count: 8)
        mdhdPayload.append(be32(mp4Timescale))
        mdhdPayload.append(be32(0))
        mdhdPayload.append(be16(0x55C4))
        mdhdPayload.append(be16(0))
        let mdhd = fullBox("mdhd", version: 0, flags: 0, payload: mdhdPayload)
        let mdia = box("mdia", payload: mdhd + hdlr + minf)

        var identityMatrix = be32(0x00010000)
        identityMatrix.append(Data(count: 12))
        identityMatrix.append(be32(0x00010000))
        identityMatrix.append(Data(count: 12))
        identityMatrix.append(be32(0x40000000))

        var tkhdPayload = Data(count: 8) // creation/modification time
        tkhdPayload.append(be32(1)) // track_ID
        tkhdPayload.append(Data(count: 16)) // reserved, duration, reserved(8)
        tkhdPayload.append(be16(0)) // layer
        tkhdPayload.append(be16(0)) // alternate_group
        tkhdPayload.append(be16(0x0100)) // volume
        tkhdPayload.append(be16(0)) // reserved
        tkhdPayload.append(identityMatrix)
        tkhdPayload.append(Data(count: 8)) // width, height
        let tkhd = fullBox("tkhd", version: 0, flags: 7, payload: tkhdPayload)

        var elstPayload = be32(1)
        elstPayload.append(be32(presentationTicks))
        elstPayload.append(be32(UInt32(preSkip)))
        elstPayload.append(be16(1))
        elstPayload.append(be16(0))
        let elst = fullBox("elst", version: 0, flags: 0, payload: elstPayload)
        let edts = box("edts", payload: elst)
        let trak = box("trak", payload: tkhd + edts + mdia)

        var mvhdPayload = Data(count: 8) // creation/modification time
        mvhdPayload.append(be32(mp4Timescale))
        mvhdPayload.append(be32(0)) // duration
        mvhdPayload.append(be32(0x00010000)) // rate
        mvhdPayload.append(be16(0x0100)) // volume
        mvhdPayload.append(Data(count: 10)) // reserved
        mvhdPayload.append(identityMatrix)
        mvhdPayload.append(Data(count: 24)) // pre_defined
        mvhdPayload.append(be32(2)) // next_track_ID
        let mvhd = fullBox("mvhd", version: 0, flags: 0, payload: mvhdPayload)

        let mehd = fullBox("mehd", version: 0, flags: 0, payload: be32(presentationTicks))
        var trexPayload = be32(1)
        trexPayload.append(be32(1))
        trexPayload.append(be32(960))
        trexPayload.append(Data(count: 8))
        let trex = fullBox("trex", version: 0, flags: 0, payload: trexPayload)
        let mvex = box("mvex", payload: mehd + trex)
        let moov = box("moov", payload: mvhd + trak + mvex)

        return ftyp + moov
    }

    private static func buildSidxBox(entries: [(size: UInt32, durationTicks: UInt32)]) -> Data {
        var payload = be32(1) + be32(mp4Timescale) + be32(0) + be32(0) + be16(0) + be16(UInt16(entries.count))
        payload.reserveCapacity(payload.count + entries.count * 12)
        for entry in entries {
            payload.append(be32(entry.size & 0x7FFF_FFFF))
            payload.append(be32(entry.durationTicks))
            payload.append(be32(0x9000_0000)) // starts_with_SAP = 1, SAP_type = 1
        }
        return fullBox("sidx", version: 0, flags: 0, payload: payload)
    }

    private static func box(_ type: String, payload: Data) -> Data {
        var out = Data()
        out.reserveCapacity(8 + payload.count)
        out.append(be32(UInt32(8 + payload.count)))
        out.append(contentsOf: type.utf8.prefix(4))
        out.append(payload)
        return out
    }

    private static func fullBox(_ type: String, version: UInt8, flags: UInt32, payload: Data) -> Data {
        let vf = (UInt32(version) << 24) | (flags & 0x00FF_FFFF)
        return box(type, payload: be32(vf) + payload)
    }

    private static func be16(_ value: UInt16) -> Data {
        var v = value.bigEndian
        return Data(bytes: &v, count: 2)
    }

    private static func be32(_ value: UInt32) -> Data {
        var v = value.bigEndian
        return Data(bytes: &v, count: 4)
    }

    private static func be64(_ value: UInt64) -> Data {
        var v = value.bigEndian
        return Data(bytes: &v, count: 8)
    }
}
