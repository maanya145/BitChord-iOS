import XCTest
@testable import Lyrics

/// The frame clock against delayed position reports (ported from Android's `LyricClockTest`).
final class LyricClockTests: XCTestCase {

    func testDelayedPollDoesNotReactivatePreviousLine() {
        var clock = LyricClockReconciler(initialReportedMs: 9_500, initialObservedAtMs: 0, initialPlaying: true)
        // A line starts at 10 seconds; rendering already crossed its boundary before a
        // delayed position report arrived.
        let reconciled = clock.reconcile(displayedMs: 10_018, reportedMs: 9_985, observedAtMs: 500, isPlaying: true)
        XCTAssertEqual(reconciled, 10_018)
        XCTAssertEqual([0, 10_000].lastIndex { $0 <= reconciled }, 1)
    }

    func testDelayedReportsNeverMoveWordsOrLinesBackwards() {
        let lineStarts = [44_754, 48_000, 51_104, 54_158]
        var clock = LyricClockReconciler(initialReportedMs: 44_500, initialObservedAtMs: 0, initialPlaying: true)
        var displayed = 44_500
        var previousLine = 0
        // Position samples are occasionally delivered several hundred milliseconds late.
        let reports = [
            (500, 44_980, 45_080), (1_000, 45_470, 45_690), (3_500, 47_930, 48_180),
            (4_000, 48_430, 48_790), (6_500, 50_900, 51_240), (9_500, 53_900, 54_260),
        ]
        for (observedAt, report, rendered) in reports {
            displayed = max(displayed, rendered)
            displayed = clock.reconcile(displayedMs: displayed, reportedMs: report, observedAtMs: observedAt, isPlaying: true)
            let line = lineStarts.lastIndex { $0 <= displayed } ?? -1
            XCTAssertGreaterThanOrEqual(line, previousLine)
            previousLine = line
        }
    }

    func testBackwardSeekResetsImmediately() {
        var clock = LyricClockReconciler(initialReportedMs: 9_500, initialObservedAtMs: 0, initialPlaying: true)
        XCTAssertEqual(clock.reconcile(displayedMs: 10_018, reportedMs: 4_000, observedAtMs: 500, isPlaying: true), 4_000)
    }

    func testForwardSeekResetsImmediately() {
        var clock = LyricClockReconciler(initialReportedMs: 9_500, initialObservedAtMs: 0, initialPlaying: true)
        XCTAssertEqual(clock.reconcile(displayedMs: 10_018, reportedMs: 20_000, observedAtMs: 500, isPlaying: true), 20_000)
    }

    func testPollAheadOfDisplayCatchesUp() {
        var clock = LyricClockReconciler(initialReportedMs: 9_500, initialObservedAtMs: 0, initialPlaying: true)
        XCTAssertEqual(clock.reconcile(displayedMs: 10_018, reportedMs: 10_050, observedAtMs: 500, isPlaying: true), 10_050)
    }

    func testPausedClockAcceptsASeekWithoutWaitingForFrames() {
        var clock = LyricClockReconciler(initialReportedMs: 10_000, initialObservedAtMs: 0, initialPlaying: false)
        XCTAssertEqual(clock.reconcile(displayedMs: 10_000, reportedMs: 30_000, observedAtMs: 250, isPlaying: false), 30_000)
    }

    /// A player says it is playing before its clock moves: the words wait for the clock.
    func testAPlayerThatHasNotMovedYetIsNotAdvancing() {
        var clock = LyricClockReconciler(initialReportedMs: 0, initialObservedAtMs: 0, initialPlaying: false)
        XCTAssertEqual(clock.reconcile(displayedMs: 0, reportedMs: 0, observedAtMs: 10, isPlaying: true), 0)
        XCTAssertFalse(clock.isAdvancing)
        XCTAssertEqual(clock.reconcile(displayedMs: 0, reportedMs: 250, observedAtMs: 2_000, isPlaying: true), 250)
        XCTAssertTrue(clock.isAdvancing)
    }

    func testASeekWaitsForThePlayerToMoveAgain() {
        var clock = LyricClockReconciler(initialReportedMs: 9_500, initialObservedAtMs: 0, initialPlaying: true)
        XCTAssertEqual(clock.reconcile(displayedMs: 10_018, reportedMs: 40_000, observedAtMs: 500, isPlaying: true), 40_000)
        XCTAssertFalse(clock.isAdvancing)
        XCTAssertEqual(clock.reconcile(displayedMs: 40_000, reportedMs: 40_250, observedAtMs: 950, isPlaying: true), 40_250)
        XCTAssertTrue(clock.isAdvancing)
    }

    /// Lyrics opened mid-song, and a resume: the player's clock is known to run.
    func testAPlayerAlreadyMovingAdvancesAtOnce() {
        var clock = LyricClockReconciler(initialReportedMs: 9_500, initialObservedAtMs: 0, initialPlaying: true)
        XCTAssertTrue(clock.isAdvancing)
        _ = clock.reconcile(displayedMs: 9_600, reportedMs: 9_600, observedAtMs: 100, isPlaying: false)
        XCTAssertFalse(clock.isAdvancing, "paused")
        _ = clock.reconcile(displayedMs: 9_600, reportedMs: 9_600, observedAtMs: 3_000, isPlaying: true)
        XCTAssertTrue(clock.isAdvancing, "resumed")
    }

    func testPausingSettlesAFrameClockThatWasSlightlyAhead() {
        var clock = LyricClockReconciler(initialReportedMs: 10_000, initialObservedAtMs: 0, initialPlaying: true)
        XCTAssertEqual(clock.reconcile(displayedMs: 10_650, reportedMs: 10_400, observedAtMs: 400, isPlaying: false), 10_400)
    }

    /// At 1.25x the player reports every 250 ms of wall time a song 312 ms further on. Frames carried
    /// at the speed meet each report where they already are: every 25 ms frame moves the words by
    /// the same 31 ms, with no stall before a report and no leap onto it.
    func testAtOneAndAQuarterSpeedTheWordsKeepPaceBetweenReports() {
        var clock = LyricClockReconciler(initialReportedMs: 20_000, initialObservedAtMs: 0, initialPlaying: true, rate: 1.25)
        let steps = frameSteps(&clock, reportAdvanceMs: 312)
        XCTAssertTrue(clock.isAdvancing)
        XCTAssertTrue(steps.allSatisfy { (29...33).contains($0) }, "every frame moves about 31 ms: \(steps)")

        // Six seconds without a report (the main thread busy): 7.5 s of song is where the speed
        // says it should be, not a seek to wait out.
        let displayed = clock.carriedMs(atMs: 8_000)
        _ = clock.reconcile(displayedMs: displayed, reportedMs: 20_000 + 8 * 312 + 7_500, observedAtMs: 8_000, isPlaying: true)
        XCTAssertTrue(clock.isAdvancing, "still moving: not taken for a seek")
    }

    /// At 2x a report that reaches the lyrics 700 ms after it was taken is 1.4 s of song behind the
    /// words: a late report to hold through, not a seek to rewind to. A real seek still jumps.
    func testAtDoubleSpeedALateReportIsHeldAndASeekStillJumps() {
        var clock = LyricClockReconciler(initialReportedMs: 20_000, initialObservedAtMs: 0, initialPlaying: true, rate: 2)
        // Taken at 0.3 s (20.6 s of song), arriving at 1 s, where the words have reached 22 s.
        XCTAssertEqual(clock.reconcile(displayedMs: 22_000, reportedMs: 20_600, observedAtMs: 1_000, isPlaying: true), 22_000)
        XCTAssertTrue(clock.isAdvancing, "still moving: not taken for a seek")

        var seeking = LyricClockReconciler(initialReportedMs: 20_000, initialObservedAtMs: 0, initialPlaying: true, rate: 2)
        XCTAssertEqual(seeking.reconcile(displayedMs: 22_000, reportedMs: 12_000, observedAtMs: 1_000, isPlaying: true), 12_000)
    }

    func testAtNormalSpeedEveryFrameMovesTheWordsByItsOwnLength() {
        var clock = LyricClockReconciler(initialReportedMs: 20_000, initialObservedAtMs: 0, initialPlaying: true)
        let steps = frameSteps(&clock, reportAdvanceMs: 250)
        XCTAssertEqual(Set(steps), [25])
    }

    /// The speed goes from 0.5x to 2x between two reports: from the next frame on the words move at
    /// 2x, with no slow run up to the report and no leap onto it. Back from 2x to 0.5x they slow at
    /// once, rather than running ahead and waiting at the report for the song.
    func testASpeedChangeBetweenReportsMovesTheWordsAtTheNewSpeedFromTheNextFrame() {
        let faster = stepsAcrossSpeedChange(from: 0.5, to: 2)
        XCTAssertTrue(faster.before.allSatisfy { (12...13).contains($0) }, "every frame moves 12.5 ms at 0.5x: \(faster.before)")
        XCTAssertTrue(faster.after.allSatisfy { (49...51).contains($0) }, "and 50 ms at 2x, the next report's included: \(faster.after)")
        let slower = stepsAcrossSpeedChange(from: 2, to: 0.5)
        XCTAssertTrue(slower.after.allSatisfy { (12...13).contains($0) }, "no frame waits for the song: \(slower.after)")
    }

    /// The speed changes at 1.1 s, between the reports at 1 and 1.25 s: how far each 25 ms frame of
    /// two seconds moved the words, up to the change and after it.
    private func stepsAcrossSpeedChange(from: Double, to: Double) -> (before: [Int], after: [Int]) {
        let changeAtMs = 1_100
        var clock = LyricClockReconciler(initialReportedMs: 20_000, initialObservedAtMs: 0, initialPlaying: true, rate: from)
        func song(_ atMs: Int) -> Int {
            20_000 + Int((Double(min(atMs, changeAtMs)) * from + Double(max(atMs - changeAtMs, 0)) * to).rounded())
        }
        var displayed = 20_000
        var before: [Int] = [], after: [Int] = []
        for frame in 1...80 {
            let now = frame * 25
            var next = max(displayed, clock.carriedMs(atMs: now))
            if now % 250 == 0 {
                next = clock.reconcile(displayedMs: next, reportedMs: song(now), observedAtMs: now, isPlaying: true)
            }
            if now == changeAtMs { clock.changeRate(to, atMs: now) }
            if now <= changeAtMs { before.append(next - displayed) } else { after.append(next - displayed) }
            displayed = next
        }
        return (before, after)
    }

    /// Two seconds of 25 ms frames with a report every 250 ms; how far each frame moved the words.
    private func frameSteps(_ clock: inout LyricClockReconciler, reportAdvanceMs: Int) -> [Int] {
        var displayed = clock.carriedMs(atMs: 0)
        var steps: [Int] = []
        for frame in 1...80 {
            let now = frame * 25
            var next = max(displayed, clock.carriedMs(atMs: now))
            if now % 250 == 0 {
                next = clock.reconcile(displayedMs: next, reportedMs: 20_000 + now / 250 * reportAdvanceMs,
                                       observedAtMs: now, isPlaying: true)
            }
            steps.append(next - displayed)
            displayed = next
        }
        return steps
    }
}

/// Which rows stay lit when vocals overlap (ported from Android's `LyricFocusTest`).
final class LyricFocusTests: XCTestCase {
    private let overlap = [
        LyricLine(timeMs: 1_000, text: "upper", sungUntilMs: 4_000),
        LyricLine(timeMs: 2_000, text: "middle", sungUntilMs: 5_000),
        LyricLine(timeMs: 3_000, text: "lower", sungUntilMs: 6_000),
    ]

    func testUpperLineKeepsAnchorAcrossThreeOverlappingVocals() {
        XCTAssertEqual(LyricFocus.activeRows(overlap, positionMs: 3_500), [0, 1, 2])
    }

    func testAnchorAdvancesExactlyWhenUpperVocalEnds() {
        XCTAssertEqual(LyricFocus.activeRows(overlap, positionMs: 4_000), [1, 2])
        XCTAssertEqual(LyricFocus.activeRows(overlap, positionMs: 5_000), [2])
    }

    func testFinishedMiddleRowDoesNotCutOffLongUpperVocal() {
        var lines = overlap
        lines[1].sungUntilMs = 2_900
        XCTAssertEqual(LyricFocus.activeRows(lines, positionMs: 3_500), [0, 2])
    }

    func testBackgroundVocalKeepsItsParentRowAnchored() {
        let lines = [
            LyricLine(timeMs: 1_000, text: "lead", sungUntilMs: 1_900, background: LyricLine(timeMs: 1_500, text: "echo", sungUntilMs: 3_000)),
            LyricLine(timeMs: 2_000, text: "next", sungUntilMs: 4_000),
        ]
        XCTAssertEqual(LyricFocus.activeRows(lines, positionMs: 2_500), [0, 1])
        XCTAssertEqual(LyricFocus.activeRows(lines, positionMs: 3_000), [1])
    }

    func testPlainLRCAdvancesWithoutInventingAnOverlap() {
        let lines = overlap.map { line -> LyricLine in
            var copy = line
            copy.sungUntilMs = nil
            return copy
        }
        XCTAssertEqual(LyricFocus.activeRows(lines, positionMs: 2_500), [1])
    }

    func testBackwardSeekRecomputesTheAnchor() {
        XCTAssertEqual(LyricFocus.activeRows(overlap, positionMs: 5_500), [2])
        XCTAssertEqual(LyricFocus.activeRows(overlap, positionMs: 1_500), [0])
        XCTAssertEqual(LyricFocus.activeRows(overlap, positionMs: 500), [])
    }

    func testTheScrollRunUpIsTheSilenceBeforeTheNextLineBounded() {
        let lines = [
            LyricLine(timeMs: 1_000, text: "a", sungUntilMs: 1_600),
            LyricLine(timeMs: 2_000, text: "b", sungUntilMs: 2_990),
            LyricLine(timeMs: 3_000, text: "c", sungUntilMs: 3_100),
            LyricLine(timeMs: 9_000, text: "d"),
        ]
        XCTAssertEqual(LyricFocus.scrollLeadMs(lines, positionMs: 1_200), 400)
        XCTAssertEqual(LyricFocus.scrollLeadMs(lines, positionMs: 2_200), 350)
        XCTAssertEqual(LyricFocus.scrollLeadMs(lines, positionMs: 3_200), 800)
        // Before the first line, and on the last, there is nothing to measure.
        XCTAssertEqual(LyricFocus.scrollLeadMs(lines, positionMs: 0), 350)
        XCTAssertEqual(LyricFocus.scrollLeadMs(lines, positionMs: 9_500), 350)
        XCTAssertEqual(LyricFocus.currentIndex(lines, positionMs: 2_500), 1)

        // Lines that don't say when they end: two thirds of the slot, within the same bounds.
        let whole = [LyricLine(timeMs: 1_000, text: "a"), LyricLine(timeMs: 2_500, text: "b"), LyricLine(timeMs: 10_000, text: "c")]
        XCTAssertEqual(LyricFocus.scrollLeadMs(whole, positionMs: 1_200), 500)
        XCTAssertEqual(LyricFocus.scrollLeadMs(whole, positionMs: 3_000), 800)
    }
}

/// The lyrics offset sheet's arithmetic (ported from Android's `LyricsOffsetTest`).
final class LyricsOffsetTests: XCTestCase {

    func testPositiveOffsetDelaysLyrics() {
        XCTAssertEqual(LyricsOffset.adjustedPosition(positionMs: 10_000, offsetMs: 1_500), 8_500)
    }

    func testNegativeOffsetAdvancesLyrics() {
        XCTAssertEqual(LyricsOffset.adjustedPosition(positionMs: 10_000, offsetMs: -1_500), 11_500)
    }

    func testOffsetNeverProducesANegativeLyricClock() {
        XCTAssertEqual(LyricsOffset.adjustedPosition(positionMs: 500, offsetMs: 1_500), 0)
    }

    func testSeekingALyricIncludesItsOffset() {
        XCTAssertEqual(LyricsOffset.seekTarget(lineTimeMs: 10_000, offsetMs: 1_500), 11_500)
        XCTAssertEqual(LyricsOffset.seekTarget(lineTimeMs: 10_000, offsetMs: -1_500), 8_500)
    }

    /// PORTING.md's done-test: +500 ms moves the highlight later.
    func testPlusFiveHundredMillisecondsMovesTheHighlightLater() {
        let lines = [LyricLine(timeMs: 0, text: "a"), LyricLine(timeMs: 10_000, text: "b")]
        let position = 10_200
        XCTAssertEqual(LyricFocus.currentIndex(lines, positionMs: LyricsOffset.adjustedPosition(positionMs: position, offsetMs: 0)), 1)
        // With +500 the line lights 500 ms later: at 10.2 s it is still on the first line…
        XCTAssertEqual(LyricFocus.currentIndex(lines, positionMs: LyricsOffset.adjustedPosition(positionMs: position, offsetMs: 500)), 0)
        // …and moves on at 10.5 s.
        XCTAssertEqual(LyricFocus.currentIndex(lines, positionMs: LyricsOffset.adjustedPosition(positionMs: 10_500, offsetMs: 500)), 1)
    }

    func testTheButtonsStepByATenthOfASecondWithinFiveSeconds() {
        XCTAssertEqual(LyricsOffset.increased(0), 100)
        XCTAssertEqual(LyricsOffset.decreased(0), -100)
        XCTAssertEqual(LyricsOffset.increased(5_000), 5_000)
        XCTAssertEqual(LyricsOffset.decreased(-5_000), -5_000)
        XCTAssertFalse(LyricsOffset.canIncrease(5_000))
        XCTAssertFalse(LyricsOffset.canDecrease(-5_000))
        XCTAssertTrue(LyricsOffset.canIncrease(0))
    }

    func testTheSliderSnapsToSteps() {
        XCTAssertEqual(LyricsOffset.fraction(forOffset: 0), 0.5, accuracy: 0.0001)
        XCTAssertEqual(LyricsOffset.fraction(forOffset: -5_000), 0, accuracy: 0.0001)
        XCTAssertEqual(LyricsOffset.offset(forFraction: 0.5), 0)
        XCTAssertEqual(LyricsOffset.offset(forFraction: 1), 5_000)
        XCTAssertEqual(LyricsOffset.offset(forFraction: 2), 5_000)
        XCTAssertEqual(LyricsOffset.offset(forFraction: 0.5123), 100)
        XCTAssertEqual(LyricsOffset.offset(forFraction: 0.5049), 0)
    }

    func testTheReadoutAlwaysShowsItsSign() {
        let posix = Locale(identifier: "en_US_POSIX")
        XCTAssertEqual(LyricsOffset.formatted(500, locale: posix), "+0.5 s")
        XCTAssertEqual(LyricsOffset.formatted(-1_200, locale: posix), "-1.2 s")
        XCTAssertEqual(LyricsOffset.formatted(0, locale: posix), "+0.0 s")
    }
}
