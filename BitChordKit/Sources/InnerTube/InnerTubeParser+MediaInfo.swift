// Parses track metadata, engagement stats, and music credits from YouTube next/webNext responses.
import BitChordCore
import Foundation

extension InnerTubeParser {
    /// Extracts merged song info, engagement counts, and structured credits for `videoId`.
    public static func parseMediaDetails(
        videoId: String,
        webNext: InnerTubeJSON?,
        musicNext: InnerTubeJSON?
    ) -> MediaDetails {
        var details = MediaDetails(videoId: videoId)

        if let webNext {
            parseWebWatchInfo(from: webNext, into: &details)
        }
        if let musicNext {
            parseMusicQueueFallback(from: musicNext, videoId: videoId, into: &details)
        }
        return details
    }

    private static func parseWebWatchInfo(from root: InnerTubeJSON, into details: inout MediaDetails) {
        let primary = collectRenderers(root, "videoPrimaryInfoRenderer").first
        let secondary = collectRenderers(root, "videoSecondaryInfoRenderer").first

        if let title = textValue(primary?["title"]) {
            details.title = title
        }

        let viewRenderer = primary.o("viewCount").o("videoViewCountRenderer")
        let rawViews = textValue(viewRenderer?["viewCount"])
            ?? textValue(viewRenderer?["shortViewCount"])
            ?? textValue(primary.o("viewCount").o("simpleViewCountRenderer")?["simpleText"])
        if let rawViews {
            details.viewCount = rawViews
        }

        if let date = textValue(primary?["dateText"]) ?? textValue(primary?["relativeDateText"]) {
            details.publishDate = date
            details.year = Patterns.year.firstMatch(in: date)
        }

        details.likeCount = parseLikeCount(from: primary)

        let owner = secondary.o("owner").o("videoOwnerRenderer")
        if let ownerTitle = textValue(owner?["title"]) {
            let cleanedOwner = ownerTitle.replacingOccurrences(of: " - Topic", with: "").trimmedText
            if !cleanedOwner.isEmpty {
                details.artist = cleanedOwner
            }
        }
        if let subs = textValue(owner?["subscriberCountText"]) {
            details.subscriberCount = subs
        }

        let rawDescription = secondary.o("attributedDescription").s("content")?.trimmedText
            ?? textValue(secondary?["description"])
        if let rawDescription, !rawDescription.isBlankText {
            details.description = rawDescription
            parseDescriptionMetadata(rawDescription, into: &details)
        }

        parseMetadataRows(from: secondary, into: &details)
    }

    private static func parseLikeCount(from primary: InnerTubeJSON?) -> String? {
        guard let primary else { return nil }
        for likeModel in objectsNamed(primary, "likeButtonViewModel") {
            let buttonModel = likeModel
                .o("toggleButtonViewModel")
                .o("toggleButtonViewModel")
                .o("defaultButtonViewModel")
                .o("buttonViewModel")
            if let title = buttonModel.s("title")?.trimmedText, containsDigit(title) {
                return title
            }
        }
        for toggle in collectRenderers(primary, "toggleButtonRenderer") {
            if toggle.o("defaultIcon").s("iconType") == "LIKE",
               let text = textValue(toggle["defaultText"]),
               containsDigit(text) {
                return text
            }
        }
        return nil
    }

    private static func parseDescriptionMetadata(_ text: String, into details: inout MediaDetails) {
        let lines = text
            .components(separatedBy: CharacterSet.newlines)
            .map(\.trimmedText)
            .filter { !$0.isEmpty }

        var roleOrder: [String] = []
        var groupedCredits: [String: [String]] = [:]

        for line in lines {
            if line.hasPrefix("Provided to YouTube by ") {
                let provider = line.removingPrefix("Provided to YouTube by ").trimmedText
                if !provider.isEmpty { details.provider = provider }
                continue
            }
            if line.hasPrefix("Released on:") {
                let date = line.removingPrefix("Released on:").trimmedText
                if !date.isEmpty {
                    details.publishDate = date
                    details.year = Patterns.year.firstMatch(in: date) ?? details.year
                }
                continue
            }
            if line.hasPrefix("℗ ") || line.hasPrefix("© ") {
                details.copyright = details.copyright ?? line
                continue
            }
            if let colon = line.firstIndex(of: ":") {
                let rawRole = String(line[..<colon]).trimmedText
                let rawValue = String(line[line.index(after: colon)...]).trimmedText
                if !rawValue.isEmpty, isCreditRole(rawRole) {
                    let role = normalizedCreditRole(rawRole)
                    if groupedCredits[role] == nil { roleOrder.append(role) }
                    if groupedCredits[role]?.contains(rawValue) != true {
                        groupedCredits[role, default: []].append(rawValue)
                    }
                }
            }
        }

        // Standard YouTube Music auto-generated descriptions place Title · Artist then Album right below Provider.
        if text.contains("Auto-generated by YouTube."),
           let titleDotIdx = lines.firstIndex(where: { $0.contains(" · ") }),
           titleDotIdx + 1 < lines.count {
            let candidateAlbum = lines[titleDotIdx + 1]
            if !candidateAlbum.hasPrefix("℗ "),
               !candidateAlbum.hasPrefix("© "),
               !candidateAlbum.hasPrefix("Released on:"),
               !candidateAlbum.contains("Auto-generated by YouTube.") {
                details.album = details.album ?? candidateAlbum
            }
        }

        for role in roleOrder {
            if let values = groupedCredits[role], !values.isEmpty {
                details.credits.append(MediaCredit(role: role, value: values.joined(separator: ", ")))
            }
        }
    }

    private static func parseMetadataRows(from secondary: InnerTubeJSON?, into details: inout MediaDetails) {
        guard let secondary else { return }
        for row in collectRenderers(secondary, "metadataRowRenderer") {
            let role = textValue(row["title"])
            let value = row.a("contents")?.compactMap(textValue).joined(separator: ", ").trimmedText
            guard let role, let value, !value.isEmpty else { continue }
            let lower = role.lowercased()
            if lower == "album", details.album == nil {
                details.album = value
            } else if lower == "artist", details.artist == nil {
                details.artist = value
            } else if lower == "licensed to youtube by", details.provider == nil {
                details.provider = value
            } else if lower != "song", !details.credits.contains(where: { $0.role.caseInsensitiveCompare(role) == .orderedSame }) {
                details.credits.append(MediaCredit(role: role, value: value))
            }
        }
    }

    private static func parseMusicQueueFallback(
        from root: InnerTubeJSON,
        videoId: String,
        into details: inout MediaDetails
    ) {
        guard let row = collectRenderers(root, "playlistPanelVideoRenderer")
            .first(where: { $0.s("videoId") == videoId }) else { return }

        if details.title == nil {
            details.title = textValue(row["title"])
        }

        let bylineRuns = row.o("longBylineText").a("runs") ?? []
        let credits = creditsOf(bylineRuns)
        if details.album == nil, let album = credits.albumName, !album.isBlankText {
            details.album = album
        }

        let joinedByline = bylineRuns.map { $0.s("text") ?? "" }.joined()
        let segments = joinedByline.splitText(" • ").map(\.trimmedText).filter { !$0.isEmpty }
        if details.artist == nil, let first = segments.first, !Patterns.tally.matches(first) {
            details.artist = first
        }
        for segment in segments.dropFirst() {
            if details.year == nil, Patterns.year.matches(segment) {
                details.year = segment
            } else if details.viewCount == nil,
                      segment.range(of: "view", options: .caseInsensitive) != nil {
                details.viewCount = segment
            } else if details.likeCount == nil,
                      segment.range(of: "like", options: .caseInsensitive) != nil {
                details.likeCount = segment
            }
        }
    }

    private static func textValue(_ node: InnerTubeJSON?) -> String? {
        guard let node else { return nil }
        if let simple = node.s("simpleText"), !simple.isBlankText {
            return simple.trimmedText
        }
        let joined = node.runs().trimmedText
        if !joined.isEmpty {
            return joined
        }
        let deep = youtubeStrings(node).joined().trimmedText
        return deep.isEmpty ? nil : deep
    }

    private static func containsDigit(_ text: String) -> Bool {
        text.rangeOfCharacter(from: .decimalDigits) != nil
    }

    private static func isCreditRole(_ role: String) -> Bool {
        knownCreditRoles.contains(role.lowercased())
    }

    private static func normalizedCreditRole(_ role: String) -> String {
        switch role.lowercased() {
        case "associated performer": return "Performer"
        default: return role
        }
    }

    private static let knownCreditRoles: Set<String> = [
        "composer", "lyricist", "writer", "writers", "producer", "associated performer",
        "author", "arranger", "mixing engineer", "mastering engineer", "recording engineer",
        "main artist", "featured artist", "vocals", "vocal", "guitar", "drums", "bass",
        "keyboards", "piano", "strings", "conductor", "orchestra", "music publisher",
        "studio personnel", "co-producer", "executive producer", "mixer", "remixer",
    ]
}
