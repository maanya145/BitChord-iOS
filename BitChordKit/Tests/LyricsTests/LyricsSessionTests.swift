import XCTest
@testable import Lyrics

/// The per-track lookup and provider picker (Android: the lyrics half of `MainViewModel`).
@MainActor
final class LyricsProviderPickerTests: XCTestCase {
    private let track = LyricsTrack(videoId: "4D7u5KF7SP8", title: "Get Lucky", artist: "Daft Punk", durationMs: 248_000)

    private func session(_ providers: [LyricsSource: any LyricsProvider], embedded: @escaping @Sendable (URL) async -> [LyricLine]? = { _ in nil },
                         store: LyricsDiskStore? = nil) -> LyricsSession {
        var all = [LyricsSource: any LyricsProvider]()
        for source in LyricsSource.allCases { all[source] = FakeLyricsProvider(lines: nil) }
        providers.forEach { all[$0.key] = $0.value }
        let repository = LyricsRepository(session: StubURLProtocol.session { _ in nil }.0, overrides: all, identifier: NoIdentifier(), store: store)
        return LyricsSession(repository: repository, embedded: embedded)
    }

    private func settle(_ session: LyricsSession, until condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private var preferences: LyricsPreferences {
        LyricsPreferences(enabledSources: [.lrcLib, .kuGou, .unison], sourceOrder: [.lrcLib, .kuGou, .unison])
    }

    func testLoadsTheWinnerAndMarksEveryProvidersRow() async {
        let session = session([.lrcLib: FakeLyricsProvider(lines: nil), .kuGou: FakeLyricsProvider(lines: lineSynced("kugou"))])
        session.load(track, preferences: preferences)
        XCTAssertFalse(session.isChecked)
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.source, .kuGou)
        XCTAssertEqual(session.lines?.map(\.text), ["kugou"])
        XCTAssertEqual(session.providerStates[.lrcLib], .notFound)
        XCTAssertEqual(session.providerStates[.kuGou], .found)
        XCTAssertEqual(session.providerStates[.genius], .notFetched)
    }

    func testChoosingAFoundProviderAppliesItFromMemory() async {
        let unison = FakeLyricsProvider(lines: lineSynced("unison"))
        // LRCLIB is first in the order but answers second, so Unison's hit is held.
        let session = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("lrclib"), delay: 0.2), .unison: unison])
        session.load(track, preferences: LyricsPreferences(enabledSources: [.lrcLib, .unison], sourceOrder: [.lrcLib, .unison]))
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.source, .lrcLib)
        XCTAssertEqual(session.providerStates[.unison], .found)
        session.selectProvider(.unison)
        XCTAssertEqual(session.source, .unison)
        XCTAssertEqual(session.lines?.map(\.text), ["unison"])
        XCTAssertEqual(unison.calls, 1, "a completed hit is applied without going online")
    }

    func testChoosingAnUntouchedProviderFetchesItAlone() async {
        let genius = FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "from genius")])
        let session = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("lrclib")), .genius: genius])
        session.load(track, preferences: LyricsPreferences(enabledSources: [.lrcLib, .genius], sourceOrder: [.lrcLib, .genius]))
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.providerStates[.genius], .notFetched)
        session.selectProvider(.genius)
        XCTAssertEqual(session.selectedSource, .genius)
        await settle(session) { session.source == .genius }
        XCTAssertEqual(session.lines?.map(\.text), ["from genius"])
        XCTAssertEqual(session.providerStates[.genius], .found)
        XCTAssertEqual(genius.calls, 1)
    }

    func testChoosingAProviderThatMissedRetriesWithoutClearingTheCurrentLyrics() async {
        let missing = FakeLyricsProvider(lines: nil)
        let session = session([.lrcLib: missing, .kuGou: FakeLyricsProvider(lines: lineSynced("kugou"))])
        session.load(track, preferences: preferences)
        await settle(session) { session.isChecked && session.providerStates[.lrcLib] == .notFound }
        session.selectProvider(.lrcLib)
        await settle(session) { missing.calls == 2 && session.providerStates[.lrcLib] == .notFound }
        XCTAssertEqual(missing.calls, 2)
        XCTAssertEqual(session.source, .kuGou)
    }

    func testChoosingAProviderStillFetchingAppliesItWhenItLands() async {
        // Syllable sync prioritised, so the race keeps waiting on KuGou after LRCLIB's
        // line-synced answer.
        let session = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("lrclib")), .kuGou: FakeLyricsProvider(lines: lineSynced("slow kugou"), delay: 0.3)])
        session.load(track, preferences: LyricsPreferences(enabledSources: [.lrcLib, .kuGou], sourceOrder: [.lrcLib, .kuGou], prioritizeSyllableSync: true))
        await settle(session) { session.providerStates[.kuGou] == .fetching && session.providerStates[.lrcLib] == .found }
        XCTAssertEqual(session.providerStates[.kuGou], .fetching)
        session.selectProvider(.kuGou)
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.source, .kuGou)
        XCTAssertEqual(session.lines?.map(\.text), ["slow kugou"])
    }

    func testChoosingARaceLoserBeforeItIsCancelledRefetchesIt() async {
        // KuGou wins at 0.2 s, which cancels LRCLIB mid-flight; the tap on LRCLIB is honoured
        // with a request of its own instead of leaving the row stuck at "Fetching".
        let lrclib = FakeLyricsProvider(lines: lineSynced("slow lrclib"), delay: 0.4)
        let session = session([.kuGou: FakeLyricsProvider(lines: lineSynced("kugou"), delay: 0.2), .lrcLib: lrclib])
        session.load(track, preferences: LyricsPreferences(enabledSources: [.lrcLib, .kuGou], sourceOrder: [.kuGou, .lrcLib]))
        await settle(session) { session.providerStates[.lrcLib] == .fetching }
        session.selectProvider(.lrcLib)
        await settle(session) { session.source == .lrcLib }
        XCTAssertEqual(session.lines?.map(\.text), ["slow lrclib"])
        XCTAssertEqual(session.providerStates[.lrcLib], .found)
        XCTAssertEqual(lrclib.calls, 2)
    }

    func testTheSameTrackAndSettingsIsANoOpButChangedSourcesReload() async {
        let lrclib = FakeLyricsProvider(lines: lineSynced("lrclib"))
        let session = session([.lrcLib: lrclib])
        let settings = LyricsPreferences(enabledSources: [.lrcLib], sourceOrder: [.lrcLib])
        session.load(track, preferences: settings)
        await settle(session) { session.isChecked }
        session.load(track, preferences: settings)
        XCTAssertTrue(session.isChecked)
        XCTAssertEqual(lrclib.calls, 1)

        session.load(track, preferences: LyricsPreferences(enabledSources: [.lrcLib, .kuGou], sourceOrder: [.lrcLib, .kuGou]))
        await settle(session) { session.isChecked }
        XCTAssertEqual(lrclib.calls, 2)
    }

    /// The order and the syllable preference pick a different answer from the same providers, so
    /// changing either looks the playing track up again; the same settings again do not.
    func testReorderingSourcesOrFlippingSyllablePriorityLooksTheTrackUpAgain() async {
        let lrclib = FakeLyricsProvider(lines: lineSynced("line by line"))
        let session = session([.lrcLib: lrclib, .kuGou: FakeLyricsProvider(lines: wordSynced("word by word"))])
        let lrclibFirst = LyricsPreferences(enabledSources: [.lrcLib, .kuGou], sourceOrder: [.lrcLib, .kuGou])
        session.load(track, preferences: lrclibFirst)
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.source, .lrcLib)
        session.load(track, preferences: lrclibFirst)
        XCTAssertTrue(session.isChecked, "the same settings look nothing up")
        XCTAssertEqual(lrclib.calls, 1)

        var kugouFirst = lrclibFirst
        kugouFirst.sourceOrder = [.kuGou, .lrcLib]
        session.load(track, preferences: kugouFirst)
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.source, .kuGou, "the new order is asked")

        session.load(track, preferences: lrclibFirst)
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.source, .lrcLib)
        var syllableFirst = lrclibFirst
        syllableFirst.prioritizeSyllableSync = true
        session.load(track, preferences: syllableFirst)
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.source, .kuGou, "the word-timed answer wins once syllable sync is preferred")
    }

    func testSwitchedOffIsCheckedWithNothingToShow() {
        let session = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("x"))])
        session.load(track, preferences: LyricsPreferences(syncedLyricsEnabled: false))
        XCTAssertTrue(session.isChecked)
        XCTAssertNil(session.lines)
    }

    func testSwitchedOffIsCheckedEvenBeforeTheDurationArrives() {
        let session = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("x"))])
        var unknown = track
        unknown.durationMs = 0
        session.load(unknown, preferences: LyricsPreferences(syncedLyricsEnabled: false))
        XCTAssertTrue(session.isChecked, "nothing will be looked up, so there is no duration to wait for")
        XCTAssertNil(session.lines)
    }

    func testWaitsForTheDurationBeforeMatchingByName() async {
        let lrclib = FakeLyricsProvider(lines: lineSynced("lrclib"))
        let session = session([.lrcLib: lrclib])
        var unknown = track
        unknown.durationMs = 0
        session.load(unknown, preferences: LyricsPreferences(enabledSources: [.lrcLib], sourceOrder: [.lrcLib]))
        XCTAssertFalse(session.isChecked)
        XCTAssertEqual(lrclib.calls, 0)
        // The re-trigger carrying the duration is not dropped as a duplicate.
        session.load(track, preferences: LyricsPreferences(enabledSources: [.lrcLib], sourceOrder: [.lrcLib]))
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.lines?.map(\.text), ["lrclib"])
    }

    func testADownloadedFilesOwnLyricsComeFirstAndWorkOffline() async {
        let lrclib = FakeLyricsProvider(lines: lineSynced("network"))
        let session = session([.lrcLib: lrclib], embedded: { _ in lineSynced("from the file") })
        var local = track
        local.durationMs = 0
        local.localFileURL = URL(fileURLWithPath: "/tmp/song.m4a")
        session.load(local, preferences: LyricsPreferences(enabledSources: [.lrcLib], sourceOrder: [.lrcLib]))
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.lines?.map(\.text), ["from the file"])
        XCTAssertNil(session.source, "the file names no provider")
        XCTAssertEqual(lrclib.calls, 0)
    }

    /// Untimed words from the file show at once and stand in until a source answers with timing;
    /// a source's own untimed copy does not displace them.
    func testAFilesUntimedLyricsGiveWayOnlyToTimedOnes() async {
        let fromFile = [LyricLine(timeMs: 0, text: "from the file")]
        var local = track
        local.localFileURL = URL(fileURLWithPath: "/tmp/song.mp3")

        let timed = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("network"))], embedded: { _ in fromFile })
        timed.load(local, preferences: LyricsPreferences(enabledSources: [.lrcLib], sourceOrder: [.lrcLib]))
        await settle(timed) { timed.source == .lrcLib }
        XCTAssertEqual(timed.lines?.map(\.text), ["network"])

        let genius = FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "untimed network copy")])
        let untimed = session([.genius: genius], embedded: { _ in fromFile })
        untimed.load(local, preferences: LyricsPreferences(enabledSources: [.genius], sourceOrder: [.genius]))
        await settle(untimed) { untimed.providerStates[.genius] == .found }
        XCTAssertEqual(untimed.lines?.map(\.text), ["from the file"], "shown while the sources are asked")
        // The lookup ends a moment after the answer is reported; give it that moment.
        for _ in 0..<20 where untimed.lines?.first?.text == "from the file" { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(untimed.lines?.map(\.text), ["from the file"])
        XCTAssertNil(untimed.source)
    }

    /// A local file's untimed words go up before its duration is known; when the duration lands
    /// they stay up while the sources are asked, rather than blinking out and back.
    func testAFilesLyricsStayUpWhenItsDurationArrives() async {
        let lrclib = FakeLyricsProvider(lines: nil)
        let session = session([.lrcLib: lrclib], embedded: { _ in [LyricLine(timeMs: 0, text: "from the file")] })
        let settings = LyricsPreferences(enabledSources: [.lrcLib], sourceOrder: [.lrcLib])
        var local = track
        local.localFileURL = URL(fileURLWithPath: "/tmp/song.mp3")
        local.durationMs = 0
        session.load(local, preferences: settings)
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.lines?.map(\.text), ["from the file"])

        local.durationMs = 248_000
        session.load(local, preferences: settings)
        XCTAssertEqual(session.lines?.map(\.text), ["from the file"], "still up the moment the duration lands")
        XCTAssertTrue(session.isChecked)
        await settle(session) { session.providerStates[.lrcLib] == .notFound }
        XCTAssertEqual(lrclib.calls, 1, "the duration still starts the lookup")
        XCTAssertEqual(session.lines?.map(\.text), ["from the file"])
    }

    /// A listing can be two seconds off the copy that plays, which is as far apart as a single and
    /// its album cut: the copy's own length, landing after the lookup began on the listing's, finds
    /// the recording that plays.
    func testTheCopysLengthPicksTheRecordingTheListingsLengthMissed() async {
        let search = #"{"results":["#
            + #"{"track_name":"Do I Wanna Know?","artist_name":"Arctic Monkeys","duration":273,"isrc":"GBCEL1300300","lyricsUrl":"https://lrc.red/s/GBCEL1300300.ttml"},"#
            + #"{"track_name":"Do I Wanna Know?","artist_name":"Arctic Monkeys","duration":272,"isrc":"GBCEL1300362","lyricsUrl":"https://lrc.red/s/GBCEL1300362.ttml"}"#
            + "]}"
        let line = #"<tt><body><div><p begin="1.0" end="2.0"><span begin="1.0" end="1.4">%@ </span><span begin="1.4" end="2.0">%@</span></p></div></body></tt>"#
        let single = String(format: line, "the", "single")
        let album = String(format: line, "album", "cut")
        let (http, _) = StubURLProtocol.session { request in
            if request.url?.host == "lyrics-api.binimum.org" { return .ok(search) }
            switch request.url?.path {
            case "/s/GBCEL1300300.ttml": return .ok(single)
            case "/s/GBCEL1300362.ttml": return .ok(album)
            default: return .status(404)
            }
        }
        var others = [LyricsSource: any LyricsProvider]()
        for source in LyricsSource.allCases where source != .lrcRed && source != .biniLyrics { others[source] = FakeLyricsProvider(lines: nil) }
        let session = LyricsSession(repository: LyricsRepository(session: http, overrides: others), embedded: { _ in nil })
        let settings = LyricsPreferences(enabledSources: [.lrcRed, .biniLyrics], sourceOrder: [.lrcRed, .biniLyrics])
        var playing = LyricsTrack(videoId: "wdo_ATH_ITg", title: "Do I Wanna Know?", artist: "Arctic Monkeys", durationMs: 274_000)
        session.load(playing, preferences: settings)
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.lines?.sung.map(\.text), ["the single"], "the listing's 274 s is nearer the single's 273")

        playing.durationMs = 272_400
        session.load(playing, preferences: settings)
        await settle(session) { session.lines?.sung.map(\.text) == ["album cut"] }
        XCTAssertEqual(session.lines?.sung.map(\.text), ["album cut"], "the copy's 272.4 s is the album recording's 272")
        XCTAssertEqual(session.source, .lrcRed)
    }

    /// A copy swapped in mid-song within half a second of the length the lines were matched
    /// against is the same recording to them, and nothing is asked again. Measured from that
    /// length, not the last copy's, one further off is matched again, and the lines showing stay up
    /// until the new ones replace them.
    func testASwappedInCopyIsMatchedAgainOnlyPastHalfASecond() async {
        let lrclib = FakeLyricsProvider { request in LyricsProviderAnswer(lines: lineSynced("at \(request.durationMs)")) }
        let session = session([.lrcLib: lrclib])
        let settings = LyricsPreferences(enabledSources: [.lrcLib], sourceOrder: [.lrcLib])
        var playing = track
        session.load(playing, preferences: settings)
        await settle(session) { session.isChecked }
        XCTAssertEqual(lrclib.calls, 1)

        playing.durationMs = 248_400
        session.load(playing, preferences: settings)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(lrclib.calls, 1, "0.4 s off: the same copy, no second request")

        playing.durationMs = 248_600
        session.load(playing, preferences: settings)
        XCTAssertEqual(session.lines?.map(\.text), ["at 248000"], "kept up while the copy is matched again")
        XCTAssertTrue(session.isChecked)
        await settle(session) { session.lines?.map(\.text) == ["at 248600"] }
        XCTAssertEqual(session.lines?.map(\.text), ["at 248600"], "0.6 s from the length matched against")
        XCTAssertEqual(lrclib.calls, 2)
    }

    func testANewTrackDiscardsTheOldLookup() async {
        let byVideo = FakeLyricsProvider { request in
            if request.videoId == "4D7u5KF7SP8" { try await Task.sleep(nanoseconds: 300_000_000) }
            return LyricsProviderAnswer(lines: lineSynced("for " + request.videoId))
        }
        let session = session([.lrcLib: byVideo])
        let settings = LyricsPreferences(enabledSources: [.lrcLib], sourceOrder: [.lrcLib])
        session.load(track, preferences: settings)
        var next = track
        next.videoId = "dQw4w9WgXcQ"
        session.load(next, preferences: settings)
        await settle(session) { session.isChecked }
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(session.lines?.map(\.text), ["for dQw4w9WgXcQ"], "the old track's late answer never lands")
        session.reset()
        XCTAssertNil(session.lines)
        XCTAssertFalse(session.isChecked)
    }

    func testVerificationChangeDropsOnlyTheManualSpicyHit() async {
        let automatic = FakeLyricsProvider(lines: lineSynced("automatic"))
        let session = session([.lrcLib: automatic, .spicyLyrics: FakeLyricsProvider(lines: lineSynced("verified"))])
        session.load(track, preferences: LyricsPreferences(enabledSources: [.lrcLib]))
        await settle(session) { session.isChecked }
        session.selectProvider(.spicyLyrics)
        await settle(session) { session.source == .spicyLyrics }
        XCTAssertEqual(session.source, .spicyLyrics)
        session.selectProvider(.lrcLib)
        session.refreshConnection(to: .distantFuture)
        XCTAssertEqual(session.source, .lrcLib)
        XCTAssertEqual(session.providerStates[.lrcLib], .found)
        XCTAssertEqual(session.providerStates[.spicyLyrics], .notFetched)
        XCTAssertEqual(automatic.calls, 1)
    }

    func testCommunityLookupRemovesOnlyLegacyCommunityCache() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let offline = LyricsResult(source: .lrcLib, lines: lineSynced("offline"))
        let community = LyricsResult(source: .spicyLyrics, lines: lineSynced("verified"))
        store.save(offline, for: track.videoId)
        store.save(community, for: track.videoId)
        XCTAssertEqual(store.load(track.videoId)?.source, .lrcLib)
        let folder = directory.appending(path: "Lyrics")
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        try Data(#"{"version":1,"source":"SPICY_LYRICS","lines":[{"timeMs":0,"text":"legacy"}]}"#.utf8).write(to: file)
        store.save(community, for: track.videoId)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testSpicyLyricsKeepsCreditsInMemoryAndNeverWritesWordsToDisk() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = Data(#"{"uploader":{"username":"Singer","url":"https://example.com/singer"}}"#.utf8)
        let credit = try JSONDecoder().decode(SpicyLyricsCredit.self, from: data)
        let provider = FakeLyricsProvider { _ in
            LyricsProviderAnswer(lines: lineSynced("verified"), spicyCredit: credit)
        }
        let session = session([.spicyLyrics: provider], store: store)
        session.load(track, preferences: LyricsPreferences(enabledSources: [.spicyLyrics]))
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.spicyCredit, credit)
        XCTAssertFalse(session.allowsExport)
        XCTAssertNil(store.load(track.videoId))
        session.selectProvider(.spicyLyrics)
        session.setSongOffset(100)
        let choice = await store.choice(for: track.videoId)
        XCTAssertNil(choice.picked)
        XCTAssertEqual(choice.offsets[.spicyLyrics], 100)
    }

    // MARK: The provider remembered for a song

    private let lrclibThenGenius = LyricsPreferences(enabledSources: [.lrcLib, .genius], sourceOrder: [.lrcLib, .genius])

    /// A store as the app lays it out, under a folder of its own to remove afterwards.
    private func temporaryStore() -> (LyricsDiskStore, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "lyrics-choice-\(UUID().uuidString)")
        return (LyricsDiskStore(directory: root.appending(path: "Lyrics"), choicesDirectory: root.appending(path: "LyricsChoices")), root)
    }

    /// Plays `track` with LRCLIB answering first, then picks Genius in the sheet.
    private func pickGenius(store: LyricsDiskStore) async {
        let session = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic")),
                             .genius: FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "picked")])], store: store)
        session.load(track, preferences: lrclibThenGenius)
        await settle(session) { session.isChecked }
        XCTAssertEqual(session.source, .lrcLib)
        session.selectProvider(.genius)
        await settle(session) { session.source == .genius }
        XCTAssertEqual(session.chosenSource, .genius)
    }

    func testAPickedProviderComesBackForTheSongAheadOfTheFileAndWithNoConnection() async {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        await pickGenius(store: store)

        // The song plays again from a downloaded file with lyrics of its own, and nothing answers.
        let lrclib = FakeLyricsProvider(lines: nil)
        let genius = FakeLyricsProvider(lines: nil)
        let next = session([.lrcLib: lrclib, .genius: genius], embedded: { _ in lineSynced("from the file") }, store: store)
        var local = track
        local.localFileURL = URL(fileURLWithPath: "/tmp/song.m4a")
        next.load(local, preferences: lrclibThenGenius)
        await settle(next) { next.isChecked }
        XCTAssertEqual(next.lines?.map(\.text), ["picked"])
        XCTAssertEqual(next.source, .genius)
        XCTAssertEqual(next.chosenSource, .genius, "the sheet marks the remembered provider")
        XCTAssertEqual(next.providerStates[.genius], .found, "and its row reads as found")
        await settle(next) { genius.calls == 1 }
        // Long enough for the miss to land, to show that it changes nothing.
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(next.lines?.map(\.text), ["picked"], "a miss on asking again keeps the remembered lines")
        XCTAssertEqual(next.providerStates[.genius], .found, "and says nothing about it")
        XCTAssertEqual(lrclib.calls, 0, "no other provider is asked")

        var other = track
        other.videoId = "otherSong01"
        let unrelated = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic"))], store: store)
        unrelated.load(other, preferences: lrclibThenGenius)
        await settle(unrelated) { unrelated.isChecked }
        XCTAssertEqual(unrelated.source, .lrcLib, "another song keeps the automatic choice")
        XCTAssertNil(unrelated.chosenSource)
    }

    /// Only a pick in the sheet is remembered: the answer the lookup found on its own is found
    /// afresh the next time the song plays.
    func testAnAutomaticAnswerIsNotRememberedForTheSong() async {
        let (store, root) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic"))], store: store)
        first.load(track, preferences: lrclibThenGenius)
        await settle(first) { first.isChecked }
        XCTAssertEqual(first.source, .lrcLib)
        XCTAssertNil(first.chosenSource)

        let next = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic, later"))], store: store)
        next.load(track, preferences: lrclibThenGenius)
        await settle(next) { next.isChecked }
        XCTAssertEqual(next.lines?.map(\.text), ["automatic, later"])
        XCTAssertNil(next.chosenSource)
        let saved = await store.choice(for: track.videoId)
        XCTAssertNil(saved.picked)
    }

    /// A provider picked while the lookup is still asking it is remembered once its lyrics land.
    func testAPickOfAProviderStillFetchingIsRemembered() async {
        let (store, root) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        // Syllable sync preferred, so the lookup keeps waiting on KuGou after LRCLIB's answer.
        let session = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("lrclib")),
                               .kuGou: FakeLyricsProvider(lines: lineSynced("slow kugou"), delay: 0.3)], store: store)
        session.load(track, preferences: LyricsPreferences(enabledSources: [.lrcLib, .kuGou], sourceOrder: [.lrcLib, .kuGou],
                                                           prioritizeSyllableSync: true))
        await settle(session) { session.providerStates[.kuGou] == .fetching && session.providerStates[.lrcLib] == .found }
        session.selectProvider(.kuGou)
        await settle(session) { session.source == .kuGou }
        XCTAssertEqual(session.chosenSource, .kuGou)
        let saved = await store.choice(for: track.videoId)
        XCTAssertEqual(saved.picked?.lines.map(\.text), ["slow kugou"])
    }

    /// A pick from a source since switched off is passed over: the song is looked up among the
    /// sources still on.
    func testARememberedPickFromASourceSwitchedOffFallsThroughToTheLookup() async {
        let (store, root) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        await pickGenius(store: store)

        let genius = FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "picked")])
        let next = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic")), .genius: genius], store: store)
        next.load(track, preferences: LyricsPreferences(enabledSources: [.lrcLib], sourceOrder: [.lrcLib, .genius]))
        await settle(next) { next.isChecked }
        XCTAssertEqual(next.source, .lrcLib)
        XCTAssertEqual(next.lines?.map(\.text), ["automatic"])
        XCTAssertNil(next.chosenSource)
        XCTAssertEqual(genius.calls, 0)
    }

    /// The remembered lines show at once, then their provider is asked again the way the sheet
    /// asks it; lines revised since replace them, on screen and on the device.
    func testARememberedPickIsAskedAgainAndRevisedLinesReplaceIt() async {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        await pickGenius(store: store)

        let lrclib = FakeLyricsProvider(lines: lineSynced("automatic"))
        let genius = FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "picked, revised")])
        let next = session([.lrcLib: lrclib, .genius: genius], store: store)
        next.load(track, preferences: lrclibThenGenius)
        await settle(next) { next.lines?.first?.text == "picked, revised" }
        XCTAssertEqual(next.lines?.map(\.text), ["picked, revised"])
        XCTAssertEqual(next.source, .genius)
        XCTAssertEqual(next.chosenSource, .genius)
        XCTAssertEqual(genius.calls, 1)
        XCTAssertEqual(lrclib.calls, 0, "only the remembered provider is asked")
        let saved = await store.choice(for: track.videoId)
        XCTAssertEqual(saved.picked?.lines.map(\.text), ["picked, revised"], "kept for the next play")
    }

    func testAutomaticUndoesAManualSpicyPickWithoutDeletingAnEarlierChoice() async {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        for saved in [false, true] {
            if saved { await pickGenius(store: store) }
            let session = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic")),
                                   .spicyLyrics: FakeLyricsProvider(lines: lineSynced("verified"))], store: store)
            session.load(track, preferences: lrclibThenGenius)
            await settle(session) { session.isChecked }
            session.selectProvider(.spicyLyrics)
            await settle(session) { session.source == .spicyLyrics }
            XCTAssertEqual(session.source, .spicyLyrics)
            XCTAssertTrue(session.canReturnToAutomatic)
            session.forgetChoice()
            await settle(session) { session.isChecked }
            XCTAssertEqual(session.source, saved ? .genius : .lrcLib)
            XCTAssertEqual(session.canReturnToAutomatic, saved)
        }
    }

    func testAutomaticForgetsThePickAndLooksTheSongUpAgain() async {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        await pickGenius(store: store)
        let remembered = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic"))], store: store)
        remembered.load(track, preferences: lrclibThenGenius)
        await settle(remembered) { remembered.isChecked }
        XCTAssertEqual(remembered.source, .genius)

        remembered.forgetChoice()
        await settle(remembered) { remembered.isChecked }
        XCTAssertEqual(remembered.source, .lrcLib)
        XCTAssertNil(remembered.chosenSource)

        let later = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic"))], store: store)
        later.load(track, preferences: lrclibThenGenius)
        await settle(later) { later.isChecked }
        XCTAssertEqual(later.source, .lrcLib, "the song stays on the automatic choice")
    }

    func testAnUnreadableChoiceIsNoChoice() async throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        await pickGenius(store: store)
        let saved = await store.choice(for: track.videoId)
        XCTAssertEqual(saved.picked?.source, .genius)
        try Data("{\"version\":".utf8).write(to: XCTUnwrap(store.choiceFile(for: track.videoId)))

        let next = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic"))], store: store)
        next.load(track, preferences: lrclibThenGenius)
        await settle(next) { next.isChecked }
        XCTAssertEqual(next.source, .lrcLib)
        XCTAssertNil(next.chosenSource)
    }

    /// A pick and an offset are the listener's own settings, so a device backup keeps them; the
    /// lyrics found automatically can be fetched again and stay out of it.
    func testChoicesAreBackedUpAndTheAutomaticResultsAreNot() async throws {
        let (store, root) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        store.save(LyricsResult(source: .lrcLib, lines: lineSynced("automatic")), for: track.videoId)
        await pickGenius(store: store)
        let choice = try XCTUnwrap(store.choiceFile(for: track.videoId))
        _ = await store.choice(for: track.videoId)
        XCTAssertTrue(FileManager.default.fileExists(atPath: choice.path))

        func excluded(_ url: URL) throws -> Bool { try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup ?? false }
        var url = choice
        while url.standardizedFileURL.path.count > root.standardizedFileURL.path.count {
            XCTAssertFalse(try excluded(url), "\(url.lastPathComponent) is backed up")
            url = url.deletingLastPathComponent()
        }
        XCTAssertTrue(try excluded(root.appending(path: "Lyrics")), "the automatic results are not")
    }

    /// Choices are pruned by when the song last played, not when the choice was made.
    func testTheChoiceOfASongStillPlayedOutlastsANewerOne() async throws {
        let (store, root) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let pick = LyricsSongChoice(picked: LyricsResult(source: .lrcLib, lines: lineSynced("picked")))
        store.saveChoice(pick, for: "olderChoice")
        store.saveChoice(pick, for: "newerChoice")
        _ = await store.choice(for: "olderChoice")

        LyricsDiskStore.prune(root.appending(path: "LyricsChoices"), keeping: 1)
        let older = await store.choice(for: "olderChoice")
        let newer = await store.choice(for: "newerChoice")
        XCTAssertEqual(older.picked?.source, .lrcLib, "played since, so kept")
        XCTAssertNil(newer.picked)
    }

    /// A song's own offset times its lyrics only on the provider it was set on, is kept with the
    /// song, and leaves every other song on the shared one.
    func testASongsOwnOffsetAppliesToTheSourceItWasSetOnAndNowhereElse() async {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let shared = 300
        let first = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic")),
                             .genius: FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "picked")])], store: store)
        first.load(track, preferences: lrclibThenGenius)
        await settle(first) { first.isChecked }
        XCTAssertEqual(first.offsetMs(global: shared), shared)
        first.setSongOffset(-1_200)
        XCTAssertEqual(first.offsetMs(global: shared), -1_200)

        first.selectProvider(.genius)
        await settle(first) { first.source == .genius }
        XCTAssertEqual(first.offsetMs(global: shared), shared, "another provider's lyrics are timed differently")

        let next = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic"))], store: store)
        next.load(track, preferences: lrclibThenGenius)
        await settle(next) { next.isChecked }
        XCTAssertEqual(next.source, .genius)
        XCTAssertEqual(next.offsetMs(global: shared), shared)
        next.forgetChoice()
        await settle(next) { next.isChecked }
        XCTAssertEqual(next.source, .lrcLib)
        XCTAssertEqual(next.offsetMs(global: shared), -1_200, "kept for the song, and back with the provider it was set on")

        var other = track
        other.videoId = "otherSong01"
        let unrelated = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic"))], store: store)
        unrelated.load(other, preferences: lrclibThenGenius)
        await settle(unrelated) { unrelated.isChecked }
        XCTAssertEqual(unrelated.offsetMs(global: shared), shared, "another song follows the shared offset")

        next.setSongOffset(9_000)
        XCTAssertEqual(next.offsetMs(global: shared), LyricsOffset.maxMs)
        next.setSongOffset(nil)
        XCTAssertEqual(next.offsetMs(global: shared), shared, "cleared, the song follows the shared offset again")
    }

    /// A remembered pick needs no length to match on, so it shows before the track has one; the
    /// length's arrival then asks its provider again without blanking the lines.
    func testARememberedPickShowsBeforeTheTrackHasALength() async {
        for file in [nil, URL(fileURLWithPath: "/tmp/song.mp3")] {
            let (store, root) = temporaryStore()
            defer { try? FileManager.default.removeItem(at: root) }
            await pickGenius(store: store)

            let genius = FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "picked, revised")])
            let next = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic")), .genius: genius], store: store)
            var known = track
            known.localFileURL = file
            var unknown = known
            unknown.durationMs = 0
            next.load(unknown, preferences: lrclibThenGenius)
            await settle(next) { next.isChecked }
            XCTAssertEqual(next.lines?.map(\.text), ["picked"], "file: \(file != nil)")
            XCTAssertEqual(genius.calls, 0, "nothing is matched without a length")

            next.load(known, preferences: lrclibThenGenius)
            XCTAssertEqual(next.lines?.map(\.text), ["picked"], "the length's arrival keeps the lines showing")
            await settle(next) { next.lines?.first?.text == "picked, revised" }
            XCTAssertEqual(next.lines?.map(\.text), ["picked, revised"], "file: \(file != nil)")
            XCTAssertEqual(genius.calls, 1, "file: \(file != nil)")
        }
    }

    /// A provider tapped while the song's remembered pick is still being read is the listener's
    /// newer word: the pick, read afterwards, does not take its place.
    func testATapWhileThePickIsReadIsNotOverriddenByIt() async {
        let (store, root) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        await pickGenius(store: store)

        let next = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic")),
                            .kuGou: FakeLyricsProvider(lines: lineSynced("tapped"), delay: 0.2)], store: store)
        next.load(track, preferences: LyricsPreferences(enabledSources: [.lrcLib, .genius, .kuGou], sourceOrder: [.lrcLib, .genius, .kuGou]))
        next.selectProvider(.kuGou)
        await settle(next) { next.source == .kuGou }
        XCTAssertEqual(next.lines?.map(\.text), ["tapped"])
        XCTAssertEqual(next.chosenSource, .kuGou)
    }

    /// Each provider keeps its own offset for the song: one set on another provider's lines
    /// leaves the first one's in place.
    func testEachProviderKeepsItsOwnOffsetForTheSong() async {
        let (store, root) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = 300
        let first = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic")),
                             .genius: FakeLyricsProvider(lines: [LyricLine(timeMs: 0, text: "picked")])], store: store)
        first.load(track, preferences: lrclibThenGenius)
        await settle(first) { first.isChecked }
        first.setSongOffset(-1_200)
        first.selectProvider(.genius)
        await settle(first) { first.source == .genius }
        first.setSongOffset(400)

        let next = session([.lrcLib: FakeLyricsProvider(lines: lineSynced("automatic"))], store: store)
        next.load(track, preferences: lrclibThenGenius)
        await settle(next) { next.isChecked }
        XCTAssertEqual(next.source, .genius)
        XCTAssertEqual(next.offsetMs(global: shared), 400)
        next.forgetChoice()
        await settle(next) { next.isChecked }
        XCTAssertEqual(next.source, .lrcLib)
        XCTAssertEqual(next.offsetMs(global: shared), -1_200, "LRCLIB's offset outlived the one set on Genius")
    }

    private struct NoIdentifier: LyricsRecordingIdentifier {
        func identify(_ request: LyricsProviderRequest) async throws -> String? { nil }
    }
}
