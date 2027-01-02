import XCTest
@testable import Automix

/// The mix view's waves: the band split, where audio lands on the picture, and which copy is read.
final class MixWaveformTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try SyntheticAudio.temporaryDirectory(for: self)
    }

    private func split(_ samples: [Float], rate: Double, seconds: Double, chunk: Int = 1_000) -> MixWaveform.Bands {
        var splitter = MixWaveform.Splitter(from: 0, to: seconds, bins: MixWaveform.bins(from: 0, to: seconds))
        for start in stride(from: 0, to: samples.count, by: chunk) {
            samples[start..<min(start + chunk, samples.count)].withUnsafeBufferPointer {
                splitter.add($0, channels: 1, at: Double(start) / rate, sampleRate: rate)
            }
        }
        return splitter.bands
    }

    func testTonesLandInTheirBandsAtAndroidsLevels() {
        // A second each of 40 Hz, 800 Hz and 6 kHz. The expected peaks were worked out separately,
        // from MixWaveform.kt's arithmetic, in the middle of each second.
        let rate = 16_000.0
        let samples = (0..<48_000).map { index -> Float in
            let frequency = [40.0, 800, 6_000][index / 16_000]
            return Float(0.5 * sin(2 * .pi * frequency * Double(index) / rate))
        }
        let bands = split(samples, rate: rate, seconds: 3)
        XCTAssertEqual(bands.low.count, 120, "40 bins a second")
        let expected: [(bin: Int, low: Float, mid: Float, high: Float)] = [
            (20, 1, 0.3086, 0.012), (60, 0.0611, 0.82, 0.221), (100, 0.0019, 0.1887, 0.5),
        ]
        for (bin, low, mid, high) in expected {
            XCTAssertEqual(bands.low[bin], low, accuracy: 0.002, "lows, bin \(bin)")
            XCTAssertEqual(bands.mid[bin], mid, accuracy: 0.002, "mids, bin \(bin)")
            XCTAssertEqual(bands.high[bin], high, accuracy: 0.002, "highs, bin \(bin)")
        }
    }

    func testOneLoudHitDoesNotFlattenTheRest() {
        let rate = 8_000.0
        var samples = (0..<32_000).map { Float(0.1 * sin(2 * .pi * 40 * Double($0) / rate)) }
        for index in 16_000..<16_200 { samples[index] *= 9 }
        let bands = split(samples, rate: rate, seconds: 4)
        XCTAssertEqual(bands.low.max() ?? 0, 1.08, accuracy: 0.001, "the hit is capped")
        XCTAssertEqual(bands.low[40], 1, accuracy: 0.05, "the steady bass still fills the deck")
    }

    func testAWaveHasBetween64And3000Bins() {
        XCTAssertEqual(MixWaveform.bins(from: 0, to: 0.5), 64)
        XCTAssertEqual(MixWaveform.bins(from: 10, to: 20), 400)
        XCTAssertEqual(MixWaveform.bins(from: 0, to: 500), 3_000)
    }

    func testAStretchDeepInAFileShowsASoundWhereItIs() async throws {
        let rate = 44_100.0
        var samples = [Float](repeating: 0, count: Int(20 * rate))
        SyntheticAudio.addTone(into: &samples, frequency: 5_000, start: 11, seconds: 0.2, sampleRate: rate, gain: 0.5)
        for name in ["burst.caf", "burst.m4a"] {
            let file = directory.appendingPathComponent(name)
            try SyntheticAudio.write([samples, samples], sampleRate: rate, to: file)
            let read = await MixWaveform.read(file, from: 10, to: 13, abort: { false })
            let high = try XCTUnwrap(read, name).bands.high
            // Bins 40..<48 are the fifth of a second from 11 s; a coder may smear it by one.
            let loud = high.indices.filter { high[$0] > 0.25 }
            XCTAssertTrue(Set(41...46).isSubset(of: loud), "\(name): \(loud)")
            XCTAssertTrue(loud.allSatisfy { (39...48).contains($0) }, "\(name): \(loud)")
        }
    }

    // MARK: Which copy

    private func analyzer(_ renditions: AutomixRenditionProvider?) -> TrackAnalyzer {
        TrackAnalyzer(renditions: renditions, store: nil, catalogMatcher: nil, isStopped: { false },
                      budget: { .efficient }, beatModelURL: nil, vocalModelURL: nil)
    }

    func testTheOpeningOfASongStillDownloadingIsReadAsFarAsItGoes() async throws {
        let rate = 22_050.0
        let drums = SyntheticAudio.drumTrack(bpm: 124, seconds: 90, sampleRate: rate)
        let whole = directory.appendingPathComponent("whole.wav")
        try SyntheticAudio.write([drums, drums], sampleRate: rate, to: whole)
        let data = try Data(contentsOf: whole)
        let head = directory.appendingPathComponent("head.wav")
        try data.prefix(data.count * 2 / 5).write(to: head)
        let provider = FakeRenditionProvider()
        let size = Int64(data.count)
        provider.set([AutomixRendition(key: "vid", contentLength: size, cachedPrefix: size * 2 / 5, fileURL: head)], for: "vid")
        let analyzer = analyzer(provider)
        let uri = try XCTUnwrap(URL(string: "bitchord://watch?v=vid"))
        func wave(_ start: Double, _ end: Double) async -> MixWaveform.Bands? {
            await analyzer.mixWaveform(trackId: "vid", uri: uri, durationSeconds: 90, from: start, to: end)
        }

        let unmeasured = await wave(2, 12)
        XCTAssertNil(unmeasured, "nothing was measured off that copy yet")
        analyzer.request(trackId: "vid", uri: uri, durationSeconds: 90)
        await analyzer.waitUntilIdle()
        let opening = await wave(2, 12)
        XCTAssertEqual(opening?.low.count, 400)
        let missing = await wave(30, 50)
        XCTAssertNil(missing, "the audio stops at 36 s: no wave rather than a silent end")

        provider.set([AutomixRendition(key: "vid", contentLength: size, cachedPrefix: size, fileURL: whole)], for: "vid")
        let complete = await wave(30, 50)
        XCTAssertNotNil(complete)
    }

    func testACancelledReadGivesNoWave() async throws {
        let rate = 22_050.0
        let drums = SyntheticAudio.drumTrack(bpm: 120, seconds: 20, sampleRate: rate)
        let file = directory.appendingPathComponent("local.wav")
        try SyntheticAudio.write([drums, drums], sampleRate: rate, to: file)
        let analyzer = analyzer(nil)
        let read = Task { () -> MixWaveform.Bands? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await analyzer.mixWaveform(trackId: "local", uri: file, durationSeconds: 20, from: 5, to: 15)
        }
        let cancelled = await read.value
        XCTAssertNil(cancelled)
        let wave = await analyzer.mixWaveform(trackId: "local", uri: file, durationSeconds: 20, from: 5, to: 15)
        XCTAssertNotNil(wave)
    }
}
