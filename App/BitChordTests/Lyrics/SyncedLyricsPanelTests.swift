import BitChordCore
import Lyrics
import SwiftUI
import XCTest
@testable import BitChord

/// PORTING.md "Synced lyrics": line and word highlighting, duet sides, backing vocals,
/// instrumental gaps, blur on unfocused lines — the panel's state, its clock and its renderer.
@MainActor
final class SyncedLyricsPanelTests: XCTestCase {
    private let lines = LyricsDemo.wordSynced

    /// A known track shows word-by-word highlighting in time with the music. As the
    /// clock moves through a line the sweep's edge moves across it, word by word, and the lit
    /// copy is only redrawn while the clock is inside the line.
    func testAKnownTrackHighlightsWordByWordInTimeWithTheMusic() throws {
        let line = lines[5] // "Hold on, hold on to me", 15.0 s on
        let layout = LyricTextLayout(text: line.text, typeface: .synced, width: 320)
        XCTAssertGreaterThan(layout.rows.count, 1, "34 pt heavy wraps at phone width")

        // Before the line nothing is lit, after it everything is.
        XCTAssertEqual(line.revealedChars(14_900), 0)
        XCTAssertEqual(line.revealedChars(line.endMs + 1), Float((line.text as NSString).length))

        // Each word lights over its own timing: halfway through "Hold" (15.0–15.45 s) is two
        // letters in, and the edge advances monotonically across the first row.
        XCTAssertEqual(line.revealedChars(15_225), 2, accuracy: 0.01)
        var previous: CGFloat = -1
        for position in stride(from: 15_000, through: 16_300, by: 50) {
            let revealed = line.revealedChars(position)
            guard let row = layout.rows.firstIndex(where: { Float($0.characters.upperBound) >= revealed }), row == 0 else { continue }
            let edge = layout.sweepEdge(revealed: revealed, row: 0)
            XCTAssertGreaterThanOrEqual(edge, previous, "the highlight never steps backwards (\(position) ms)")
            previous = edge
        }
        // "on," starts the moment "Hold" ends, so the edge is already past the space.
        XCTAssertEqual(line.revealedChars(15_450), 5)
        XCTAssertEqual(layout.sweepEdge(revealed: 5, row: 0), layout.x(ofBoundary: 5, row: 0), accuracy: 0.5)
        XCTAssertGreaterThan(layout.x(ofBoundary: 5, row: 0), layout.x(ofBoundary: 4, row: 0), "\"Hold\" is fully lit as it ends")

        // The renderer follows the frame clock.
        let clock = LyricFrameClock()
        clock.now = { 100 }
        clock.reset(positionMs: 15_225, isPlaying: false)
        let view = LyricLineUIView(frame: CGRect(x: 0, y: 0, width: 340, height: 200))
        view.configure(line: line, style: LyricVoiceStyle(typeface: .synced, room: 10, feather: true), rightToLeftLayout: false,
                       dimAlpha: LyricRowStyle.unsungAlpha, glowAlpha: 0.62, clock: clock, animated: false)
        view.layoutIfNeeded()
        XCTAssertEqual(view.fittingSize(forWidth: 340).height, layout.size.height + 20, accuracy: 2)
        let renderer = UIGraphicsImageRenderer(size: view.bounds.size)
        let image = renderer.image { view.layer.render(in: $0.cgContext) }
        XCTAssertGreaterThan(image.size.width, 0)
    }

    func testThePlayingRowIsTrackedAndThePageLeadsItByTheRunUp() {
        let model = LyricsPanelModel()
        model.setLines(lines)
        XCTAssertTrue(model.isSynced)

        model.update(positionMs: 2_500)
        XCTAssertEqual(model.activeRows, [1])
        XCTAssertEqual(model.scrollLine, 1)
        XCTAssertTrue(model.isActive(1))
        XCTAssertEqual(model.offset(of: 4), 3)

        // With a breath before the next line (this one ends at 23,200, the next lands at 23,600), the
        // page is already heading for it while the brightness stays on the line it left.
        model.update(positionMs: 23_450)
        XCTAssertEqual(model.scrollLine, 6)
        XCTAssertEqual(model.leadLine, 7)
        XCTAssertEqual(model.focusLine, 7)

        // As on Apple Music, the line the page is heading for lights as the page sets off, and the
        // line it leaves dims then, not when the next one lands.
        XCTAssertFalse(model.isActive(6))
        XCTAssertTrue(model.isActive(7))

        // On fast singing the run-up starts before this line is done (it ends at 4,600, the next
        // lands at 4,800): the page leaves 350 ms ahead of the next line, as on Android, so the move
        // ends as the words land. This line stays lit until its last word is over.
        model.update(positionMs: 4_400)
        XCTAssertEqual(model.leadLine, 1)
        model.update(positionMs: 4_450)
        XCTAssertEqual(model.scrollLine, 1)
        XCTAssertEqual(model.leadLine, 2, "the page is on its way while the last word is sung")
        XCTAssertTrue(model.isActive(1), "a line is not dimmed while it is still being sung")
        XCTAssertTrue(model.isActive(2))
        XCTAssertEqual(model.offset(of: 1), 0, "a row counts as sung only once the next line lands")
        model.update(positionMs: 4_600)
        XCTAssertFalse(model.isActive(1))
        XCTAssertTrue(model.isActive(2))
        XCTAssertEqual(model.distance(of: 1), -1, "the line just left falls off with the page")

        // A line lit whole, not word by word, is the line the page is on from the run-up (a third
        // of the 2 s slot here), but holds its words back until it starts: lit ahead of its stamp
        // it would read as sung early. The line before it stays lit until then.
        let whole = LyricsPanelModel()
        whole.setLines([LyricLine(timeMs: 1_000, text: "first"), LyricLine(timeMs: 3_000, text: "second")])
        whole.update(positionMs: 2_300)
        XCTAssertEqual(whole.leadLine, 0)
        whole.update(positionMs: 2_400)
        XCTAssertEqual(whole.leadLine, 1, "the page is on its way")
        XCTAssertTrue(whole.isActive(0))
        XCTAssertTrue(whole.isActive(1))
        XCTAssertFalse(whole.hasStarted(1))
        whole.update(positionMs: 3_000)
        XCTAssertFalse(whole.isActive(0))
        XCTAssertTrue(whole.isActive(1))
        XCTAssertTrue(whole.hasStarted(1))

        // The answering vocal keeps its line active past the lead's own last word.
        model.update(positionMs: 8_200)
        XCTAssertEqual(model.activeRows, [2, 3], "the line with a backing vocal is still sung as the gap opens")
    }

    /// A short line past a pause: the page never goes back for it.
    func testThePageNeverGoesBackForAShortLine() {
        func sung(_ at: Int, _ end: Int, _ text: String) -> LyricLine {
            LyricLine(timeMs: at, text: text, words: [LyricWord(startMs: at, endMs: end, text: text)])
        }
        let short = LyricsPanelModel()
        short.setLines([sung(9_000, 10_000, "p"), sung(10_300, 10_500, "n"), sung(10_500, 12_000, "q")])
        var furthest = -1
        for position in stride(from: 9_900, through: 11_000, by: 16) {
            short.update(positionMs: position)
            XCTAssertGreaterThanOrEqual(short.leadLine, furthest, "the page went back at \(position) ms")
            furthest = max(furthest, short.leadLine)
        }
        XCTAssertEqual(furthest, 2)

        // After a long pause the run-up is 800 ms, longer than the short line lit whole: the page
        // heads for it, not past it to the next.
        let paused = LyricsPanelModel()
        paused.setLines([
            LyricLine(timeMs: 1_000, text: "held", sungUntilMs: 3_800),
            LyricLine(timeMs: 5_000, text: "short"),
            LyricLine(timeMs: 5_500, text: "after"),
            LyricLine(timeMs: 9_000, text: "last"),
        ])
        furthest = -1
        for position in stride(from: 3_000, through: 6_000, by: 16) {
            paused.update(positionMs: position)
            XCTAssertGreaterThanOrEqual(paused.leadLine, furthest, "the page went back at \(position) ms")
            if (4_200..<5_000).contains(position) { XCTAssertEqual(paused.leadLine, 1, "at \(position) ms") }
            furthest = max(furthest, paused.leadLine)
        }
        XCTAssertEqual(furthest, 2)
    }

    func testInstrumentalBreaksDuetSidesAndBackingVocals() {
        let model = LyricsPanelModel()
        model.setLines(lines)
        XCTAssertTrue(model.isDuet, "a song naming a second voice is laid out in two lanes")
        model.update(positionMs: 10_000)
        XCTAssertEqual(model.scrollLine, 3)
        XCTAssertTrue(lines[3].isGap, "the break is the playing row")

        let backing = try! XCTUnwrap(lines[2].background).withoutBracketPunctuation()
        XCTAssertEqual(backing.text, "calling me home")
        XCTAssertEqual(backing.words.map(\.text), ["calling", "me", "home"], "the sweep still finds each word")

        let single = LyricsPanelModel()
        single.setLines(LyricsDemo.japanese)
        XCTAssertFalse(single.isDuet)
        let plain = LyricsPanelModel()
        plain.setLines(LyricsDemo.plain)
        XCTAssertFalse(plain.isSynced)
        plain.update(positionMs: 5_000)
        XCTAssertEqual(plain.activeRows, [], "plain lyrics don't follow the song")
    }

    func testUnfocusedLinesFallAwayAndBlurUnlessBrowsingOrSwitchedOff() {
        XCTAssertEqual(LyricRowStyle.alpha(synced: true, active: true, browsing: false, distance: 0), 1)
        XCTAssertEqual(LyricRowStyle.alpha(synced: true, active: false, browsing: false, distance: 1), 0.8)
        XCTAssertEqual(LyricRowStyle.alpha(synced: true, active: false, browsing: false, distance: 4), 0.46)
        XCTAssertEqual(LyricRowStyle.alpha(synced: true, active: false, browsing: false, distance: 5), 0.46)
        XCTAssertEqual(LyricRowStyle.alpha(synced: true, active: false, browsing: false, distance: -9), 0.46)
        XCTAssertEqual(LyricRowStyle.blur(synced: true, active: false, browsing: false, distance: 5, blurEnabled: true), 2.4,
                       "the blur's last step stands for every row past it")
        XCTAssertEqual(LyricRowStyle.alpha(synced: true, active: false, browsing: true, distance: 3), 0.8, "reading by hand flattens the stack")
        XCTAssertEqual(LyricRowStyle.alpha(synced: false, active: false, browsing: false, distance: 3), 0.95)

        XCTAssertEqual(LyricRowStyle.blur(synced: true, active: false, browsing: false, distance: 4, blurEnabled: true), 2.4)
        XCTAssertEqual(LyricRowStyle.blur(synced: true, active: true, browsing: false, distance: 0, blurEnabled: true), 0)
        XCTAssertEqual(LyricRowStyle.blur(synced: true, active: false, browsing: true, distance: 4, blurEnabled: true), 0)
        XCTAssertEqual(LyricRowStyle.blur(synced: true, active: false, browsing: false, distance: 4, blurEnabled: false), 0)

        XCTAssertEqual(LyricRowStyle.scale(pressed: true, active: true), 0.96)
        XCTAssertEqual(LyricRowStyle.scale(pressed: false, active: false), 0.98)
        XCTAssertEqual(LyricRowStyle.tailAlpha(sung: false), 0.45)
        XCTAssertEqual(LyricRowStyle.litAlpha(synced: true, sung: false, active: false), 0.45)
        XCTAssertEqual(LyricRowStyle.litAlpha(synced: false, sung: false, active: false), 1)
    }

    func testTheClockCarriesAReportForwardAndJumpsOnASeek() {
        var now: CFTimeInterval = 10
        let clock = LyricFrameClock()
        clock.now = { now }
        clock.isRunnable = false
        clock.reset(positionMs: 1_000, isPlaying: true)
        now += 0.2
        clock.advance(to: now)
        XCTAssertEqual(clock.positionMs, 1_200, "a frame carries the last report forward")
        // A late report slightly behind the display is a delivery delay, not a seek: held.
        clock.report(positionMs: 1_150, isPlaying: true)
        XCTAssertEqual(clock.positionMs, 1_200)
        // A real seek jumps at once.
        now += 0.05
        clock.report(positionMs: 40_000, isPlaying: true)
        XCTAssertEqual(clock.positionMs, 40_000)
        // Pausing settles on the report.
        clock.report(positionMs: 39_900, isPlaying: false)
        XCTAssertEqual(clock.positionMs, 39_900)
        XCTAssertFalse(clock.isTicking)
    }

    func testThePanelRendersEveryState() {
        let settings = makeTestSettings()
        let clock = LyricFrameClock()
        clock.reset(positionMs: 15_900, isPlaying: false)
        let translation = LyricsTranslationController()
        for (lines, looking) in [(LyricsDemo.wordSynced, false), (LyricsDemo.plain, false), ([], true), ([], false)] {
            let host = renderLyricsView(
                LyricsPanelContent(lines: lines, subLines: nil, looking: looking, trackKey: "t", clock: clock, isPlaying: false, translation: translation, onSeek: { _ in }),
                settings: settings
            )
            XCTAssertNotNil(host.view)
            if lines == LyricsDemo.wordSynced {
                XCTAssertFalse(host.view.lyricsDescendants(of: LyricLineUIView.self).isEmpty, "lines are drawn by the lyric renderer")
            }
        }
        // The entry view on its own: no player, no session injected.
        renderLyricsView(LyricsPanel(), settings: settings)
    }

    /// SwiftUI measures a line from inside its own update. A commit there lays out the screen a
    /// second time within that update, which aborts the app (a crash on the owner's iPad while the
    /// lyrics offset was being changed), so drawing a line must leave committing to the run loop.
    func testDrawingALineNeverCommitsLayerChangesItself() throws {
        let view = hostedLineView()
        let clock = LyricFrameClock()
        let selector = #selector(CATransaction.commit as () -> Void)
        let method = try XCTUnwrap(class_getClassMethod(CATransaction.self, selector))
        let original = method_getImplementation(method)
        typealias Commit = @convention(c) (AnyObject, Selector) -> Void
        var commits = 0
        let counting: @convention(block) (AnyObject) -> Void = { target in
            commits += 1
            unsafeBitCast(original, to: Commit.self)(target, selector)
        }
        method_setImplementation(method, imp_implementationWithBlock(counting))
        defer { method_setImplementation(method, original) }
        CATransaction.begin()
        CATransaction.commit()
        XCTAssertEqual(commits, 1, "commits are being counted")

        commits = 0
        let style = LyricVoiceStyle(typeface: .synced, feather: true)
        // Before, during and after one line, then on to the next, as an offset change moves them.
        for (index, position) in [(5, 14_000), (5, 15_225), (5, 15_900), (5, 60_000), (6, 60_000)] {
            clock.reset(positionMs: position, isPlaying: false)
            view.configure(line: lines[index], style: style, rightToLeftLayout: false,
                           dimAlpha: index == 5 ? LyricRowStyle.unsungAlpha : 1, glowAlpha: index == 5 ? 0.62 : 0,
                           clock: clock, animated: false)
            _ = view.fittingSize(forWidth: 340)
            view.layoutSubviews()
            view.lyricClockDidTick(position)
        }
        XCTAssertEqual(commits, 0)
    }

    // MARK: The line's own crossfades

    /// Hosts a `LyricLineUIView` in a key window, the way the panel does, so Core Animation
    /// actually renders its fades and the presentation layers sample right.
    private func hostedLineView() -> LyricLineUIView {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let view = LyricLineUIView(frame: CGRect(x: 0, y: 0, width: 340, height: 90))
        window.addSubview(view)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return view
    }

    /// A line-synced line's brightness (the "lit" state carried by the dim copy,
    /// Android's default spring) crossfades instead of popping. The inert fade this replaces —
    /// a Core Animation action with no start or end — lands the new brightness in one frame,
    /// which is the sharp step a listener sees when a line starts.
    func testALineSyncedLinesBrightnessCrossfadesInsteadOfPopping() async throws {
        let view = hostedLineView()
        // Keep the presentation tree alive across suspension points.
        let window = try XCTUnwrap(view.window)
        defer { window.isHidden = true }
        let style = LyricVoiceStyle(typeface: .plain, room: 0, sweeps: false, rises: false)
        let line = LyricsDemo.japanese[2] // 遠い波の音が窓をたたく朝, line-synced
        view.configure(line: line, style: style, rightToLeftLayout: false,
                       dimAlpha: LyricRowStyle.unsungAlpha, glowAlpha: 0, clock: nil, animated: false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(view.layer.sublayers?.count ?? 0, 4, "the dim, bloom, lit and particle copies")
        let dim = view.layer.sublayers![0] as CALayer
        let glow = view.layer.sublayers![1] as CALayer
        XCTAssertEqual(dim.opacity, Float(LyricRowStyle.unsungAlpha), accuracy: .ulpOfOne, "the unsung line starts dim")

        // The line starts: its brightness rises on the spring, not in one frame.
        view.configure(line: line, style: style, rightToLeftLayout: false,
                       dimAlpha: 1, glowAlpha: 0, clock: nil, animated: true)
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(50))
        let mid = dim.presentation()?.opacity ?? 1
        XCTAssertGreaterThan(mid, 0.46, "still rising from the unsung tail (\(mid))")
        XCTAssertLessThan(mid, 0.99, "not there yet at 50 ms (\(mid))")
        await waitUntil("the fade settles") { dim.presentation()?.opacity ?? 1 >= 0.999 }
        XCTAssertEqual(dim.opacity, 1 as Float)

        // The bloom crossfades the same way (a held note's glow): held at 1.0 first, then
        // fifty ms into its 420 ms fade down to 0.62 it is already partway down — mid-fade,
        // not the 0.62 an inert action would land in the first frame.
        view.configure(line: LyricsDemo.wordSynced[5], style: style, rightToLeftLayout: false,
                       dimAlpha: 1, glowAlpha: 1, clock: nil, animated: false)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(glow.opacity, 1, "the bloom starts held at full")
        view.configure(line: LyricsDemo.wordSynced[5], style: style, rightToLeftLayout: false,
                       dimAlpha: 1, glowAlpha: LyricRowStyle.glowAlpha, clock: nil, animated: true)
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(50))
        let glowMid = glow.presentation()?.opacity ?? 0.62
        XCTAssertGreaterThanOrEqual(glowMid, 0.62, "the bloom is on its way down, not stepped (\(glowMid))")
        XCTAssertLessThan(glowMid, 0.999, "and not landed yet (\(glowMid))")
        await waitUntil("the bloom fades down to its rest strength") { glow.presentation()?.opacity ?? 1 <= 0.621 }
        XCTAssertEqual(glow.opacity, Float(LyricRowStyle.glowAlpha))
    }

    /// With the fade off (Reduce Motion, or a layout pass), the brightness lands at once.
    func testABrightnessChangeWithoutAnimationLandsAtOnce() {
        let view = hostedLineView()
        let style = LyricVoiceStyle(typeface: .plain, room: 0, sweeps: false, rises: false)
        view.configure(line: LyricsDemo.japanese[2], style: style, rightToLeftLayout: false,
                       dimAlpha: LyricRowStyle.unsungAlpha, glowAlpha: 0, clock: nil, animated: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        view.configure(line: LyricsDemo.japanese[2], style: style, rightToLeftLayout: false,
                       dimAlpha: 1, glowAlpha: 0, clock: nil, animated: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        let dim = view.layer.sublayers![0] as CALayer
        XCTAssertEqual(dim.presentation()?.opacity ?? 0, 1, accuracy: 0.001, "no fade when animated is false")
    }

    // MARK: The sweep's edge

    /// No line shows through the letter being sung. The soft edge's erase stopped
    /// exactly at the edge, where the lit copy's clip stops too, so the pixel the edge cuts kept
    /// part of the lit copy and shone as a thin bright line inside the dimmer letter. Across a held
    /// word, at many sub-pixel phases of the edge, how lit the letters are only ever falls through
    /// the soft edge, never rises again. The soft edge is centred on the singing, so the scan goes
    /// from behind where the fade begins (up to 15 pt back) to past where it ends.
    func testNoLineShowsThroughTheLetterBeingSung() throws {
        // The second "on" is held from 16.35 s to 18.75 s.
        let line = try XCTUnwrap(lines.first { $0.text == "Hold on, hold on to me" })
        let (view, clock) = sweepView()
        var seams: [String] = []
        var checked = 0
        // Fully lit pixels actually read, so a lit copy that drew nothing can't pass.
        var litPixels = 0
        for position in stride(from: 16_400, to: 18_700, by: 97) {
            let frame = sweepFrame(view, line, clock, at: position)
            let layout = view.textLayout(forWidth: view.bounds.width)
            let revealed = line.revealedChars(position)
            // The row the renderer softens: none while the edge sits on a wrap.
            guard let index = layout.rows.firstIndex(where: { Float($0.characters.upperBound) > revealed && Float($0.characters.lowerBound) < revealed }) else { continue }
            let row = layout.rows[index]
            let room = LyricsPanelMetrics.glowRoom
            let edge = layout.sweepEdge(revealed: revealed, row: index, spans: line.wordSpans) + room
            checked += 1
            for y in Int((row.top + room - 6) * frame.scale)..<Int((row.bottom + room) * frame.scale) {
                var last: Double?
                for x in Int((edge - 24) * frame.scale)..<Int((edge + 34) * frame.scale) {
                    guard let lit = frame.fraction(x, y) else { last = nil; continue }
                    if lit > 0.9 { litPixels += 1 }
                    if let last, lit > last + 0.06, lit > 0.08 {
                        seams.append("\(position) ms: \(Int(lit * 100))% lit after \(Int(last * 100))% at x \(x), y \(y)")
                        break
                    }
                    last = lit
                }
            }
        }
        XCTAssertGreaterThan(checked, 10, "the edge is measured through the held word")
        XCTAssertGreaterThan(litPixels, 100, "the lit copy is drawn and read")
        XCTAssertEqual(seams.count, 0, "the lit copy brightens again at the edge: \(seams.prefix(4))")
    }

    /// As the sweep reaches the end of a row, the row's last letter is lit by the sweep
    /// itself. The soft edge kept the last letter of each row partly dark until the row was done,
    /// then it came on in one frame, as the line handed over. The part of the fade behind the edge
    /// shrinks to nothing at the row's end, so the letters behind the edge are whole as the last
    /// letter is reached.
    func testTheSweepLightsARowsLastLetterBeforeItMovesOn() throws {
        // It wraps: a row's end inside the line, and the line's own.
        let line = try XCTUnwrap(lines.first { $0.text == "Like a lighthouse in the dark" })
        let (view, clock) = sweepView()
        let room = LyricsPanelMetrics.glowRoom
        _ = sweepFrame(view, line, clock, at: line.timeMs)
        let layout = view.textLayout(forWidth: view.bounds.width)
        XCTAssertGreaterThan(layout.rows.count, 1)
        for (index, row) in layout.rows.enumerated() {
            guard !row.characters.isEmpty else {
                XCTFail("row \(index) holds only whitespace")
                continue
            }
            // A frame before the word that ends the row is done.
            // Found from the layout, not assumed: which word ends a row depends on the width.
            guard let word = line.wordSpans.firstIndex(where: { $0.upperBound == row.characters.upperBound }), line.words.indices.contains(word) else {
                XCTFail("row \(index) ends inside a word")
                continue
            }
            let position = line.words[word].endMs - 1
            let frame = sweepFrame(view, line, clock, at: position)
            let letter = layout.box(ofCharacter: row.characters.upperBound - 1).offsetBy(dx: room, dy: room)
            let edge = layout.sweepEdge(revealed: line.revealedChars(position), row: index, spans: line.wordSpans) + room
            guard edge - 1 > letter.minX else {
                XCTFail("row \(index), \(position) ms: the sweep's edge (\(edge)) is not on the row's last letter (\(letter))")
                continue
            }
            var lit: [Double] = []
            for y in Int((letter.minY - 3) * frame.scale)..<Int(letter.maxY * frame.scale) {
                for x in Int(letter.minX * frame.scale)..<Int((edge - 1) * frame.scale) {
                    if let fraction = frame.fraction(x, y) { lit.append(fraction) }
                }
            }
            XCTAssertGreaterThan(lit.count, 50, "row \(index): the letter is measured")
            let mean = lit.reduce(0, +) / Double(max(lit.count, 1))
            XCTAssertGreaterThan(mean, 0.9, "row \(index), \(position) ms: its last letter is lit as the sweep reaches it (\(Int(mean * 100))%)")
        }
    }

    /// The soft edge is centred on the singing: a quarter of the way through a word the lit copy is
    /// whole well behind the edge (25 to 17 pt back), about half lit at the edge, and gone well
    /// ahead (17 to 25 pt on), falling steadily between. With the whole fade ahead of the singing
    /// the middle of it showed about 15 pt early; narrowed to fit the row, the edge cut through a
    /// letter like a line.
    func testTheSoftEdgeIsCentredOnTheSinging() throws {
        let line = try XCTUnwrap(lines.first { $0.text == "Like a lighthouse in the dark" })
        let (view, clock) = sweepView()
        let room = LyricsPanelMetrics.glowRoom
        _ = sweepFrame(view, line, clock, at: line.timeMs)
        let layout = view.textLayout(forWidth: view.bounds.width)
        let row = try XCTUnwrap(layout.rows.first)
        // The widest word on the first row: found from the layout, so the row's break doesn't matter.
        let onRow = line.wordSpans.indices.filter { line.wordSpans[$0].lowerBound >= row.characters.lowerBound && line.wordSpans[$0].upperBound <= row.characters.upperBound }
        let word = try XCTUnwrap(onRow.max { layout.span(line.wordSpans[$0], row: 0).to - layout.span(line.wordSpans[$0], row: 0).from < layout.span(line.wordSpans[$1], row: 0).to - layout.span(line.wordSpans[$1], row: 0).from })
        let (from, to) = layout.span(line.wordSpans[word], row: 0)
        let position = line.words[word].startMs + (line.words[word].endMs - line.words[word].startMs) / 4
        let frame = sweepFrame(view, line, clock, at: position)
        let edge = layout.sweepEdge(revealed: line.revealedChars(position), row: 0, spans: line.wordSpans) + room
        XCTAssertEqual(edge, from + room + (to - from) / 4, accuracy: 0.5, "a quarter of the way across the word")
        // The fade is its full 30 pt and nothing has shrunk it: room on the row both sides of the edge.
        XCTAssertGreaterThanOrEqual(edge - room - row.left, 30, "the fade has grown to its width")
        XCTAssertGreaterThanOrEqual(row.right + room - edge, 25, "the row runs well past the edge")
        func lit(_ x0: CGFloat, _ x1: CGFloat) -> (count: Int, mean: Double) {
            var seen: [Double] = []
            for y in Int((row.top + room) * frame.scale)..<Int((row.bottom + room) * frame.scale) {
                for x in Int((edge + x0) * frame.scale)..<Int((edge + x1) * frame.scale) {
                    if let fraction = frame.fraction(x, y) { seen.append(fraction) }
                }
            }
            return (seen.count, seen.reduce(0, +) / Double(max(seen.count, 1)))
        }
        let behind = lit(-25, -17)
        let atEdge = lit(-4, 4)
        let ahead = lit(17, 25)
        XCTAssertGreaterThan(min(behind.count, atEdge.count, ahead.count), 5, "letters on every side of the edge are measured")
        XCTAssertGreaterThan(behind.mean, 0.9, "well behind the edge the letters are lit whole (\(Int(behind.mean * 100))%)")
        XCTAssertEqual(atEdge.mean, 0.5, accuracy: 0.15, "at the edge the lit copy is about half lit (\(Int(atEdge.mean * 100))%)")
        XCTAssertLessThan(ahead.mean, 0.05, "well ahead of the edge the letters are dim (\(Int(ahead.mean * 100))%)")
        // Six-point strips across the fade, 15 pt back to 15 pt ahead: about 90, 70, 50, 30, 10 %.
        let steps = stride(from: -15 as CGFloat, to: 15, by: 6).map { lit($0, $0 + 6) }
        XCTAssertGreaterThan(steps.map(\.count).min() ?? 0, 5, "the fade is measured across its width")
        for (earlier, later) in zip(steps, steps.dropFirst()) {
            XCTAssertGreaterThan(earlier.mean, later.mean + 0.1, "the fade falls steadily (\(steps.map { Int($0.mean * 100) })%)")
        }
    }

    /// Where the soft edge's fade sits, from the layout alone. The edge is 40 pt into a wide row,
    /// so the fade's 30 pt are grown in and 15 pt of it fit behind the edge and ahead.
    func testTheSoftEdgeGeometry() throws {
        let layout = LyricTextLayout(text: "Like a lighthouse in the dark", typeface: .synced, width: 900)
        let row = try XCTUnwrap(layout.rows.first)
        XCTAssertGreaterThan(row.right - row.left, 80, "wide enough for the cases below")
        func fade(_ edge: CGFloat, ahead: CGFloat = 0.5) -> (start: CGFloat, lead: CGFloat, width: CGFloat) {
            layout.featheredEdge(edge: edge, row: 0, feather: 30, ahead: ahead)
        }

        let mid = fade(row.left + 40)
        XCTAssertEqual(mid.width, 30, accuracy: 0.001)
        XCTAssertEqual(mid.start, row.left + 25, accuracy: 0.001, "the fade begins 15 pt behind the edge")
        XCTAssertEqual(mid.lead, row.left + 55, accuracy: 0.001, "and the lit copy is cut 15 pt ahead")

        // The part behind the edge shrinks over the row's last stretch: 6 pt from the end, 6 pt behind.
        let nearEnd = fade(row.right - 6)
        XCTAssertEqual(nearEnd.start, row.right - 12, accuracy: 0.001)
        XCTAssertEqual(nearEnd.lead, row.right, accuracy: 0.001, "the lit copy is never cut past the row")
        let atEnd = fade(row.right)
        XCTAssertEqual(atEnd.start, row.right, accuracy: 0.001, "the row is lit whole as its last letter is reached")
        XCTAssertEqual(atEnd.lead, row.right, accuracy: 0.001)

        // The fade grows in over the row's first stretch: 4 pt in it is 4 pt wide, half of it behind.
        let intoRow = fade(row.left + 4)
        XCTAssertEqual(intoRow.width, 4, accuracy: 0.001)
        XCTAssertEqual(intoRow.start, row.left + 2, accuracy: 0.001)
        XCTAssertEqual(intoRow.lead, row.left + 6, accuracy: 0.001)

        // All of it ahead is the old geometry: whole up to the edge.
        let allAhead = fade(row.left + 40, ahead: 1)
        XCTAssertEqual(allAhead.start, row.left + 40, accuracy: 0.001)
        XCTAssertEqual(allAhead.lead, row.left + 70, accuracy: 0.001)

        // A row narrower than the fade starts unlit, not part lit in its first frame, and the lit
        // copy never runs past the row's end.
        let narrow = LyricTextLayout(text: "I", typeface: .synced, width: 320)
        let only = try XCTUnwrap(narrow.rows.first)
        XCTAssertLessThan(only.right - only.left, 30)
        XCTAssertGreaterThanOrEqual(only.right - only.left, 6, "room for 2 pt behind and 4 pt of fade, so neither is cut short by the row's end")
        let unlit = narrow.featheredEdge(edge: only.left, row: 0, feather: 30, ahead: 0.5)
        XCTAssertEqual(unlit.start, only.left, accuracy: 0.001)
        XCTAssertEqual(unlit.lead, only.left, accuracy: 0.001)
        XCTAssertEqual(unlit.width, 0, accuracy: 0.001)
        let partWay = narrow.featheredEdge(edge: only.left + 4, row: 0, feather: 30, ahead: 0.5)
        XCTAssertEqual(partWay.width, 4, accuracy: 0.001)
        XCTAssertEqual(partWay.start, only.left + 2, accuracy: 0.001, "half of the 4 pt fade is behind the edge")
        XCTAssertEqual(partWay.lead, only.left + 6, accuracy: 0.001, "and the other half ahead")

        // Right to left the same fade runs the other way: the lit copy is cut ahead of the edge in
        // reading order, which is to its left.
        let hebrew = LyricTextLayout(text: "שלום לכולם בעולם הזה", typeface: .synced, width: 900)
        XCTAssertTrue(hebrew.rightToLeftText, "the text reads right to left")
        let rtlRow = try XCTUnwrap(hebrew.sweepRuns.first)
        XCTAssertGreaterThan(rtlRow.right - rtlRow.left, 80, "wide enough for the cases below")
        let rtlMid = hebrew.featheredEdge(edge: rtlRow.right - 40, row: 0, feather: 30, ahead: 0.5)
        XCTAssertEqual(rtlMid.width, 30, accuracy: 0.001)
        XCTAssertEqual(rtlMid.start, rtlRow.right - 40 + 15, accuracy: 0.001, "the fade begins 15 pt behind the edge, to its right")
        XCTAssertEqual(rtlMid.lead, rtlRow.right - 40 - 15, accuracy: 0.001, "and the lit copy is cut 15 pt ahead, to its left")
        // 6 pt from the row's end (its left): 6 pt behind the edge, and the cut stops at the row.
        let rtlEnd = hebrew.featheredEdge(edge: rtlRow.left + 6, row: 0, feather: 30, ahead: 0.5)
        XCTAssertEqual(rtlEnd.start, rtlRow.left + 12, accuracy: 0.001)
        XCTAssertEqual(rtlEnd.lead, rtlRow.left, accuracy: 0.001, "the lit copy is never cut past the row")
    }

    /// At a row's end the feather keeps its width: the lead stops at the row's edge, but the fade
    /// still runs its full 30 pt, so the last letter fades towards the row's end rather than being
    /// cut off or squeezed (Android's gradient keeps its width where the clip is cut short by the
    /// end of the row). With the edge 10 pt inside the row's last letter, the fade runs from 10 pt
    /// behind the edge to 20 ahead, so the strip between the edge and the row's end goes from about
    /// 67% lit to about 33%. Squeezed into the 10 pt left, it would reach nothing by the end.
    func testTheFeatherKeepsItsWidthAtARowsEnd() throws {
        let line = try XCTUnwrap(lines.first { $0.text == "Like a lighthouse in the dark" })
        let (view, clock) = sweepView()
        let room = LyricsPanelMetrics.glowRoom
        _ = sweepFrame(view, line, clock, at: line.timeMs)
        let layout = view.textLayout(forWidth: view.bounds.width)
        let row = try XCTUnwrap(layout.rows.first)
        let word = try XCTUnwrap(line.wordSpans.firstIndex { $0.upperBound == row.characters.upperBound })
        let (from, to) = layout.span(line.wordSpans[word], row: 0)
        XCTAssertGreaterThan(to - from, 20)
        let through = Double(to - from - 10) / Double(to - from)
        let position = line.words[word].startMs + Int(Double(line.words[word].endMs - line.words[word].startMs) * through)
        let frame = sweepFrame(view, line, clock, at: position)
        let edge = layout.sweepEdge(revealed: line.revealedChars(position), row: 0, spans: line.wordSpans) + room
        XCTAssertEqual(edge, row.right + room - 10, accuracy: 1, "the edge is 10 pt short of the row's end")
        var lit: [Double] = []
        for y in Int((row.top + room) * frame.scale)..<Int((row.bottom + room) * frame.scale) {
            for x in Int((edge + 1) * frame.scale)..<Int((row.right + room - 1) * frame.scale) {
                if let fraction = frame.fraction(x, y) { lit.append(fraction) }
            }
        }
        XCTAssertGreaterThan(lit.count, 5, "the row's last points are measured")
        let mean = lit.reduce(0, +) / Double(max(lit.count, 1))
        XCTAssertEqual(mean, 0.5, accuracy: 0.12, "the last letter fades from about two thirds lit to a third (\(Int(mean * 100))%)")
        var last: [Double] = []
        for y in Int((row.top + room) * frame.scale)..<Int((row.bottom + room) * frame.scale) {
            for x in Int((row.right + room - 7) * frame.scale)..<Int((row.right + room - 1) * frame.scale) {
                if let fraction = frame.fraction(x, y) { last.append(fraction) }
            }
        }
        XCTAssertGreaterThan(last.count, 3, "the row's last 6 points are measured")
        let tail = last.reduce(0, +) / Double(max(last.count, 1))
        XCTAssertGreaterThan(tail, 0.3, "the fade has not been squeezed to nothing by the row's end (\(Int(tail * 100))%)")
    }

    /// Inside a word the edge moves at one pace (Android's `horizontalAt`): a quarter of the way
    /// through the word's time it is a quarter of the way across the word's width, whatever the
    /// letters under it. Read letter by letter it crossed a "w" in the time of an "i", a wobble a
    /// held note made plain. The space after a word still goes letter by letter.
    func testTheSweepCrossesAWordAtOnePace() throws {
        let line = try XCTUnwrap(lines.first { $0.text == "Like a lighthouse in the dark" })
        let layout = LyricTextLayout(text: line.text, typeface: .synced, width: 900)
        XCTAssertEqual(layout.rows.count, 1)
        let word = line.wordSpans[2]
        XCTAssertEqual((line.text as NSString).substring(with: NSRange(location: word.lowerBound, length: word.count)), "lighthouse")
        let (from, to) = layout.span(word, row: 0)
        for quarter in 1...3 {
            let revealed = Float(word.lowerBound) + Float(word.count) * Float(quarter) / 4
            XCTAssertEqual(layout.sweepEdge(revealed: revealed, row: 0, spans: line.wordSpans), from + (to - from) * CGFloat(quarter) / 4, accuracy: 0.5, "quarter \(quarter)")
        }
        // One letter in, the paced edge is past the letter's own edge: an "l" is narrower than a
        // tenth of its word.
        let afterL = Float(word.lowerBound) + 1
        XCTAssertGreaterThan(layout.sweepEdge(revealed: afterL, row: 0, spans: line.wordSpans), layout.sweepEdge(revealed: afterL, row: 0) + 2)
        let space = Float(word.upperBound) + 0.5
        XCTAssertEqual(layout.sweepEdge(revealed: space, row: 0, spans: line.wordSpans), layout.sweepEdge(revealed: space, row: 0), accuracy: 0.01)
    }

    /// The strip over the scrubber cuts a long line at an ellipsis, and its sweep waits there while
    /// the hidden words are sung. Waiting, the row is lit whole (the fade has run
    /// off the end of the row), not held part dark at a soft edge for the rest of the line.
    func testARowCutForAnEllipsisIsLitWholeAtTheCut() throws {
        let line = try XCTUnwrap(lines.first { $0.text == "Like a lighthouse in the dark" })
        let strip = LyricVoiceStyle(typeface: .strip, room: 0, sweeps: true, rises: false, feather: true, maxLines: 1)
        let (view, clock) = sweepView(width: 140, height: 40)
        let position = 4_200 // "dark", past the ellipsis
        let frame = sweepFrame(view, line, clock, at: position, style: strip)
        let layout = view.textLayout(forWidth: view.bounds.width)
        guard let row = layout.rows.first, row.truncatedFrom != nil else { return XCTFail("the line is cut for an ellipsis at 140 pt (\(layout.rows))") }
        let edge = layout.sweepEdge(revealed: line.revealedChars(position), row: 0)
        XCTAssertEqual(edge, row.right, accuracy: 0.5, "the sweep waits at the ellipsis")
        var lit: [Double] = []
        for y in Int(row.top * frame.scale)..<Int(row.bottom * frame.scale) {
            for x in Int((edge - 12) * frame.scale)..<Int((edge - 1) * frame.scale) {
                if let fraction = frame.fraction(x, y) { lit.append(fraction) }
            }
        }
        XCTAssertGreaterThan(lit.count, 10, "the end of the row is measured")
        let mean = lit.reduce(0, +) / Double(max(lit.count, 1))
        XCTAssertGreaterThan(mean, 0.9, "the last points before the ellipsis are lit whole (\(Int(mean * 100))% lit)")
    }

    /// A line view drawn the way the panel draws the line being sung, on black in a window.
    func testPicturesOfLinesBeingSung() {
        let songs: [(String, [String])] = [
            ("gurmukhi", ["ਇੰਜਣ ", "ਚੱਲ ", "ਰਿਹਾ ", "ਹੈ"]),
            ("arabic", ["السَّلَامُ ", "عليكم ", "صديقي"]),
            ("arabic-syllables", ["مر", "حبا ", "بال", "جميع"]),
            ("english", ["start ", "the ", "engine"]),
            ("mixed", ["engine ", "ਚੱਲ ", "مرحبا ", "now"]),
        ]
        let (view, clock) = sweepView(width: 370, height: 130)
        let style = LyricVoiceStyle(typeface: .synced, room: LyricsPanelMetrics.glowRoom, feather: true)
        for (name, parts) in songs {
            var words: [LyricWord] = []
            for (index, part) in parts.enumerated() {
                let last = index == parts.count - 1
                words.append(LyricWord(startMs: index * 600, endMs: index * 600 + (last ? 2_000 : 600), text: part.trimmingCharacters(in: .whitespaces)))
            }
            let line = LyricLine(timeMs: 0, text: parts.joined(), words: words)
            for position in [300, 900, 1_500, 2_400] {
                clock.reset(positionMs: position, isPlaying: false)
                view.configure(line: line, style: style, rightToLeftLayout: false, dimAlpha: LyricRowStyle.unsungAlpha,
                               glowAlpha: 0.62, clock: clock, animated: false)
                view.layoutIfNeeded()
                _ = redChannel(of: view, at: position, attachment: "\(name)-\(position)")
            }
        }
    }

    private func sweepView(width: CGFloat = 340, height: CGFloat = 130) -> (LyricLineUIView, LyricFrameClock) {
        let view = hostedLineView()
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.backgroundColor = .black
        return (view, LyricFrameClock())
    }

    /// One frame of the sweep at the screen's scale, drawn twice from the same layout: the lit
    /// copy alone, and every letter at full brightness (the dim copy at 1 under it).
    private struct SweepFrame {
        let scale: CGFloat
        let width: Int
        let lit: [UInt8]
        let whole: [UInt8]

        /// How lit the letters are at device pixel (x, y), 0…1; nil off the letters and on their
        /// anti-aliased rims, where two part-covered copies don't add up to one.
        func fraction(_ x: Int, _ y: Int) -> Double? {
            let index = y * width + x
            guard x >= 0, x < width, y >= 0, index < whole.count, index < lit.count, whole[index] == 255 else { return nil }
            return Double(lit[index]) / Double(whole[index])
        }
    }

    private func sweepFrame(_ view: LyricLineUIView, _ line: LyricLine, _ clock: LyricFrameClock, at positionMs: Int,
                            style: LyricVoiceStyle = LyricVoiceStyle(typeface: .synced, room: LyricsPanelMetrics.glowRoom, feather: true)) -> SweepFrame {
        clock.reset(positionMs: positionMs, isPlaying: false)
        func render(dim: Double) -> (width: Int, values: [UInt8]) {
            view.configure(line: line, style: style, rightToLeftLayout: false, dimAlpha: dim, glowAlpha: 0, clock: clock, animated: false)
            view.layoutIfNeeded()
            return redChannel(of: view, at: positionMs)
        }
        let lit = render(dim: 0)
        let whole = render(dim: 1)
        return SweepFrame(scale: CGFloat(lit.width) / view.bounds.width, width: lit.width, lit: lit.values, whole: whole.values)
    }

    /// What `view` shows on screen, composited by Core Animation: one red value per device pixel
    /// (the letters are white on black, so red is brightness). Kept in the result bundle as
    /// `<attachment>.png` when named, to be looked at.
    private func redChannel(of view: UIView, at positionMs: Int, attachment: String? = nil) -> (width: Int, values: [UInt8]) {
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) }
        if let attachment {
            let kept = XCTAttachment(image: image)
            kept.name = attachment
            kept.lifetime = .keepAlways
            add(kept)
        }
        // A frame with nothing in it would let a test pass without reading a pixel.
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else {
            XCTFail("\(positionMs) ms: the renderer gave no image")
            return (0, [])
        }
        var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let context = CGContext(data: &pixels, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return (cg.width, stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] })
    }

    // MARK: The held word's glow

    /// "sweat" is held for three seconds and ends the line, so nothing else is drawn to its right.
    func testStartingTheSweepPreservesRestingInk() {
        let (view, clock) = sweepView(width: 600)
        for text in ["ਇੰਜਣ ਚੱਲ ਰਿਹਾ ਹੈ", "السَّلَامُ عليكم", "engine ਚੱਲ مرحبا now", "مرحبا engine عالم"] {
            let words = text.split(separator: " ").enumerated().map { i, word in
                LyricWord(startMs: 500 + i * 300, endMs: 800 + i * 300, text: String(word))
            }
            let line = LyricLine(timeMs: 0, text: text, words: words)
            let resting = sweepFrame(view, line, clock, at: 0).whole
            // Live layers are in place before the first lift, so ink should still coincide.
            let live = sweepFrame(view, line, clock, at: 250).whole
            XCTAssertEqual(resting.count, live.count)
            XCTAssertGreaterThan(resting.filter { $0 > 200 }.count, 100)
            let missing = zip(resting, live).filter { $0.0 > 200 && $0.1 < 30 }
            XCTAssertTrue(missing.isEmpty, "\(text) lost \(missing.count) solid pixels")
        }
    }

    /// Pieces that lift on their own would pull a joined word apart where its syllables are timed.
    func testSyllablesOfAJoinedWordDoNotLiftApart() throws {
        let arabic = LyricTextLayout(text: "مرحبا بكم", typeface: .synced, width: 600)
        let run = try XCTUnwrap(arabic.sweepRuns.first)
        XCTAssertFalse(arabic.canLiftWords(in: run, spans: [0..<3, 3..<5, 6..<9]), "syllables of one word")
        XCTAssertTrue(arabic.canLiftWords(in: run, spans: [0..<5, 6..<9]), "whole words")
        let english = LyricTextLayout(text: "sweater", typeface: .synced, width: 600)
        XCTAssertTrue(english.canLiftWords(in: try XCTUnwrap(english.sweepRuns.first), spans: [0..<5, 5..<7]))
    }

    func testMixedLyricsSweepInTheDirectionOfTheMiddleWord() throws {
        try checkMiddleWord(["engine", "مرحبا", "now"], rightToLeft: true)
        try checkMiddleWord(["مرحبا", "engine", "عالم"], rightToLeft: false)
    }

    private func checkMiddleWord(_ words: [String], rightToLeft: Bool) throws {
        let line = LyricsDemo.line(0, words.map { ($0, 400) })
        let (view, clock) = sweepView(width: 600)
        let style = LyricVoiceStyle(typeface: .synced, room: 20, rises: false)
        let frame = sweepFrame(view, line, clock, at: 600, style: style)
        let layout = view.textLayout(forWidth: view.bounds.width)
        let glyphs = layout.glyphs(for: line.wordSpans[1])
        var box = CGRect.null
        layout.layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs,
            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: layout.container) { rect, _ in
            box = box.union(rect)
        }
        XCTAssertGreaterThan(box.width, 20)
        var left = [Double](), right = [Double]()
        for pixel in frame.whole.indices where frame.whole[pixel] == 255 {
            let x = CGFloat(pixel % frame.width) / frame.scale - style.room
            guard x > box.minX + 2, x < box.maxX - 2 else { continue }
            let lit = Double(frame.lit[pixel]) / 255
            if x < box.midX - 2 { left.append(lit) }
            if x > box.midX + 2 { right.append(lit) }
        }
        XCTAssertLessThan(try XCTUnwrap((rightToLeft ? left : right).max()), 0.1)
        XCTAssertGreaterThan(try XCTUnwrap((rightToLeft ? right : left).min()), 0.9)
    }

    private let heldLine = LyricLine(timeMs: 0, text: "Make me sweat", words: [
        LyricWord(startMs: 0, endMs: 300, text: "Make"),
        LyricWord(startMs: 300, endMs: 600, text: "me"),
        LyricWord(startMs: 600, endMs: 3_600, text: "sweat"),
    ])

    /// A held word gives off light, as on Android 1.9 (a blurred copy of its letters
    /// behind the line). Midway through "sweat", the pixels just past its last letter, inside the
    /// glow's reach, are lit with the glow on and dark with it off. The glow drawn as a shadow
    /// thrown from a copy far off to the side left them dark either way: its offset was turned
    /// into pixels, but a layer's context takes shadow offsets in points, so the shadow landed
    /// off the layer. Composited, as on screen; a bare bitmap takes pixels and hid that.
    func testAHeldWordGlowsPastItsLetters() throws {
        let (view, clock) = sweepView()
        let position = 2_400
        XCTAssertTrue(heldLine.isGrowing(position), "the fixture holds \"sweat\" long enough to swell")
        func frame(glowAlpha: CGFloat) -> (scale: CGFloat, width: Int, values: [UInt8]) {
            clock.reset(positionMs: position, isPlaying: false)
            view.configure(line: heldLine, style: LyricVoiceStyle(typeface: .synced, room: LyricsPanelMetrics.glowRoom, feather: true),
                           rightToLeftLayout: false, dimAlpha: LyricRowStyle.unsungAlpha, glowAlpha: glowAlpha, clock: clock, animated: false)
            view.layoutIfNeeded()
            let red = redChannel(of: view, at: position, attachment: glowAlpha > 0 ? "held-word-glow-on" : "held-word-glow-off")
            return (CGFloat(red.width) / view.bounds.width, red.width, red.values)
        }
        let on = frame(glowAlpha: LyricRowStyle.glowAlpha)
        let off = frame(glowAlpha: 0)

        let layout = view.textLayout(forWidth: view.bounds.width)
        let room = LyricsPanelMetrics.glowRoom
        let word = (heldLine.text as NSString).range(of: "sweat")
        let letters = (word.location..<NSMaxRange(word)).map { layout.box(ofCharacter: $0) }
            .reduce(CGRect.null) { $0.union($1) }
            .offsetBy(dx: room, dy: room)
        // Past the last letter, which its swell and lean carry to about its box's edge at this
        // point, and inside the glow (a 6 pt blur fades out over about 10 pt).
        let band = CGRect(x: letters.maxX + 2, y: letters.midY - 8, width: 4, height: 16)
        func brightest(_ frame: (scale: CGFloat, width: Int, values: [UInt8])) -> UInt8 {
            var most: UInt8 = 0
            for y in Int(band.minY * frame.scale)..<Int(band.maxY * frame.scale) {
                for x in Int(band.minX * frame.scale)..<Int(band.maxX * frame.scale) {
                    let index = y * frame.width + x
                    if x < frame.width, frame.values.indices.contains(index) { most = max(most, frame.values[index]) }
                }
            }
            return most
        }
        XCTAssertLessThan(Int(brightest(off)), 4, "with the glow off nothing reaches past the letters")
        XCTAssertGreaterThan(Int(brightest(on)), 10, "the held word's glow spreads past its letters")
    }

    /// The sweep's soft edge erases in a band that reaches up past its own row. Everything lit used
    /// to share the layer it erases from, so where the edge passed under a descender of the row
    /// above, that descender went down to the dim copy ("asking" over "gone").
    /// The rows already sung come out the same with the soft edge as without it.
    func testTheSweepsSoftEdgeLeavesTheDescendersOfTheRowAboveAlone() throws {
        let view = hostedLineView()
        view.frame.size.height = 480 // Room for the rows the fixture wraps to.
        view.backgroundColor = .black
        let clock = LyricFrameClock()
        let words = (0..<24).map { LyricWord(startMs: $0 * 1_000, endMs: ($0 + 1) * 1_000, text: "gggg") }
        let line = LyricLine(timeMs: 0, text: words.map(\.text).joined(separator: " "), words: words)
        let room = LyricsPanelMetrics.glowRoom

        // The lit copy alone, as composited on screen: the dim copy at 0 and no bloom.
        func lit(feather: Bool, at position: Int) -> (width: Int, scale: CGFloat, pixels: [UInt8]) {
            clock.reset(positionMs: position, isPlaying: false)
            view.configure(line: line, style: LyricVoiceStyle(typeface: .synced, room: room, rises: false, feather: feather),
                           rightToLeftLayout: false, dimAlpha: 0, glowAlpha: 0, clock: clock, animated: false)
            view.layoutIfNeeded()
            let red = redChannel(of: view, at: position)
            return (red.width, CGFloat(red.width) / view.bounds.width, red.values)
        }
        func alphas(_ frame: (width: Int, scale: CGFloat, pixels: [UInt8]), rows: Range<Int>) -> [UInt8] {
            rows.flatMap { y in (0..<frame.width).map { x in frame.pixels[y * frame.width + x] } }
        }

        _ = lit(feather: false, at: 0)
        let layout = view.textLayout(forWidth: view.bounds.width)
        let boundary = try XCTUnwrap(layout.rows.indices.dropFirst().first, "the fixture wraps")
        let row = layout.rows[boundary]
        let position = try XCTUnwrap(stride(from: 0, to: 24_000, by: 100).first {
            let revealed = line.revealedChars($0)
            return revealed > Float(row.characters.lowerBound) + 6 && revealed < Float(row.characters.upperBound) - 2
        }, "the sweep is partway through the second row")

        let soft = lit(feather: true, at: position)
        let hard = lit(feather: false, at: position)
        // The strip of the row above that the edge's band reaches into: its descenders.
        let top = Int((row.top + room) * soft.scale)
        let overlap = (top - Int(6 * soft.scale))..<top
        XCTAssertTrue(alphas(hard, rows: overlap).contains { $0 > 200 }, "the row above has descenders in the strip")
        XCTAssertEqual(alphas(soft, rows: overlap), alphas(hard, rows: overlap), "the soft edge erased the row above")
        // And the edge did soften its own row, or this proves nothing.
        let own = top..<Int((row.bottom + room) * soft.scale)
        XCTAssertNotEqual(alphas(soft, rows: own), alphas(hard, rows: own), "the soft edge ran")
    }

    /// A word lifts 2 pt as it is sung, over a few hundred milliseconds: a slow move of a few device
    /// pixels. Drawn with the glyphs snapped to whole pixels it went up a pixel at a time, a handful
    /// of jumps a second where every frame should move it a little. The centre of the word's ink,
    /// read every 8 ms of the rise, never jumps half a pixel.
    func testASungWordLiftsSmoothlyNotAPixelAtATime() throws {
        // "steady" is sung for 600 ms: too quick to swell letter by letter, long enough to lift well.
        let line = LyricLine(timeMs: 0, text: "keep steady now", words: [
            LyricWord(startMs: 0, endMs: 300, text: "keep"),
            LyricWord(startMs: 300, endMs: 900, text: "steady"),
            LyricWord(startMs: 2_000, endMs: 2_300, text: "now"),
        ])
        XCTAssertNil(line.growingAt(1), "the fixture's word is not one that swells")
        let (view, clock) = sweepView()
        let room = LyricsPanelMetrics.glowRoom
        func centre(at position: Int) throws -> Double {
            let frame = sweepFrame(view, line, clock, at: position)
            let layout = view.textLayout(forWidth: view.bounds.width)
            let row = try XCTUnwrap(layout.rows.first)
            let (from, to) = layout.span(line.wordSpans[1], row: 0)
            var weight = 0.0, moment = 0.0
            for y in Int((row.top + room - 6) * frame.scale)..<Int((row.bottom + room) * frame.scale) {
                for x in Int((from + room) * frame.scale)..<Int((to + room) * frame.scale) {
                    let index = y * frame.width + x
                    guard frame.whole.indices.contains(index) else { continue }
                    weight += Double(frame.whole[index])
                    moment += Double(frame.whole[index]) * Double(y)
                }
            }
            XCTAssertGreaterThan(weight, 0, "\(position) ms: the word is not drawn")
            return moment / max(weight, 1)
        }
        // Most of the rise: the first 600 ms from the word's start (300), three quarters of the way.
        let centres = try stride(from: 300, through: 900, by: 8).map { try centre(at: $0) }
        let travel = (centres.first ?? 0) - (centres.last ?? 0)
        XCTAssertGreaterThan(travel, 2, "the word lifts a few device pixels (\(travel))")
        let steps = zip(centres, centres.dropFirst()).map { abs($1 - $0) }
        XCTAssertLessThan(steps.max() ?? 1, 0.5, "the lift jumps a pixel at a time: largest step \(steps.max() ?? 0) px of \(travel) px")
    }

    /// Only the lead voice lifts its words. The answering vocal under it still sweeps, but lifting
    /// its words too made the row look busy (Android leaves them on the line). Each word's ink is
    /// read in the panel as it starts and most of the way through: "home" on the lead goes up,
    /// "calling" on the backing vocal stays where it is.
    func testOnlyTheLeadVoiceLiftsTheWordBeingSung() throws {
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled, "system Reduce Motion is on in this simulator: no voice lifts")
        let clock = LyricFrameClock()
        clock.reset(positionMs: 6_700, isPlaying: false)
        let host = hostLyricsPanel(lines: lines, clock: clock, settings: makeTestSettings())
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let lead = try XCTUnwrap(host.lyricsVoice("You keep on calling me home"), "the lead voice is on screen")
        let backing = try XCTUnwrap(host.view.lyricsDescendants(of: LyricLineUIView.self).first { $0.line.text == "calling me home" },
                                    "the backing vocal is on screen")

        // The height of the middle of word `index`'s ink in `view` at `position`, in device pixels.
        // Every letter is drawn at full brightness (the dim copy at 1 under the lit one, no glow), as
        // `sweepFrame`'s `whole` is: the sweep crossing a word shifts the middle of its brightness
        // by itself, so only a lift moves this.
        func inkCentre(_ view: LyricLineUIView, word index: Int, at position: Int) throws -> Double {
            clock.reset(positionMs: position, isPlaying: false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            view.configure(line: view.line, style: view.style, rightToLeftLayout: false, dimAlpha: 1, glowAlpha: 0,
                           clock: clock, animated: false)
            view.layoutIfNeeded()
            let (width, values) = redChannel(of: view, at: position)
            let scale = CGFloat(width) / view.bounds.width
            let layout = view.textLayout(forWidth: view.bounds.width)
            let span = view.line.wordSpans[index]
            let rowIndex = try XCTUnwrap(layout.row(ofCharacter: span.lowerBound))
            let row = layout.rows[rowIndex]
            let room = view.style.room
            let (from, to) = layout.span(span, row: rowIndex)
            var weight = 0.0, moment = 0.0
            for y in max(Int((row.top + room - 6) * scale), 0)..<Int((row.bottom + room) * scale) {
                for x in Int((from + room) * scale)..<Int((to + room) * scale) {
                    let pixel = y * width + x
                    guard values.indices.contains(pixel) else { continue }
                    weight += Double(values[pixel])
                    moment += Double(values[pixel]) * Double(y)
                }
            }
            XCTAssertGreaterThan(weight, 0, "\(position) ms: the word is not drawn")
            return moment / max(weight, 1)
        }

        // "home" is the lead's last word, 6.7 to 7.6 s; "calling" opens the backing vocal, 7.0 to 7.5 s.
        let leadTravel = try inkCentre(lead, word: 5, at: 6_700) - inkCentre(lead, word: 5, at: 7_300)
        let backingTravel = try inkCentre(backing, word: 0, at: 7_000) - inkCentre(backing, word: 0, at: 7_400)
        XCTAssertGreaterThan(leadTravel, 1, "the lead's word lifts (\(leadTravel) px)")
        XCTAssertEqual(backingTravel, 0, accuracy: 0.1, "the backing vocal's word stays on its line (\(backingTravel) px)")
    }

    /// A right-to-left line sits on the right by its own words, in an app laid out left to right;
    /// a left-to-right line stays on the left. In a duet each singer keeps their lane whatever the
    /// words.
    func testARightToLeftLineIsRightAlignedByItsOwnDirection() throws {
        let hebrew = "האור שלנו", english = "Our light"
        func edges(of text: String, in lines: [LyricLine]) throws -> (left: CGFloat, right: CGFloat, width: CGFloat) {
            let clock = LyricFrameClock()
            clock.reset(positionMs: 1_000, isPlaying: false)
            let host = hostLyricsPanel(lines: lines, clock: clock, settings: makeTestSettings())
            let view = try XCTUnwrap(host.lyricsVoice(text), "\(text) is on screen")
            let layout = view.textLayout(forWidth: view.bounds.width)
            let row = try XCTUnwrap(layout.rows.first)
            return (row.left, row.right, layout.container.size.width)
        }

        let single = [LyricLine(timeMs: 1_000, text: hebrew, sungUntilMs: 3_000),
                      LyricLine(timeMs: 3_000, text: english, sungUntilMs: 5_000)]
        let rightToLeft = try edges(of: hebrew, in: single)
        XCTAssertGreaterThan(rightToLeft.right, rightToLeft.width - 2, "the Hebrew line ends at the row's right edge")
        XCTAssertGreaterThan(rightToLeft.left, 40, "and starts well in from the left")
        let leftToRight = try edges(of: english, in: single)
        XCTAssertEqual(leftToRight.left, 0, accuracy: 1, "the English line starts at the left edge")

        let duet = [LyricLine(timeMs: 1_000, text: hebrew, sungUntilMs: 3_000, alignment: .start),
                    LyricLine(timeMs: 3_000, text: english, sungUntilMs: 5_000, alignment: .end)]
        // The left edge is the ink's, which for right-to-left glyphs can overhang the row's start.
        let firstLane = try edges(of: hebrew, in: duet)
        XCTAssertLessThan(firstLane.left, 1, "the first singer's lane is the left, Hebrew or not")
        XCTAssertLessThan(firstLane.right, firstLane.width - 40, "and it stays well clear of the right")
    }

    /// A line grows as it lights and shrinks as it dims about the side its words sit at, so the edge
    /// they are read from stays put: a Hebrew line on the right keeps its right edge, an English line
    /// on the left keeps its left one, whichever way the app is laid out.
    func testALineLightsAndDimsWithoutMovingTheEdgeItIsReadFrom() throws {
        let hebrew = "האור שלנו בלילה", english = "Our light at night"
        let lines = [LyricLine(timeMs: 1_000, text: hebrew, sungUntilMs: 3_000),
                     LyricLine(timeMs: 3_000, text: english, sungUntilMs: 5_000),
                     LyricLine(timeMs: 5_000, text: "And on we go", sungUntilMs: 7_000)]
        for layoutDirection in [LayoutDirection.leftToRight, .rightToLeft] {
            let clock = LyricFrameClock()
            clock.reset(positionMs: 1_500, isPlaying: false)
            let host = hostLyricsPanel(lines: lines, clock: clock, settings: makeTestSettings(), layoutDirection: layoutDirection)
            // The left and right ends of `text`'s first row in the window at `positionMs`, once the row has settled.
            func ends(of text: String, at positionMs: Int) throws -> (left: CGFloat, right: CGFloat) {
                clock.reset(positionMs: positionMs, isPlaying: false)
                RunLoop.main.run(until: Date().addingTimeInterval(0.7))
                let view = try XCTUnwrap(host.lyricsVoice(text), "\(text) is on screen")
                let row = try XCTUnwrap(view.textLayout(forWidth: view.bounds.width).rows.first)
                let room = view.style.room
                return (view.convert(CGPoint(x: row.left + room, y: 0), to: nil).x,
                        view.convert(CGPoint(x: row.right + room, y: 0), to: nil).x)
            }
            let lit = try ends(of: hebrew, at: 1_500), dimmed = try ends(of: hebrew, at: 3_500)
            XCTAssertGreaterThan(abs(lit.left - dimmed.left), 0.5, "\(layoutDirection): the Hebrew line shrinks as it dims")
            XCTAssertEqual(lit.right, dimmed.right, accuracy: 0.5, "\(layoutDirection): the Hebrew line's right edge holds")
            let litEnglish = try ends(of: english, at: 3_500), dimmedEnglish = try ends(of: english, at: 5_500)
            XCTAssertGreaterThan(abs(litEnglish.right - dimmedEnglish.right), 0.5, "\(layoutDirection): the English line shrinks as it dims")
            XCTAssertEqual(litEnglish.left, dimmedEnglish.left, accuracy: 0.5, "\(layoutDirection): the English line's left edge holds")
        }
    }

    // MARK: Handover motion (Android: PlayerLyrics.kt, the follow effect and ScrollRun)

    /// The motion settings: the page never snaps to a line it can travel to. The
    /// first line of a track is placed at once; the in-app toggle changes nothing about the follow
    /// (Android's Reduce animation gates only the glow and the sub-lyric reveal); iOS's Reduce
    /// Motion swaps the travel for a short ease (Apple: replace the motion, don't remove it).
    func testThePageFollowsALineByTheRightMotionForEachSetting() {
        // A track's first placement jumps, whatever the settings.
        XCTAssertEqual(LyricMotion.follow(placed: false, systemReduceMotion: false, rowOnScreen: false, leadMs: 500), .jump)
        XCTAssertEqual(LyricMotion.follow(placed: false, systemReduceMotion: true, rowOnScreen: true, leadMs: 500), .jump)
        // Otherwise: the run-up's own duration when the row is on screen, the staged scroll when not.
        XCTAssertEqual(LyricMotion.follow(placed: true, systemReduceMotion: false, rowOnScreen: true, leadMs: 420), .glide(milliseconds: 420))
        XCTAssertEqual(LyricMotion.follow(placed: true, systemReduceMotion: false, rowOnScreen: false, leadMs: 420), .staged)
        // Reduce Motion: a short ease, on screen or not, and never a snap.
        for onScreen in [true, false] {
            let motion = LyricMotion.follow(placed: true, systemReduceMotion: true, rowOnScreen: onScreen, leadMs: 500)
            XCTAssertEqual(motion, .shortEase)
            XCTAssertNotNil(motion.animation, "an ease to the line, not a jump")
        }
        XCTAssertNil(LyricFollow.jump.animation)
    }

    /// With the in-app Reduce animation toggle on, a line change still travels: the new line's row
    /// is seen part way to its place in frames between the two, not in one jump (it used to snap).
    func testALineChangeStillGlidesWithTheInAppAnimationToggleOn() {
        let settings = makeTestSettings()
        settings.reduceAnimation = true
        let clock = LyricFrameClock()
        clock.reset(positionMs: 4_000, isPlaying: false)
        let host = hostLyricsPanel(lines: lyricsHandoverLines, clock: clock, settings: settings)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let next = lyricsHandoverLines[2].text
        guard let before = host.lyricsVoice(next)?.drawnTopInWindow else { return XCTFail("the next row is not on screen") }

        clock.report(positionMs: 5_700, isPlaying: false)
        let frames = host.recordLyricsTops(of: [next], seconds: 0.9).map { $0[0] }
        let after = frames.last ?? before
        XCTAssertGreaterThan(before - after, 40, "the page moved to the new line (\(before) to \(after))")
        let between = frames.filter { $0 < before - 3 && $0 > after + 3 }
        XCTAssertGreaterThan(between.count, 2, "seen part way along, not jumped (\(between.count) frames between)")
    }

    /// A line that lands while the page is still moving to the last one comes to rest at
    /// the follow top. An animated scrollTo issued mid-move used to be lost, leaving the sung line a
    /// row low in about half the runs, so the handover is repeated.
    func testALineLandingMidMoveStillComesToRestAtTheFollowTop() throws {
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled, "system Reduce Motion is on in this simulator: the first move is as short as the wait, so nothing lands mid-move")
        let next = lyricsHandoverLines[5].text
        var rests: [CGFloat] = []
        for _ in 0..<6 {
            let clock = LyricFrameClock()
            clock.reset(positionMs: 10_000, isPlaying: false)
            let host = hostLyricsPanel(lines: lyricsHandoverLines, clock: clock, settings: makeTestSettings())
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            clock.report(positionMs: 11_700, isPlaying: false)      // row 4's run-up: the page sets off
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            clock.report(positionMs: 14_600, isPlaying: false)      // row 5's, 200 ms into that move
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            rests.append((host.lyricsVoice(next)?.drawnTopInWindow ?? 0) - 120 - host.lyricsRestTop)
            host.view.window?.isHidden = true
        }
        XCTAssertTrue(rests.allSatisfy { abs($0) <= 1.5 },
                      "the new line comes to rest at the follow top every time, off by: \(rests.map { Int($0) })")
    }

    /// The same, with the first move's first frame held up. The wait for the move used to
    /// be timed from when it was asked for, so a late frame had the new line follow while the page
    /// was still moving, and it stayed a row low.
    func testALineLandingMidMoveComesToRestWhenTheMoveStartsLate() throws {
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled, "system Reduce Motion is on in this simulator: the first move is as short as the wait, so nothing lands mid-move")
        let next = lyricsHandoverLines[5].text
        var rests: [CGFloat] = []
        for _ in 0..<4 {
            let clock = LyricFrameClock()
            clock.reset(positionMs: 10_000, isPlaying: false)
            let host = hostLyricsPanel(lines: lyricsHandoverLines, clock: clock, settings: makeTestSettings())
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            // Every turn of the run loop takes 150 ms, so the frame after the move is asked for is late.
            let slow = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
                Thread.sleep(forTimeInterval: 0.15)
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), slow, .commonModes)
            clock.report(positionMs: 11_700, isPlaying: false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), slow, .commonModes)
            clock.report(positionMs: 14_600, isPlaying: false)
            RunLoop.main.run(until: Date().addingTimeInterval(1.6))
            rests.append((host.lyricsVoice(next)?.drawnTopInWindow ?? 0) - 120 - host.lyricsRestTop)
            host.view.window?.isHidden = true
        }
        XCTAssertTrue(rests.allSatisfy { abs($0) <= 1.5 },
                      "the new line comes to rest at the follow top every time, off by: \(rests.map { Int($0) })")
    }

    /// Through an instrumental break, the rows below the three dots travel with the page
    /// as the dots open and close, and the line after the break comes to rest at the follow top like
    /// any other line. The row used to change height on its own clock: the rows below jumped 56 pt
    /// in one frame each way, and the line after the break, already at the top, was pulled up past
    /// it and left there.
    func testABreakOpensAndClosesWithThePageAndTheLineAfterItRestsAtTheFollowTop() {
        let lines: [LyricLine] = [
            LyricsDemo.line(1_000, [("One", 300), ("line", 300), ("before", 400)]),
            LyricsDemo.line(2_400, [("Then", 300), ("the", 300), ("break", 600)]),
            LyricLine(timeMs: 3_600, text: ""),
            LyricsDemo.line(7_600, [("Back", 300), ("again", 500), ("now", 500)]),
            LyricsDemo.line(9_300, [("And", 300), ("on", 300), ("we", 300), ("go", 500)]),
            LyricsDemo.line(11_000, [("Still", 300), ("more", 300), ("words", 500)]),
        ]
        let clock = LyricFrameClock()
        clock.reset(positionMs: 2_700, isPlaying: false)
        let host = hostLyricsPanel(lines: lines, clock: clock, settings: makeTestSettings())
        host.view.backgroundColor = .black // white words, for the snapshots
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let after = "Back again now"
        let below = [after, "And on we go"]
        var jumps: [String] = []
        // Plays from `from` to `to`, noting a row below the break that moves faster than the
        // page's glide. The limit is per elapsed time, not per runner frame, so a loaded runner
        // does not turn one sparse sample into a false jump.
        func play(from: Int, to: Int) {
            clock.reset(positionMs: from, isPlaying: true)
            var last: (tops: [CGFloat], at: Date)?
            while clock.positionMs < to {
                RunLoop.main.run(until: Date().addingTimeInterval(0.008))
                // A row's layer seen before its first commit reads as the window's origin: skipped.
                let tops = below.compactMap { host.lyricsVoice($0)?.drawnTopInWindow }.filter { abs($0) > 0.5 }
                let now = Date()
                guard tops.count == below.count else { last = nil; continue }
                if let last {
                    let maximumTravel = CGFloat(1_400 * now.timeIntervalSince(last.at) + 8)
                    for ((text, was), top) in zip(zip(below, last.tops), tops) where abs(top - was) > maximumTravel {
                        jumps.append("\(text) \(Int(was - 120)) to \(Int(top - 120)) at \(clock.positionMs) ms")
                    }
                }
                last = (tops, now)
            }
        }
        play(from: 2_900, to: 4_200)    // the page moves onto the break and the dots open
        uiSnapshot(host, "lyrics-break-open")
        play(from: 6_900, to: 8_300)    // and off it, onto the line after it
        clock.report(positionMs: 8_300, isPlaying: false)
        XCTAssertEqual(jumps, [], "the rows below the dots moved with the page, not in one frame")

        var rested = 0
        let deadline = Date().addingTimeInterval(1.0)
        while rested < 3, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if let top = host.lyricsVoice(after)?.drawnTopInWindow, abs(top - 120 - host.lyricsRestTop) <= 1 { rested += 1 } else { rested = 0 }
        }
        uiSnapshot(host, "lyrics-after-break")
        guard let voice = host.lyricsVoice(after) else { return XCTFail("the line after the break is not on screen") }
        let top = voice.drawnTopInWindow - 120
        XCTAssertEqual(top, host.lyricsRestTop, accuracy: 1, "the line after the break rests at the follow top")
    }

    /// The gap opens on the first placement before playback reaches its stamp. It
    /// must already be exposed to VoiceOver during that run-up.
    func testAnInstrumentalRunUpIsAccessibleOnFirstPlacement() async {
        let lines: [LyricLine] = [
            LyricsDemo.line(1_000, [("Before", 500), ("the", 300), ("break", 400)]),
            LyricLine(timeMs: 3_600, text: ""),
            LyricsDemo.line(7_600, [("After", 500), ("the", 300), ("break", 400)]),
        ]
        await enableAccessibilityTree()     // SwiftUI builds the labels VoiceOver reads only while this is on
        let clock = LyricFrameClock()
        // The gap's 350 ms run-up has started, but its own stamp is still ahead.
        clock.reset(positionMs: 3_300, isPlaying: false)
        let host = hostLyricsPanel(lines: lines, clock: clock, settings: makeTestSettings())
        let labels = await renderedLabelsSettling(host)

        XCTAssertTrue(labels.contains(L10n.instrumental),
                      "the open gap is available before its first silent beat")
    }

    /// A line followed late catches up in the time left to its stamp, between the Reduce
    /// Motion ease and the run-up, instead of taking a whole run-up after the wait.
    func testALateFollowCatchesUpInTheTimeLeft() {
        for rate in [0.5, 2.0] {
            XCTAssertEqual(LyricMotion.catchUpMs(lineStartMs: 100, positionMs: 120, runUpMs: 500, rate: rate), 200)
        }
        XCTAssertEqual(LyricMotion.catchUpMs(lineStartMs: 900, positionMs: 100, runUpMs: 500, rate: 2), 250)
        XCTAssertEqual(LyricMotion.catchUpMs(lineStartMs: 15_000, positionMs: 14_600, runUpMs: 500), 400)
        XCTAssertEqual(LyricMotion.catchUpMs(lineStartMs: 15_000, positionMs: 14_950, runUpMs: 500), 200, "never a snap")
        XCTAssertEqual(LyricMotion.catchUpMs(lineStartMs: 15_000, positionMs: 15_300, runUpMs: 500), 200, "already sung: the short ease")
        XCTAssertEqual(LyricMotion.catchUpMs(lineStartMs: 15_000, positionMs: 14_000, runUpMs: 450), 450, "never longer than the run-up")
    }

    /// The page's busy window belongs to the track it was moving over. A new track's
    /// first placement used to wait out the old track's move, up to one move late.
    func testAMoveOnOneTrackDoesNotMakeAnotherTracksFirstPlacementWait() throws {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let scroll = FollowScroll()
        XCTAssertNil(scroll.remaining(track: "a", now: start), "nothing has moved yet")
        scroll.began(track: "a", now: start, duration: 0.5)
        XCTAssertEqual(try XCTUnwrap(scroll.remaining(track: "a", now: start.addingTimeInterval(0.2))), 0.3, accuracy: 0.001)
        XCTAssertNil(scroll.remaining(track: "b", now: start.addingTimeInterval(0.2)), "another track has no move to wait for")
        XCTAssertNil(scroll.remaining(track: "a", now: start.addingTimeInterval(0.6)), "the move is over")
    }

    /// The page is held until its move reports its end, for its whole duration if the
    /// report comes early, and never for good if it does not come.
    func testAMoveHoldsThePageUntilItsEndIsReportedAndNeverForGood() throws {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        let scroll = FollowScroll()

        let late = scroll.began(track: "a", now: start, duration: 0.5, grace: 1)
        XCTAssertNotNil(scroll.remaining(track: "a", now: at(0.6)), "its time is up, but it has not reported its end")
        XCTAssertTrue(scroll.ended(late, now: at(0.65)))
        XCTAssertNil(scroll.remaining(track: "a", now: at(0.65)), "reported: the page is free")

        let early = scroll.began(track: "a", now: start, duration: 0.5, grace: 1)
        XCTAssertTrue(scroll.ended(early, now: at(0.1)))
        XCTAssertEqual(try XCTUnwrap(scroll.remaining(track: "a", now: at(0.1))), 0.4, accuracy: 0.001, "reported early: the rest of its time")

        let old = scroll.began(track: "a", now: start, duration: 0.5, grace: 1)
        scroll.began(track: "b", now: at(0.2), duration: 0.5, grace: 1)
        XCTAssertFalse(scroll.ended(old, now: at(0.5)), "an older move's end says nothing about the new one")
        XCTAssertNotNil(scroll.remaining(track: "b", now: at(0.5)))
        XCTAssertNil(scroll.remaining(track: "b", now: at(1.8)), "no report came: free all the same")
    }
}
