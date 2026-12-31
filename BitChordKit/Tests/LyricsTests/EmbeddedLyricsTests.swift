import XCTest
@testable import Lyrics

/// The reader has to agree with what the download taggers write (ported from Android's
/// `EmbeddedLyricsTest`). Android wrote with its real `Mp4Tagger`/`FlacTagger`/`WebmTagger`;
/// those live in the Downloads module here, so `TestTagger` below reproduces the exact byte
/// layout each of them emits (same atoms, blocks and elements, same order). Placeholder
/// text throughout.
final class EmbeddedLyricsTests: XCTestCase {
    private let lrc = "[00:01.00]first line\n[00:05.00]second line"

    private var wordLines: [LyricLine] {
        [LyricLine(timeMs: 1_000, text: "two words", words: [
            LyricWord(startMs: 1_000, endMs: 1_400, text: "two"), LyricWord(startMs: 1_400, endMs: 2_000, text: "words"),
        ])]
    }

    func testAnM4AWrittenByTheTaggerReadsBack() {
        XCTAssertEqual(EmbeddedLyrics.fromBytes(TestTagger.mp4(lyrics: lrc)), lrc)
    }

    func testAFLACWrittenByTheTaggerReadsBack() {
        XCTAssertEqual(EmbeddedLyrics.fromBytes(TestTagger.flac(lyrics: lrc)), lrc)
    }

    func testAWebMWrittenByTheTaggerReadsBack() {
        XCTAssertEqual(EmbeddedLyrics.fromBytes(TestTagger.webm(lyrics: lrc)), lrc)
    }

    /// A cover is a `data` box too, in the same `ilst` as the lyrics. Reading the first one
    /// that turns up rather than the lyrics' own would hand a JPEG back as a string.
    func testACoverAlongsideTheLyricsIsNotMistakenForThem() {
        XCTAssertEqual(EmbeddedLyrics.fromBytes(TestTagger.mp4(lyrics: lrc, cover: Data(repeating: 0x7F, count: 64))), lrc)
    }

    func testPrivateLyricsKeepLiteralEntitiesAndSingerPrefixesAcrossVersions() throws {
        let old = "[00:01.00]<R>V2: A &amp; B\n[00:02.00]<00:02.00>&lt;<00:03.00>"
        let original = try XCTUnwrap(EmbeddedLyrics.lines(old))
        XCTAssertEqual(original.map(\.text), ["V2: A &amp; B", "&lt;"])
        XCTAssertEqual(original.last?.words.first?.text, "&lt;")
        XCTAssertEqual(original.first?.alignment, .end)

        let lines = original + [LyricLine(timeMs: 3_000, text: "V2: <00:04.00> &amp;")]
        XCTAssertEqual(EmbeddedLyrics.lines(LRCFormat.enhancedLRC(from: lines)), lines)
        let plain = [LyricLine(timeMs: 1_000, text: "<R> V2: &amp; <00:02.00>")]
        XCTAssertEqual(EmbeddedLyrics.lines(LRCFormat.enhancedLRC(from: plain)), plain)
    }

    /// The whole point of the second field: a word-synced download has to come back
    /// word-synced, in all three containers.
    func testWordTimingsSurviveTheWriteAndTheReadInAllThreeContainers() throws {
        let plain = LRCFormat.lrc(from: wordLines)
        let enhanced = LRCFormat.enhancedLRC(from: wordLines)
        for bytes in [
            TestTagger.mp4(lyrics: plain, wordLyrics: enhanced),
            TestTagger.flac(lyrics: plain, wordLyrics: enhanced),
            TestTagger.webm(lyrics: plain, wordLyrics: enhanced),
        ] {
            // The word-timed field wins over the plain one sitting beside it.
            let read = LRCFormat.parse(try XCTUnwrap(EmbeddedLyrics.fromBytes(bytes)))
            XCTAssertEqual(read.count, 1)
            XCTAssertEqual(read[0].text, "two words")
            XCTAssertEqual(read[0].words.map(\.text), ["two", "words"])
            XCTAssertEqual(read[0].words.map(\.startMs), [1_000, 1_400])
            XCTAssertEqual(read[0].endMs, 2_000)
        }
    }

    /// The standard field must stay plain whatever else is written beside it.
    func testThePortableFieldNeverCarriesWordStamps() {
        XCTAssertEqual(LRCFormat.lrc(from: wordLines), "[00:01.00]two words")
    }

    func testAFileWithNoLyricsAtAllReadsBackAsNothing() {
        XCTAssertNil(EmbeddedLyrics.fromBytes(TestTagger.mp4(lyrics: nil)))
    }

    func testSomethingThatIsNoneOfTheThreeContainersIsNotGuessedAt() {
        XCTAssertNil(EmbeddedLyrics.fromBytes(Data((0..<512).map { UInt8($0 & 0xFF) })))
    }

    func testTruncatedAndCorruptContainersReadAsNothingRatherThanCrashing() {
        let full = TestTagger.mp4(lyrics: lrc)
        for length in [0, 7, 12, 40, full.count / 2, full.count - 3] {
            XCTAssertNil(EmbeddedLyrics.fromBytes(full.prefix(length)), "m4a cut to \(length) bytes")
        }
        for whole in [TestTagger.flac(lyrics: lrc), TestTagger.webm(lyrics: lrc)] {
            for length in [whole.count / 2, whole.count - 3] {
                XCTAssertNil(EmbeddedLyrics.fromBytes(whole.prefix(length)), "cut to \(length) of \(whole.count) bytes")
            }
        }
        var lying = [UInt8](TestTagger.flac(lyrics: lrc))
        lying[5] = 0xFF // a block length far past the end of the file
        XCTAssertNil(EmbeddedLyrics.fromBytes(Data(lying)))
    }

    // MARK: MP3 (ID3v2)

    func testAnMP3sTimedUSLTReadsBackInEveryID3VersionAndEncoding() {
        XCTAssertEqual(EmbeddedLyrics.fromBytes(TestTagger.id3(major: 3, encoding: 0, lyrics: lrc)), lrc)
        XCTAssertEqual(EmbeddedLyrics.fromBytes(TestTagger.id3(major: 4, encoding: 3, lyrics: lrc, description: "desc")), lrc)
        XCTAssertEqual(EmbeddedLyrics.fromBytes(TestTagger.id3(major: 2, encoding: 0, lyrics: lrc)), lrc, "ULT in v2.2")
        XCTAssertEqual(EmbeddedLyrics.fromBytes(TestTagger.id3(major: 3, encoding: 2, lyrics: lrc)), lrc, "UTF-16 big-endian")
    }

    /// UTF-16 with a byte order mark (little-endian here) on both the description and the lyrics.
    func testAnMP3sUTF16LyricsWithAByteOrderMarkReadBack() {
        let words = "[00:02.00]тихий берег\n[00:06.00]второй куплет"
        XCTAssertEqual(EmbeddedLyrics.fromBytes(TestTagger.id3(major: 3, encoding: 1, lyrics: words, description: "описание")), words)
    }

    func testStandardUSLTPreservesDuetAlignment() async throws {
        let file = try packageDirectory([:]).appendingPathComponent("duet.mp3")
        try TestTagger.id3(lyrics: "[00:01.00]v1:First\n[00:02.00]v2:Second").write(to: file)
        let lines = try await XCTUnwrapAsync(await EmbeddedLyrics.lyrics(forFileAt: file))
        XCTAssertEqual(lines.map(\.text), ["First", "Second"])
        XCTAssertEqual(lines.map(\.alignment), [.start, .end])
    }

    func testAnImportedMP3sTimedLyricsAreShownTimed() async throws {
        let file = try packageDirectory([:]).appendingPathComponent("song.mp3")
        try TestTagger.id3(lyrics: lrc).write(to: file)
        let lines = try await XCTUnwrapAsync(await EmbeddedLyrics.lyrics(forFileAt: file)).filter { !$0.isGap }
        XCTAssertEqual(lines.map(\.text), ["first line", "second line"])
        XCTAssertEqual(lines.map(\.timeMs), [1_000, 5_000])
    }

    /// Most taggers store lyrics untimed: they show as plain lines, and an LRC header with
    /// nothing stamped under it is not sung.
    func testUntimedLyricsInAFileShowAsPlainLines() async throws {
        let file = try packageDirectory([:]).appendingPathComponent("song.mp3")
        try TestTagger.id3(lyrics: "[ar:Invented Band]\nfirst line\n\nsecond line\n").write(to: file)
        let lines = await EmbeddedLyrics.lyrics(forFileAt: file)
        XCTAssertEqual(lines?.map(\.text), ["first line", "second line"])
        XCTAssertEqual(lines?.map(\.timeMs), [0, 0])
        XCTAssertNil(EmbeddedLyrics.lines("[ar:Invented Band]\n[length:03:20]\n  \n"))
    }

    /// A download from an earlier build may have written an instrumental's notice as its lyrics.
    func testAFileWhoseLyricsAreOnlyTheInstrumentalNoticeHasNone() async throws {
        let file = try packageDirectory([:]).appendingPathComponent("song.mp3")
        try TestTagger.id3(encoding: 3, lyrics: "[00:00.00]纯音乐，请欣赏").write(to: file)
        let lines = await EmbeddedLyrics.lyrics(forFileAt: file)
        XCTAssertNil(lines)
    }

    /// A compressed, encrypted or grouped frame's bytes are not its text: it is passed over for a
    /// plain one after it, and alone it is no lyrics. A v2.4 unsynchronised one is undone and read.
    func testAnMP3sPackedLyricsFrameIsPassedOver() {
        let cases: [(major: UInt8, flags: UInt8)] = [(3, 0x80), (3, 0x40), (3, 0x20), (4, 0x40), (4, 0x08), (4, 0x04), (4, 0x01)]
        for (major, flags) in cases {
            let packed = (formatFlags: flags, lyrics: "packed bytes")
            XCTAssertEqual(EmbeddedLyrics.fromBytes(TestTagger.id3(major: major, lyrics: lrc, packedBefore: packed)), lrc, "v2.\(major) flags \(flags)")
            XCTAssertNil(EmbeddedLyrics.fromBytes(TestTagger.id3(major: major, lyrics: nil, packedBefore: packed)), "v2.\(major) flags \(flags) alone")
        }
        XCTAssertEqual(EmbeddedLyrics.fromBytes(TestTagger.id3(major: 4, lyrics: nil, packedBefore: (formatFlags: 0x02, lyrics: "plain words"))), "plain words")
    }

    func testAnMP3WithNoLyricsFrameReadsAsNothing() {
        XCTAssertNil(EmbeddedLyrics.fromBytes(TestTagger.id3(lyrics: nil)), "a title frame and no USLT")
        XCTAssertNil(EmbeddedLyrics.fromBytes(Data("ID3".utf8) + Data([3, 0, 0, 0, 0, 0, 16]) + Data(count: 16)), "padding only")
    }

    func testATruncatedOrCorruptID3TagReadsAsNothingRatherThanCrashing() throws {
        let whole = TestTagger.id3(lyrics: lrc)
        // Padding and an MPEG frame header follow the frames: 20 bytes.
        for length in [0, 3, 9, 14, 24, whole.count - 21] {
            XCTAssertNil(EmbeddedLyrics.fromBytes(whole.prefix(length)), "cut to \(length) of \(whole.count) bytes")
        }
        var lying = [UInt8](TestTagger.id3(lyrics: lrc))
        let uslt = try XCTUnwrap((0..<(lying.count - 4)).first { Array(lying[$0..<($0 + 4)]) == Array("USLT".utf8) })
        lying.replaceSubrange((uslt + 4)..<(uslt + 8), with: [0xFF, 0xFF, 0xFF, 0xFF]) // a frame far longer than the file
        XCTAssertNil(EmbeddedLyrics.fromBytes(Data(lying)))
        var shortTag = [UInt8](TestTagger.id3(lyrics: lrc))
        shortTag.replaceSubrange(6..<10, with: [0, 0, 0, 30]) // a tag that ends inside the lyrics frame
        XCTAssertNil(EmbeddedLyrics.fromBytes(Data(shortTag)))
        var unknownEncoding = [UInt8](TestTagger.id3(lyrics: lrc))
        unknownEncoding[uslt + 10] = 9
        XCTAssertNil(EmbeddedLyrics.fromBytes(Data(unknownEncoding)))
    }

    // MARK: Offline packages

    func testAPackagesLyricsComeFromTheSidecarBesideItsPlaylist() throws {
        let root = try packageDirectory(["lyrics.lrc": lrc])
        XCTAssertEqual(EmbeddedLyrics.sidecar(path: root.appendingPathComponent("playlist.m3u8").path), lrc)
    }

    func testWordTimingsSurviveASidecarToo() throws {
        let root = try packageDirectory(["lyrics.lrc": LRCFormat.enhancedLRC(from: wordLines)])
        let read = LRCFormat.parse(try XCTUnwrap(EmbeddedLyrics.sidecar(path: root.appendingPathComponent("playlist.m3u8").path)))
        XCTAssertEqual(read.first?.words.map(\.text), ["two", "words"])
        XCTAssertEqual(read.first?.words.map(\.startMs), [1_000, 1_400])
    }

    func testAPackageWithNoLyricsAndAnOrdinaryFileAreLeftToTheContainerReader() throws {
        XCTAssertNil(EmbeddedLyrics.sidecar(path: try packageDirectory(["lyrics.lrc": "  \n"]).appendingPathComponent("playlist.m3u8").path))
        XCTAssertNil(EmbeddedLyrics.sidecar(path: try packageDirectory([:]).appendingPathComponent("playlist.m3u8").path))
        XCTAssertNil(EmbeddedLyrics.sidecar(path: try packageDirectory(["lyrics.lrc": lrc]).appendingPathComponent("song.flac").path))
        XCTAssertNil(EmbeddedLyrics.sidecar(path: nil))
    }

    func testReadsAFileOnDiskAndSplitsItsBackingVocals() async throws {
        let directory = try packageDirectory([:])
        let file = directory.appendingPathComponent("song.m4a")
        try TestTagger.mp4(lyrics: "[00:01.00]lead words (echo)").write(to: file)
        let lines = await EmbeddedLyrics.lyrics(forFileAt: file)
        XCTAssertEqual(lines?.first?.text, "lead words")
        XCTAssertEqual(lines?.first?.background?.text, "(echo)")
        let missing = await EmbeddedLyrics.lyrics(forFileAt: directory.appendingPathComponent("absent.m4a"))
        XCTAssertNil(missing)
    }

    /// A file tagged from a source that stamps a line's last word with no length reads back with
    /// that word given the line's pace, as the network answer is: a download is read instead of it.
    func testAClippedLastWordInAFileIsGivenTheLinesPace() async throws {
        let directory = try packageDirectory([:])
        let file = directory.appendingPathComponent("song.m4a")
        try TestTagger.mp4(lyrics: "[00:01.00]<00:01.00>la <00:01.30>la <00:01.60>go <00:01.62>\n[00:08.00]<00:08.00>next <00:08.50>").write(to: file)
        let lines = await EmbeddedLyrics.lyrics(forFileAt: file)
        // 150 ms a letter, three times over two letters.
        XCTAssertEqual(lines?.first { $0.text == "la la go" }?.words.last?.endMs, 2_500)
    }

    /// A file longer than the window read for tags: an m4a written without the faststart pass
    /// keeps `moov` after `mdat`, and a Matroska file keeps its tags after the audio.
    func testTagsPastTheFirstEightMiBAreStillFound() throws {
        let directory = try packageDirectory([:])
        let audio = Data(count: EmbeddedLyrics.maxTagBytes + 1024)

        let m4a = directory.appendingPathComponent("song.m4a")
        try moovAfterMdat(TestTagger.mp4(lyrics: lrc), audio: audio).write(to: m4a)
        XCTAssertEqual(EmbeddedLyrics.read(m4a), lrc)

        // The EBML header is the first 9 bytes of the tagger's output.
        let webm = TestTagger.webm(lyrics: lrc)
        let mkv = directory.appendingPathComponent("song.webm")
        try (webm.prefix(9) + audio + webm.dropFirst(9)).write(to: mkv)
        XCTAssertEqual(EmbeddedLyrics.read(mkv), lrc)
    }

    /// The same big file with no lyrics in it is still nothing.
    func testALargeM4AWithNoLyricsStillReadsAsNothing() throws {
        let file = try packageDirectory([:]).appendingPathComponent("plain.m4a")
        try moovAfterMdat(TestTagger.mp4(lyrics: nil), audio: Data(count: EmbeddedLyrics.maxTagBytes + 1024)).write(to: file)
        XCTAssertNil(EmbeddedLyrics.read(file))
    }

    /// `ftyp`, then `audio` in an `mdat`, then `moov` — the tagger's `ftyp` is its first 12 bytes.
    private func moovAfterMdat(_ tagged: Data, audio: Data) -> Data {
        let size = UInt32(8 + audio.count)
        let header = Data([UInt8(size >> 24 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)])
        return tagged.prefix(12) + header + Data("mdat".utf8) + audio + tagged.dropFirst(12)
    }

    private func packageDirectory(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("offline-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try "#EXTM3U\n#EXT-X-ENDLIST\n".write(to: root.appendingPathComponent("playlist.m3u8"), atomically: true, encoding: .utf8)
        for (name, text) in files {
            try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return root
    }
}

/// The byte layouts Android's three download taggers write, just enough to test the reader.
enum TestTagger {

    // MARK: MP4 (Mp4Tagger): moov gains udta/meta/ilst with ©nam ©ART ©lyr ---- covr

    static func mp4(lyrics: String?, wordLyrics: String? = nil, cover: Data? = nil) -> Data {
        var items = [Data]()
        items.append(textItem("©nam", "t"))
        items.append(textItem("©ART", "a"))
        if let lyrics, !lyrics.isEmpty { items.append(textItem("©lyr", lyrics)) }
        if let wordLyrics, !wordLyrics.isEmpty {
            let mean = box("mean", Data(count: 4) + Data("com.music.bitchord".utf8))
            let name = box("name", Data(count: 4) + Data(LRCFormat.wordLyricsField.utf8))
            items.append(box("----", mean + name + dataAtom(1, Data(wordLyrics.utf8))))
        }
        if let cover { items.append(box("covr", dataAtom(13, cover))) }
        var hdlr = Data(count: 25)
        hdlr.replaceSubrange(8..<12, with: Data("mdir".utf8))
        let meta = box("meta", Data(count: 4) + box("hdlr", hdlr) + box("ilst", items.reduce(Data(), +)))
        let udta = box("udta", meta)
        // The tagger appends udta at moov's end and grows moov's size to cover it.
        return box("ftyp", Data("isom".utf8)) + box("moov", udta)
    }

    private static func box(_ type: String, _ payload: Data) -> Data {
        let size = UInt32(8 + payload.count)
        var out = Data([UInt8(size >> 24 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)])
        // ISO-8859-1, so the © of the iTunes item names is the single byte 0xA9.
        out.append(contentsOf: type.unicodeScalars.map { UInt8($0.value & 0xFF) })
        return out + payload
    }

    private static func dataAtom(_ type: UInt32, _ payload: Data) -> Data {
        var body = Data([UInt8(type >> 24 & 0xFF), UInt8(type >> 16 & 0xFF), UInt8(type >> 8 & 0xFF), UInt8(type & 0xFF)])
        body.append(Data(count: 4))
        return box("data", body + payload)
    }

    private static func textItem(_ fourCC: String, _ text: String) -> Data {
        box(fourCC, dataAtom(1, Data(text.utf8)))
    }

    // MARK: FLAC (FlacTagger): STREAMINFO, then a VORBIS_COMMENT as the last block

    static func flac(lyrics: String?, wordLyrics: String? = nil) -> Data {
        var fields = ["TITLE=t", "ARTIST=a"]
        if let lyrics { fields.append("LYRICS=" + lyrics) }
        if let wordLyrics { fields.append(LRCFormat.wordLyricsField + "=" + wordLyrics) }
        var comment = Data()
        func le(_ value: Int) { comment.append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24 & 0xFF)]) }
        let vendor = Data("BitChord".utf8)
        le(vendor.count)
        comment.append(vendor)
        le(fields.count)
        for field in fields {
            let encoded = Data(field.utf8)
            le(encoded.count)
            comment.append(encoded)
        }
        let streamInfo = Data(count: 34)
        var out = Data("fLaC".utf8)
        out.append(contentsOf: [0x00, 0, 0, UInt8(streamInfo.count)])
        out.append(streamInfo)
        out.append(contentsOf: [0x84, UInt8(comment.count >> 16 & 0xFF), UInt8(comment.count >> 8 & 0xFF), UInt8(comment.count & 0xFF)])
        out.append(comment)
        out.append(0xFF)
        return out
    }

    // MARK: MP3: an ID3v2 tag, a title frame and a lyrics frame, padding, then the audio

    /// `encoding` is ID3's text encoding byte: 0 ISO-8859-1, 1 UTF-16 with a byte order mark,
    /// 2 UTF-16 big-endian, 3 UTF-8. `ULT` and three-byte sizes in v2.2, syncsafe sizes in v2.4.
    /// `packedBefore` writes a lyrics frame carrying those format flags ahead of the plain one.
    static func id3(
        major: UInt8 = 3, encoding: UInt8 = 0, lyrics: String?, description: String = "",
        packedBefore: (formatFlags: UInt8, lyrics: String)? = nil
    ) -> Data {
        func encoded(_ text: String) -> Data {
            switch encoding {
            case 1: return Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)!
            case 2: return text.data(using: .utf16BigEndian)!
            case 3: return Data(text.utf8)
            default: return text.data(using: .isoLatin1)!
            }
        }
        func frame(_ id: String, _ body: Data, formatFlags: UInt8 = 0) -> Data {
            let size = body.count
            let sizeBytes: [UInt8]
            switch major {
            case 2: sizeBytes = [UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)]
            case 4: sizeBytes = syncsafe(size)
            default: sizeBytes = [UInt8(size >> 24 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)]
            }
            return Data(id.utf8) + Data(sizeBytes) + (major == 2 ? Data() : Data([0, formatFlags])) + body
        }
        func uslt(_ text: String, formatFlags: UInt8 = 0) -> Data {
            let terminator: [UInt8] = encoding == 1 || encoding == 2 ? [0, 0] : [0]
            return frame(major == 2 ? "ULT" : "USLT", Data([encoding]) + Data("eng".utf8) + encoded(description) + Data(terminator) + encoded(text),
                         formatFlags: formatFlags)
        }
        var frames = frame(major == 2 ? "TT2" : "TIT2", Data([3]) + Data("Invented Title".utf8))
        if let packedBefore { frames += uslt(packedBefore.lyrics, formatFlags: packedBefore.formatFlags) }
        if let lyrics { frames += uslt(lyrics) }
        let padding = Data(count: 16)
        return Data("ID3".utf8) + Data([major, 0, 0]) + Data(syncsafe(frames.count + padding.count)) + frames + padding
            + Data([0xFF, 0xFB, 0x90, 0x00])
    }

    private static func syncsafe(_ value: Int) -> [UInt8] {
        [UInt8(value >> 21 & 0x7F), UInt8(value >> 14 & 0x7F), UInt8(value >> 7 & 0x7F), UInt8(value & 0x7F)]
    }

    // MARK: WebM (WebmTagger): Tags/Tag/Targets + SimpleTags appended to the Segment

    static func webm(lyrics: String?, wordLyrics: String? = nil) -> Data {
        var simple = [simpleTag("TITLE", "t"), simpleTag("ARTIST", "a")]
        if let lyrics { simple.append(simpleTag("LYRICS", lyrics)) }
        if let wordLyrics { simple.append(simpleTag(LRCFormat.wordLyricsField, wordLyrics)) }
        let tags = element([0x12, 0x54, 0xC3, 0x67], element([0x73, 0x73], element([0x63, 0xC0], Data()) + simple.reduce(Data(), +)))
        let header = Data([0x1A, 0x45, 0xDF, 0xA3, 0x84, 0, 0, 0, 0])
        let body = Data(count: 8) + tags
        let size = body.count
        let segment = Data([0x18, 0x53, 0x80, 0x67, 0x01, 0, 0, 0, 0, UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)]) + body
        return header + segment
    }

    private static func simpleTag(_ name: String, _ value: String) -> Data {
        element([0x67, 0xC8], element([0x45, 0xA3], Data(name.utf8)) + element([0x44, 0x87], Data(value.utf8)))
    }

    private static func element(_ id: [UInt8], _ payload: Data) -> Data {
        Data(id) + vint(payload.count) + payload
    }

    private static func vint(_ value: Int) -> Data {
        var width = 1
        while width < 8 && value > (1 << (7 * width)) - 2 { width += 1 }
        var bytes = [UInt8](repeating: 0, count: width)
        var remaining = value
        for index in stride(from: width - 1, through: 0, by: -1) {
            bytes[index] = UInt8(remaining & 0xFF)
            remaining >>= 8
        }
        bytes[0] |= UInt8(0x80 >> (width - 1))
        return Data(bytes)
    }
}
