// Reads only attributed Spicy Lyrics results from the BetterLyrics provider stream.
import BitChordCore
import Foundation

public struct SpicyLyricsCredit: Decodable, Hashable, Sendable {
    public struct Contributor: Decodable, Hashable, Sendable {
        public let username: String
        public let url: URL

        fileprivate var valid: Bool {
            !username.kIsBlank && url.scheme == "https" && url.host != nil && url.user == nil && url.password == nil
        }
    }

    public let uploader: Contributor
    public let maker: Contributor?
}

public struct SpicyLyricsProvider: LyricsProvider {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? BetterLyricsService.session
    }

    public func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        guard request.videoId.count == 11,
              request.videoId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              request.durationMs > 0, !request.title.kIsBlank,
              let url = BetterLyricsService.baseURL?.appending(path: "v2/lyrics"),
              let token = await BetterLyricsConnection.shared.token else { return nil }
        var form = [("token", token), ("videoId", request.videoId), ("song", request.title),
                    ("artist", request.artist), ("duration", String(Double(request.durationMs) / 1_000))]
        if let album = request.album, !album.kIsBlank { form.append(("album", album)) }
        if let isrc = request.isrc, !isrc.kIsBlank { form.append(("isrc", isrc)) }
        var post = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        post.httpMethod = "POST"
        post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        post.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        post.httpBody = Data(LyricsURL.formEncoded(form).utf8)
        do {
            let sent = post
            return try await withLyricsDeadline(LyricsHTTP.standardDeadline) {
                let (bytes, response) = try await session.musicSession().bytes(for: sent)
                defer { bytes.task.cancel() }
                guard let http = response as? HTTPURLResponse else { return nil }
                guard http.statusCode == 200 else {
                    let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                    var reason: String?
                    if http.statusCode == 403 {
                        // BetterLyrics also returns 403 for a temporarily limited session.
                        struct Failure: Decodable { let reason: String }
                        var data = Data()
                        for try await byte in bytes.prefix(4096) { data.append(byte) }
                        reason = (try? JSONDecoder().decode(Failure.self, from: data))?.reason
                    }
                    await BetterLyricsConnection.shared.rejected(token, status: http.statusCode, reason: reason, retryIn: retry)
                    throw LyricsHTTPError.status(http.statusCode)
                }

                DebugLog.d("BetterLyrics", "Verified provider stream opened")
                // BetterLyrics emits one JSON data line per event. An unrelated provider's
                // error or success must never end the search or be credited as Spicy Lyrics.
                var event = ""
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    if line.hasPrefix("event:") {
                        event = String(line.dropFirst(6)).kTrimmed
                        if event == "done" {
                            DebugLog.d("BetterLyrics", "Stream completed without an attributed Spicy Lyrics match")
                            return nil
                        }
                    } else if event == "provider", line.hasPrefix("data:"),
                              let answer = Self.answer(from: Data(line.dropFirst(5).utf8)) {
                        guard await BetterLyricsConnection.shared.token == token else { return nil }
                        DebugLog.d("BetterLyrics", "Received attributed Spicy Lyrics timing")
                        return answer
                    }
                }
                return nil
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            DebugLog.w("BetterLyrics", "Spicy Lyrics lookup unavailable")
            return nil
        }
    }

    private struct Event: Decodable {
        struct Result: Decodable {
            let lyrics: String
            let attribution: SpicyLyricsCredit
            let fetchedAt: TimeInterval?
        }
        let provider: String
        let results: Result
    }

    private static func answer(from data: Data) -> LyricsProviderAnswer? {
        guard let event = try? JSONDecoder().decode(Event.self, from: data), event.provider == "spicy" else { return nil }
        let result = event.results
        let credit = result.attribution
        guard credit.uploader.valid, credit.maker?.valid != false else { return nil }
        if let fetched = result.fetchedAt, Date().timeIntervalSince1970 - fetched >= 30 * 86_400 { return nil }
        let lines = TTMLLyrics.parse(result.lyrics)
        guard lines.contains(where: { !$0.text.kIsBlank }) else { return nil }
        return LyricsProviderAnswer(lines: lines, spicyCredit: credit)
    }
}
