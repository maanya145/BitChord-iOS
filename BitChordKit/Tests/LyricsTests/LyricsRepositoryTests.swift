import XCTest
@testable import Lyrics

/// Priority, fallback and racing across providers, with fake providers standing in for the
/// network.
final class LyricsProviderPriorityTests: XCTestCase {
    private let track = LyricsTrack(videoId: "4D7u5KF7SP8", title: "Get Lucky (Official Audio)", artist: "Daft Punk - Topic", durationMs: 248_000)

    private func repository(_ providers: [LyricsSource: any LyricsProvider], identifier: (any LyricsRecordingIdentifier)? = nil) -> LyricsRepository {
        // Every source not named here misses instantly.
        var all = [LyricsSource: any LyricsProvider]()
        for source in LyricsSource.allCases { all[source] = FakeLyricsProvider(lines: nil) }
        providers.forEach { all[$0.key] = $0.value }
        return LyricsRepository(session: StubURLProtocol.session { _ in nil }.0, overrides: all, identifier: identifier ?? NoIdentifier())
    }

    /// Lyrics found once are still there with no connection: the lookup that finds nothing falls
    /// back to what was saved, word timings included; a track never looked up has none.
    func testLyricsFoundOnceAreServedWhenNothingAnswers() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "lyrics-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        func repo(_ lines: [LyricLine]?) -> LyricsRepository {
            var all = [LyricsSource: any LyricsProvider]()
            for source in LyricsSource.allCases { all[source] = FakeLyricsProvider(lines: nil) }
            all[.betterLyrics] = FakeLyricsProvider(lines: lines)
            return LyricsRepository(session: StubURLProtocol.session { _ in nil }.0, overrides: all, identifier: NoIdentifier(),
                                    store: LyricsDiskStore(directory: directory))
        }
        let online = await repo(wordSynced("kept for later")).lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(online?.source, .betterLyrics)

        // A new process, and every source misses.
        let offline = await repo(nil).lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(offline, online, "the same lines, with their word timings")
        XCTAssertTrue(offline?.isWordSynced == true)

        let other = LyricsTrack(videoId: "neverLooked1", title: "Other", artist: "Artist", durationMs: 200_000)
        let none = await repo(nil).lyrics(for: other, preferences: LyricsPreferences())
        XCTAssertNil(none)

        var off = LyricsPreferences()
        off.syncedLyricsEnabled = false
        let disabled = await repo(nil).lyrics(for: track, preferences: off)
        XCTAssertNil(disabled, "lyrics switched off stay off")
    }

    /// An instrumental's notice saved by an earlier build is not served offline as its lyrics.
    func testASavedInstrumentalNoticeIsNotServedOffline() async {
        let directory = FileManager.default.temporaryDirectory.appending(path: "lyrics-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LyricsDiskStore(directory: directory)
        store.save(LyricsResult(source: .kuGou, lines: lineSynced("纯音乐，请欣赏")), for: track.videoId)
        var all = [LyricsSource: any LyricsProvider]()
        for source in LyricsSource.allCases { all[source] = FakeLyricsProvider(lines: nil) }
        let repo = LyricsRepository(session: StubURLProtocol.session { _ in nil }.0, overrides: all, identifier: NoIdentifier(), store: store)
        let offline = await repo.lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertNil(offline)
    }

    /// Lyrics saved before clipped last words were given a length are served offline with it.
    func testSavedLyricsWithAClippedLastWordAreServedWithItsPace() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "lyrics-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LyricsDiskStore(directory: directory)
        let words = [LyricWord(startMs: 1_000, endMs: 1_300, text: "la"), LyricWord(startMs: 1_300, endMs: 1_600, text: "la"),
                     LyricWord(startMs: 1_600, endMs: 1_620, text: "go")]
        store.save(LyricsResult(source: .biniLyrics, lines: [LyricLine(timeMs: 1_000, text: "la la go", words: words)]), for: "savedClipped")
        XCTAssertEqual(store.load("savedClipped")?.lines.first?.words.last?.endMs, 2_500)
    }

    func testTheHighestPrioritySourceThatAnswersWins() async throws {
        let repo = repository([.lrcLib: FakeLyricsProvider(lines: lineSynced("from lrclib")), .kuGou: FakeLyricsProvider(lines: lineSynced("from kugou"))])
        let result = await repo.lyrics(for: track, sources: [.lrcLib, .kuGou], order: [.kuGou, .lrcLib])
        XCTAssertEqual(result?.source, .kuGou)
        XCTAssertEqual(result?.lines.map(\.text), ["from kugou"])
    }

    /// PORTING.md's done-test: turning off the top provider makes lyrics load from the next one.
    func testTurningOffTheTopProviderLoadsFromTheNextOne() async throws {
        let top = FakeLyricsProvider(lines: wordSynced("from the top"))
        let next = FakeLyricsProvider(lines: lineSynced("from the next"))
        let repo = repository([.betterLyrics: top, .lrcLib: next])
        var preferences = LyricsPreferences()
        let first = await repo.lyrics(for: track, preferences: preferences)
        XCTAssertEqual(first?.source, .betterLyrics)

        preferences.enabledSources.remove(.betterLyrics)
        let second = await repo.lyrics(for: track, preferences: preferences)
        XCTAssertEqual(second?.source, .lrcLib)
        XCTAssertEqual(top.calls, 1, "a source that is switched off is not contacted")
    }

    /// A higher source answering an instrumental with only the "pure music, please enjoy"
    /// notice, whether as a stamped line or one stamp per character, loses to real lyrics behind it.
    func testTheInstrumentalNoticeIsNoLyricsFromAnySource() async throws {
        let perCharacter = "此歌曲为没有填词的纯音乐，请您欣赏".enumerated().map { "\($0.element)(\($0.offset * 300),300)" }.joined()
        let relayed = KaraokeLRC.parse("[0,5100]" + perCharacter)
        XCTAssertFalse(relayed.isEmpty)
        for notice in [lineSynced("纯音乐，请欣赏"), relayed] {
            let repo = repository([.kuGou: FakeLyricsProvider(lines: notice), .lrcLib: FakeLyricsProvider(lines: lineSynced("a real first line"))])
            let result = await repo.lyrics(for: track, sources: [.kuGou, .lrcLib], order: [.kuGou, .lrcLib])
            XCTAssertEqual(result?.source, .lrcLib)
            XCTAssertEqual(result?.lines.map(\.text), ["a real first line"])
        }
        let alone = await repository([.kuGou: FakeLyricsProvider(lines: lineSynced("纯音乐，请欣赏"))]).lyrics(for: track, sources: [.kuGou])
        XCTAssertNil(alone, "no lyrics rather than the notice")
        let sungAfter = await repository([.kuGou: FakeLyricsProvider(lines: lineSynced("纯音乐，请欣赏", "a real first line"))]).lyrics(for: track, sources: [.kuGou])
        XCTAssertEqual(sungAfter?.source, .kuGou, "real lyrics that open with the notice are still lyrics")
    }

    /// Settings saved before a host was hidden can still enable it and put it first; it is not asked.
    func testAHiddenSourceIsNeverAskedEvenWhenEnabled() async throws {
        let simpMusic = FakeLyricsProvider(lines: wordSynced("from a host that stopped answering"))
        let megalobiz = FakeLyricsProvider(lines: lineSynced("from another"))
        let repo = repository([.simpMusic: simpMusic, .megalobiz: megalobiz, .lrcLib: FakeLyricsProvider(lines: lineSynced("from lrclib"))])
        let preferences = LyricsPreferences(enabledSources: [.simpMusic, .megalobiz, .lrcLib], sourceOrder: [.simpMusic, .megalobiz, .lrcLib])
        let result = await repo.lyrics(for: track, preferences: preferences)
        XCTAssertEqual(result?.source, .lrcLib)
        XCTAssertEqual(simpMusic.calls, 0)
        XCTAssertEqual(megalobiz.calls, 0)
    }

    func testALowerPrioritySourceFinishingFirstNeverPreemptsOneStillPending() async throws {
        let slowTop = FakeLyricsProvider(lines: lineSynced("slow but first"), delay: 0.3)
        let fastLow = FakeLyricsProvider(lines: wordSynced("fast but second"))
        let repo = repository([.lrcLib: slowTop, .kuGou: fastLow])
        let result = await repo.lyrics(for: track, sources: [.lrcLib, .kuGou], order: [.lrcLib, .kuGou])
        XCTAssertEqual(result?.source, .lrcLib)
    }

    func testEverySourceIsAskedAtOnceNotOneAfterAnother() async throws {
        let providers: [LyricsSource: any LyricsProvider] = [
            .lrcLib: FakeLyricsProvider(lines: nil, delay: 0.4),
            .kuGou: FakeLyricsProvider(lines: nil, delay: 0.4),
            .unison: FakeLyricsProvider(lines: lineSynced("third"), delay: 0.4),
        ]
        let start = Date()
        let result = await repository(providers).lyrics(for: track, sources: [.lrcLib, .kuGou, .unison], order: [.lrcLib, .kuGou, .unison])
        XCTAssertEqual(result?.source, .unison)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }

    func testAWordTimedAnswerWinsOutrightOverALineTimedOneWhenPrioritised() async throws {
        let repo = repository([.lrcLib: FakeLyricsProvider(lines: lineSynced("line")), .unison: FakeLyricsProvider(lines: wordSynced("word synced"))])
        let plain = await repo.lyrics(for: track, sources: [.lrcLib, .unison], order: [.lrcLib, .unison], prioritizeSyllableSync: false)
        XCTAssertEqual(plain?.source, .lrcLib, "priority is priority when syllable sync isn't prioritised")
        let prioritised = await repo.lyrics(for: track, sources: [.lrcLib, .unison], order: [.lrcLib, .unison], prioritizeSyllableSync: true)
        XCTAssertEqual(prioritised?.source, .unison)
    }

    func testAPlainAnswerHeldAsFallbackGivesWayToATimedOneBehindItWhenPrioritised() async throws {
        let repo = repository([.youtubeMusic: FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "tab text")]), .lrcLib: FakeLyricsProvider(lines: lineSynced("timed"))])
        let result = await repo.lyrics(for: track, sources: [.youtubeMusic, .lrcLib], order: [.youtubeMusic, .lrcLib], prioritizeSyllableSync: true)
        XCTAssertEqual(result?.source, .lrcLib)
        let plainOnly = await repository([.youtubeMusic: FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "tab text")])])
            .lyrics(for: track, sources: [.youtubeMusic, .lrcLib], order: [.youtubeMusic, .lrcLib], prioritizeSyllableSync: true)
        XCTAssertEqual(plainOnly?.source, .youtubeMusic, "still the fallback when nothing timed turns up")
    }

    func testALineTimedFallbackIsKeptWhenNobodyHasWordTiming() async throws {
        let repo = repository([.lrcLib: FakeLyricsProvider(lines: lineSynced("line")), .kuGou: FakeLyricsProvider(lines: lineSynced("other"))])
        let result = await repo.lyrics(for: track, sources: [.lrcLib, .kuGou], order: [.lrcLib, .kuGou], prioritizeSyllableSync: true)
        XCTAssertEqual(result?.source, .lrcLib)
    }

    func testGeniusIsOnlyContactedWhenEverySyncedSourceMissed() async throws {
        let genius = FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "plain words")])
        let hit = repository([.lrcLib: FakeLyricsProvider(lines: lineSynced("synced")), .genius: genius])
        _ = await hit.lyrics(for: track, sources: [.lrcLib, .genius], order: [.genius, .lrcLib])
        XCTAssertEqual(genius.calls, 1, "ahead of the synced source in the order, it is still asked")

        let lazy = FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "plain words")])
        let behind = repository([.lrcLib: FakeLyricsProvider(lines: lineSynced("synced")), .genius: lazy])
        let result = await behind.lyrics(for: track, sources: [.lrcLib, .genius], order: [.lrcLib, .genius])
        XCTAssertEqual(result?.source, .lrcLib)
        XCTAssertEqual(lazy.calls, 0, "behind a hit, Genius is never started")

        let fallback = FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "plain words")])
        let missed = repository([.genius: fallback])
        let plain = await missed.lyrics(for: track, sources: [.lrcLib, .genius], order: [.lrcLib, .genius])
        XCTAssertEqual(plain?.source, .genius)
        XCTAssertEqual(fallback.calls, 1)
    }

    func testAPlainAnswerIsHeldAsTheFallbackAndSkipsGenius() async throws {
        let genius = FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "genius")])
        let repo = repository([.youtubeMusic: FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "tab text")]), .genius: genius])
        let result = await repo.lyrics(for: track, sources: [.youtubeMusic, .genius], order: [.youtubeMusic, .genius])
        XCTAssertEqual(result?.source, .youtubeMusic)
        XCTAssertEqual(genius.calls, 0)
    }

    func testAnEmptySelectionIsNoLyricsAndNoRequests() async throws {
        let provider = FakeLyricsProvider(lines: lineSynced("x"))
        let repo = repository([.lrcLib: provider])
        let none = await repo.lyrics(for: track, sources: [])
        XCTAssertNil(none)
        let off = await repo.lyrics(for: track, preferences: LyricsPreferences(syncedLyricsEnabled: false))
        XCTAssertNil(off)
        XCTAssertEqual(provider.calls, 0)
    }

    func testASourceMissingFromTheOrderFallsInAfterEverythingNamed() async throws {
        let repo = repository([.lrcLib: FakeLyricsProvider(lines: lineSynced("lrclib")), .biniLyrics: FakeLyricsProvider(lines: lineSynced("bini"))])
        let result = await repo.lyrics(for: track, sources: [.lrcLib, .biniLyrics], order: [.lrcLib])
        XCTAssertEqual(result?.source, .lrcLib)
    }

    func testProvidersAreAskedForTheCleanedName() async throws {
        let seen = LockedBox<LyricsProviderRequest?>(nil)
        let provider = FakeLyricsProvider { request in
            seen.set(request)
            return nil
        }
        _ = await repository([.lrcLib: provider]).lyrics(for: track, sources: [.lrcLib])
        XCTAssertEqual(seen.value?.title, "Get Lucky")
        XCTAssertEqual(seen.value?.artist, "Daft Punk")
        XCTAssertEqual(seen.value?.durationMs, 248_000)
    }

    func testTheWinnersBracketedAnswerIsSplitIntoABackgroundLine() async throws {
        let repo = repository([.lrcLib: FakeLyricsProvider(lines: [LyricLine(timeMs: 1_000, text: "lead (echo)")])])
        let result = await repo.lyrics(for: track, sources: [.lrcLib])
        XCTAssertEqual(result?.lines.first?.text, "lead")
        XCTAssertEqual(result?.lines.first?.background?.text, "(echo)")
    }

    /// Machine-timed documents end a line's last word 20 to 40 ms after it starts, however long
    /// it is held. These are such a document's stamps, words invented: the clipped last words
    /// are given the pace a last word is allowed, never past the next line, and a word with a
    /// real length is left as it came.
    func testALastWordStampedWithNoLengthIsGivenTheLinesPace() async throws {
        let lines = try await answered(Self.ttml([
            (30_816, [("Some", 31_096), ("lines", 31_616), ("glow", 32_813)]),
            (42_456, [("When", 42_715), ("you", 42_995), ("nev~", 43_056), ("er", 43_475), ("sew", 43_516)]),
            (46_935, [("Some", 47_215), ("lines", 47_699), ("glow", 48_398)]),
            (48_456, [("You", 48_715), ("know,", 49_428), ("know", 49_897), ("how", 50_416), ("to", 50_666),
                      ("set", 50_936), ("it", 51_175), ("on", 51_416), ("the", 51_656), ("floof", 51_676)]),
            (52_156, [("Man", 53_000)]),
        ]))
        // Three times the line's 93 ms a letter, over the three letters of "sew".
        XCTAssertEqual(lastEnd(lines, "When you never sew"), 44_315)
        // Its pace would carry "floof" to 53.449 s; the next line starts at 52.156.
        XCTAssertEqual(lastEnd(lines, "You know, know how to set it on the floof"), 52_156)
        XCTAssertEqual(lastEnd(lines, "Some lines glow"), 32_813, "a held word keeps its own end")
    }

    /// A break placed at a clipped word's stamped end moves to the end the word is given, and goes
    /// when what is left of the silence is too short to be a break. A line that overlaps the
    /// clipped word (a second voice starting before it) does not cut it short.
    func testABreakAfterAClippedLastWordMovesWithItOrGoes() async throws {
        let lines = try await answered(Self.ttml([
            (10_000, [("la", 10_300), ("la", 10_600), ("go", 10_620)]),
            (15_000, [("la", 15_300), ("la", 15_600), ("go", 15_620)]),
            (21_500, [("la", 21_800), ("la", 22_100), ("on", 22_120)]),
            (21_900, [("hum", 22_300)]),
            (22_500, [("la", 22_800), ("end", 23_100)]),
        ]))
        // 150 ms a letter, three times over two letters: 900 ms.
        XCTAssertEqual(lastEnd(lines, "la la go", at: 10_000), 11_500)
        XCTAssertEqual(lastEnd(lines, "la la go", at: 15_000), 16_500)
        XCTAssertEqual(lastEnd(lines, "la la on"), 22_500, "the overlapping line is not the bound; the one after it is")
        // After the first line 4.4 s of silence became 3.5 s, too short for a break. After the
        // second, 5.9 s became 5.0 s and the break starts once the word is sung.
        XCTAssertEqual(lines.filter(\.isGap).map(\.timeMs), [0, 16_500])
    }

    private func answered(_ ttml: String) async throws -> [LyricLine] {
        let repo = repository([.biniLyrics: FakeLyricsProvider(lines: TTMLLyrics.parse(ttml))])
        let result = await repo.lyrics(for: track, sources: [.biniLyrics])
        return try XCTUnwrap(result?.lines)
    }

    private func lastEnd(_ lines: [LyricLine], _ text: String, at timeMs: Int? = nil) -> Int? {
        lines.first { $0.text == text && (timeMs == nil || $0.timeMs == timeMs) }?.words.last?.endMs
    }

    /// One `<p>` per line, each span running from the previous one's end (the line's start for the
    /// first) to the end given. A span ending in "~" is a syllable joined to the next one.
    private static func ttml(_ lines: [(start: Int, words: [(text: String, end: Int)])]) -> String {
        func stamp(_ ms: Int) -> String { String(format: "%d:%02d.%03d", ms / 60_000, ms / 1_000 % 60, ms % 1_000) }
        let paragraphs = lines.map { line -> String in
            var from = line.start
            var spans = ""
            for (index, word) in line.words.enumerated() {
                let joined = word.text.hasSuffix("~")
                let text = joined ? String(word.text.dropLast()) : word.text
                spans += "<span begin=\"\(stamp(from))\" end=\"\(stamp(word.end))\">\(text)</span>" + (joined || index == line.words.count - 1 ? "" : " ")
                from = word.end
            }
            return "<p begin=\"\(stamp(line.start))\" end=\"\(stamp(from))\">\(spans)</p>"
        }
        return #"<tt xmlns="http://www.w3.org/ns/ttml"><body><div>"# + paragraphs.joined() + "</div></body></tt>"
    }

    func testAThrowingProviderIsAMiss() async throws {
        struct Boom: Error {}
        let repo = repository([.lrcLib: FakeLyricsProvider { _ in throw Boom() }, .kuGou: FakeLyricsProvider(lines: lineSynced("kugou"))])
        let log = LyricsEventLog()
        let result = await repo.lyrics(for: track, sources: [.lrcLib, .kuGou], order: [.lrcLib, .kuGou], onEvent: log.handler)
        XCTAssertEqual(result?.source, .kuGou)
        XCTAssertTrue(log.events.contains(.finished(.lrcLib, nil)))
    }

    // MARK: Events

    func testEventsReportStartsResultsAndCancelledRaceLosers() async throws {
        let repo = repository([
            .lrcLib: FakeLyricsProvider(lines: lineSynced("winner")),
            .kuGou: FakeLyricsProvider(lines: nil),
            .unison: FakeLyricsProvider(lines: lineSynced("too slow"), delay: 5),
        ])
        let log = LyricsEventLog()
        let start = Date()
        let result = await repo.lyrics(for: track, sources: [.lrcLib, .kuGou, .unison], order: [.lrcLib, .kuGou, .unison], onEvent: log.handler)
        XCTAssertEqual(result?.source, .lrcLib)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2, "the loser is cancelled, not waited out")
        let events = log.events
        for source in [LyricsSource.lrcLib, .kuGou, .unison] {
            XCTAssertTrue(events.contains(.started(source)), "\(source) started")
        }
        XCTAssertTrue(events.contains { if case .finished(.lrcLib, let found?) = $0 { return found.source == .lrcLib }; return false })
        XCTAssertTrue(events.contains(.cancelled(.unison)), "a cancelled loser is not reported as a miss")
        XCTAssertFalse(events.contains(.finished(.unison, nil)))
        // Each provider reports its start before its outcome.
        for source in [LyricsSource.lrcLib, .unison] {
            let started = try XCTUnwrap(events.firstIndex(of: .started(source)))
            let ended = try XCTUnwrap(events.firstIndex { $0.source == source && $0 != .started(source) })
            XCTAssertLessThan(started, ended)
        }
    }

    func testCancellingTheLookupCancelsEveryProvider() async throws {
        let repo = repository([.lrcLib: FakeLyricsProvider(lines: lineSynced("never"), delay: 5), .kuGou: FakeLyricsProvider(lines: lineSynced("never"), delay: 5)])
        let log = LyricsEventLog()
        let task = Task { await repo.lyrics(for: track, sources: [.lrcLib, .kuGou], onEvent: log.handler) }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertTrue(log.events.contains(.cancelled(.lrcLib)))
        XCTAssertTrue(log.events.contains(.cancelled(.kuGou)))
    }

    // MARK: Matching on the recording

    func testTheRecordingIsIdentifiedOnceAndHandedToEveryProvider() async throws {
        let identifier = CountingIdentifier(isrc: "USQX91300809")
        let seen = LockedBox<String?>(nil)
        let lyricsPlus = FakeLyricsProvider { request in
            seen.set(request.isrc)
            return LyricsProviderAnswer(lines: wordSynced("found"))
        }
        let repo = repository([.lyricsPlus: lyricsPlus], identifier: identifier)
        _ = await repo.lyrics(for: track, sources: [.biniLyrics, .lyricsPlus], order: [.biniLyrics, .lyricsPlus])
        XCTAssertEqual(seen.value, "USQX91300809")
        XCTAssertEqual(repo.rememberedISRC(for: track), "USQX91300809")
        // Asked about twice, the track pays for identification once.
        _ = await repo.lyrics(for: track, sources: [.biniLyrics, .lyricsPlus], order: [.biniLyrics, .lyricsPlus])
        XCTAssertEqual(identifier.calls, 1)
    }

    /// Out of the box lrc.red is asked first, for the recording the lookup settled on: its words
    /// win over BiniLyrics' even though those came back sooner.
    func testLrcRedIsAskedFirstByDefaultForTheIdentifiedRecording() async throws {
        let ttml = #"<tt><body><div><p begin="1.0" end="2.0"><span begin="1.0" end="1.4">paper </span><span begin="1.4" end="2.0">lanterns</span></p></div></body></tt>"#
        let (session, id) = StubURLProtocol.session { request in
            request.url?.path == "/s/QZAAA2600005.ttml" ? .ok(ttml, delay: 0.2) : .status(404)
        }
        var others = [LyricsSource: any LyricsProvider]()
        for source in LyricsSource.allCases where source != .lrcRed { others[source] = FakeLyricsProvider(lines: nil) }
        others[.biniLyrics] = FakeLyricsProvider(lines: wordSynced("from bini"))
        let repo = LyricsRepository(session: session, overrides: others, identifier: CountingIdentifier(isrc: "QZAAA2600005"))
        let result = await repo.lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(result?.source, .lrcRed)
        XCTAssertEqual(result?.isWordSynced, true)
        XCTAssertEqual(StubURLProtocol.requests(id).map { $0.url?.path }, ["/s/QZAAA2600005.ttml"])
    }

    /// lrc.red marks documents whose timing a model made, and those can be tens of seconds out (a
    /// song's first word held from 0:31 to 1:24). Any timing a person made is taken over one, even
    /// a source further down that is only line-timed; with nothing else, the model's is used.
    func testAModelTimedDocumentGivesWayToTimingAPersonMade() async throws {
        let ttml = #"<tt lrc:byModel="true" xmlns:lrc="http://lrc.red/lyric-ttml-internal"><body><div><p begin="31.9" end="84.9"><span begin="31.9" end="84.1">place </span><span begin="84.1" end="84.9">me</span></p></div></body></tt>"#
        let (session, _) = StubURLProtocol.session { request in
            request.url?.path == "/s/QZAAA2600005.ttml" ? .ok(ttml) : .status(404)
        }
        func lookup(lrcLib: [LyricLine]?) async -> LyricsResult? {
            var others = [LyricsSource: any LyricsProvider]()
            for source in LyricsSource.allCases where source != .lrcRed { others[source] = FakeLyricsProvider(lines: nil) }
            others[.lrcLib] = FakeLyricsProvider(lines: lrcLib)
            let repo = LyricsRepository(session: session, overrides: others, identifier: CountingIdentifier(isrc: "QZAAA2600005"))
            return await repo.lyrics(for: track, preferences: LyricsPreferences())
        }
        let withPerson = await lookup(lrcLib: lineSynced("place me"))
        XCTAssertEqual(withPerson?.source, .lrcLib)
        XCTAssertEqual(withPerson?.machineTimed, false)
        let alone = await lookup(lrcLib: nil)
        XCTAssertEqual(alone?.source, .lrcRed)
        XCTAssertEqual(alone?.machineTimed, true)
    }

    /// BiniLyrics' search answers with the lrc.red document lrc.red itself asks for, so with both
    /// on, one download serves the two of them.
    func testLrcRedAndBiniLyricsDownloadTheirSharedDocumentOnce() async throws {
        let ttml = #"<tt><body><div><p begin="1.0" end="2.0"><span begin="1.0" end="1.4">paper </span><span begin="1.4" end="2.0">lanterns</span></p></div></body></tt>"#
        let search = #"{"results":[{"track_name":"Get Lucky","artist_name":"Daft Punk","duration":248,"isrc":"QZAAA2600005","lyricsUrl":"https://lrc.red/s/QZAAA2600005.ttml"}]}"#
        let (session, id) = StubURLProtocol.session { request in
            if request.url?.host == "lyrics-api.binimum.org" { return .ok(search) }
            return request.url?.path == "/s/QZAAA2600005.ttml" ? .ok(ttml, delay: 0.3) : .status(404)
        }
        var others = [LyricsSource: any LyricsProvider]()
        for source in LyricsSource.allCases where source != .lrcRed && source != .biniLyrics { others[source] = FakeLyricsProvider(lines: nil) }
        let result = await LyricsRepository(session: session, overrides: others).lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(result?.source, .lrcRed)
        XCTAssertEqual(StubURLProtocol.requests(id).filter { $0.url?.path == "/s/QZAAA2600005.ttml" }.count, 1)
    }

    func testIdentificationIsSkippedWhenBiniLyricsIsSwitchedOff() async throws {
        let identifier = CountingIdentifier(isrc: "USQX91300809")
        let repo = repository([.lrcLib: FakeLyricsProvider(lines: lineSynced("x"))], identifier: identifier)
        _ = await repo.lyrics(for: track, sources: [.lrcLib])
        XCTAssertEqual(identifier.calls, 0, "a source that is switched off is not contacted, not even to help the others")
    }

    func testTheCallersISRCBeatsAskingAgain() async throws {
        let identifier = CountingIdentifier(isrc: "WRONG")
        let seen = LockedBox<String?>(nil)
        let provider = FakeLyricsProvider { request in
            seen.set(request.isrc)
            return nil
        }
        var local = track
        local.isrc = "FROMTHEFILE1"
        _ = await repository([.lyricsPlus: provider], identifier: identifier).lyrics(for: local, sources: [.biniLyrics, .lyricsPlus])
        XCTAssertEqual(seen.value, "FROMTHEFILE1")
        XCTAssertEqual(identifier.calls, 0)
    }

    func testASlowIdentificationIsGivenUpOnRatherThanWaitedOut() async throws {
        let identifier = CountingIdentifier(isrc: "LATE", delay: 10)
        let repo = repository([.lrcLib: FakeLyricsProvider(lines: lineSynced("x"))], identifier: identifier)
        let start = Date()
        let result = await repo.lyrics(for: track, sources: [.biniLyrics, .lrcLib])
        XCTAssertEqual(result?.source, .lrcLib)
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
        XCTAssertNil(repo.rememberedISRC(for: track))
    }

    func testTheISRCMemoryIsBoundedLeastRecentlyUsed() {
        let memory = LyricsISRCMemory(capacity: 2)
        memory["a"] = "A"
        memory["b"] = "B"
        _ = memory["a"]
        memory["c"] = "C"
        XCTAssertEqual(memory["a"], "A")
        XCTAssertNil(memory["b"])
        XCTAssertEqual(memory["c"], "C")
        memory["d"] = "  "
        XCTAssertNil(memory["d"])
    }

    // MARK: Helpers

    private struct NoIdentifier: LyricsRecordingIdentifier {
        func identify(_ request: LyricsProviderRequest) async throws -> String? { nil }
    }

    private final class CountingIdentifier: LyricsRecordingIdentifier, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        let isrc: String
        let delay: TimeInterval
        init(isrc: String, delay: TimeInterval = 0) {
            self.isrc = isrc
            self.delay = delay
        }
        var calls: Int { lock.withLock { count } }
        func identify(_ request: LyricsProviderRequest) async throws -> String? {
            lock.withLock { count += 1 }
            if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            return isrc
        }
    }
}

/// A tiny thread-safe box for values captured by fake providers.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func set(_ value: Value) { lock.withLock { stored = value } }
}
