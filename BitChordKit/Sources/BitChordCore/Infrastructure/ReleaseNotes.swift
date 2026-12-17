import Foundation

/// A release's plain-text description, split up for display. Only bullet markers are dropped;
/// anything not recognised stays as plain text, in order.
public struct ReleaseNotes: Equatable, Sendable {
    public enum Block: Equatable, Sendable {
        case heading(String), bullet(String), text(String)
    }

    /// The opening paragraph, when the description starts with one.
    public let lead: String?
    public let blocks: [Block]

    public init(_ description: String) {
        var blocks: [Block] = []
        // Whether a plain line carries on the last block: a blank line ends it.
        var isOpen = false
        for source in description.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = source.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                isOpen = false
            } else if let item = Self.bullet(line) {
                if case .text(let text)? = blocks.last, Self.isHeading(text) {
                    blocks[blocks.count - 1] = .heading(text)
                }
                blocks.append(.bullet(item))
                isOpen = true
            } else if isOpen, source.first?.isWhitespace == true, case .bullet(let item)? = blocks.last {
                // Only an indented line carries on a bullet: "Fixed" right under one is a heading.
                blocks[blocks.count - 1] = .bullet(item + " " + line)
            } else if isOpen, case .text(let text)? = blocks.last {
                blocks[blocks.count - 1] = .text(text + "\n" + line)
            } else {
                blocks.append(.text(line))
                isOpen = true
            }
        }
        if case .text(let text)? = blocks.first {
            lead = text
            blocks.removeFirst()
        } else {
            lead = nil
        }
        self.blocks = blocks
    }

    /// "- item", "* item", "• item" or "•item". "-6 dB" and "**" are text.
    private static func bullet(_ line: String) -> String? {
        guard let marker = line.first, "-*•".contains(marker) else { return nil }
        let rest = line.dropFirst()
        guard marker == "•" || rest.first?.isWhitespace == true else { return nil }
        let item = rest.trimmingCharacters(in: .whitespaces)
        return item.isEmpty ? nil : item
    }

    /// Judged by shape, so it holds in any language: one short line that doesn't end like a
    /// sentence. The caller has checked that a bullet comes next.
    private static func isHeading(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return text.count <= 40 && !text.contains(where: \.isNewline) && !".!?…。！？।".contains(last)
    }
}
