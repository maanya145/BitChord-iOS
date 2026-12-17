import XCTest
import BitChordTestSupport
@testable import BitChordCore

final class ReleaseNotesTests: XCTestCase {
    func testTheRealNotesKeepTheirLeadSectionsAndClosingParagraph() throws {
        let release102 = try FixtureLoader(bundle: .module).string("release-notes-1.0.2.txt")
        let notes = parse(release102)
        XCTAssertEqual(notes.lead, "Improves playback on slow connections and resolves tester reported issues.")
        XCTAssertEqual(notes.blocks.count, 19)
        XCTAssertEqual(notes.blocks.first, .heading("New"))
        XCTAssertEqual(notes.blocks[1], .bullet("Send lyrics as a card, choose which lines to include."))
        XCTAssertEqual(notes.blocks[8], .heading("Fixed"))
        XCTAssertEqual(notes.blocks.last, .text("Overwrite the previous app. Downloads, Library & Settings are retained."))
        XCTAssertEqual(notes.blocks.filter { if case .bullet = $0 { true } else { false } }.count, 16)
        XCTAssertEqual(parse(release102.replacingOccurrences(of: "\n", with: "\r\n")), notes, "Windows line ends")
    }

    func testUnexpectedNotesKeepEveryWord() {
        let huge = String(repeating: "One long paragraph. ", count: 200).trimmingCharacters(in: .whitespaces)
        let cases: [(String, String?, [ReleaseNotes.Block])] = [
            ("", nil, []),
            (" \n\r\n ", nil, []),
            (huge, huge, []),
            ("Playback fixes", "Playback fixes", []),
            ("First.\n\nSecond.\n\nThird", "First.", [.text("Second."), .text("Third")]),
            ("New\n- a", nil, [.heading("New"), .bullet("a")]),
            ("- a\n* b\n• c\n•d", nil, [.bullet("a"), .bullet("b"), .bullet("c"), .bullet("d")]),
            ("Lead.\n\nNew:\n\n- a", "Lead.", [.heading("New:"), .bullet("a")]),
            ("Lead.\n\nBehoben\n- a", "Lead.", [.heading("Behoben"), .bullet("a")]),
            ("- starts here\n  and ends here\n- next", nil, [.bullet("starts here and ends here"), .bullet("next")]),
            ("New\n- a\nFixed\n- b", nil, [.heading("New"), .bullet("a"), .heading("Fixed"), .bullet("b")]),
            ("A sentence, not a heading.\n- a", "A sentence, not a heading.", [.bullet("a")]),
            ("Two lines\nof text\n- a", "Two lines\nof text", [.bullet("a")]),
            ("Lead.\n\n-6 dB is louder\n\n-\n\n•", "Lead.", [.text("-6 dB is louder"), .text("-"), .text("•")]),
            ("- a\n\nNot followed by bullets", nil, [.bullet("a"), .text("Not followed by bullets")]),
        ]
        for (input, lead, blocks) in cases {
            let notes = parse(input)
            XCTAssertEqual(notes.lead, lead, input)
            XCTAssertEqual(notes.blocks, blocks, input)
        }
    }

    /// Parses, and checks that nothing but blanks and bullet markers went missing or moved.
    private func parse(_ input: String, line: UInt = #line) -> ReleaseNotes {
        let notes = ReleaseNotes(input)
        let shown = notes.blocks.reduce(notes.lead ?? "") { text, block in
            switch block {
            case .heading(let part), .bullet(let part), .text(let part): text + part
            }
        }
        func words(_ text: String) -> String { text.filter { !$0.isWhitespace && !"-*•".contains($0) } }
        XCTAssertEqual(words(shown), words(input), line: line)
        return notes
    }
}
