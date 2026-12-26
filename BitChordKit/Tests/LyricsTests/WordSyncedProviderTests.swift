import XCTest
@testable import Lyrics

/// The wire formats the smaller providers use (ported from Android's `ProviderLyricsTest`).
final class ProviderLyricsFormatTests: XCTestCase {

    func testAllFourteenProvidersAreExposed() {
        XCTAssertEqual(LyricsSource.allCases.count, 14)
        XCTAssertTrue(LyricsSource.spicyLyrics.wordSynced)
        XCTAssertTrue(LyricsSource.lrcLib.wordSynced)
        for source in [LyricsSource.lrcRed, .betterLyricsPortato, .megalobiz, .youtubeTranscript, .youtubeMusic] {
            XCTAssertTrue(LyricsSource.allCases.contains(source))
        }
    }

    func testDuetTagsFollowPlaybackOrderAndRepeatedWordsKeepTheirTiming() {
        let lrc = """
        [00:03.00] V2: It&#x27;s &amp; ours
        [00:01.00][00:05.00]v1:<00:01.00>First <00:01.50>voice<00:02.00>
        """
        for lines in [LRCFormat.parse(lrc).sung, EnhancedLRC.parse(lrc).sung] {
            XCTAssertEqual(lines.map(\.text), ["First voice", "It's & ours", "First voice"])
            XCTAssertEqual(lines.map(\.alignment), [.start, .end, .start])
            XCTAssertEqual(lines.last?.words.map(\.startMs), [5_000, 5_500])
        }
    }

    func testTaggedSilenceStartsAfterTheBackingVocal() {
        let lines = EnhancedLRC.parse("""
        [00:01.00]<00:01.00>lead<00:02.00>
        [bg:<00:01.50>echo<00:03.00>]
        [00:09.00]<00:09.00>again<00:10.00>
        """)
        XCTAssertEqual(lines.filter(\.isGap).map(\.timeMs), [3_000])
    }

    func testPrivateFieldKeepsDuetSidesAndDecodesEntitiesOnce() {
        let lines = [LyricLine(timeMs: 1_000, text: "A &amp; <R>", alignment: .end)]
        XCTAssertEqual(LRCFormat.parse(LRCFormat.enhancedLRC(from: lines)).sung, lines)
        XCTAssertEqual(EnhancedLRC.decodeEntities("&#38;apos;"), "&apos;")
    }

    func testLRCLIBUsesWordTimingsOverPlainLRC() throws {
        let answer = #"{"hasWordSync":true,"syncedLyrics":"[00:01.00]fallback","lyricsfile":"lines:\n- text: sing along\n  start_ms: 1000\n  words:\n  - text: sing\n    start_ms: 1000\n  - text: along\n    start_ms: 1400\n    end_ms: 2000"}"#
        let line = try XCTUnwrap(LrcLibProvider.lines(inExactAnswer: answer)?.sung.first)
        XCTAssertEqual(line.text, "sing along")
        XCTAssertEqual(line.words.map(\.startMs), [1_000, 1_400])
        XCTAssertEqual(line.words.last?.endMs, 2_000)
    }

    func testJSONWrappedTTMLKeepsAppleWordTiming() throws {
        let raw = #"{"content":"<tt><body><div><p begin=\"1.0\" end=\"2.0\"><span begin=\"1.0\" end=\"1.4\">sing </span><span begin=\"1.4\" end=\"2.0\">along</span></p></div></body></tt>"}"#
        let line = try XCTUnwrap(ProviderLyrics.parse(raw)?.sung.first)
        XCTAssertEqual(line.text, "sing along")
        XCTAssertEqual(line.words.count, 2)
        XCTAssertEqual(line.words.last?.endMs, 2_000)
    }

    func testNetEasePrefixYRCGetsAppleStyleWordAnimation() throws {
        let line = try XCTUnwrap(KaraokeLRC.parse("[1000,900](1000,400,0)sing(1400,500,0)along").sung.first)
        XCTAssertEqual(line.text, "singalong")
        XCTAssertEqual(line.words.map(\.startMs), [1_000, 1_400])
        XCTAssertEqual(line.words.last?.endMs, 1_900)
    }

    func testQQSuffixQRCGetsAppleStyleWordAnimation() throws {
        let line = try XCTUnwrap(KaraokeLRC.parse("[1000,900]sing (1000,400,0)along(1400,500,0)").sung.first)
        XCTAssertEqual(line.text, "sing along")
        XCTAssertEqual(line.words.count, 2)
        XCTAssertTrue(line.isWordSynced)
    }

    func testQQXMLEnvelopeIsRecognisedAsKaraokeRatherThanTTML() throws {
        let qrc = #"<QrcInfos><LyricInfo LyricContent="[1000,900]sing (1000,400,0)along(1400,500,0)"/></QrcInfos>"#
        let line = try XCTUnwrap(ProviderLyrics.parse(qrc)?.sung.first)
        XCTAssertEqual(line.text, "sing along")
        XCTAssertEqual(line.words.count, 2)
    }

    // MARK: Syllables written without a space

    func testYRCGluesSyllablesWrittenWithoutASpaceIntoOneWord() throws {
        let line = try XCTUnwrap(KaraokeLRC.parse("[31000,1600](31000,839,0)glass (31839,157,0)lan(31996,533,0)tern").sung.first)
        XCTAssertEqual(line.text, "glass lantern")
        XCTAssertEqual(line.words.map { LyricWord(startMs: $0.startMs, endMs: $0.endMs, text: $0.text) }, [
            LyricWord(startMs: 31_000, endMs: 31_839, text: "glass"),
            LyricWord(startMs: 31_839, endMs: 32_529, text: "lantern"),
        ])
        // The sweep keeps the syllables' own times: "lan" is done here, a quarter of the way through the word.
        XCTAssertEqual(line.revealedChars(31_996), 9, accuracy: 0.01)
    }

    func testQRCInAScriptWithoutSpacesKeepsAWordPerStamp() throws {
        // The space before the last stamp would glue the three before it, were they Latin.
        let line = try XCTUnwrap(KaraokeLRC.parse("[1000,1200]山(1000,300,0)水(1300,300,0)花(1600,300,0) 月(1900,300,0)").sung.first)
        XCTAssertEqual(line.words.map(\.text), ["山", "水", "花", "月"])
    }

    func testEnhancedLRCGluesSyllablesInsteadOfSpacingThemApart() throws {
        let line = try XCTUnwrap(EnhancedLRC.parse("[00:30.18]<00:30.189>glass <00:31.839>lan<00:31.996>tern<00:32.529>").sung.first)
        XCTAssertEqual(line.text, "glass lantern")
        XCTAssertEqual(line.words.map(\.text), ["glass", "lantern"])
        XCTAssertEqual(line.words.map(\.startMs), [30_189, 31_839])
    }

    func testEnhancedLRCWithNoSpacesAnywhereKeepsAWordPerStamp() throws {
        let line = try XCTUnwrap(EnhancedLRC.parse("[00:01.00]<00:01.00>we<00:01.20>row<00:01.50>home<00:02.00>").sung.first)
        XCTAssertEqual(line.words.map(\.text), ["we", "row", "home"])
        XCTAssertEqual(line.text, "we row home")
    }

    func testYouTubeNestedTextObjectsAreTraversedWithoutCrashing() throws {
        let response = try XCTUnwrap(LyricsJSON.parse(#"{"text":{"runs":[{"text":"Lyrics"}]}}"#))
        XCTAssertEqual(response.youtubeStrings, ["Lyrics"])
    }

    func testAnErrorEnvelopeIsNotLyrics() {
        XCTAssertNil(ProviderLyrics.parse(#"{"error":"qq: no songs found for: Get Lucky - Daft Punk","provider":"qq"}"#))
        XCTAssertNil(ProviderLyrics.parse(#"{"isError":true,"lyrics":"x"}"#))
        XCTAssertNil(ProviderLyrics.parse("Lyrics not found"))
        XCTAssertNil(ProviderLyrics.parse("   "))
    }

    func testPlainTextBecomesUnsyncedLinesWithoutTags() throws {
        let lines = try XCTUnwrap(ProviderLyrics.parse("```\n[ar:Someone]\nfirst\n\nsecond\n```"))
        XCTAssertEqual(lines.map(\.text), ["first", "second"])
        XCTAssertTrue(lines.allSatisfy { $0.timeMs == 0 })
    }

    func testEscapedTTMLInsideJSONIsUnescaped() throws {
        let raw = #"{"lyrics":"&lt;tt&gt;&lt;body&gt;&lt;p begin=&quot;1&quot; end=&quot;2&quot;&gt;&lt;span begin=&quot;1&quot; end=&quot;2&quot;&gt;hi&lt;/span&gt;&lt;/p&gt;&lt;/body&gt;&lt;/tt&gt;"}"#
        XCTAssertEqual(try XCTUnwrap(ProviderLyrics.parse(raw)).sung.first?.words.map(\.text), ["hi"])
    }
}

/// Each Apple-catalogue host against the answer it actually gave for "Get Lucky".
final class AppleCatalogueProviderTests: XCTestCase {

    func testBetterLyricsServesWordTimedTTMLInAJSONEnvelope() throws {
        let lines = try XCTUnwrap(ProviderLyrics.parse(Fixture.text("betterlyrics-get-lucky.json")))
        XCTAssertGreaterThan(lines.sung.count, 40)
        XCTAssertTrue(lines.sung.allSatisfy(\.isWordSynced))
        XCTAssertEqual(lines.sung.first?.text, "Tile press soft fast press hang, shadow")
    }

    func testPortatosRefusalIsAMissNotLyrics() throws {
        XCTAssertNil(ProviderLyrics.parse(try Fixture.text("betterlyrics-portato-401.json")))
        XCTAssertNil(ProviderLyrics.parse(try Fixture.text("betterlyrics-portato-404.json")))
    }

    func testBetterLyricsSendsTitleArtistDurationAndAlbum() async throws {
        let body = try Fixture.data("betterlyrics-get-lucky.json")
        let (session, id) = StubURLProtocol.session { _ in .ok(body) }
        let lines = await BetterLyricsProvider(session: session).lyrics(title: "Get Lucky", artist: "Daft Punk", durationMs: 248_500, album: "Random Access Memories")
        XCTAssertNotNil(lines)
        let request = try XCTUnwrap(StubURLProtocol.requests(id).first)
        XCTAssertEqual(request.url?.host, "lyrics-api.boidu.dev")
        XCTAssertEqual(request.query("s"), "Get Lucky")
        XCTAssertEqual(request.query("a"), "Daft Punk")
        XCTAssertEqual(request.query("d"), "248")
        XCTAssertEqual(request.query("al"), "Random Access Memories")
    }

    func testReadsABiniLyricsSearchHit() throws {
        let hits = BiniLyricsProvider.hits(try Fixture.text("binilyrics-search-get-lucky.json"))
        XCTAssertEqual(hits.count, 20)
        let hit = try XCTUnwrap(hits.first)
        XCTAssertEqual(hit.isrc, "USQX91300809")
        XCTAssertEqual(hit.timingType, "word")
        XCTAssertEqual(hit.duration, 248)
        XCTAssertEqual(hit.lyricsURL, "https://lrc.red/s/USQX91300809.ttml")
        XCTAssertTrue(BiniLyricsProvider.hits(#"{"total":0}"#).isEmpty)
    }

    func testBiniLyricsIdentifiesOnceAndReusesTheHitForTheWords() async throws {
        let search = try Fixture.data("binilyrics-search-get-lucky.json")
        let ttml = try Fixture.data("binilyrics-USQX91300809.ttml")
        let (session, id) = StubURLProtocol.session { request in
            request.url?.host == "lrc.red" ? .ok(ttml) : .ok(search)
        }
        let bini = BiniLyricsProvider(session: session)
        let request = LyricsProviderRequest(videoId: "4D7u5KF7SP8", title: "Get Lucky (Radio Edit)", artist: "Daft Punk", durationMs: 248_000)
        let isrc = try await bini.identify(request)
        XCTAssertEqual(isrc, "USQX91300809")
        var withISRC = request
        withISRC.isrc = isrc
        let answer = try await XCTUnwrapAsync(try await bini.lyrics(for: withISRC))
        XCTAssertEqual(answer.isrc, "USQX91300809")
        XCTAssertGreaterThan(answer.lines.sung.count, 40)
        // One search, one document: the hit found by identify was reused.
        XCTAssertEqual(StubURLProtocol.requests(id).map { $0.url?.host }, ["lyrics-api.binimum.org", "lrc.red"])
        XCTAssertEqual(StubURLProtocol.requests(id).first?.query("duration"), "248")
    }

    func testBiniLyricsAsksByRecordingWhenTheISRCIsKnown() async throws {
        let (session, id) = StubURLProtocol.session { _ in .status(404) }
        let request = LyricsProviderRequest(videoId: "x", title: "Dracula", artist: "Tame Impala", durationMs: 205_000, isrc: "AUUM72500001")
        _ = try await BiniLyricsProvider(session: session).lyrics(for: request)
        let sent = try XCTUnwrap(StubURLProtocol.requests(id).first)
        XCTAssertEqual(sent.query("isrc"), "AUUM72500001")
        XCTAssertNil(sent.query("track"))
    }

    /// A name search whose results lead with recordings that are not this one: a medley, a
    /// remix, a longer cut and a namesake by someone else.
    private static func biniSearch(including match: Bool) -> String {
        var results = [
            #"{"track_name":"Paper Lanterns / Night Ferry (Mixed)","artist_name":"Club Atlas, Juniper Vale","duration":118,"isrc":"QZAAA2600001","lyricsUrl":"https://lrc.red/s/QZAAA2600001.ttml"}"#,
            #"{"track_name":"Paper Lanterns (Remix)","artist_name":"Juniper Vale","duration":201,"isrc":"QZAAA2600002","lyricsUrl":"https://lrc.red/s/QZAAA2600002.ttml"}"#,
            #"{"track_name":"Paper Lanterns","artist_name":"Juniper Vale","duration":262,"isrc":"QZAAA2600003","lyricsUrl":"https://lrc.red/s/QZAAA2600003.ttml"}"#,
            #"{"track_name":"Paper Lanterns","artist_name":"Harbour Lights","duration":201,"isrc":"QZAAA2600004","lyricsUrl":"https://lrc.red/s/QZAAA2600004.ttml"}"#,
        ]
        if match {
            results.append(#"{"track_name":"Paper Lanterns (feat. Ola Brisk) - 2019 Remaster","artist_name":"Juniper Vale, Ola Brisk","duration":201,"isrc":"QZAAA2600005","lyricsUrl":"https://lrc.red/s/QZAAA2600005.ttml"}"#)
        }
        return #"{"total":\#(results.count),"results":["# + results.joined(separator: ",") + "]}"
    }

    private static let inventedTTML = #"<tt><body><div><p begin="1.0" end="2.0"><span begin="1.0" end="1.4">paper </span><span begin="1.4" end="2.0">lanterns</span></p></div></body></tt>"#

    private static let paperLanterns = LyricsProviderRequest(videoId: "v1", title: "Paper Lanterns", artist: "Juniper Vale", durationMs: 200_500)

    func testBiniLyricsPassesOverHitsForOtherRecordingsToTheOneThatMatches() async throws {
        let search = Self.biniSearch(including: true)
        let ttml = Self.inventedTTML
        let (session, id) = StubURLProtocol.session { request in
            request.url?.host == "lrc.red" ? .ok(ttml) : .ok(search)
        }
        let bini = BiniLyricsProvider(session: session)
        let isrc = try await bini.identify(Self.paperLanterns)
        XCTAssertEqual(isrc, "QZAAA2600005")
        let answer = try await XCTUnwrapAsync(try await bini.lyrics(for: Self.paperLanterns))
        XCTAssertEqual(answer.isrc, "QZAAA2600005")
        XCTAssertEqual(StubURLProtocol.requests(id).last?.url?.lastPathComponent, "QZAAA2600005.ttml")
    }

    func testBiniLyricsNameSearchWithNoMatchingHitIsAMiss() async throws {
        let search = Self.biniSearch(including: false)
        let ttml = Self.inventedTTML
        let (session, id) = StubURLProtocol.session { request in
            request.url?.host == "lrc.red" ? .ok(ttml) : .ok(search)
        }
        let bini = BiniLyricsProvider(session: session)
        let isrc = try await bini.identify(Self.paperLanterns)
        XCTAssertNil(isrc)
        let answer = try await bini.lyrics(for: Self.paperLanterns)
        XCTAssertNil(answer)
        XCTAssertFalse(StubURLProtocol.requests(id).contains { $0.url?.host == "lrc.red" }, "no document fetched for a hit that is not this recording")
        XCTAssertEqual(StubURLProtocol.requests(id).count, 1, "the words are not searched for again after identify missed")
    }

    func testBiniLyricsSearchByISRCStillTakesTheFirstHit() async throws {
        let search = Self.biniSearch(including: false)
        let ttml = Self.inventedTTML
        let (session, id) = StubURLProtocol.session { request in
            request.url?.host == "lrc.red" ? .ok(ttml) : .ok(search)
        }
        var request = Self.paperLanterns
        request.isrc = "QZAAA2600001"
        let answer = try await XCTUnwrapAsync(try await BiniLyricsProvider(session: session).lyrics(for: request))
        XCTAssertEqual(answer.isrc, "QZAAA2600001")
        XCTAssertEqual(StubURLProtocol.requests(id).last?.url?.lastPathComponent, "QZAAA2600001.ttml")
    }

    /// An lrc.red search page in the shape the host answers with, leading with the same
    /// recordings that are not this one.
    private static func lrcRedSearch(including match: Bool) -> String {
        var hits = [
            #"{"isrc":"QZAAA2600001","title":"Paper Lanterns / Night Ferry (Mixed)","artist":"Club Atlas, Juniper Vale","duration":118.204}"#,
            #"{"isrc":"QZAAA2600002","title":"Paper Lanterns (Remix)","artist":"Juniper Vale","duration":201.4}"#,
            #"{"isrc":"QZAAA2600003","title":"Paper Lanterns","artist":"Juniper Vale","duration":262.071}"#,
            #"{"isrc":"QZAAA2600004","title":"Paper Lanterns","artist":"Harbour Lights","duration":200.9}"#,
        ]
        if match {
            hits.append(#"{"isrc":"QZAAA2600005","title":"Paper Lanterns (Remastered 2019)","artist":"Juniper Vale","album":"Lanterns","year":2019,"duration":201.312}"#)
        }
        return #"{"hits":["# + hits.joined(separator: ",") + #"],"next":null}"#
    }

    func testLrcRedFetchesAKnownRecordingsDocumentWithoutSearching() async throws {
        let ttml = Self.inventedTTML
        let (session, id) = StubURLProtocol.session { request in
            request.url?.path == "/s/QZAAA2600005.ttml" ? .ok(ttml) : .status(404)
        }
        var request = Self.paperLanterns
        request.isrc = " qz-aaa-26-00005 "
        let answer = try await XCTUnwrapAsync(try await LrcRedProvider(session: session).lyrics(for: request))
        XCTAssertEqual(answer.lines.sung.first?.isWordSynced, true)
        XCTAssertEqual(StubURLProtocol.requests(id).map { $0.url?.absoluteString }, ["https://lrc.red/s/QZAAA2600005.ttml"])
    }

    /// A source that loses the race is cancelled while waiting on a download another source
    /// shares; it stops waiting at once, since the lookup waits for it, and the other source still
    /// gets the document from the one download.
    func testACancelledSourceStopsWaitingWhileTheSharedDownloadCarriesOn() async throws {
        let ttml = Self.inventedTTML
        let (session, id) = StubURLProtocol.session { request in
            request.url?.path == "/s/QZAAA2600005.ttml" ? .ok(ttml, delay: 1) : .status(404)
        }
        let lrcRed = LrcRedProvider(session: session, documents: LyricsDocuments(session: session))
        var request = Self.paperLanterns
        request.isrc = "QZAAA2600005"
        let loser = Task { try await lrcRed.lyrics(for: request) }
        let winner = Task { try await lrcRed.lyrics(for: request) }
        try await Task.sleep(for: .milliseconds(200))
        let cancelled = Date()
        loser.cancel()
        _ = try? await loser.value
        XCTAssertLessThan(Date().timeIntervalSince(cancelled), 0.4)
        let answer = try await winner.value
        XCTAssertEqual(answer?.lines.sung.first?.isWordSynced, true)
        XCTAssertEqual(StubURLProtocol.requests(id).filter { $0.url?.path == "/s/QZAAA2600005.ttml" }.count, 1)
    }

    /// A download every source has stopped waiting for is called off, so skipping through songs
    /// leaves nothing running; the next lookup for that song starts a fresh one.
    func testADownloadNobodyWaitsForIsCalledOff() async throws {
        let ttml = Self.inventedTTML
        let (session, id) = StubURLProtocol.session { request in
            request.url?.path == "/s/QZAAA2600005.ttml" ? .ok(ttml, delay: 1) : .status(404)
        }
        let lrcRed = LrcRedProvider(session: session, documents: LyricsDocuments(session: session))
        var request = Self.paperLanterns
        request.isrc = "QZAAA2600005"
        let skipped = Task { try await lrcRed.lyrics(for: request) }
        try await Task.sleep(for: .milliseconds(200))
        skipped.cancel()
        _ = try? await skipped.value
        let again = try await lrcRed.lyrics(for: request)
        XCTAssertEqual(again?.lines.sung.first?.isWordSynced, true)
        XCTAssertEqual(StubURLProtocol.cancelledRequests(id).map { $0.url?.path }, ["/s/QZAAA2600005.ttml"])
        XCTAssertEqual(StubURLProtocol.requests(id).filter { $0.url?.path == "/s/QZAAA2600005.ttml" }.count, 2,
                       "the abandoned download is not handed to the next lookup")
    }

    /// Skipping through more songs than are remembered still calls off each abandoned download,
    /// the earliest included.
    func testAnAbandonedDownloadIsCalledOffWhenMoreSongsHaveStartedSince() async throws {
        let ttml = Self.inventedTTML
        let (session, id) = StubURLProtocol.session { _ in .ok(ttml, delay: 1) }
        let lrcRed = LrcRedProvider(session: session, documents: LyricsDocuments(session: session))
        let codes = (1...5).map { String(format: "QZAAA260001%d", $0) }
        let lookups = codes.map { code in
            var request = Self.paperLanterns
            request.isrc = code
            return Task { try await lrcRed.lyrics(for: request) }
        }
        try await Task.sleep(for: .milliseconds(300))
        lookups[0].cancel()
        _ = try? await lookups[0].value
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(StubURLProtocol.cancelledRequests(id).map { $0.url?.path }, ["/s/QZAAA2600011.ttml"])
        for lookup in lookups.dropFirst() { lookup.cancel() }
    }

    /// A download that failed is not kept, so the next lookup for that song asks again.
    func testAFailedSharedDownloadIsAskedForAgain() async throws {
        let ttml = Self.inventedTTML
        let failures = LockedBox(1)
        let (session, _) = StubURLProtocol.session { request in
            guard request.url?.path == "/s/QZAAA2600005.ttml" else { return .status(404) }
            if failures.value > 0 { failures.set(failures.value - 1); return .status(503) }
            return .ok(ttml)
        }
        let lrcRed = LrcRedProvider(session: session, documents: LyricsDocuments(session: session))
        var request = Self.paperLanterns
        request.isrc = "QZAAA2600005"
        let first = try await lrcRed.lyrics(for: request)
        XCTAssertNil(first)
        let again = try await lrcRed.lyrics(for: request)
        XCTAssertEqual(again?.lines.sung.first?.isWordSynced, true)
    }

    /// A recording lrc.red has no document for is looked for by name, and the match found under
    /// another code is fetched instead.
    func testLrcRedSearchesByNameWhenItLacksTheKnownRecording() async throws {
        let search = Self.lrcRedSearch(including: true)
        let ttml = Self.inventedTTML
        let (session, id) = StubURLProtocol.session { request in
            switch request.url?.path {
            case "/search.json": return .ok(search)
            case "/s/QZAAA2600005.ttml": return .ok(ttml)
            default: return .status(404)
            }
        }
        var request = Self.paperLanterns
        request.isrc = "QZAAA2600009"
        let answer = try await XCTUnwrapAsync(try await LrcRedProvider(session: session).lyrics(for: request))
        XCTAssertEqual(answer.lines.sung.first?.isWordSynced, true)
        let sent = StubURLProtocol.requests(id)
        XCTAssertEqual(sent.map { $0.url?.path }, ["/s/QZAAA2600009.ttml", "/search.json", "/s/QZAAA2600005.ttml"])
        XCTAssertEqual(sent.first { $0.url?.path == "/search.json" }?.query("q"), "Paper Lanterns Juniper Vale")
    }

    func testLrcRedDoesNotAskTwiceForADocumentItLacks() async throws {
        let search = Self.lrcRedSearch(including: true)
        let (session, id) = StubURLProtocol.session { request in
            request.url?.path == "/search.json" ? .ok(search) : .status(404)
        }
        var request = Self.paperLanterns
        request.isrc = "QZAAA2600005"
        let answer = try await LrcRedProvider(session: session).lyrics(for: request)
        XCTAssertNil(answer)
        XCTAssertEqual(StubURLProtocol.requests(id).map { $0.url?.path }, ["/s/QZAAA2600005.ttml", "/search.json"])
    }

    func testLrcRedNameSearchWithNoMatchingHitIsAMiss() async throws {
        let search = Self.lrcRedSearch(including: false)
        let ttml = Self.inventedTTML
        let (session, id) = StubURLProtocol.session { request in
            request.url?.path == "/search.json" ? .ok(search) : .ok(ttml)
        }
        let answer = try await LrcRedProvider(session: session).lyrics(for: Self.paperLanterns)
        XCTAssertNil(answer)
        XCTAssertEqual(StubURLProtocol.requests(id).map { $0.url?.path }, ["/search.json"], "no document fetched for a hit that is not this recording")
    }

    func testReadsTheRealLyricsPlusAnswer() throws {
        let response = try XCTUnwrap(LyricsPlusProvider.Response(json: Fixture.text("lyricsplus-get-lucky.json")))
        let lines = LyricsPlusProvider.parse(response)
        XCTAssertEqual(lines.sung.count, 87)
        XCTAssertEqual(lines.sung.first?.text, "Tile press soft fast press hang, shadow")
        XCTAssertEqual(lines.sung.first?.words.map(\.text).prefix(4), ["Tile", "press", "soft", "fast"])
        XCTAssertEqual(lines.sung.first?.words[2].startMs, 15_526)
        XCTAssertEqual(lines.sung.first?.words[2].endMs, 16_014)
    }

    func testLyricsPlusTakesTheFirstMirrorWithLyricsAndRemembersIt() async throws {
        let body = try Fixture.data("lyricsplus-get-lucky.json")
        let broke = try Fixture.data("lyricsplus-mirror-402.json")
        let (session, id) = StubURLProtocol.session { request in
            switch request.url?.host {
            case "lyricsplus.binimum.org": return .ok(body, delay: 0.05)
            case "lyricsplus.atomix.one": return .ok(#"{"lyrics":[]}"#)
            default: return .init(status: 402, body: broke)
            }
        }
        let provider = LyricsPlusProvider(session: session)
        let lines = await provider.lyrics(title: "Get Lucky", artist: "Daft Punk", durationMs: 248_000, isrc: "USQX91300809")
        XCTAssertEqual(lines?.sung.count, 87)
        XCTAssertEqual(StubURLProtocol.requests(id).count, 6)
        XCTAssertTrue(StubURLProtocol.requests(id).allSatisfy { $0.query("isrc") == "USQX91300809" && $0.query("title") == "Get Lucky" })
        // Next time the host that answered goes first in line. Every mirror is still started, and
        // concurrent tasks give no order to assert, so this only proves the second lookup works.
        _ = await provider.lyrics(title: "Get Lucky", artist: "Daft Punk", durationMs: 248_000)
        XCTAssertEqual(StubURLProtocol.requests(id).count, 12)
    }

}

/// The community databases and the YouTube sources, against real (or, for SimpMusic,
/// schema-faithful) answers.
final class CommunityProviderTests: XCTestCase {

    func testReadsALineSyncedUnisonEntry() throws {
        let root = try XCTUnwrap(LyricsJSON.parse(Fixture.text("unison-golden-hour.json"))?.object)
        XCTAssertEqual(root["success"], .bool(true))
        let lines = try XCTUnwrap(UnisonProvider.lines(of: XCTUnwrap(UnisonProvider.Entry(root["data"])))).sung
        XCTAssertEqual(lines.prefix(2).map(\.text), ["Throw quiet flag pocket bridge", "Pepper' train press silver, shadow shadow Shake, tablet' cover print sunny"])
        XCTAssertEqual(lines[0].timeMs, 15_460)
        XCTAssertFalse(lines.contains(where: \.isWordSynced))
    }

    func testReadsAWordSyncedUnisonEntryAsTTML() throws {
        let lines = try XCTUnwrap(UnisonProvider.lines(of: .init(
            lyrics: #"<tt><body><div><p begin="1.0" end="2.0"><span begin="1.0" end="1.4">hold</span> <span begin="1.4" end="2.0">on</span></p></div></body></tt>"#,
            format: "ttml",
            syncType: "wordsync"
        )))
        let line = try XCTUnwrap(lines.sung.first)
        XCTAssertEqual(line.text, "hold on")
        XCTAssertTrue(line.isWordSynced)
        XCTAssertEqual(line.words[0].endMs, 1_400)
    }

    func testReadsAnUnsyncedUnisonEntryAsPlainLines() throws {
        let lines = try XCTUnwrap(UnisonProvider.lines(of: .init(lyrics: "  first line \n\n second line \n", format: "lrc", syncType: "plain")))
        XCTAssertEqual(lines.map(\.text), ["first line", "second line"])
        XCTAssertTrue(lines.allSatisfy { $0.timeMs == 0 })
    }

    func testAnEntryWithNoLyricsInItIsNotAMatch() {
        XCTAssertNil(UnisonProvider.lines(of: .init(format: "lrc", syncType: "linesync")))
        XCTAssertNil(UnisonProvider.lines(of: .init(lyrics: "  ", format: "lrc", syncType: "linesync")))
    }

    func testUnisonsNotFoundIsAMiss() async throws {
        let body = try Fixture.text("unison-404.json")
        let (session, _) = StubURLProtocol.session { _ in .status(404, body) }
        let lines = await UnisonProvider(session: session).lyrics(title: "Get Lucky", artist: "Daft Punk", durationMs: 248_000)
        XCTAssertNil(lines)
    }

    func testSimpMusicPrefersRichSyncFromTheCutClosestInLength() throws {
        let body = try Fixture.text("simpmusic-get-lucky-constructed.json")
        let lines = try XCTUnwrap(SimpMusicProvider.parse(body, durationMs: 248_000)).sung
        XCTAssertTrue(lines.allSatisfy(\.isWordSynced))
        XCTAssertEqual(lines.first?.text, "Tile press soft fast press hang")
        // The escaped apostrophe is decoded.
        XCTAssertTrue(lines.contains { $0.text == "Tool't chilly fresh pickle" })
        // The 369s album entry is outside the tolerance for a 248s video.
        XCTAssertFalse(lines.contains { $0.text == "album cut line" })
    }

    func testSimpMusicReadsEitherSuccessEnvelopeAndNothingElse() throws {
        let entry = #"{"durationSeconds": 248, "syncedLyrics": "[00:15.03]Tile press soft fast press hang"}"#
        // The published schema's envelope, and the `type` spelling other clients read.
        XCTAssertEqual(SimpMusicProvider.parse(#"{"success": true, "data": [\#(entry)]}"#, durationMs: 248_000)?.sung.first?.text, "Tile press soft fast press hang")
        XCTAssertEqual(SimpMusicProvider.parse(#"{"type": "success", "data": [\#(entry)]}"#, durationMs: 248_000)?.sung.first?.text, "Tile press soft fast press hang")
        // A failed lookup carries an error rather than data, and anything else is not an answer.
        XCTAssertNil(SimpMusicProvider.parse(#"{"success": false, "error": {"code": 404, "reason": "Not found"}}"#, durationMs: 248_000))
        XCTAssertNil(SimpMusicProvider.parse(#"{"type": "error", "data": [\#(entry)]}"#, durationMs: 248_000))
        XCTAssertNil(SimpMusicProvider.parse(#"{"data": [\#(entry)]}"#, durationMs: 248_000))
    }

    func testSimpMusicsCloudflareBlockIsAMiss() throws {
        XCTAssertNil(SimpMusicProvider.parse(try Fixture.text("simpmusic-403.html"), durationMs: 248_000))
    }

    func testFindsTheLyricsTabAndReadsItsText() throws {
        let next = LyricsJSON.parse(try Fixture.text("youtube-next-4D7u5KF7SP8.json"))
        let endpoint = try XCTUnwrap(YouTubeMusicLyricsProvider.lyricsBrowseEndpoint(inNext: next))
        XCTAssertEqual(endpoint.browseId, "MPLYt_K8qWMWVqXGi-8")
        let lines = try XCTUnwrap(YouTubeMusicLyricsProvider.lines(inBrowse: LyricsJSON.parse(try Fixture.text("youtube-browse-lyrics-4D7u5KF7SP8.json"))))
        XCTAssertEqual(lines.first?.text, "Tile press soft fast press hang")
        XCTAssertTrue(lines.allSatisfy { $0.timeMs == 0 && !$0.text.contains("\r") })
    }

    func testReadsTranscriptCuesAsTimedLines() throws {
        let response = LyricsJSON.parse("""
        {"actions":[{"updateEngagementPanelAction":{"content":{"transcriptRenderer":{"body":{"transcriptBodyRenderer":{"cueGroups":[
          {"transcriptCueGroupRenderer":{"cues":[{"transcriptCueRenderer":{"cue":{"simpleText":"♪ Tile press soft fast press hang ♪"},"startOffsetMs":"15030","durationMs":"4000"}}]}},
          {"transcriptCueGroupRenderer":{"cues":[{"transcriptCueRenderer":{"cue":{"runs":[{"text":"Leaf gate"},{"text":" drawer scrub"}]},"startOffsetMs":"19550"}}]}},
          {"transcriptCueGroupRenderer":{"cues":[{"transcriptCueRenderer":{"cue":{"simpleText":"♪"},"startOffsetMs":"1000"}}]}}
        ]}}}}}}]}
        """)
        let lines = try XCTUnwrap(YouTubeTranscriptLyricsProvider.lines(inTranscript: response))
        XCTAssertEqual(lines.map(\.text), ["Tile press soft fast press hang", "Leaf gate drawer scrub"])
        XCTAssertEqual(lines.map(\.timeMs), [15_030, 19_550])
    }

    func testTheYouTubeSourcesAskTheInnerTubeClientForTheExactVideo() async throws {
        let next = try Fixture.data("youtube-next-4D7u5KF7SP8.json")
        let browse = try Fixture.data("youtube-browse-lyrics-4D7u5KF7SP8.json")
        let (session, id) = StubURLProtocol.session { request in
            request.url?.path.hasSuffix("/next") == true ? .ok(next) : .ok(browse)
        }
        let client = LyricsWebRemixClient(session: session)
        let lines = await YouTubeMusicLyricsProvider(client: client).lyrics(videoId: "4D7u5KF7SP8")
        XCTAssertGreaterThan(lines?.count ?? 0, 20)
        let requests = StubURLProtocol.requests(id)
        XCTAssertEqual(requests.map { $0.url?.path }, ["/youtubei/v1/next", "/youtubei/v1/browse"])
        let nextBody = try XCTUnwrap(requests[0].httpBody.flatMap { LyricsJSON.parse(String(decoding: $0, as: UTF8.self)) })
        XCTAssertEqual(nextBody["videoId"]?.content, "4D7u5KF7SP8")
        XCTAssertEqual(nextBody["playlistId"]?.content, "RDAMVM4D7u5KF7SP8")
        XCTAssertEqual(nextBody["context"]?["client"]?["clientName"]?.content, "WEB_REMIX")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "X-YouTube-Client-Name"), "67")
        let browseBody = try XCTUnwrap(requests[1].httpBody.flatMap { LyricsJSON.parse(String(decoding: $0, as: UTF8.self)) })
        XCTAssertEqual(browseBody["browseId"]?.content, "MPLYt_K8qWMWVqXGi-8")
        // A malformed id is never sent.
        let none = await YouTubeMusicLyricsProvider(client: client).lyrics(videoId: "not-an-id")
        XCTAssertNil(none)
    }

    func testTranscriptParamsAreTheOneFieldProtobufAndroidSends() {
        XCTAssertEqual(LyricsWebRemixClient.transcriptParams("4D7u5KF7SP8"), "Cgs0RDd1NUtGN1NQOA==")
    }
}
