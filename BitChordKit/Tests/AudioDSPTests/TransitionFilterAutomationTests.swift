import XCTest
@testable import AudioDSP

/// The Automix transition filter as a crossfade drives it: set, swept, parked.
final class TransitionFilterAutomationTests: XCTestCase {

    private let sampleRate = 44_100.0

    func testCutoffsAreClampedToTheirRanges() {
        let filter = TransitionFilterProcessor()
        filter.apply(TransitionEffects(lowPassHz: 1, highPassHz: 9_000))
        XCTAssertEqual(filter.targetEffects.lowPassHz, 10)
        XCTAssertEqual(filter.targetEffects.highPassHz, TransitionFilterProcessor.maxHighPassHz)
        filter.apply(TransitionEffects(lowPassHz: 50_000, highPassHz: 0))
        XCTAssertEqual(filter.targetEffects.lowPassHz, TransitionEffects.openHz)
        XCTAssertEqual(filter.targetEffects.highPassHz, TransitionEffects.offHz)
    }

    /// A NaN cutoff would poison the filter state for the rest of the item.
    func testANaNCutoffMeansNotFiltering() {
        let filter = TransitionFilterProcessor()
        filter.apply(TransitionEffects(lowPassHz: .nan, highPassHz: .nan))
        XCTAssertEqual(filter.targetEffects.lowPassHz, TransitionEffects.openHz)
        XCTAssertEqual(filter.targetEffects.highPassHz, TransitionEffects.offHz)
        XCTAssertFalse(filter.isFiltering)
    }

    func testIsFilteringCoversTheTargetAndTheGlideBack() {
        let filter = TransitionFilterProcessor()
        filter.configure(sampleRate: sampleRate, channelCount: 2)
        XCTAssertFalse(filter.isFiltering)

        filter.apply(TransitionEffects(lowPassHz: 400))
        XCTAssertTrue(filter.isFiltering)
        let noiseCount = 8_192 * 2
        let noise: [Float] = (0..<noiseCount).map { (sample: Int) -> Float in
            let value = (sample * 7_919) % 201 - 100
            return Float(value) / 200.0
        }
        _ = DSPTestSignals.run(filter, noise, sampleRate: sampleRate, configure: false)

        filter.apply(.open)
        _ = DSPTestSignals.run(filter, Array(noise.prefix(128)), sampleRate: sampleRate, configure: false)
        XCTAssertTrue(filter.isFiltering, "still gliding back open")
        // The glide is geometric and parks within 1 Hz of fully open: about a third of a second from 400 Hz.
        var glidedFrames = 64
        while filter.isFiltering && glidedFrames < Int(sampleRate / 2) {
            _ = DSPTestSignals.run(filter, Array(noise.prefix(2_048)), sampleRate: sampleRate, configure: false)
            glidedFrames += 1_024
        }
        XCTAssertFalse(filter.isFiltering, "parked once the glide lands")
        XCTAssertGreaterThan(glidedFrames, Int(sampleRate / 10), "the glide back is not a snap")
        XCTAssertEqual(DSPTestSignals.run(filter, noise, sampleRate: sampleRate, configure: false), noise,
                       "a parked filter hands samples back untouched")
    }

    /// A sweep is automation, not a switch: closing a low-pass over a bright
    /// tone takes the level down progressively rather than in one step.
    func testClosingTheLowPassSweepsRatherThanSteps() {
        let filter = TransitionFilterProcessor()
        filter.configure(sampleRate: sampleRate, channelCount: 2)
        filter.apply(TransitionEffects(lowPassHz: 300))
        let tone = DSPTestSignals.stereoSine(hz: 3_000, amplitude: 0.5, frames: 8_820, sampleRate: sampleRate)
        let output = DSPTestSignals.run(filter, tone, sampleRate: sampleRate, chunkFrames: 64, configure: false)

        func level(_ from: Int, _ to: Int) -> Double {
            DSPTestSignals.rms(of: output, channel: 0, channelCount: 2, from: from, to: to) /
                DSPTestSignals.rms(of: tone, channel: 0, channelCount: 2, from: from, to: to)
        }
        let early = level(0, 441)
        let middle = level(1_323, 1_764)
        let late = level(7_938, 8_820)
        XCTAssertGreaterThan(early, middle)
        XCTAssertGreaterThan(middle, late)
        XCTAssertGreaterThan(early, 0.5, "the first 10 ms should still be mostly open")
        XCTAssertLessThan(late, 0.02, "three octaves above a 24 dB/oct cutoff, once arrived")
    }

    /// Configure and flush snap to the target, as Android's do, so a filter set
    /// before audio starts is already in place for the first sample.
    func testConfigureSnapsToTheTarget() {
        let filter = TransitionFilterProcessor()
        filter.apply(TransitionEffects(highPassHz: 1_000))
        filter.configure(sampleRate: sampleRate, channelCount: 1)
        let tone = (0..<4_410).map { Float(0.5 * sin(2 * .pi * 60 * Double($0) / sampleRate)) }
        let output = DSPTestSignals.run(filter, tone, channelCount: 1, sampleRate: sampleRate, configure: false)
        let level = DSPTestSignals.rms(of: output, channel: 0, channelCount: 1, from: 441) /
            DSPTestSignals.rms(of: tone, channel: 0, channelCount: 1, from: 441)
        XCTAssertLessThan(level, 0.001, "60 Hz under a 1 kHz 24 dB/oct high-pass, from the start")
    }

    /// Butterworth: -3 dB at the cutoff, whichever side.
    func testTheResponseIsThreeDecibelsDownAtTheCutoff() {
        for (low, high, probe) in [(Float(2_000), TransitionEffects.offHz, 2_000.0),
                                   (TransitionEffects.openHz, Float(500), 500.0)] {
            let filter = TransitionFilterProcessor()
            filter.apply(TransitionEffects(lowPassHz: low, highPassHz: high))
            let tone = DSPTestSignals.stereoSine(hz: probe, amplitude: 0.5, frames: 44_100, sampleRate: sampleRate)
            let output = DSPTestSignals.run(filter, tone, sampleRate: sampleRate)
            let gain = DSPTestSignals.decibels(
                DSPTestSignals.amplitude(of: output, channel: 0, channelCount: 2, hz: probe, sampleRate: sampleRate, settleFrames: 11_025) /
                    DSPTestSignals.amplitude(of: tone, channel: 0, channelCount: 2, hz: probe, sampleRate: sampleRate, settleFrames: 11_025))
            XCTAssertEqual(gain, -3, accuracy: 0.3, "cutoff at \(probe) Hz")
        }
    }

    func testResetParksTheFilter() {
        let filter = TransitionFilterProcessor()
        filter.apply(TransitionEffects(lowPassHz: 500, highPassHz: 300))
        filter.reset()
        XCTAssertFalse(filter.isFiltering)
        XCTAssertEqual(filter.targetEffects.lowPassHz, TransitionEffects.openHz)
    }

    // MARK: - EQ

    private func gain(of effects: TransitionEffects, at hz: Double) -> Double {
        let processor = TransitionFilterProcessor()
        processor.apply(effects)
        let tone = DSPTestSignals.stereoSine(hz: hz, amplitude: 0.25, frames: 44_100, sampleRate: sampleRate)
        let output = DSPTestSignals.run(processor, tone, sampleRate: sampleRate)
        func level(_ samples: [Float]) -> Double {
            DSPTestSignals.amplitude(of: samples, channel: 1, channelCount: 2, hz: hz, sampleRate: sampleRate, settleFrames: 11_025)
        }
        return DSPTestSignals.decibels(level(output) / level(tone))
    }

    /// The three bands of a DJ mixer: each cuts its own part of the sound and leaves the far ends alone.
    func testEachBandCutsItsOwnPartOfTheSound() {
        let bassCut = TransitionEffects(lowDb: -12)
        XCTAssertEqual(gain(of: bassCut, at: 50), -12, accuracy: 0.5)
        XCTAssertEqual(gain(of: bassCut, at: 5_000), 0, accuracy: 0.1)

        let midCut = TransitionEffects(midDb: -6)
        XCTAssertEqual(gain(of: midCut, at: 1_000), -6, accuracy: 0.1)
        XCTAssertEqual(gain(of: midCut, at: 40), 0, accuracy: 0.2)

        let trebleCut = TransitionEffects(highDb: -8)
        XCTAssertEqual(gain(of: trebleCut, at: 15_000), -8, accuracy: 0.5)
        XCTAssertEqual(gain(of: trebleCut, at: 200), 0, accuracy: 0.1)
    }

    /// A bass swap is a move, not a switch, and once the band is back at 0 dB the samples are the
    /// track's own again.
    func testABandGlidesAndThenLeavesTheSamplesAlone() {
        let processor = TransitionFilterProcessor()
        processor.configure(sampleRate: sampleRate, channelCount: 2)
        processor.apply(TransitionEffects(lowDb: -12))
        let tone = DSPTestSignals.stereoSine(hz: 50, amplitude: 0.5, frames: 22_050, sampleRate: sampleRate)
        let output = DSPTestSignals.run(processor, tone, sampleRate: sampleRate, chunkFrames: 512, configure: false)
        func level(_ from: Int, _ to: Int) -> Double {
            DSPTestSignals.rms(of: output, channel: 0, channelCount: 2, from: from, to: to) /
                DSPTestSignals.rms(of: tone, channel: 0, channelCount: 2, from: from, to: to)
        }
        XCTAssertGreaterThan(level(0, 441), 0.7, "the first 10 ms are still mostly there")
        XCTAssertLessThan(level(17_640, 22_050), 0.27, "-12 dB once arrived")
        XCTAssertTrue(processor.isFiltering)

        processor.apply(.open)
        _ = DSPTestSignals.run(processor, tone, sampleRate: sampleRate, chunkFrames: 512, configure: false)
        XCTAssertFalse(processor.isFiltering)
        XCTAssertEqual(DSPTestSignals.run(processor, tone, sampleRate: sampleRate, configure: false), tone)
    }

    // MARK: - Echo

    /// The outgoing song's last beat comes back on the beat, quieter each time, with nothing of the
    /// song itself left under it.
    func testTheEchoRepeatsOnTheBeatAndDiesAway() {
        let processor = TransitionFilterProcessor()
        processor.configure(sampleRate: sampleRate, channelCount: 2)
        processor.apply(TransitionEffects(echo: .init(delaySeconds: 0.25, send: 1, dry: 0)))
        // One block for the levels to arrive, then a single click on both channels.
        _ = DSPTestSignals.run(processor, [Float](repeating: 0, count: 512 * 2), sampleRate: sampleRate, configure: false)
        var click = [Float](repeating: 0, count: 70_000 * 2)
        click[0] = 1
        click[1] = 1
        let output = DSPTestSignals.run(processor, click, sampleRate: sampleRate, chunkFrames: 512, configure: false)
        func peak(_ frames: Range<Int>) -> Float { output[(frames.lowerBound * 2)..<(frames.upperBound * 2)].map(abs).max() ?? 0 }

        let beat = Int(0.25 * sampleRate)
        XCTAssertEqual(peak(0..<beat), 0, "the song itself is gone")
        XCTAssertEqual(output[beat * 2], TransitionFilterProcessor.echoWet, accuracy: 1e-6, "back after one beat")
        let repeats = (1...5).map { peak(($0 * beat)..<(($0 + 1) * beat)) }
        XCTAssertEqual(repeats, repeats.sorted(by: >), "each repeat quieter than the last")
        XCTAssertGreaterThan(repeats[1], 0.01)
        XCTAssertLessThan(repeats[4], 0.01, "the fifth is inaudible, which is how long a track is kept for it")
    }

    func testAParkedEchoIsCutAndTheNextOneStartsClean() {
        let processor = TransitionFilterProcessor()
        processor.configure(sampleRate: sampleRate, channelCount: 2)
        let echo = TransitionEffects(echo: .init(delaySeconds: 0.1, send: 1, dry: 1))
        let tone = DSPTestSignals.stereoSine(hz: 440, amplitude: 0.5, frames: 8_820, sampleRate: sampleRate)
        let silence = [Float](repeating: 0, count: tone.count)
        processor.apply(echo)
        _ = DSPTestSignals.run(processor, tone, sampleRate: sampleRate, chunkFrames: 512, configure: false)
        processor.apply(.open)
        XCTAssertEqual(DSPTestSignals.run(processor, tone, sampleRate: sampleRate, chunkFrames: 512, configure: false), tone)
        processor.apply(echo)
        XCTAssertEqual(DSPTestSignals.run(processor, silence, sampleRate: sampleRate, chunkFrames: 512, configure: false), silence,
                       "nothing of the last transition is left in the delay")
    }
}
