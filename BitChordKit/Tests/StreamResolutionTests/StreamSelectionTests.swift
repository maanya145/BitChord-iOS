import XCTest
@testable import StreamResolution

/// Playback codec preferences, download containers and quality ceilings.
final class StreamSelectionTests: XCTestCase {
    private var visionOS: [PlayerResponse.Format] = []

    override func setUpWithError() throws {
        visionOS = try StreamFixture.playerResponse("player_visionos_ok.json").audioFormats
    }

    func testUnderCeilingTakesTheHighestRungWithinBudget() {
        let rungs = [(kbps: 48, value: "139"), (kbps: 129, value: "140"), (kbps: 256, value: "141")]
        XCTAssertEqual(underCeiling(rungs, maxKbps: 128), "139")
        XCTAssertEqual(underCeiling(rungs, maxKbps: 129), "140")
        XCTAssertEqual(underCeiling(rungs, maxKbps: .max), "141")
    }

    /// Everything above the ceiling: a rung over budget still beats no audio at all.
    func testUnderCeilingFallsBackToTheCheapestWhenAllAreOver() {
        let rungs = [(kbps: 160, value: "a"), (kbps: 130, value: "b"), (kbps: 250, value: "c")]
        XCTAssertEqual(underCeiling(rungs, maxKbps: 64), "b")
        XCTAssertNil(underCeiling([(kbps: Int, value: String)](), maxKbps: 64))
    }

    func testExplicitAACNeverPicksWebMWhateverTheCeiling() throws {
        for ceiling in [32, 64, 128, 160, Int.max] {
            let pick = try XCTUnwrap(StreamSelection.playback(maxKbps: ceiling, codec: .aac).pick(from: visionOS))
            XCTAssertTrue(pick.isMP4Audio, "ceiling \(ceiling) picked \(pick.mimeType ?? "")")
        }
        let opusOnly = visionOS.filter(\.isWebMOpus)
        let aac = StreamSelection.playback(maxKbps: .max, codec: .aac)
        XCTAssertNil(aac.pick(from: opusOnly))
        XCTAssertFalse(aac.offersContainer(opusOnly))
        let automatic = StreamSelection.playback(maxKbps: .max)
        XCTAssertTrue(automatic.offersContainer(opusOnly))
        XCTAssertEqual(automatic.pick(from: opusOnly)?.itag, 251)
    }

    func testQualityTiersRespectAutomaticAndExplicitAACSelection() {
        for quality in StreamAudioQuality.allCases {
            let auto = StreamSelection.playback(maxKbps: quality.maxKbps)
            let aac = StreamSelection.playback(maxKbps: quality.maxKbps, codec: .aac)
            XCTAssertEqual(auto.pick(from: visionOS)?.itag, quality == .low ? 250 : 251, quality.rawValue)
            XCTAssertEqual(aac.pick(from: visionOS)?.itag, quality == .low ? 139 : 140, quality.rawValue)
        }
    }

    func testPremiumAACExceptionRespectsPlaybackCeiling() throws {
        var premium = try XCTUnwrap(visionOS.first(where: \.isMP4Audio))
        premium.itag = 141
        premium.averageBitrate = 256_000
        let formats = visionOS.filter(\.isWebMOpus) + [premium]
        XCTAssertEqual(StreamSelection.playback(maxKbps: 64).pick(from: formats)?.itag, 250)
        XCTAssertEqual(StreamSelection.playback(maxKbps: 256).pick(from: formats)?.itag, 141)
    }

    func testDownloadRequiringM4aTakesAAC() {
        XCTAssertEqual(StreamSelection.download(maxKbps: StreamDownloadQuality.high.maxKbps, requireM4a: true).pick(from: visionOS)?.itag, 140)
        XCTAssertEqual(StreamSelection.download(maxKbps: StreamDownloadQuality.standard.maxKbps, requireM4a: true).pick(from: visionOS)?.itag, 139)
    }

    /// Without the MP4 requirement a download keeps Opus-in-WebM, as Android's app-private ones do.
    func testDownloadWithoutM4aTakesTheOpusLadderUnderItsCeiling() {
        XCTAssertEqual(StreamSelection.download(maxKbps: .max, requireM4a: false).pick(from: visionOS)?.itag, 251)
        // 251 averages 128.9 kbps, which Standard's 128 ceiling admits (kbps is truncated, as on Android).
        XCTAssertEqual(StreamSelection.download(maxKbps: StreamDownloadQuality.standard.maxKbps, requireM4a: false).pick(from: visionOS)?.itag, 251)
        XCTAssertEqual(StreamSelection.download(maxKbps: 100, requireM4a: false).pick(from: visionOS)?.itag, 250)
    }

    func testDynamicRangeCompressedAndDubbedRenditionsAreSkipped() throws {
        var drc = try XCTUnwrap(visionOS.first { $0.itag == 140 })
        drc.isDrc = true
        drc.averageBitrate = 400_000
        var dub = try XCTUnwrap(visionOS.first { $0.itag == 140 })
        dub.audioTrack = .init(displayName: "French", id: "fr.3", audioIsDefault: false)
        dub.averageBitrate = 300_000
        let pick = StreamSelection.playback(maxKbps: .max, codec: .aac).pick(from: visionOS + [drc, dub])
        XCTAssertEqual(pick?.averageBitrate, visionOS.first { $0.itag == 140 }?.averageBitrate)
    }

    func testTierCeilingsMatchAndroid() {
        XCTAssertEqual(StreamAudioQuality.low.maxKbps, 64)
        XCTAssertEqual(StreamAudioQuality.medium.maxKbps, Int.max)
        XCTAssertEqual(StreamDownloadQuality.standard.maxKbps, 128)
        XCTAssertEqual(StreamDownloadQuality.lossless.maxKbps, Int.max)
    }
}

/// The container a resolved stream's bytes are in (Android's `Stream.downloadExtension`).
final class ResolvedStreamContainerTests: XCTestCase {
    private func stream(_ mime: String) -> ResolvedYouTubeStream {
        ResolvedYouTubeStream(
            videoId: "dQw4w9WgXcQ", url: URL(string: "https://example.googlevideo.com/videoplayback")!, itag: 0,
            kbps: 0, mimeType: mime, clientName: "X", profileId: "x", mediaHeaders: [:]
        )
    }

    func testAACInMP4IsSavedAsM4a() {
        XCTAssertEqual(stream(#"audio/mp4; codecs="mp4a.40.2""#).downloadExtension, "m4a")
        XCTAssertEqual(stream("audio/m4a").downloadExtension, "m4a")
        XCTAssertEqual(stream("audio/mp4").downloadMimeType, "audio/mp4")
        XCTAssertTrue(stream("audio/mp4").isAVPlayerCompatible)
    }

    /// YouTube's Opus is Opus-in-WebM; naming it `.opus` would promise an Ogg file.
    func testOpusIsSavedAsWebMNotOpus() {
        XCTAssertEqual(stream(#"audio/webm; codecs="opus""#).downloadExtension, "webm")
        XCTAssertEqual(stream("audio/opus").downloadExtension, "webm")
        XCTAssertEqual(stream("audio/webm").downloadMimeType, "audio/webm")
        XCTAssertFalse(stream("audio/webm").isAVPlayerCompatible)
    }
}
