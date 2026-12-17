import Foundation

/// One stamped run of text as a source wrote it, its spacing untouched: a word, or one
/// syllable of one. `raw` keeps whatever whitespace sat around it, because that whitespace
/// is the only thing saying where one word stops.
struct TimedRun {
    let startMs: Int
    let endMs: Int
    let raw: String
}

/// `runs` glued into words (Android: `wordsFromRuns`).
///
/// Every format that times syllables says which ones belong together the same way, by
/// leaving the space out: an A2 line's `<00:31.83>e<00:31.99>nough `, QQ's
/// `e(31839,157)nough(31996,533)`. A run that neither ends in whitespace nor is followed by
/// a run starting with it is therefore the front of a word that carries on, and the word
/// ends where its last run does. A blank run, such as the bare stamp that closes an A2
/// line, ends the word in hand.
///
/// Two cases where a missing space says nothing:
///
/// - Han, kana and Thai are written without spaces at all, so leaving them out is not a
///   decision about words. Each run there stays a word of its own; glued, a whole line
///   would become one word and lift as one.
/// - A writer that puts no whitespace anywhere in the line is not stating word boundaries
///   either, just omitting them. Each run stays a word. Passing `spacingIsExplicit` says
///   the source marks every space it means, so even a line that is one long split word is
///   believed.
func gluedWords(_ runs: [TimedRun], spacingIsExplicit: Bool = false) -> [LyricWord] {
    let glue = spacingIsExplicit || runs.contains { $0.raw.unicodeScalars.contains(where: \.kIsWhitespace) }

    var words = [LyricWord]()
    var current = ""
    var start = 0
    var end = 0

    func flush() {
        if !current.isEmpty { words.append(LyricWord(startMs: start, endMs: max(start, end), text: current)) }
        current = ""
    }

    for run in runs {
        let content = run.raw.kTrimmed
        if content.isEmpty {
            flush()
            continue
        }
        let joins = glue && !current.isEmpty
            && run.raw.unicodeScalars.first?.kIsWhitespace == false
            && current.unicodeScalars.last?.isInUnspacedScript == false
            && content.unicodeScalars.first?.isInUnspacedScript == false
        if !joins { flush() }
        if current.isEmpty {
            start = run.startMs
            end = run.startMs
        }
        current += content
        end = max(end, run.startMs, run.endMs)
        if !glue || run.raw.unicodeScalars.last?.kIsWhitespace == true { flush() }
    }
    flush()
    return words
}

extension Unicode.Scalar {
    /// Han, kana, CJK punctuation, full-width forms and Thai: scripts written without
    /// spaces between words.
    fileprivate var isInUnspacedScript: Bool {
        switch value {
        case 0x3400...0x9FFF, 0x3040...0x30FF, 0x3000...0x303F, 0xFF00...0xFFEF, 0x0E00...0x0E7F: true
        default: false
        }
    }
}
