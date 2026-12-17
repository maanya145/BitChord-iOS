import SwiftUI
import XCTest
import BitChordCore
@testable import BitChord

@MainActor
final class UpdateSheetTests: XCTestCase {
    /// The narrowest iPhone: an SE with Display Zoom.
    private let narrow: CGFloat = 320

    private func release102() throws -> String {
        let ios = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardizedFileURL
        return try String(contentsOf: ios.appending(path: "BitChordKit/Tests/BitChordCoreTests/Fixtures/release-notes-1.0.2.txt"),
                          encoding: .utf8)
    }

    private func sheet(_ notes: String) throws -> some View {
        let json = try JSONEncoder().encode(["version": "1.0.2", "buildVersion": "9", "localizedDescription": notes])
        return UpdateSheet(update: try JSONDecoder().decode(AppUpdate.self, from: json)).environment(AppRouter())
    }

    private func height(of view: some View, width: CGFloat) -> CGFloat {
        let fitted = view.frame(width: width).fixedSize(horizontal: false, vertical: true)
        return UIHostingController(rootView: fitted).sizeThatFits(in: CGSize(width: width, height: 20_000)).height
    }

    /// Closed, the buttons are on screen without scrolling, however long the opening paragraph is.
    func testTheClosedSheetFitsTheSmallestPhone() throws {
        let long = String(repeating: "One long paragraph without a break. ", count: 80)
        for notes in [try release102(), long] {
            let closed = height(of: try sheet(notes).dynamicTypeSize(.large), width: narrow)
            XCTAssertGreaterThan(closed, 200, "measured the sheet's content")
            XCTAssertLessThan(closed, 500)
        }
    }

    /// A release described in one paragraph too long for the preview still has the way to the rest.
    func testOnlyAParagraphThatIsCutShortGetsWhatsNew() async throws {
        await enableAccessibilityTree()
        let long = hostInScene(try sheet(String(repeating: "One long paragraph without a break. ", count: 80)), test: self)
        await waitUntil("What's New is offered") { long.view.renderedLabels.contains(L10n.whatsNew) }
        let short = hostInScene(try sheet("Playback fixes"), test: self)
        await waitUntil("the sheet is drawn") { short.view.renderedLabels.contains(L10n.remindMeLater) }
        XCTAssertFalse(short.view.renderedLabels.contains(L10n.whatsNew))
    }

    func testTheRealNotesWrapAndKeepTheirClosingParagraphAtEveryTextSize() throws {
        let blocks = ReleaseNotes(try release102()).blocks
        XCTAssertEqual(blocks.last, .text("Overwrite the previous app. Downloads, Library & Settings are retained."))
        for size in [DynamicTypeSize.large, .accessibility5] {
            func listed(_ blocks: [ReleaseNotes.Block], _ width: CGFloat) -> CGFloat {
                height(of: ReleaseNotesView(blocks: blocks).dynamicTypeSize(size), width: width)
            }
            let all = listed(blocks, narrow - 48)
            XCTAssertGreaterThan(all, listed(blocks, 700), "\(size): long items wrap rather than being cut")
            XCTAssertGreaterThan(all, listed(Array(blocks.dropLast()), narrow - 48) + 30, "\(size): the last paragraph has its own lines")
        }
    }
}
