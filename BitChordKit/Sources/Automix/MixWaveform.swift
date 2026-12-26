/*
 * Ported from BitChord for Android's MixWaveform.kt.
 *
 * Copyright (C) 2026 Kushagra Singh
 *
 * This program is free software: you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the Free
 * Software Foundation, either version 3 of the License, or (at your option)
 * any later version.
 */

import Foundation

/// The three-band waveform the mix view draws: lows, mids and highs as separate peak envelopes over
/// a short stretch of one song.
///
/// Not from the stored analysis: its energy curve is too coarse to show a beat. The stretch is decoded
/// afresh and reduced as it decodes, so its audio is never held.
public enum MixWaveform {
    /// Columns per second of audio, and the bounds on how many one wave has.
    static let binsPerSecond = 40.0
    static let binLimits = 64...3_000

    /// Peaks per bin. Loud passages reach 1 in the lows, 0.82 in the mids and 0.5 in the highs, and
    /// nothing passes 1.08 times that.
    public struct Bands: Sendable, Equatable {
        public var low: [Float]
        public var mid: [Float]
        public var high: [Float]

        public init(low: [Float], mid: [Float], high: [Float]) {
            self.low = low
            self.mid = mid
            self.high = high
        }
    }

    /// Audio decoded ahead of the stretch to settle the filters.
    static let warmUpSeconds = 0.05

    static func bins(from start: Double, to end: Double) -> Int {
        // Bounded while still a Double: `Int(_:)` traps on a stretch no song has.
        let wanted = max(0, min((end - start) * binsPerSecond, Double(binLimits.upperBound)))
        return max(Int(wanted), binLimits.lowerBound)
    }

    /// Reads `start..<end` of the file, or nil when nothing there decodes. `decodedTo` is where its
    /// audio stopped, which in a file still downloading can be before `end`.
    static func read(
        _ url: URL, from start: Double, to end: Double, abort: @escaping @Sendable () -> Bool
    ) async -> (bands: Bands, decodedTo: Double)? {
        guard start.isFinite, end.isFinite, end > start else { return nil }
        let sink = Sink(Splitter(from: start, to: end, bins: bins(from: start, to: end)))
        guard await AutomixAudioDecoder.decode(url, from: max(0, start - warmUpSeconds), to: end, into: sink, abort: abort) != nil else { return nil }
        return (sink.splitter.bands, sink.splitter.decodedTo)
    }

    private final class Sink: AutomixAudioDecoder.PCMSink, @unchecked Sendable {
        var splitter: Splitter
        private var consumed = 0

        init(_ splitter: Splitter) { self.splitter = splitter }

        override func consume(_ interleaved: UnsafeBufferPointer<Float>, channels: Int) {
            splitter.add(interleaved, channels: channels, at: chunkStart, sampleRate: sampleRate)
            consumed += interleaved.count / channels
        }

        override var frames: Int { consumed }
    }

    /// Splits audio into the three bands and keeps each bin's peak. Two one-pole stages per split: a
    /// gentle 12 dB an octave, which is all a picture needs.
    struct Splitter {
        /// Below this is the bass; above the other, the highs.
        private static let lowHz = 200.0
        private static let highHz = 2_500.0

        private let start: Double
        private let bins: Int
        private let perSecond: Double
        private var low: [Float]
        private var mid: [Float]
        private var high: [Float]
        private var rate = 0.0
        private var lowA: Float = 0
        private var highA: Float = 0
        private var l1: Float = 0
        private var l2: Float = 0
        private var h1: Float = 0
        private var h2: Float = 0
        private(set) var decodedTo = 0.0

        init(from start: Double, to end: Double, bins: Int) {
            self.start = start
            self.bins = bins
            perSecond = Double(bins) / (end - start)
            low = [Float](repeating: 0, count: bins)
            mid = low
            high = low
        }

        /// Adds one decoded chunk, downmixed to mono, that starts `at` seconds into the song.
        mutating func add(_ interleaved: UnsafeBufferPointer<Float>, channels: Int, at: Double, sampleRate: Double) {
            guard channels > 0, sampleRate > 0 else { return }
            let frames = interleaved.count / channels
            let end = at + Double(frames) / sampleRate
            decodedTo = max(decodedTo, end)
            // Audio further ahead of the stretch than the warm-up is skipped, not filtered for nothing.
            if end < start - MixWaveform.warmUpSeconds { return }
            if sampleRate != rate {
                rate = sampleRate
                lowA = Float(1 - exp(-2 * .pi * Self.lowHz / rate))
                highA = Float(1 - exp(-2 * .pi * Self.highHz / rate))
            }
            let firstBin = (at - start) * perSecond
            let step = perSecond / rate
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels { sum += interleaved[frame * channels + channel] }
                let x = sum / Float(channels)
                l1 += lowA * (x - l1)
                l2 += lowA * (l1 - l2)
                h1 += highA * (x - h1)
                h2 += highA * (h1 - h2)
                let position = firstBin + Double(frame) * step
                if position < 0 { continue }
                if position >= Double(bins) { break }
                let bin = Int(position)
                low[bin] = max(low[bin], abs(l2))
                mid[bin] = max(mid[bin], abs(h2 - l2))
                high[bin] = max(high[bin], abs(x - h2))
            }
        }

        var bands: Bands {
            Bands(low: Self.normalized(low, to: 1), mid: Self.normalized(mid, to: 0.82), high: Self.normalized(high, to: 0.5))
        }

        /// Scales a band so its loud passages reach `ceiling`, judged by a high percentile: the single
        /// biggest peak would let one transient set the whole picture.
        private static func normalized(_ band: [Float], to ceiling: Float) -> [Float] {
            let heard = band.filter { $0 > 0 }.sorted()
            guard !heard.isEmpty else { return band }
            let reference = heard[min(Int(Double(heard.count) * 0.97), heard.count - 1)]
            guard reference > 1e-6 else { return band }
            return band.map { min($0 / reference * ceiling, ceiling * 1.08) }
        }
    }
}
