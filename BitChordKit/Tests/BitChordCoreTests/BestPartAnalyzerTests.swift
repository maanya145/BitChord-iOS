import XCTest
@testable import BitChordCore

/// Ported from ReplayBestPartTest.kt (the analyser half; the parser's is in InnerTubeTests).
///
/// Pins where Best Part starts each song: the bump in YouTube's "Most replayed" curve, else the
/// chorus in the lyrics, else a fixed point.
final class BestPartAnalyzerTests: XCTestCase {
    /// A four-minute song in YouTube's hundred equal segments.
    private let segment: Int64 = 2_400

    /// How a real curve looks: hot at the very start, sagging as people drift off, with the chorus
    /// standing up out of the sag at `bumpFrom...bumpTo`.
    private func decaying(bumpFrom: Int? = nil, bumpTo: Int? = nil) -> BestPartHeatmap {
        BestPartHeatmap(segmentMs: segment, intensity: (0..<100).map { index -> Float in
            let base: Float = index == 0 ? 1 : 0.6 - 0.003 * Float(index)
            var bump: Float = 0
            if let from = bumpFrom, let to = bumpTo, (from...to).contains(index) { bump = 0.25 }
            return base + bump
        })
    }

    private func line(_ timeMs: Int64, _ text: String) -> BestPartTimedLine {
        BestPartTimedLine(timeMs: timeMs, text: text, isGap: text.isEmpty)
    }

    private lazy var lyrics = [
        line(10_000, "Woke up early in the morning"),
        line(14_000, "Coffee on the window sill"),
        line(18_000, "Every road is getting longer"),
        line(22_000, ""),
        line(30_000, "Hold on to me"),
        line(34_000, "Never let go"),
        line(50_000, "Streetlights humming out of tune"),
        line(54_000, "Somebody singing on the bus"),
        line(70_000, "Hold on to me"),
        line(74_000, "Never let go"),
        line(110_000, "Hold on, to me!"),
        line(114_000, "Never let go"),
    ]

    // MARK: Heat curve

    func testTheChorusBumpWinsOverTheHotOpening() throws {
        let start = try XCTUnwrap(BestPartAnalyzer.peakMs(heat: decaying(bumpFrom: 40, bumpTo: 50), durationMs: 240_000))
        // Where the bump starts climbing, not its middle and not the opening.
        XCTAssertTrue((38 * segment...41 * segment).contains(start), "started at \(start)")
    }

    func testAFlatCurveHasNoBestPart() {
        let flat = BestPartHeatmap(segmentMs: segment, intensity: Array(repeating: 0.4, count: 100))
        XCTAssertNil(BestPartAnalyzer.peakMs(heat: flat, durationMs: 240_000))
    }

    func testAShortSongHasNoBestPart() {
        XCTAssertNil(BestPartAnalyzer.peakMs(heat: decaying(bumpFrom: 40, bumpTo: 50), durationMs: 50_000))
    }

    func testABumpInTheLastHalfMinuteDoesNotCount() {
        // 97...99 is the final seven seconds of a four-minute song.
        XCTAssertNil(BestPartAnalyzer.peakMs(heat: decaying(bumpFrom: 97, bumpTo: 99), durationMs: 240_000))
    }

    func testTheCurvesOwnLengthStandsInWhenTheSongsIsUnknown() {
        XCTAssertNotNil(BestPartAnalyzer.peakMs(heat: decaying(bumpFrom: 40, bumpTo: 50)))
    }

    // MARK: Lyrics

    func testTheChorusIsWhereTheMostRepeatedLinesFirstCome() {
        XCTAssertEqual(BestPartAnalyzer.chorusMs(lines: lyrics, durationMs: 180_000), 30_000)
    }

    func testWordsThatNeverRepeatHaveNoChorus() {
        let verses = lyrics.filter { !$0.text.contains("Hold") && !$0.text.contains("Never") }
        XCTAssertNil(BestPartAnalyzer.chorusMs(lines: verses, durationMs: 180_000))
    }

    func testAShortSongHasNoChorus() {
        XCTAssertNil(BestPartAnalyzer.chorusMs(lines: lyrics, durationMs: 50_000))
    }

    // MARK: Snap, fallback, pick

    func testTheStartIsPulledBackToALineBeginning() {
        // The earlier line is preferred over a slightly nearer later one.
        XCTAssertEqual(BestPartAnalyzer.snap(targetMs: 96_000, lineStarts: [95_200, 96_500]), 94_950)
        // No line nearby: a second early.
        XCTAssertEqual(BestPartAnalyzer.snap(targetMs: 96_000, lineStarts: [10_000, 200_000]), 95_000)
    }

    func testTheCurveIsTrustedBeforeTheWordsAndTheWordsBeforeTheFallback() {
        let heat = decaying(bumpFrom: 40, bumpTo: 50)
        XCTAssertEqual(BestPartAnalyzer.pick(heat: heat, lines: lyrics, durationMs: 240_000).source, .heatmap)
        XCTAssertEqual(BestPartAnalyzer.pick(heat: nil, lines: lyrics, durationMs: 240_000).source, .lyrics)
        let flat = BestPartHeatmap(segmentMs: segment, intensity: Array(repeating: 0.4, count: 100))
        XCTAssertEqual(BestPartAnalyzer.pick(heat: flat, lines: lyrics, durationMs: 240_000).source, .lyrics)
        let nothing = BestPartAnalyzer.pick(heat: nil, lines: [], durationMs: 200_000)
        XCTAssertEqual(nothing.source, .fallback)
        XCTAssertEqual(nothing.startMs, 60_000)
    }

    func testTheFallbackIsPastTheIntroAndBeforeTheEnd() {
        XCTAssertEqual(BestPartAnalyzer.fallbackMs(durationMs: 0), 45_000)
        XCTAssertEqual(BestPartAnalyzer.fallbackMs(durationMs: 40_000), 0)
        // A minute-long song: 30% would be inside the intro, so it's held at 20 s.
        XCTAssertEqual(BestPartAnalyzer.fallbackMs(durationMs: 61_000), 20_000)
        // A long one: 30% in, still well clear of the last half minute.
        XCTAssertEqual(BestPartAnalyzer.fallbackMs(durationMs: 300_000), 90_000)
    }

    // MARK: The pill's window (BestPartPill's AHEAD_SLACK_MS and HEARD_WINDOW_MS)

    func testThePillIsOfferedUntilTheBestPartIsAlmostReached() {
        XCTAssertTrue(BestPartAnalyzer.isAhead(positionMs: 0, startMs: 60_000))
        XCTAssertTrue(BestPartAnalyzer.isAhead(positionMs: 59_599, startMs: 60_000))
        XCTAssertFalse(BestPartAnalyzer.isAhead(positionMs: 59_600, startMs: 60_000))
        XCTAssertFalse(BestPartAnalyzer.isAhead(positionMs: 90_000, startMs: 60_000))
    }

    func testOnlyAPlayheadInsideTheBestPartCountsAsHearingIt() {
        XCTAssertFalse(BestPartAnalyzer.isReaching(positionMs: 10_000, startMs: 60_000))
        XCTAssertTrue(BestPartAnalyzer.isReaching(positionMs: 59_600, startMs: 60_000))
        XCTAssertTrue(BestPartAnalyzer.isReaching(positionMs: 80_000, startMs: 60_000))
        // A skip past it, or a reading left over from the last track, is not hearing it.
        XCTAssertFalse(BestPartAnalyzer.isReaching(positionMs: 80_001, startMs: 60_000))
    }
}
