// Fetches and ranks signatures from the artist-signature server selected by the listener.

import BitChordCore
import Foundation

public actor ArtistSignatures {
    public static let shared = ArtistSignatures()

    private let session: URLSession
    private let cache = NSCache<NSString, SignatureInk>()
    private var generation = 0

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        session = URLSession(configuration: config)
        cache.countLimit = 64
        cache.totalCostLimit = 32 * 1024 * 1024
    }

    public func clear() {
        generation += 1
        cache.removeAllObjects()
    }

    /// The editor stores a base address only. Credentials and query strings don't belong in settings.
    public nonisolated static func baseURL(_ input: String) -> URL? {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while raw.last == "/" { raw.removeLast() }
        guard raw.count <= 500, let url = webURL(raw), url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    private nonisolated static func webURL(_ input: String) -> URL? {
        guard let url = URL(string: input, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    public func checkHealth(_ base: URL) async -> Bool {
        do {
            let (_, response) = try await (AddonProxyStore.network.session(for: nil) ?? session).bytes(from: base.appending(path: "v1/health"))
            return (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
        } catch {
            if !Task.isCancelled { DebugLog.w("ArtistSignatures", "Health check failed (\((error as NSError).code))") }
            return false
        }
    }

    /// Retry temporary failures while this artist is visible. An ambiguous or empty response is final.
    public func signature(for artist: String, base: URL) async -> SignatureInk? {
        let name = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let url = CanvasURL.make(base.appending(path: "v1/signatures").absoluteString,
                                                     [("artist", name)]) else { return nil }
        let key = url.absoluteString as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let revision = generation
        for delay in [0, 5, 15, 30] {
            do {
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                try Task.checkCancellation()
                guard generation == revision else { return nil }
                let body = try await fetch(url, limit: 1024 * 1024)
                guard let best = Self.best(in: body), generation == revision else { return nil }
                let data = try await fetch(best.url, limit: 8 * 1024 * 1024)
                try Task.checkCancellation()
                guard let ink = await SignatureInk.decode(data, svg: best.format == "svg"),
                      generation == revision, !Task.isCancelled else { return nil }
                cache.setObject(ink, forKey: key, cost: ink.image.bytesPerRow * ink.image.height)
                return ink
            } catch {
                guard !Task.isCancelled, generation == revision else { return nil }
                DebugLog.d("ArtistSignatures", "Signature request failed (\((error as NSError).code))")
                guard let failure = error as? URLError,
                      [.timedOut, .networkConnectionLost, .cannotConnectToHost, .resourceUnavailable]
                        .contains(failure.code) else { return nil }
            }
        }
        return nil
    }

    private func fetch(_ url: URL, limit: Int) async throws -> Data {
        do {
            let (bytes, response) = try await (AddonProxyStore.network.session(for: nil) ?? session).bytes(from: url)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            switch http.statusCode {
            case 200..<300: break
            case 408, 429, 500...599: throw URLError(.resourceUnavailable)
            default: throw URLError(.badServerResponse)
            }
            guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            return data
        } catch {
            if !Task.isCancelled { DebugLog.d("ArtistSignatures", "Could not load signature data") }
            throw error
        }
    }

    private struct Candidate {
        let url: URL
        let format: String
        let score: Int
        let area: Double
    }

    /// Match Android's license, format, verification, shape and resolution priorities.
    private static func best(in data: Data) -> Candidate? {
        guard let rows = CanvasJSON.parse(CanvasHTTP.decode(data))?.object?["signatures"]?.array else { return nil }
        return rows.compactMap { row -> Candidate? in
            guard let item = row.object else { return nil }
            let asset = item["asset"]?.object
            let paths = [asset?["url"], item["asset"], item["url"], item["original_url"], item["originalUrl"]]
            guard let url = paths.lazy.compactMap({ $0?.string.flatMap(webURL) }).first else { return nil }
            let format = [asset?["format"]?.string, item["format"]?.string, url.pathExtension]
                .compactMap { $0 }.first { !$0.isEmpty }?.lowercased() ?? ""
            func dimension(_ key: String) -> Double {
                [item[key], asset?[key]].compactMap { $0?.double ?? $0?.string.flatMap(Double.init) }
                    .first { $0.isFinite && $0 > 0 } ?? 0
            }
            let width = dimension("width"), height = dimension("height")
            let status = item["license"]?.object?["status"]?.string?.lowercased() ?? ""
            let license = ["known": 2, "requires_review": 1][status] ?? 0
            let type = ["svg": 2, "png": 1][format] ?? 0
            let verification = item["verification"]?.string?.lowercased() ?? ""
            let trust = ["artist_verified": 3, "verified": 2, "unverified": 1][verification] ?? 0
            let aspect = width > 0 && height > 0 ? width / height : 2.5
            let score = license * 1000 + type * 100 + trust * 10 + (aspect >= 1.4 ? 1 : 0)
            return Candidate(url: url, format: format, score: score, area: width * height)
        }.max { ($0.score, $0.area) < ($1.score, $1.area) }
    }
}
