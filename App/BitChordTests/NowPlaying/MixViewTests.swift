import BitChordCore
import SwiftUI
import Theming
import UIKit
import XCTest
@testable import BitChord

/// The mix view: what its card says and draws of one transition, and when the player offers it.
@MainActor
final class MixViewTests: XCTestCase {
    private var savedOverride: String?

    override func setUp() async throws {
        try await super.setUp()
        savedOverride = LanguageBundle.override
        LanguageBundle.override = "en"
    }

    override func tearDown() async throws {
        LanguageBundle.override = savedOverride
        try await super.tearDown()
    }

    // MARK: Offered

    func testTheOverviewIsOfferedOnlyWhileAutomixCanMixTheSong() throws {
        let harness = PlayerHarness(test: self)
        let song = Song(videoId: "a", title: "A", artist: "B")
        harness.settings.smartFadeEnabled = false
        XCTAssertFalse(harness.player.offersAutomixOverview(for: song))

        harness.settings.smartFadeEnabled = true
        XCTAssertTrue(harness.player.offersAutomixOverview(for: song))
        XCTAssertFalse(harness.player.offersAutomixOverview(for: Song(videoId: "v", title: "V", artist: "B", isVideo: true)))

        harness.player.isInParty = true
        XCTAssertFalse(harness.player.offersAutomixOverview(for: song))
    }

    // MARK: The length

    func testTheLengthReadsInBarsAndInSecondsWithoutABeat() {
        var transition = MixSample.transition()
        XCTAssertEqual(transition.lengthLabel, "8 Bars")
        transition.beats = 4
        XCTAssertEqual(transition.lengthLabel, "1 Bar")
        transition.beats = 0
        XCTAssertEqual(transition.lengthLabel, "16 sec")
        XCTAssertNil(MixSample.transition(analysing: true).lengthLabel, "the plan can still change")
    }

    // MARK: The waves

    func testAWaveIsDimWhereItsSongIsSilentAndHasNoLowsWhileTheOtherDeckHasTheBass() throws {
        let transition = MixSample.transition()
        let wave = MixWave(from: transition.outgoing.from, to: transition.outgoing.to,
                           low: Array(repeating: 1, count: 148), mid: Array(repeating: 1, count: 148), high: Array(repeating: 1, count: 148))
        // One slice a point: the blend is 24...124, the bass changes decks at 74.
        let outgoing = MixWaveColumn.columns(of: wave, transition: transition, outgoing: true, width: 148)
        XCTAssertEqual(outgoing[10].opacity, 1)
        XCTAssertEqual(outgoing[60].low, 1)
        XCTAssertEqual(outgoing[90].low, 0)
        XCTAssertEqual(outgoing[90].mid, 1)
        XCTAssertGreaterThan(outgoing[30].opacity, outgoing[110].opacity)
        XCTAssertLessThan(outgoing[140].opacity, outgoing[110].opacity)

        var incomingWave = wave
        incomingWave.from = transition.incoming.from
        incomingWave.to = transition.incoming.to
        let incoming = MixWaveColumn.columns(of: incomingWave, transition: transition, outgoing: false, width: 148)
        XCTAssertLessThan(incoming[10].opacity, incoming[30].opacity)
        XCTAssertEqual(incoming[60].low, 0)
        XCTAssertEqual(incoming[90].low, 1)
        XCTAssertEqual(incoming[140].opacity, 1)
    }

    func testAWaveTakesItsCoversColours() {
        let twoColours = MixWaveColours(cover: MeshPalette(colors: [ThemeColor(argb: 0xFFE0_1010), ThemeColor(argb: 0xFF20_30A0)]))
        XCTAssertEqual(hue(twoColours.low), 0, accuracy: 2, "the most vivid one")
        XCTAssertEqual(hue(twoColours.mid), 232, accuracy: 3, "the one furthest from it")

        let oneHue = MixWaveColours(cover: MeshPalette(colors: [ThemeColor(argb: 0xFFE0_1010), ThemeColor(argb: 0xFF80_1010)]))
        XCTAssertEqual(hue(oneHue.mid), 40, accuracy: 2, "set apart from the lows all the same")

        // A strong colour too close to the lows doesn't hide a paler one that is far enough.
        let closeAndFar = MixWaveColours(cover: MeshPalette(colors: [0xFFE0_1010, 0xFF99_540F, 0xFFCC_CC99].map { ThemeColor(argb: $0) }))
        XCTAssertEqual(hue(closeAndFar.mid), 60, accuracy: 2)

        let monochrome = MixWaveColours(cover: MeshPalette(colors: [ThemeColor(argb: 0xFF10_1010), ThemeColor(argb: 0xFFE0_E0E0)]))
        XCTAssertEqual(monochrome, .grey)
    }

    private func hue(_ colour: Color) -> CGFloat {
        var hue: CGFloat = 0
        UIColor(colour).getHue(&hue, saturation: nil, brightness: nil, alpha: nil)
        return hue * 360
    }

    // MARK: The card

    func testTheCardNamesBothSongsAndGivesTheirNumbersOnceMeasured() async {
        await enableAccessibilityTree()
        let measured = await labels(of: .planned)
        for text in ["First song", "First artist", "120 bpm", "8A", "3:24", "Second song", "122 bpm", "9B"] {
            XCTAssertTrue(measured.contains(text), "\(text) in \(measured)")
        }
        let loading = await labels(of: .loading)
        XCTAssertTrue(loading.contains("First song"), loading)
        XCTAssertFalse(loading.contains("bpm"), loading)
    }

    private func labels(of sample: MixSample) async -> String {
        let host = hostAndLayOut(sample.card)
        defer { host.view.window?.isHidden = true }
        return await renderedLabelsSettling(host).joined(separator: " | ")
    }

    /// Read in the gap between the decks, where nothing else is drawn.
    func testThePlayheadStandsWhereTheBlendIsAndOnlyWhileOneIsHeard() throws {
        func playhead(_ progress: (() -> Double?)?) -> CGRect? {
            let decks = MixDecks(transition: MixSample.transition(), outgoingWave: .unavailable, incomingWave: .unavailable,
                                 outgoingColours: .standard, incomingColours: .standard, progress: progress, isPlaying: false)
                .environment(\.verticalSizeClass, .regular)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Color.black)
                .ignoresSafeArea()
            let host = hostAndLayOut(decks, size: CGSize(width: 370, height: 320))
            defer { host.view.window?.isHidden = true }
            return host.view.drawnBounds(in: CGRect(x: 0, y: 130, width: 370, height: 10)) { min($0, $1, $2) > 120 }
        }
        let line = try XCTUnwrap(playhead { 0.4 })
        // The blend is 60...310 of 370 points.
        XCTAssertEqual(line.midX, 160, accuracy: 2)
        XCTAssertNil(playhead(nil))
        XCTAssertNil(playhead { nil }, "a planned blend isn't being heard")
        XCTAssertNil(playhead { 1 }, "the blend is over")
    }
}
