import BitChordCore
import Lyrics
import SwiftUI
import XCTest
@testable import BitChord

/// PORTING.md "Lyrics offset": the listener shifts lyric timing.
@MainActor
final class LyricsOffsetUITests: XCTestCase {
    /// +500 ms moves the highlight later. Five taps of + in the sheet, then the panel
    /// fed the same playback position lights the earlier line for half a second longer.
    func testPlusFiveHundredMillisecondsMovesTheHighlightLater() {
        let settings = makeTestSettings()
        let control = LyricsOffsetControl(settings: settings)
        for _ in 0..<5 { control.increase() }
        XCTAssertEqual(settings.lyricsOffsetMs, 500)
        XCTAssertEqual(control.readout, LyricsOffset.formatted(500, locale: LanguageBundle.locale))
        XCTAssertTrue(control.readout.hasPrefix("+"))

        let lines = LyricsDemo.wordSynced
        let playback = 12_200 // 0.2 s into "I hear you over the water" (12.0 s)
        let model = LyricsPanelModel()
        model.setLines(lines)

        model.update(positionMs: LyricsOffset.adjustedPosition(positionMs: playback, offsetMs: 0))
        XCTAssertEqual(model.scrollLine, 4, "without an offset the new line is lit")
        model.update(positionMs: LyricsOffset.adjustedPosition(positionMs: playback, offsetMs: settings.lyricsOffsetMs))
        XCTAssertNotEqual(model.scrollLine, 4, "with +500 ms it isn't yet")
        model.update(positionMs: LyricsOffset.adjustedPosition(positionMs: playback + 500, offsetMs: settings.lyricsOffsetMs))
        XCTAssertEqual(model.scrollLine, 4, "…and lights half a second later")

        // Tapping the line seeks to where it lands with the offset applied.
        XCTAssertEqual(LyricsOffset.seekTarget(lineTimeMs: lines[4].timeMs, offsetMs: 500), 12_500)
    }

    func testTheButtonsClampAndTheSliderSnapsToTheStep() {
        let settings = makeTestSettings()
        let control = LyricsOffsetControl(settings: settings)
        XCTAssertFalse(control.canReset)
        control.setFraction(1)
        XCTAssertEqual(settings.lyricsOffsetMs, 5_000)
        XCTAssertFalse(control.canIncrease)
        control.increase()
        XCTAssertEqual(settings.lyricsOffsetMs, 5_000)
        control.setFraction(0.5123)
        XCTAssertEqual(settings.lyricsOffsetMs % 100, 0)
        control.decrease()
        control.reset()
        XCTAssertEqual(settings.lyricsOffsetMs, 0)
        control.setFraction(0)
        XCTAssertFalse(control.canDecrease)
        XCTAssertEqual(control.readout.first, "-")
    }

    /// "This song" starts from the offset in force and moves only the song's; "All songs" hands the
    /// song back to the shared offset, which never moved.
    func testThisSongStartsFromTheCurrentOffsetAndLeavesTheSharedOneAlone() async {
        let settings = makeTestSettings()
        settings.lyricsOffsetMs = 700
        let session = LyricsSession(repository: LyricsDemo.repository())
        session.load(LyricsDemo.track, preferences: .default)
        await waitUntil("lookup") { session.isChecked }
        let control = LyricsOffsetControl(settings: settings, session: session)
        XCTAssertFalse(control.perSong)
        XCTAssertTrue(control.canSetPerSong)

        control.setPerSong(true)
        XCTAssertTrue(control.perSong)
        XCTAssertEqual(control.offsetMs, 700, "starts from the offset in force")
        control.increase()
        XCTAssertEqual(control.offsetMs, 800)
        XCTAssertEqual(session.offsetMs(global: settings.lyricsOffsetMs), 800, "what the lyrics are timed with")
        XCTAssertEqual(settings.lyricsOffsetMs, 700, "every other song keeps the shared offset")

        control.setPerSong(false)
        XCTAssertFalse(control.perSong)
        XCTAssertEqual(control.offsetMs, 700)
    }

    /// At the largest text sizes the drawer, half a small phone, is shorter than its controls: they
    /// scroll, so Reset under the card can still be reached.
    func testAtTheLargestTextSizesTheOffsetSheetScrollsToReset() throws {
        let settings = makeTestSettings()
        settings.lyricsOffsetMs = -1_200
        let host = renderLyricsView(LyricsOffsetSheet().environment(\.dynamicTypeSize, .accessibility3), settings: settings,
                                    size: CGSize(width: 320, height: 280))
        let scroll = try XCTUnwrap(host.view.lyricsDescendants(of: UIScrollView.self).first, "nothing scrolls")
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height, "the controls are taller than the drawer")
    }
}
