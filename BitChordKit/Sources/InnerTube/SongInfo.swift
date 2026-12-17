import Foundation

/// What youtube.com says about one upload: the "Song info" sheet (Android: `SongInfo`). Every
/// field is nil or empty when YouTube does not say, and the sheet leaves it out.
public struct SongInfo: Equatable, Sendable {
    public struct Credit: Equatable, Sendable {
        public let role: String
        public let names: String
    }

    public var album: String?
    /// The day the recording was released, at midnight UTC. Only the description's own "Released
    /// on:" line counts: the date a video went up describes the video, not the recording.
    public var releaseDate: Date?
    public var views: Int?
    /// The like button's own label ("1.2M"), already in the viewer's language.
    public var likes: String?
    public var comments: String?
    /// Not in the `next` answer: ``InnerTubeParser/parseSongCredits(_:)`` reads them from the credits page.
    public var credits: [Credit] = []

    public init() {}
}

extension InnerTubeParser {
    /// Reads a youtube.com `next` answer (``InnerTubeClient/webNext(videoId:)``) for the song info
    /// sheet. Throws when the answer has no watch page in it, so the sheet offers Retry rather than
    /// an empty page.
    public static func parseSongInfo(_ answer: InnerTubeJSON) throws -> SongInfo {
        // Only the current video's primary renderer: recommendations carry counts too.
        guard let primary = collectRenderers(answer, "videoPrimaryInfoRenderer").first else {
            throw InnerTubeError.missingData("no watch page in the answer")
        }
        var info = SongInfo()

        // The digits of "6,763,736 views". The answer's own `originalViewCount` is "0" for the
        // anonymous WEB client, so it is not read.
        let viewRenderer = primary.o("viewCount").o("videoViewCountRenderer")
        info.views = infoText(viewRenderer?["viewCount"]).flatMap { Int($0.filter(\.isNumber)) }

        info.likes = likeLabel(in: primary)
        info.comments = commentCount(in: answer)

        for description in objectsNamed(answer, "attributedDescription").compactMap({ $0.s("content") }) {
            info.releaseDate = info.releaseDate ?? releaseDate(in: description)
            info.album = info.album ?? albumLine(in: description)
        }
        return info
    }

    private static func likeLabel(in primary: InnerTubeJSON) -> String? {
        guard let model = objectsNamed(primary, "likeButtonViewModel").first,
              let title = objectsNamed(model, "buttonViewModel").first.s("title") else { return nil }
        return withDigits(title)
    }

    /// The comments panel's header carries the count ("72"); the comments section's own header only
    /// says "Comments".
    private static func commentCount(in answer: InnerTubeJSON) -> String? {
        for panel in collectRenderers(answer, "engagementPanelSectionListRenderer")
        where panel.s("panelIdentifier") == "engagement-panel-comments-section" {
            if let header = collectRenderers(panel, "engagementPanelTitleHeaderRenderer").first,
               let text = infoText(header["contextualInfo"]), let count = withDigits(text) { return count }
        }
        return nil
    }

    /// The credits page (`browse` of `MPTC<videoId>`): a dialog of sections, each a role ("Written
    /// by") over its names, one to a line. Empty when the track has none.
    public static func parseSongCredits(_ page: InnerTubeJSON) -> [SongInfo.Credit] {
        var credits: [SongInfo.Credit] = []
        for section in objectsNamed(page, "dismissableDialogContentSectionRenderer") {
            guard let role = infoText(section["title"]), let names = infoText(section["subtitle"]) else { continue }
            let lines = names.split(whereSeparator: \.isNewline).map { String($0).trimmedText }.filter { !$0.isEmpty }
            let credit = SongInfo.Credit(role: role, names: lines.joined(separator: ", "))
            if !lines.isEmpty, !credits.contains(credit) { credits.append(credit) }
        }
        return credits
    }

    /// A catalogue upload's description is "Provided to YouTube by …", a "Title · Artists" line,
    /// then the album.
    private static func albumLine(in description: String) -> String? {
        let lines = description.split(whereSeparator: \.isNewline).map { String($0).trimmedText }.filter { !$0.isEmpty }
        guard lines.first?.hasPrefix("Provided to YouTube by") == true,
              let credit = lines.firstIndex(where: { $0.contains(" · ") }), credit + 1 < lines.count else { return nil }
        let album = lines[credit + 1]
        return ["℗", "©"].contains { album.hasPrefix($0) } || album.lowercased().hasPrefix("released on:") ? nil : album
    }

    private static func infoText(_ node: InnerTubeJSON?) -> String? {
        guard let node else { return nil }
        let text = node.s("simpleText") ?? node.runs()
        return text.isBlankText ? nil : text.trimmedText
    }

    private static func withDigits(_ text: String) -> String? {
        text.contains(where: \.isNumber) ? text : nil
    }

    private static func releaseDate(in description: String) -> Date? {
        let released = TextPattern(#"released on:\s*(\d{4}-\d{2}-\d{2})"#, caseInsensitive: true)
        for line in description.split(whereSeparator: \.isNewline) {
            guard let day = released.firstGroup(in: String(line).trimmedText) else { continue }
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.timeZone = TimeZone(identifier: "UTC")
            parser.dateFormat = "yyyy-MM-dd"
            return parser.date(from: day)
        }
        return nil
    }
}
