import BitChordCore
import Foundation

/// Reads from a URL before trusting it. Port of `StreamResolver.probe`.
///
/// This is the whole difference between a track that fails and a track that fails *visibly and
/// instantly*. A URL that 403s is indistinguishable from a good one until something reads from
/// it; handed to AVPlayer, the failure surfaces as a track that spins and never starts.
///
/// The range has to be as large as the real fetch will ask for, not a token one: a URL minted
/// for a session Google has reservations about serves small ranges to anybody and then refuses
/// the multi-megabyte ranges listening is made of. It starts past the first megabyte when the
/// file is that long, because some clients' URLs serve the opening and 403 everything after —
/// measured today for ANDROID_VR, whose URLs stop at about a minute of audio. Sixteen kilobytes
/// of the answer still have to actually arrive, so a response that stalls after its headers is
/// a failure too. The headers are the ones the media fetch will really use.
struct StreamURLProbe: Sendable {
    enum Verdict: Equatable, Sendable {
        /// Served media bytes; safe to play and to cache.
        case ok
        /// Answered, but refused this request — the client is the problem.
        case refused
        /// Never got an answer worth interpreting; blame nothing in particular.
        case unreachable
    }

    /// Preserve the distinction between denied access, stale URLs and transport errors.
    struct Check: Equatable, Sendable {
        let verdict: Verdict
        var statusCode: Int?
        static let unreachable = Check(verdict: .unreachable)
    }

    let session: URLSession
    /// Short, because waiting out a long timeout is indistinguishable from the stall being tested for.
    var timeout: TimeInterval = 6

    /// Where googlevideo stops authorising some clients' URLs (InnerTubeX: "CDN 403 after 1 MiB").
    static let authBoundaryBytes: Int64 = 1024 * 1024
    /// How much of the answer must actually arrive, to catch a stalled body.
    static let readBytes: Int64 = 16 * 1024
    static let refusalCodes: Set<Int> = [403, 404, 410]

    /// The byte range the probe asks for: past the auth boundary when the file is long enough,
    /// and as wide as one real range request for this client.
    static func probeRange(for url: URL) -> ClosedRange<Int64> {
        let length = url.streamQueryValue("clen").flatMap { Int64($0) }
        let start: Int64 = (length.map { $0 > authBoundaryBytes + readBytes } ?? false) ? authBoundaryBytes : 0
        let chunk = StreamPlayerClient.rangeBytes(for: url)
        let (sum, overflow) = start.addingReportingOverflow(chunk)
        let limit = overflow ? Int64.max : sum
        let end = min(limit, length ?? Int64.max) - 1
        return start...max(start, end)
    }

    func probe(_ url: URL, headers: [String: String], videoId: String? = nil) async -> Verdict {
        await check(url, headers: headers, videoId: videoId).verdict
    }

    func check(_ url: URL, headers: [String: String], videoId: String?) async -> Check {
        let range = Self.probeRange(for: url)
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = timeout
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        let session = self.session
        let timeout = self.timeout

        return await withTaskGroup(of: Check?.self) { group in
            group.addTask { await Self.read(request, session: session, videoId: videoId) }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                } catch {
                    // The media request finished before the deadline.
                    return nil
                }
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            guard let verdict = first else {
                streamLog.warning("probe timed out after \(timeout, privacy: .public)s")
                TrackLog.w(StreamResolver.logCategory, "probe unreachable: timed out after \(timeout)s", about: videoId)
                return .unreachable
            }
            return verdict
        }
    }

    private static func read(_ request: URLRequest, session: URLSession, videoId: String?) async -> Check {
        // Enough to tell why a URL failed. The signed URL and its headers stay out of the shareable log.
        let itag = request.url?.streamQueryValue("itag") ?? "?"
        let client = request.url?.streamQueryValue("c") ?? "?"
        let address = request.url?.streamQueryValue("ip").map { $0.contains(":") ? "v6" : "v4" } ?? "?"
        func report(_ what: String) {
            TrackLog.w("Streams", "Audio check itag \(itag): \(what) client=\(client) ip=\(address)", about: videoId)
        }
        do {
            let (bytes, response) = try await session.musicSession().bytes(for: request)
            // Stop the multi-megabyte transfer once the sample has answered the check.
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { return .unreachable }
            let code = http.statusCode
            let type = http.mimeType?.lowercased() ?? "unknown"
            guard (200...299).contains(code), type.hasPrefix("audio/") else {
                report("HTTP \(code), \(type)")
                if refusalCodes.contains(code) || code == 416 || (200...299).contains(code) {
                    return Check(verdict: .refused, statusCode: code)
                }
                return .unreachable
            }
            // Headers can arrive long before a body that never does. Insisting on the bytes is
            // the point: a trickle that yields its first byte and stalls is a failure too.
            var received: Int64 = 0
            for try await _ in bytes {
                received += 1
                if received >= readBytes { return Check(verdict: .ok, statusCode: code) }
            }
            report("HTTP \(code), stopped after \(received) bytes")
            return .unreachable
        } catch {
            // Cancelled by `probe` when its timeout wins, which it logs itself.
            if !(error is CancellationError), !Task.isCancelled {
                streamLog.warning("probe failed: \(error.localizedDescription, privacy: .public)")
                report(error.localizedDescription)
            }
            return .unreachable
        }
    }
}
