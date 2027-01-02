import XCTest
@testable import Automix

/// The analysis orchestrator end to end: files on disk in, ``TrackAnalysis`` out.
final class TrackAnalyzerTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = try SyntheticAudio.temporaryDirectory(for: self)
    }

    /// A drum track written to disk as stereo (22.05 kHz unless asked otherwise: generating the
    /// audio is most of what these tests cost).
    private func drumFile(_ name: String, bpm: Double, seconds: Double, rate: Double = 22_050) throws -> URL {
        let samples = SyntheticAudio.drumTrack(bpm: bpm, seconds: seconds, sampleRate: rate)
        let url = directory.appendingPathComponent(name)
        try SyntheticAudio.write([samples, samples], sampleRate: rate, to: url)
        return url
    }

    /// DSP only: the model passes are exercised by their own tests and by the full-pipeline case,
    /// and leaving them out keeps the bookkeeping tests fast.
    private func dspAnalyzer(
        renditions: AutomixRenditionProvider? = nil,
        store: AutomixAnalysisStore? = nil,
        catalogMatcher: AutomixCatalogMatcher? = nil,
        isStopped: @escaping @Sendable () -> Bool = { false },
        isHot: @escaping @Sendable () -> Bool = { false }
    ) -> TrackAnalyzer {
        TrackAnalyzer(
            renditions: renditions,
            store: store,
            catalogMatcher: catalogMatcher,
            isStopped: isStopped,
            isHot: isHot,
            budget: { .efficient },
            beatModelURL: nil,
            vocalModelURL: nil
        )
    }

    // MARK: - Local files

    func testALocalFileIsAnalysedWholeWithBothModelsAndPersisted() async throws {
        let file = try drumFile("local.m4a", bpm: 120, seconds: 40, rate: 44_100)
        let store = AutomixAnalysisStore(directory: directory.appendingPathComponent("store"))
        let analyzer = TrackAnalyzer(store: store, budget: { .balanced })

        XCTAssertEqual(analyzer.state(of: "local"), .waiting)
        analyzer.request(trackId: "local", uri: file, durationSeconds: 40)
        XCTAssertTrue(analyzer.isAnalysing("local"))
        XCTAssertEqual(analyzer.state(of: "local"), .analysing)
        await analyzer.waitUntilIdle()

        let analysis = analyzer.analysis(for: "local")
        XCTAssertTrue(analysis.isUsable)
        XCTAssertEqual(analyzer.state(of: "local"), .analysed)
        XCTAssertFalse(analyzer.isAnalysing("local"))
        XCTAssertEqual(analysis.trackId, "local")
        XCTAssertEqual(analysis.duration, 40)
        XCTAssertEqual(analysis.bpm, 120, accuracy: 2.4)
        XCTAssertGreaterThan(analysis.beatConfidence, 0.35)
        XCTAssertEqual(analysis.contentEndTime, 39.7, accuracy: 1)
        XCTAssertFalse(analysis.mixInCandidates.isEmpty)
        XCTAssertFalse(analysis.mixOutCandidates.isEmpty)
        XCTAssertFalse(analysis.downbeats.isEmpty)
        XCTAssertEqual(analysis.downbeats, analysis.downbeats.sorted())
        XCTAssertEqual(analysis.vocalActivityMask.count, analysis.energyCurve.count)

        // Persisted, so the next launch does not re-earn it.
        XCTAssertEqual(store.load("local")?.bpm, analysis.bpm)
        analyzer.release()
    }

    func testAStoredResultIsRestoredInsteadOfDecodedAgain() async throws {
        let store = AutomixAnalysisStore(directory: directory)
        let stored = AnalysisFixtures.track(id: "known", bpm: 99)
        store.save("known", stored)
        let analyzer = dspAnalyzer(store: store)
        // The file is gone: only the store can answer.
        analyzer.request(trackId: "known", uri: directory.appendingPathComponent("gone.m4a"), durationSeconds: 210)
        await analyzer.waitUntilIdle()
        XCTAssertEqual(analyzer.analysis(for: "known").bpm, 99)
        XCTAssertTrue(analyzer.analysis(for: "known").isUsable)
    }

    func testAFileThatWillNotDecodeIsRecordedAsFailedAndNotRetried() async throws {
        let garbage = directory.appendingPathComponent("garbage.m4a")
        try Data(repeating: 7, count: 10_000).write(to: garbage)
        let analyzer = dspAnalyzer()
        analyzer.request(trackId: "bad", uri: garbage, durationSeconds: 180)
        await analyzer.waitUntilIdle()
        XCTAssertEqual(analyzer.state(of: "bad"), .failed)
        XCTAssertFalse(analyzer.analysis(for: "bad").isUsable)

        analyzer.request(trackId: "bad", uri: garbage, durationSeconds: 180)
        XCTAssertFalse(analyzer.isAnalysing("bad"), "a local file is its only copy, and it was read")
    }

    func testATrackTooLongToHoldInMemoryIsGivenUpAtOnce() async throws {
        let file = try drumFile("mix.caf", bpm: 120, seconds: 4)
        let analyzer = dspAnalyzer()
        analyzer.request(trackId: "mix", uri: file, durationSeconds: 4 * 3_600)
        await analyzer.waitUntilIdle()
        XCTAssertEqual(analyzer.state(of: "mix"), .failed, "a decode that ran would count as short and be tried again")
    }

    func testATruncatedFileGetsThreeStrikesBeforeItIsWrittenOff() async throws {
        // Thirty seconds of audio claiming to be sixty: decoding it would read as a track that
        // goes quiet at 0:30, which is refused rather than published.
        let file = try drumFile("short.wav", bpm: 120, seconds: 30)
        let analyzer = dspAnalyzer()
        for attempt in 1...3 {
            analyzer.request(trackId: "short", uri: file, durationSeconds: 60)
            await analyzer.waitUntilIdle()
            XCTAssertEqual(analyzer.state(of: "short"), attempt < 3 ? .waiting : .failed, "after attempt \(attempt)")
        }
        XCTAssertEqual(analyzer.analysis(for: "short").duration, 60)
    }

    func testNothingHappensWhileStopped() async throws {
        let file = try drumFile("party.wav", bpm: 120, seconds: 50)
        let analyzer = dspAnalyzer(isStopped: { true })
        analyzer.request(trackId: "party", uri: file, durationSeconds: 50)
        XCTAssertFalse(analyzer.isAnalysing("party"))
        await analyzer.waitUntilIdle()
        XCTAssertEqual(analyzer.state(of: "party"), .waiting)
    }

    func testAHotDeviceStartsNoAnalysisButStillRestoresStoredOnesAndStartsOnceCooled() async throws {
        let store = AutomixAnalysisStore(directory: directory.appendingPathComponent("store"))
        store.save("known", AnalysisFixtures.track(id: "known", bpm: 99))
        let file = try drumFile("hot.wav", bpm: 120, seconds: 30)
        let heat = Heat()
        let analyzer = dspAnalyzer(store: store, isHot: { heat.isHot })

        analyzer.request(trackId: "known", uri: file, durationSeconds: 30)
        analyzer.request(trackId: "new", uri: file, durationSeconds: 30)
        XCTAssertFalse(analyzer.isAnalysing("new"))
        await analyzer.waitUntilIdle()
        XCTAssertEqual(analyzer.analysis(for: "known").bpm, 99, "a stored result costs nothing to read")
        XCTAssertEqual(analyzer.state(of: "new"), .waiting, "put off, not written off")

        heat.isHot = false
        analyzer.request(trackId: "new", uri: file, durationSeconds: 30)
        await analyzer.waitUntilIdle()
        XCTAssertEqual(analyzer.state(of: "new"), .analysed)
    }

    func testReleaseDropsQueuedWork() async throws {
        let file = try drumFile("released.wav", bpm: 120, seconds: 50)
        let analyzer = dspAnalyzer()
        // Queued first, so release has something to drop.
        analyzer.request(trackId: "released", uri: file, durationSeconds: 50)
        XCTAssertTrue(analyzer.isAnalysing("released"))
        analyzer.release()
        await analyzer.waitUntilIdle()
        XCTAssertFalse(analyzer.isAnalysed("released"))
        XCTAssertFalse(analyzer.isAnalysing("released"))
    }

    /// Closing the queue while a caller is waiting on it must not strand that caller, and must
    /// still drop the work that had not started.
    func testClosingTheQueueResolvesAWaitingDrainAndDropsPendingJobs() async throws {
        let jobs = AutomixSerialJobs()
        let gate = AsyncStream<Void>.makeStream()
        let started = expectation(description: "first job running")
        jobs.enqueue {
            started.fulfill()
            for await _ in gate.stream { break }
        }
        let dropped = expectation(description: "pending job ran")
        dropped.isInverted = true
        jobs.enqueue { dropped.fulfill() }
        await fulfillment(of: [started], timeout: 5)

        let drained = expectation(description: "drain returned")
        Task {
            await jobs.drain()
            drained.fulfill()
        }
        // Long enough for the drain marker to be buffered behind the running job.
        try await Task.sleep(nanoseconds: 100_000_000)
        jobs.close()
        gate.continuation.yield(())

        await fulfillment(of: [drained], timeout: 5)
        await fulfillment(of: [dropped], timeout: 0.2)
    }

    // MARK: - Cached renditions

    func testAHeadPassIsProvisionalUntilTheWholeTrackSupersedesIt() async throws {
        let whole = try drumFile("whole.wav", bpm: 124, seconds: 90)
        let data = try Data(contentsOf: whole)
        let head = directory.appendingPathComponent("head.wav")
        try data.prefix(data.count * 2 / 5).write(to: head)
        let provider = FakeRenditionProvider()
        let size = Int64(data.count)
        provider.set([AutomixRendition(key: "vid", contentLength: size, cachedPrefix: size * 2 / 5, fileURL: head)], for: "vid")
        let store = AutomixAnalysisStore(directory: directory.appendingPathComponent("store"))
        let analyzer = dspAnalyzer(renditions: provider, store: store)
        let uri = try XCTUnwrap(URL(string: "bitchord://watch?v=vid"))

        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 90)
        await analyzer.waitUntilIdle()
        let provisional = analyzer.analysis(for: "vid")
        XCTAssertTrue(provisional.isUsable, "an entry-only estimate from the cached opening")
        XCTAssertEqual(provisional.bpm, 124, accuracy: 0.5)
        XCTAssertFalse(provisional.mixInCandidates.isEmpty)
        XCTAssertEqual(provisional.contentEndTime, 0, "nothing about the rest of the track is claimed")
        XCTAssertTrue(provisional.energyCurve.isEmpty)
        XCTAssertTrue(provisional.mixOutCandidates.isEmpty)
        XCTAssertNil(store.load("vid"), "a head result is never persisted")

        // Still downloading: asking again only nudges the cache for the rest.
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 90)
        XCTAssertFalse(analyzer.isAnalysing("vid"))
        XCTAssertEqual(provider.requestedHeads.last, uri)

        // The download completes: the whole-track pass replaces the provisional numbers.
        provider.set([AutomixRendition(key: "vid", contentLength: size, cachedPrefix: size, fileURL: whole)], for: "vid")
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 90)
        XCTAssertEqual(analyzer.state(of: "vid"), .refining)
        await analyzer.waitUntilIdle()
        let complete = analyzer.analysis(for: "vid")
        XCTAssertEqual(complete.contentEndTime, 89.7, accuracy: 1)
        XCTAssertFalse(complete.energyCurve.isEmpty)
        XCTAssertFalse(complete.mixOutCandidates.isEmpty)
        XCTAssertEqual(analyzer.state(of: "vid"), .analysed)
        XCTAssertNotNil(store.load("vid"))
    }

    func testTooLittleCachedAsksTheCacheForTheOpening() async throws {
        let whole = try drumFile("tiny.wav", bpm: 124, seconds: 90)
        let size = Int64(try Data(contentsOf: whole).count)
        let provider = FakeRenditionProvider()
        // A sliver: under the twelve seconds' worth (plus margin) the head pass insists on.
        provider.set([AutomixRendition(key: "vid", contentLength: size, cachedPrefix: size / 20, fileURL: whole)], for: "vid")
        let analyzer = dspAnalyzer(renditions: provider)
        let uri = try XCTUnwrap(URL(string: "bitchord://watch?v=vid"))
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 90)
        XCTAssertFalse(analyzer.isAnalysing("vid"))
        XCTAssertEqual(provider.requestedHeads, [uri])
    }

    func testASubstituteCopyIsNotBorrowedForAYouTubeTrack() async throws {
        let whole = try drumFile("alt.wav", bpm: 124, seconds: 90)
        let provider = FakeRenditionProvider()
        provider.set([try FakeRenditionProvider.rendition(key: "vid#alt", file: whole)], for: "vid")
        let analyzer = dspAnalyzer(renditions: provider)
        let uri = try XCTUnwrap(URL(string: "bitchord://watch?v=vid"))
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 90)
        await analyzer.waitUntilIdle()
        XCTAssertFalse(analyzer.isAnalysed("vid"))
        XCTAssertEqual(provider.requestedHeads, [uri], "the canonical copy is fetched instead")
    }

    func testASongWhoseCopyCannotBeHadReadsAsFailedAndIsStillAskedFor() async throws {
        let provider = FakeRenditionProvider()
        let analyzer = dspAnalyzer(renditions: provider)
        let uri = try XCTUnwrap(URL(string: "bitchord://watch?v=vid"))
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 90)
        XCTAssertEqual(analyzer.state(of: "vid"), .waiting, "its copy may be on its way")

        provider.headsFail = true
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 90)
        XCTAssertEqual(analyzer.state(of: "vid"), .failed, "the mix view would show a skeleton for good")
        XCTAssertEqual(provider.requestedHeads.count, 2)

        let whole = try drumFile("late.wav", bpm: 124, seconds: 90)
        provider.set([try FakeRenditionProvider.rendition(key: "vid", file: whole)], for: "vid")
        provider.headsFail = false
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 90)
        await analyzer.waitUntilIdle()
        XCTAssertEqual(analyzer.state(of: "vid"), .analysed)
    }

    func testACompleteCopyThatDecodesShortIsThrownOffDiskOnce() async throws {
        // The header promises sixty seconds; the bytes hold about half.
        let full = try drumFile("full.caf", bpm: 124, seconds: 60)
        let data = try Data(contentsOf: full)
        let broken = directory.appendingPathComponent("broken.caf")
        try data.prefix(data.count / 2).write(to: broken)
        let provider = FakeRenditionProvider()
        provider.set([try FakeRenditionProvider.rendition(key: "vid", file: broken)], for: "vid")
        let analyzer = dspAnalyzer(renditions: provider)
        let uri = try XCTUnwrap(URL(string: "bitchord://watch?v=vid"))

        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 60)
        await analyzer.waitUntilIdle()
        XCTAssertEqual(provider.discarded, ["vid"])
        XCTAssertEqual(analyzer.state(of: "vid"), .waiting, "no copy was read to completion, so nothing is recorded")

        // The same broken copy again: a second discard would loop, so it is only struck.
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 60)
        await analyzer.waitUntilIdle()
        XCTAssertEqual(provider.discarded, ["vid"])
    }

    func testADifferentCutIsRejectedByItsLength() async throws {
        let edit = try drumFile("edit.wav", bpm: 124, seconds: 70)
        let provider = FakeRenditionProvider()
        provider.set([try FakeRenditionProvider.rendition(key: "vid", file: edit)], for: "vid")
        let analyzer = dspAnalyzer(renditions: provider)
        let uri = try XCTUnwrap(URL(string: "bitchord://watch?v=vid"))
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 90)
        await analyzer.waitUntilIdle()
        XCTAssertFalse(analyzer.isAnalysed("vid"), "a 70 s copy does not describe a 90 s track")

        // Asking again must not reopen the same copy: its length is not going to change, so the
        // next tick would spend the same read to reach the same answer.
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 90)
        XCTAssertFalse(analyzer.isAnalysing("vid"), "the rejected copy is not read again")
        XCTAssertEqual(analyzer.state(of: "vid"), .failed, "nothing else is on its way, so nobody should wait for it")
    }

    /// YouTube refuses the song (a VPN or DNS filter on the device does that to most of them) and another
    /// service's copy plays: that one is measured, by its own length, as soon as it is all on disk.
    func testThePlayingCopyIsMeasuredWhenYouTubeRefusesTheSong() async throws {
        let provider = FakeRenditionProvider()
        provider.headsFail = true
        provider.playingKey = "vid#alt"
        let heard = try drumFile("heard.wav", bpm: 124, seconds: 30)
        let analyzer = dspAnalyzer(renditions: provider)
        let uri = try XCTUnwrap(URL(string: "bitchord://watch?v=vid"))

        provider.set([try FakeRenditionProvider.rendition(key: "vid", file: heard, cachedFraction: 0.01)], for: "vid")
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 32.4)
        XCTAssertEqual(analyzer.state(of: "vid"), .failed, "a scrap of YouTube's copy is all there is")

        provider.set([try FakeRenditionProvider.rendition(key: "vid#alt", file: heard, cachedFraction: 0.01)], for: "vid")
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 32.4)
        XCTAssertEqual(analyzer.state(of: "vid"), .waiting, "the copy being played is still arriving")

        provider.set([try FakeRenditionProvider.rendition(key: "vid#alt", file: heard)], for: "vid")
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 32.4)
        await analyzer.waitUntilIdle()
        XCTAssertEqual(analyzer.state(of: "vid"), .analysed)
        XCTAssertEqual(analyzer.analysis(for: "vid").bpm, 124, accuracy: 0.5)
    }

    /// Another service's copy plays, 2.4 s shorter than YouTube's: the one heard is measured, and only
    /// that one of the other copies on disk.
    func testThePlayingCopyIsMeasuredWhenYouTubesIsAnotherCut() async throws {
        let provider = FakeRenditionProvider()
        provider.set([
            try FakeRenditionProvider.rendition(key: "vid", file: drumFile("youtube.wav", bpm: 100, seconds: 32.4)),
            try FakeRenditionProvider.rendition(key: "vid#hifi", file: drumFile("other.wav", bpm: 100, seconds: 30)),
            try FakeRenditionProvider.rendition(key: "vid#alt", file: drumFile("heard.wav", bpm: 124, seconds: 30)),
        ], for: "vid")
        provider.playingKey = "vid#alt"
        let analyzer = dspAnalyzer(renditions: provider)
        let uri = try XCTUnwrap(URL(string: "bitchord://watch?v=vid"))
        // The second time with a catalogue's length, which fits neither copy.
        for stated in [30, 34.0] {
            analyzer.request(trackId: "vid", uri: uri, durationSeconds: stated)
            await analyzer.waitUntilIdle()
        }
        XCTAssertTrue(analyzer.isAnalysed("vid"))
        XCTAssertEqual(analyzer.analysis(for: "vid").bpm, 124, accuracy: 0.5)
        XCTAssertEqual(analyzer.analysis(for: "vid").duration, 30, accuracy: 0.1, "the length of what is heard")
    }

    func testASourceBackedTrackIsAnalysedFromItsYouTubeMatch() async throws {
        let whole = try drumFile("matched.wav", bpm: 124, seconds: 30)
        let provider = FakeRenditionProvider()
        provider.set([try FakeRenditionProvider.rendition(key: "yt123", file: whole)], for: "yt123")
        let analyzer = dspAnalyzer(renditions: provider, catalogMatcher: FixedCatalogMatcher(videoId: "yt123"))
        let uri = try XCTUnwrap(URL(string: "bitchord://source?title=Song&artist=Artist&d=30"))

        // The first request only starts the match; later ticks pick the result up.
        let deadline = Date().addingTimeInterval(10)
        while !analyzer.isAnalysed("jio-1") && Date() < deadline {
            analyzer.request(trackId: "jio-1", uri: uri, durationSeconds: 30)
            await analyzer.waitUntilIdle()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(analyzer.analysis(for: "jio-1").isUsable)
        XCTAssertEqual(analyzer.analysis(for: "jio-1").bpm, 124, accuracy: 0.5)
    }

    /// A song only an add-on has: its copy is the one heard, whatever length the catalogue states.
    func testAnAddonSongYouTubeDoesNotHaveIsMeasuredFromTheCopyThatPlays() async throws {
        let whole = try drumFile("addon.wav", bpm: 124, seconds: 30)
        let provider = FakeRenditionProvider()
        let analyzer = dspAnalyzer(renditions: provider, catalogMatcher: FixedCatalogMatcher(videoId: nil))
        let uri = try XCTUnwrap(URL(string: "bitchord://source?id=addon-1&title=Song"))
        func ask(until done: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(10)
            while !done() && Date() < deadline {
                analyzer.request(trackId: "addon-1", uri: uri, durationSeconds: 33)
                await analyzer.waitUntilIdle()
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        try await ask { analyzer.state(of: "addon-1") == .failed }
        XCTAssertEqual(analyzer.state(of: "addon-1"), .failed, "none of it is here yet")

        provider.set([try FakeRenditionProvider.rendition(key: "addon|1#hifi", file: whole)], for: "addon-1")
        var asks = 0
        try await ask { asks += 1; return asks > 3 }
        XCTAssertFalse(analyzer.isAnalysed("addon-1"), "the player hasn't opened it, and its length is off")

        provider.playingKey = "addon|1#hifi"
        try await ask { analyzer.isAnalysed("addon-1") }
        XCTAssertTrue(analyzer.analysis(for: "addon-1").isUsable)
        XCTAssertEqual(analyzer.analysis(for: "addon-1").bpm, 124, accuracy: 0.5)
        XCTAssertEqual(analyzer.analysis(for: "addon-1").duration, 30, accuracy: 0.1, "the length of what is heard")
    }

    func testASourceWithNoMatchIsNeverAnalysed() async throws {
        let analyzer = dspAnalyzer(renditions: FakeRenditionProvider(), catalogMatcher: FixedCatalogMatcher(videoId: nil))
        let uri = try XCTUnwrap(URL(string: "bitchord://source?title=Unknown"))
        for _ in 0..<3 {
            analyzer.request(trackId: "jio-2", uri: uri, durationSeconds: 60)
            await analyzer.waitUntilIdle()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(analyzer.state(of: "jio-2"), .failed, "nothing is on its way, so nobody should wait for it")
    }

    /// The same add-on song, first as the listener's own pick, which is refused, and then as the
    /// app's stand-in for a music video.
    func testARefusedRowDoesNotSpeakForTheSameSongInAnotherRow() async throws {
        let whole = try drumFile("standin.wav", bpm: 124, seconds: 30)
        let provider = FakeRenditionProvider()
        provider.set([try FakeRenditionProvider.rendition(key: "yt124", file: whole)], for: "yt124")
        struct StandInsOnly: AutomixCatalogMatcher {
            func youTubeVideoId(forSourceURI uri: URL) async -> String? {
                uri.absoluteString.contains("replacesVideo=1") ? "yt124" : nil
            }
        }
        let analyzer = dspAnalyzer(renditions: provider, catalogMatcher: StandInsOnly())
        func ask(_ row: String, until done: () -> Bool) async throws {
            let uri = try XCTUnwrap(URL(string: "bitchord://source?title=Song&\(row)"))
            let deadline = Date().addingTimeInterval(10)
            while !done() && Date() < deadline {
                analyzer.request(trackId: "addon-1", uri: uri, durationSeconds: 30)
                await analyzer.waitUntilIdle()
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        try await ask("replacesVideo=0") { analyzer.state(of: "addon-1") == .failed }
        XCTAssertEqual(analyzer.state(of: "addon-1"), .failed)
        try await ask("replacesVideo=1") { analyzer.isAnalysed("addon-1") }
        XCTAssertTrue(analyzer.analysis(for: "addon-1").isUsable)
    }

    // MARK: - Windows

    func testTheModelsCoverTheOpeningAndTheEndingInOverlappingWindows() {
        // Two 22 s windows from the start and three up to the end, a second apart at each seam.
        let windows = TrackAnalyzer.modelWindows(headEnd: 43, tailStart: 176, duration: 240, span: 22)
        XCTAssertEqual(windows, [0 ..< 22, 21 ..< 43, 176 ..< 198, 197 ..< 219, 218 ..< 240])
        // A song short enough for the two to meet is covered once, evenly.
        let short = TrackAnalyzer.modelWindows(headEnd: 43, tailStart: 0, duration: 60, span: 22)
        XCTAssertEqual(short, [0 ..< 22, 19 ..< 41, 38 ..< 60])
        XCTAssertEqual(TrackAnalyzer.modelWindows(headEnd: 15, tailStart: 0, duration: 15, span: 22), [0 ..< 15])
    }

    func testOverlappingWindowsShareTheirBeatsAtTheMiddleOfTheOverlap() throws {
        func region(_ start: Double, _ beats: [Double], confidence: Double) -> TrackAnalyzer.Region {
            TrackAnalyzer.Region(
                grid: .init(beats: beats, downbeats: [beats[0]], bpm: 120, beatInterval: 0.5, firstBeat: beats[0], beatConfidence: confidence),
                seconds: 10, start: start
            )
        }
        // They overlap from 8 to 10. The second one hears the same beats 40 ms later.
        let first = region(0, stride(from: 0.0, to: 10, by: 0.5).map { $0 }, confidence: 0.9)
        let second = region(8, stride(from: 8.04, to: 18, by: 0.5).map { $0 }, confidence: 0.5)
        let all = TrackAnalyzer.seamBeats([second, first])
        XCTAssertEqual(all.beats, all.beats.sorted())
        XCTAssertEqual(all.beats.filter { $0 < 9 }.count, 18, "the earlier window's up to the middle")
        XCTAssertEqual(try XCTUnwrap(all.beats.first { $0 >= 9 }), 9.04, accuracy: 1e-9, "the later one's after it")
        XCTAssertEqual(all.confidence, (0.9 * 18 + 0.5 * 18) / 36, accuracy: 1e-9)

        let side = try XCTUnwrap(TrackAnalyzer.beatSide(all, from: 0, to: 8))
        XCTAssertEqual(side.bpm, 120, accuracy: 0.01)
        XCTAssertNil(TrackAnalyzer.beatSide(all, from: 17, to: 18), "too few beats to say")
    }

    func testALevelWindowSaysWhereASongIsSilent() throws {
        let rate = 44_100.0
        let samples = [Float](repeating: 0, count: Int(rate)) + [Float](repeating: 0.5, count: Int(rate))
        let level = try XCTUnwrap(TrackAnalyzer.levelWindow(left: samples, right: samples, sampleRate: rate, start: 30))
        XCTAssertEqual(level.values.count, 20)
        XCTAssertEqual(level.startTime, 30)
        XCTAssertEqual(level.values[0], 0)
        XCTAssertEqual(Double(level.values[19]), (20 * log10(0.5) + 60) / 60, accuracy: 0.001)
    }

    func testModelMasksOverlayTheNeutralCurveWhereTheyRan() {
        let neutral = TrackAnalyzer.neutralVocal
        XCTAssertLessThan(neutral, TrackAnalysis.vocalActiveThreshold)
        let curve = (0 ..< 6).map { EnergySample(time: Double($0), energy: 1) }
        let tail = TrackAnalyzer.vocalMask(CurveWindow(startTime: 4, frameRate: 1, values: [0.1, 0.9]), over: curve)
        XCTAssertEqual(tail, [neutral, neutral, neutral, neutral, Double(Float(0.1)), Double(Float(0.9))])
        XCTAssertEqual(
            TrackAnalyzer.mergeMasks(size: 6, [[0.9, 0.8, neutral], [neutral, neutral, neutral, neutral, 0.1, 0.3]]),
            [0.9, 0.8, neutral, neutral, 0.1, 0.3]
        )
        XCTAssertNil(TrackAnalyzer.mergeMasks(size: 6, []), "no model ran: keep the DSP estimate")
        XCTAssertNil(TrackAnalyzer.mergeMasks(size: 0, [[1]]))
    }
}

/// A device that is hot until it is told otherwise.
private final class Heat: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true
    var isHot: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
