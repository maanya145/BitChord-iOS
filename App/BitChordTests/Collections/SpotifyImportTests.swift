import BitChordCore
import Integrations
import Sources
import XCTest
@testable import BitChord

/// Link import after the playlist is read: matching each song as Android does, then the playlist,
/// the notice and the page. Every search is a closure; nothing reaches YouTube.
@MainActor
final class SpotifyImportTests: XCTestCase {
    private typealias Track = SpotifyPlaylistImporter.Track

    // MARK: One song

    func testTheMatcherPassesOverARemixForTheSong() async throws {
        let remix = Song(videoId: "r1", title: "Midnight City (Remix)", artist: "M83")
        let original = Song(videoId: "o1", title: "Midnight City", artist: "M83")
        let match = try await SpotifyImport.match(TrackMatcher.Target("Midnight City", "M83")) { query in
            query == "Midnight City M83" ? [remix, original] : []
        }
        XCTAssertEqual(match?.videoId, "o1")
    }

    /// Unlike Android, no fallback to the search's first song: that imported songs the playlist
    /// doesn't have.
    func testCandidatesTheMatcherRefusesAreAMiss() async throws {
        let match = try await SpotifyImport.match(TrackMatcher.Target("Midnight City", "M83")) { _ in
            [Song(videoId: "x1", title: "Something Else Entirely", artist: "Nobody"),
             Song(videoId: "x2", title: "Another One", artist: "Somebody")]
        }
        XCTAssertNil(match)
    }

    // MARK: Language preference

    func testALanguageJoinsTheQueryAndACandidateMarkedAsAnotherIsPassedOver() async throws {
        let telugu = Song(videoId: "te", title: "Song (Telugu)", artist: "A")
        let plain = Song(videoId: "ok", title: "Song", artist: "A")
        let match = try await SpotifyImport.match(TrackMatcher.Target("Song", "A"), language: "Tamil") { query in
            query == "Song A Tamil" ? [telugu, plain] : []
        }
        XCTAssertEqual(match?.videoId, "ok")
    }

    func testWhenEveryCandidateIsMarkedAsAnotherLanguageTheBestIsKept() async throws {
        let match = try await SpotifyImport.match(TrackMatcher.Target("Song", "A"), language: "Tamil") { _ in
            [Song(videoId: "te", title: "Song (Telugu)", artist: "A")]
        }
        XCTAssertEqual(match?.videoId, "te")
    }

    /// Asking for Hindi lost 4 of 50 songs that a plain import found (2026-12-15).
    func testASongTheLanguageSearchMissesIsFoundWithoutTheLanguage() async throws {
        let match = try await SpotifyImport.match(TrackMatcher.Target("Song", "A"), language: "Hindi") { query in
            query == "Song A" ? [Song(videoId: "te", title: "Song (Telugu)", artist: "A"), Song(videoId: "ok", title: "Song", artist: "A")]
                : [Song(videoId: "x", title: "Something Else Entirely", artist: "Nobody")]
        }
        XCTAssertEqual(match?.videoId, "ok")
    }

    func testNoPreferenceMultilingualAndABlankEntryLeaveTheSearchAsItWas() async throws {
        let telugu = Song(videoId: "te", title: "Song (Telugu)", artist: "A")
        let plain = Song(videoId: "ok", title: "Song", artist: "A")
        for language in ["No Preference", "Multilingual", "  "] {
            let match = try await SpotifyImport.match(TrackMatcher.Target("Song", "A"), language: language) { query in
                query == "Song A" ? [telugu, plain] : []
            }
            XCTAssertEqual(match?.videoId, "te", language)
        }
    }

    func testATypedLanguageReachesEveryImportSearch() async throws {
        let (store, service) = makeCollectionsStore()
        _ = try await SpotifyImport.run(.init(name: "Mix", tracks: [Track(title: "Song", artist: "A")]), language: " Punjabi ",
                                        privacy: .private, store: store, search: { query in
            query == "Song A Punjabi" ? [Song(videoId: "pa", title: "Song", artist: "A")] : []
        }, progress: { _, _ in }, open: { _ in })
        XCTAssertEqual(service.createdPlaylists.first?.videoIds, ["pa"])
    }

    /// Android marks these untranslatable; an app-language override must not show their keys.
    func testTheLanguageLabelsStayEnglishUnderALanguageOverride() {
        let saved = LanguageBundle.override
        defer { LanguageBundle.override = saved }
        LanguageBundle.override = "fr"
        XCTAssertEqual(L10n.spotifyImportLanguagePreference, "Language preference")
        XCTAssertEqual(L10n.spotifyImportLanguageHint, "e.g. Punjabi, Marathi, Korean…")
    }

    // MARK: A whole list

    func testAnEmptySearchAndAFailedSearchListTheTrackAsUnmatched() async throws {
        struct Refused: Error {}
        let tracks = [Track(title: "Found", artist: "A"), Track(title: "Nothing", artist: "B"), Track(title: "Broken", artist: "C")]
        let matched = try await SpotifyImport.matchAll(tracks, search: { query in
            if query.hasPrefix("Found") { return [Song(videoId: "f1", title: "Found", artist: "A")] }
            if query.hasPrefix("Broken") { throw Refused() }
            return []
        }, progress: { _, _ in })
        XCTAssertEqual(matched.map { $0?.videoId }, ["f1", nil, nil])
    }

    func testMatchingKeepsPlaylistOrderWhenLaterSearchesAnswerFirst() async throws {
        let gate = FirstAnswersLast(others: 2)
        let tracks = [Track(title: "One", artist: "A"), Track(title: "Two", artist: "A"), Track(title: "Three", artist: "A")]
        var reports: [Int] = []
        let matched = try await SpotifyImport.matchAll(tracks, search: { query in
            let title = String(query.dropLast(2))
            if title == "One" { await gate.holdFirst() }
            return [Song(videoId: title, title: title, artist: "A")]
        }, progress: { done, total in
            XCTAssertEqual(total, 3)
            reports.append(done)
            // Released only once the others' answers are collected, so "One" always lands last.
            Task { await gate.otherAnswered() }
        })
        XCTAssertEqual(matched.map { $0?.videoId }, ["One", "Two", "Three"])
        XCTAssertEqual(reports, [1, 2, 3], "progress counts each answer as it lands")
    }

    // MARK: The import

    func testABlockedSearchMidListCreatesNothingAndReportsFailure() async {
        let (store, service) = makeCollectionsStore()
        let tracks = (1...6).map { Track(title: "Song \($0)", artist: "A") }
        do {
            _ = try await SpotifyImport.run(.init(name: "Mix", tracks: tracks), privacy: .private, store: store, search: { query in
                if query.hasPrefix("Song 3") { throw YouTubeNetworkError.blocked(retryAt: Date()) }
                return [Song(videoId: query, title: String(query.dropLast(2)), artist: "A")]
            }, progress: { _, _ in }, open: { _ in XCTFail("nothing to open") })
            XCTFail("a block must stop the import")
        } catch {
            XCTAssertEqual(SpotifyImport.message(for: error), L10n.spotifyImportFailed(L10n.youtubeNetworkLimited))
        }
        XCTAssertTrue(service.createdPlaylists.isEmpty)
    }

    func testNoMatchesCreatesNothing() async {
        let (store, service) = makeCollectionsStore()
        do {
            _ = try await SpotifyImport.run(.init(name: "Mix", tracks: [Track(title: "Gone", artist: "A")]), privacy: .private,
                                            store: store, search: { _ in [] }, progress: { _, _ in }, open: { _ in })
            XCTFail("nothing matched, so nothing is made")
        } catch {
            XCTAssertEqual(SpotifyImport.message(for: error), L10n.spotifyImportFailed(L10n.spotifyImportNone))
        }
        XCTAssertTrue(service.createdPlaylists.isEmpty)
    }

    /// Android's result: whatever matched is created, the notice posts and the page opens; the
    /// misses come back for the sheet to list over that page.
    func testSomeMissesStillCreateNotifyAndOpenThePageAndComeBackForTheList() async throws {
        let (store, service) = makeCollectionsStore()
        var notices: [String] = []
        store.notify = { message, _ in notices.append(message) }
        var opened: [String] = []
        let tracks = [Track(title: "Kept", artist: "A"), Track(title: "Lost", artist: "B"), Track(title: "Also kept", artist: "C")]

        let missed = try await SpotifyImport.run(.init(name: "Road Trip", tracks: tracks), privacy: .unlisted, store: store, search: { query in
            query.hasPrefix("Lost") ? [] : [Song(videoId: String(query.prefix(4)), title: String(query.dropLast(2)), artist: String(query.suffix(1)))]
        }, progress: { _, _ in }, open: { opened.append($0.browseId) })

        XCTAssertEqual(service.createdPlaylists.first?.title, "Road Trip")
        XCTAssertEqual(service.createdPlaylists.first?.privacy, .unlisted)
        XCTAssertEqual(service.createdPlaylists.first?.videoIds, ["Kept", "Also"])
        XCTAssertEqual(notices, [L10n.spotifyImportDone("Road Trip")])
        XCTAssertEqual(opened, ["VLPLnew1"])
        XCTAssertEqual(missed, [tracks[1]])
    }

    /// Two tracks that match one video (the owner's playlist lists the same remix twice): the first
    /// is kept, the repeat is a miss, and the create never carries the same video twice (YouTube
    /// refuses a batch that does).
    func testRepeatedVideosAreDroppedBeforeCreateAndListedAsMisses() async throws {
        let (store, service) = makeCollectionsStore()
        let tracks = [Track(title: "One", artist: "A"), Track(title: "Two", artist: "A"), Track(title: "One", artist: "A")]

        let missed = try await SpotifyImport.run(.init(name: "Mix", tracks: tracks), privacy: .private, store: store, search: { query in
            [Song(videoId: query.hasPrefix("Two") ? "v2" : "v1", title: String(query.dropLast(2)), artist: "A")]
        }, progress: { _, _ in }, open: { _ in })

        XCTAssertEqual(service.createdPlaylists.first?.videoIds, ["v1", "v2"])
        XCTAssertEqual(missed, [tracks[2]])
        XCTAssertEqual(store.playlists.first?.subtitle, L10n.songCountPlural(2))
    }

    /// The owner's import (iPad, 2026-12-14): 81 songs, the create took 50 and YouTube refused the
    /// add of the other 31. The card counts what landed, and every song that didn't land joins the
    /// misses in playlist order. Waits out the real one-second pause before the retry.
    func testSongsYouTubeRefusesAreCountedOutAndListedInPlaylistOrder() async throws {
        let (store, service) = makeCollectionsStore()
        service.addFailures = ["PLnew1"]
        var notices: [String] = []
        store.notify = { message, _ in notices.append(message) }
        var opened: [String] = []
        // 82 tracks, the 11th never found: 81 matched, the create takes 50, 31 are left to add.
        let tracks = (0..<82).map { Track(title: "Song \($0)", artist: "A") }

        let missed = try await SpotifyImport.run(.init(name: "Big", tracks: tracks), privacy: .private, store: store, search: { query in
            query == "Song 10 A" ? [] : [Song(videoId: query, title: String(query.dropLast(2)), artist: "A")]
        }, progress: { _, _ in }, open: { opened.append($0.browseId) })

        XCTAssertEqual(service.createdPlaylists.first?.videoIds.count, 50)
        XCTAssertEqual(missed, [tracks[10]] + tracks[51...])
        XCTAssertEqual(notices, [L10n.spotifyImportDone("Big")])
        XCTAssertEqual(opened, ["VLPLnew1"])
        XCTAssertEqual(store.playlists.first?.subtitle, L10n.songCountPlural(50))
    }

    // MARK: Saved on this device

    /// Signed out, Android saves what matched on the phone: every match in playlist order, a repeat
    /// included, and nothing is sent to YouTube. Only the songs not found are misses.
    func testSignedOutTheMatchesAreSavedOnThisDeviceRepeatsIncluded() async throws {
        let (store, service) = makeCollectionsStore()
        service.isSignedIn = false
        var notices: [String] = []
        store.notify = { message, _ in notices.append(message) }
        var opened: [String] = []
        let tracks = [Track(title: "One", artist: "A"), Track(title: "Lost", artist: "A"),
                      Track(title: "Two", artist: "A"), Track(title: "One", artist: "A")]

        let missed = try await SpotifyImport.run(.init(name: "Road Trip", tracks: tracks), privacy: .private, store: store, search: { query in
            query.hasPrefix("Lost") ? [] : [Song(videoId: query.hasPrefix("Two") ? "v2" : "v1", title: String(query.dropLast(2)), artist: "A")]
        }, progress: { _, _ in }, open: { opened.append($0.browseId) })

        XCTAssertTrue(service.createdPlaylists.isEmpty)
        XCTAssertEqual(store.devicePlaylists.playlists.count, 1)
        let saved = try XCTUnwrap(store.devicePlaylists.playlists.first)
        XCTAssertEqual(saved.title, "Road Trip")
        XCTAssertEqual(saved.songs.map(\.videoId), ["v1", "v2", "v1"])
        XCTAssertEqual(notices, [L10n.spotifyImportDone("Road Trip")])
        XCTAssertEqual(opened, [saved.browseId])
        XCTAssertEqual(missed, [tracks[1]])
    }

    /// Signed in, a create YouTube refuses no longer fails the import: it is saved on this device,
    /// and the notice says why.
    func testARefusedCreateIsSavedOnThisDeviceInstead() async throws {
        let (store, service) = makeCollectionsStore()
        service.failWrites = true
        var notices: [String] = []
        store.notify = { message, _ in notices.append(message) }
        var opened: [String] = []

        let missed = try await SpotifyImport.run(.init(name: "Mix", tracks: [Track(title: "One", artist: "A")]), privacy: .private,
                                                 store: store, search: { _ in [Song(videoId: "v1", title: "One", artist: "A")] },
                                                 progress: { _, _ in }, open: { opened.append($0.browseId) })

        XCTAssertEqual(service.calls.filter { $0.hasPrefix("create:") }, ["create:Mix"])
        XCTAssertEqual(store.devicePlaylists.playlists.map(\.title), ["Mix"])
        XCTAssertEqual(notices, [L10n.spotifyImportLocalFallback("Mix")])
        XCTAssertEqual(opened, store.devicePlaylists.playlists.map(\.browseId))
        XCTAssertTrue(missed.isEmpty)
    }

    // MARK: Adding past the first 50

    /// YouTube refuses a whole batch that holds a video the playlist already has. The retry is
    /// refused too, so the songs go one at a time and only the repeat stays out.
    func testABatchRefusedForARepeatLandsEverySongButTheRepeat() async {
        var playlist: [String] = ["x"]
        var pauses = 0
        let songs = ["a", "x", "b"].map { Song(videoId: $0, title: $0, artist: "") }

        let landed = await SpotifyImport.addInBatches(songs, add: { ids in
            if ids.contains(where: { playlist.contains($0) }) { throw YouTubeRefused() }
            playlist += ids
        }, pause: { pauses += 1 })

        XCTAssertEqual(landed.map(\.videoId), ["a", "b"])
        XCTAssertEqual(playlist, ["x", "a", "b"])
        XCTAssertEqual(pauses, 1)
    }

    func testABatchRefusedOnceIsSentWholeAgainAfterAPause() async {
        var sent: [[String]] = []
        var events: [String] = []
        let songs = ["a", "b", "c"].map { Song(videoId: $0, title: $0, artist: "") }

        let landed = await SpotifyImport.addInBatches(songs, add: { ids in
            sent.append(ids)
            events.append("add")
            if sent.count == 1 { throw YouTubeRefused() }
        }, pause: { events.append("pause") })

        XCTAssertEqual(landed.map(\.videoId), ["a", "b", "c"])
        XCTAssertEqual(sent, [["a", "b", "c"], ["a", "b", "c"]])
        XCTAssertEqual(events, ["add", "pause", "add"])
    }

    func testOneBadSongAmong31KeepsTheOther30InOrder() async {
        let songs = (1...31).map { Song(videoId: "s\($0)", title: "", artist: "") }
        var playlist: [String] = []

        let landed = await SpotifyImport.addInBatches(songs, add: { ids in
            if ids.contains("s17") { throw YouTubeRefused() }
            playlist += ids
        }, pause: {})

        let expected = songs.map(\.videoId).filter { $0 != "s17" }
        XCTAssertEqual(landed.map(\.videoId), expected)
        XCTAssertEqual(playlist, expected)
    }

    func testANetworkBlockStopsTheAddingWithWhatLanded() async {
        let songs = (1...120).map { Song(videoId: "s\($0)", title: "", artist: "") }
        var sent = 0

        let landed = await SpotifyImport.addInBatches(songs, add: { _ in
            sent += 1
            if sent > 1 { throw YouTubeNetworkError.blocked(retryAt: .distantFuture) }
        }, pause: {})

        XCTAssertEqual(landed.count, 50)
        XCTAssertEqual(sent, 2)
    }

    func testSongsPast50GoInBatchesOf50() async {
        let songs = (1...120).map { Song(videoId: "s\($0)", title: "", artist: "") }
        var sent: [Int] = []

        let landed = await SpotifyImport.addInBatches(songs, add: { sent.append($0.count) }, pause: {})

        XCTAssertEqual(sent, [50, 50, 20])
        XCTAssertEqual(landed.count, 120)
    }

    // MARK: The Playlists shelf

    /// Android 400ca7031: the creation cards lead an empty shelf and follow the playlists.
    func testCreationCardsLeadAnEmptyShelfAndTrailPlaylists() {
        XCTAssertEqual(PlaylistShelfCards.placement(in: HomeShelf(title: "Playlists", items: [])), .leading)
        XCTAssertEqual(PlaylistShelfCards.placement(in: HomeShelf(title: "Playlists", items: [CollectionsFixtures.card("VLPL1", "Mine")])), .trailing)
    }
}

private struct YouTubeRefused: Error {}

/// Holds the first search until the others have answered.
private actor FirstAnswersLast {
    private let others: Int
    private var answered = 0
    private var held: CheckedContinuation<Void, Never>?

    init(others: Int) { self.others = others }

    func holdFirst() async {
        guard answered < others else { return }
        await withCheckedContinuation { held = $0 }
    }

    func otherAnswered() {
        answered += 1
        if answered == others { held?.resume(); held = nil }
    }
}
