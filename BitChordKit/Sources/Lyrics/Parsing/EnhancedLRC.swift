import Foundation

/// Enhanced ("A2") LRC — a normal LRC line with a stamp in front of each word:
///
///     [00:27.39]<00:27.39>I <00:27.54>been <00:27.74>tryna <00:28.07>call
///
/// This is what SimpMusic serves. Only starts are written down, so each word runs until the
/// next one begins, and the last word of a line until the next line does or its line's pace
/// says it has been sung, whichever comes first. Syllables stamped with no space between them
/// are one word (`gluedWords`).
enum EnhancedLRC {
    private static let line = LyricsRegex(#"^\[([0-9]{1,3}):([0-9]{2})[.:]([0-9]{2,3})\](.*)$"#)
    private static let word = LyricsRegex(#"<([0-9]{1,3}):([0-9]{2})[.:]([0-9]{2,3})>([^<]*)"#)
    private static let tailMs = 800

    private struct Row {
        let timeMs: Int
        /// Each word stamp's time and the text up to the next one.
        let words: [(startMs: Int, raw: String)]
        let plain: String
    }

    /// Empty when `lrc` carries no word stamps — the caller can then fall back.
    ///
    /// A line with several stamps is sung at each, as in plain LRC (`LRCFormat.parse`).
    static func parse(_ lrc: String) -> [LyricLine] {
        let rows = lrc.kLines.flatMap { raw -> [Row] in
            guard let match = line.matchEntire(raw.kTrimmed) else { return [] }
            let (more, body) = LRCFormat.furtherStamps(match.groupValues[4])
            let stamps = [LRCFormat.milliseconds(match.groupValues[1], match.groupValues[2], match.groupValues[3])] + more
            let words = word.allMatches(in: body).map { (startMs: stamp($0), raw: decodeEntities($0.groupValues[4])) }
            return stamps.map { time -> Row in
                let shift = words.first.map { LRCFormat.wordShiftMs(copy: time, of: stamps, firstWordMs: $0.startMs) } ?? 0
                return Row(timeMs: time, words: words.map { (startMs: $0.startMs + shift, raw: $0.raw) }, plain: body.kTrimmed)
            }
        }.kSortedBy(\.timeMs)
        // Nothing word-stamped in here: this is an ordinary LRC file and the caller is better
        // served parsing it as one.
        if !rows.contains(where: { !$0.words.isEmpty }) { return [] }

        if lrc.range(of: "[bg:", options: .caseInsensitive) != nil {
            return LRCFormat.parse(lrc).withInstrumentalGaps().endingLastWordsAtLinePace(parser: "Enhanced LRC")
        }
        let vocals = rows.map { LRCFormat.vocal($0.plain) }
        let sides = lineAlignments(singers: vocals.map(\.singer), types: [:])
        return rows.enumerated().compactMap { index, row -> LyricLine? in
            let vocal = vocals[index]
            let alignment = vocal.singer == nil ? vocal.alignment : sides[index]
            if row.words.isEmpty {
                let text = decodeEntities(vocal.text).kTrimmed
                return text.isEmpty ? nil : LyricLine(timeMs: row.timeMs, text: text, alignment: alignment)
            }
            // A word runs until the next one starts; the last runs until the next line does,
            // which `endingLastWordsAtLinePace` then brings in to the line's own pace.
            // Without a next line — the closing word of the song — give it a beat rather than
            // zero, or its sweep never runs.
            let lineEnd = rows.kGet(index + 1)?.timeMs ?? (row.words[row.words.count - 1].startMs + tailMs)

            let words = gluedWords(row.words.enumerated().map { i, run in
                TimedRun(startMs: run.startMs, endMs: row.words.kGet(i + 1)?.startMs ?? lineEnd, raw: run.raw)
            })
            guard let first = words.first else { return nil }
            return LyricLine(
                timeMs: min(row.timeMs, first.startMs),
                text: words.map(\.text).joined(separator: " "),
                words: words,
                alignment: alignment
            )
        // Breaks first, from the ends as given: a guessed end must not open one (see the helper).
        }.withInstrumentalGaps().endingLastWordsAtLinePace(parser: "Enhanced LRC")
    }

    private static func stamp(_ match: LyricsMatch) -> Int {
        LRCFormat.milliseconds(match.groupValues[1], match.groupValues[2], match.groupValues[3])
    }

    /// Replace references in a single pass so even a numeric ampersand cannot trigger a second decode.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return entity.replacing(in: text) { match in
            switch match.value {
            case "&apos;": return "'"
            case "&quot;": return "\""
            case "&nbsp;": return " "
            case "&lt;": return "<"
            case "&gt;": return ">"
            case "&amp;": return "&"
            default:
                let hex = !match.groupValues[1].isEmpty
                let digits = match.groupValues[hex ? 1 : 2]
                guard let value = UInt32(digits, radix: hex ? 16 : 10),
                      let scalar = Unicode.Scalar(value) else { return match.value }
                return String(scalar)
            }
        }
    }

    private static let entity = LyricsRegex(#"&(?:apos|quot|nbsp|lt|gt|amp|#[xX]([0-9a-fA-F]+)|#([0-9]+));"#)
}

/// QQ/QRC and NetEase YRC: millisecond line and word ranges (Android: `KaraokeLrc`).
enum KaraokeLRC {
    private static let line = LyricsRegex(#"^\[([0-9]{1,8}),([0-9]{1,8})\](.*)$"#)
    private static let prefixWord = LyricsRegex(#"\(([0-9]{1,8}),([0-9]{1,8})(?:,[0-9]{1,8})?\)([^()]*)"#)
    private static let suffixWord = LyricsRegex(#"([^()]*)\(([0-9]{1,8}),([0-9]{1,8})(?:,[0-9]{1,8})?\)"#)
    private static let wordTime = LyricsRegex(#"\([0-9]{1,8},[0-9]{1,8}(?:,[0-9]{1,8})?\)"#)
    private static let content = LyricsRegex(#"LyricContent[ \t\n\x0B\f\r]*=[ \t\n\x0B\f\r]*"([^"]*)""#, caseInsensitive: true)

    static func looksLike(_ raw: String) -> Bool {
        lyricContent(raw).kLines.contains { source in
            guard let body = line.matchEntire(source.kTrimmed)?.groupValues[3] else { return false }
            return prefixWord.containsMatch(in: body) || suffixWord.containsMatch(in: body)
        }
    }

    static func parse(_ raw: String) -> [LyricLine] {
        let rows = lyricContent(raw).kLines.compactMap { source -> LyricLine? in
            guard let match = line.matchEntire(source.kTrimmed) else { return nil }
            let lineStart = Int(match.groupValues[1]) ?? 0
            let lineDuration = Int(match.groupValues[2]) ?? 0
            let body = match.groupValues[3]
            // QRC and YRC stamp each syllable, and say which ones make a word by leaving the
            // space out between them.
            let prefixed = gluedWords(prefixWord.allMatches(in: body).map {
                timedRun($0.groupValues[3], start: $0.groupValues[1], duration: $0.groupValues[2])
            })
            let suffixed = gluedWords(suffixWord.allMatches(in: body).map {
                timedRun($0.groupValues[1], start: $0.groupValues[2], duration: $0.groupValues[3])
            })
            let prefixedLength = prefixed.reduce(0) { $0 + $1.text.kLength }
            let suffixedLength = suffixed.reduce(0) { $0 + $1.text.kLength }
            let words = prefixedLength >= suffixedLength ? prefixed : suffixed
            guard let first = words.first else { return nil }
            return LyricLine(
                timeMs: min(lineStart, first.startMs),
                text: EnhancedLRC.decodeEntities(wordTime.replacing(in: body, with: "")).kTrimmed,
                words: words,
                sungUntilMs: lineDuration > 0 ? lineStart + lineDuration : nil
            )
        }.filter { !$0.text.isEmpty }.kSortedBy(\.timeMs)
        return rows.withInstrumentalGaps()
    }

    private static func timedRun(_ text: String, start: String, duration: String) -> TimedRun {
        let startMs = Int(start) ?? 0
        return TimedRun(startMs: startMs, endMs: startMs + (Int(duration) ?? 0), raw: EnhancedLRC.decodeEntities(text))
    }

    private static func lyricContent(_ raw: String) -> String {
        guard let found = content.firstMatch(in: raw)?.groupValues[1] else { return raw }
        return found
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
