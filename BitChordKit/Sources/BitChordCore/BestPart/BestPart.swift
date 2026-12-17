// Pure Best Part computation from YouTube Most Replayed heatmaps and synced lyric choruses
// (ui/replay/year/BestPart.kt). Taken from K007-K's fork, commit 7d25f7c27.
import Foundation

/// YouTube's "Most replayed" curve for a track: how much each `segmentMs` stretch is replayed (`0...1`).
public struct BestPartHeatmap: Hashable, Codable, Sendable {
    public let segmentMs: Int64
    public let intensity: [Float]

    public init(segmentMs: Int64, intensity: [Float]) {
        self.segmentMs = segmentMs
        self.intensity = intensity
    }

    public var durationMs: Int64 {
        segmentMs * Int64(intensity.count)
    }
}

/// Lightweight synced lyric line representation used by Best Part chorus detection.
public struct BestPartTimedLine: Hashable, Sendable {
    public let timeMs: Int64
    public let text: String
    public let isGap: Bool

    public init(timeMs: Int64, text: String, isGap: Bool) {
        self.timeMs = timeMs
        self.text = text
        self.isGap = isGap
    }
}

/// Where a track's Best Part starts and which signal supplied it.
public struct BestPartStart: Hashable, Sendable {
    public enum Source: String, Hashable, Sendable {
        /// Bump in YouTube's "Most replayed" curve.
        case heatmap
        /// First repeated chorus block in synced lyrics.
        case lyrics
        /// Fixed fallback point when neither heatmap nor lyrics matched.
        case fallback
    }

    public let startMs: Int64
    public let source: Source

    public init(startMs: Int64, source: Source) {
        self.startMs = startMs
        self.source = source
    }
}

/// Computes where a song's Best Part begins from replay heat curves and synced lyric timing.
public enum BestPartAnalyzer {
    /// Nothing in a track's opening seconds counts (everyone "replays" the start).
    public static let skipHeadMs: Int64 = 5_000
    /// A Best Part needs at least this much track remaining afterwards.
    public static let skipTailMs: Int64 = 30_000
    /// Interludes and skits under a minute have no Best Part to jump to.
    public static let minSongMs: Int64 = 60_000

    /// Just short of the best part already counts as there, so the pill doesn't flash back on a late reading.
    public static let aheadSlackMs: Int64 = 400
    /// How far into the best part a playhead still counts as having heard it.
    public static let heardWindowMs: Int64 = 20_000

    public static let minMarkers = 10
    private static let minRise: Float = 0.08
    private static let minLift: Float = 0.03
    private static let smoothHalfMs: Double = 4_500
    private static let trendHalfMs: Double = 45_000
    private static let trendFloor: Float = 0.05
    private static let fallbackShare: Double = 0.30
    private static let fallbackMinMs: Int64 = 20_000
    private static let fallbackUnknownMs: Int64 = 45_000

    /// Whether the playhead is still short of the best part at `startMs`.
    public static func isAhead(positionMs: Int64, startMs: Int64) -> Bool {
        positionMs < startMs - aheadSlackMs
    }

    /// Whether the playhead is inside the best part. Only that counts as hearing it: further on is a
    /// reading left over from the last track, or a skip past it, and the pill should come back for
    /// a seek to before it.
    public static func isReaching(positionMs: Int64, startMs: Int64) -> Bool {
        (startMs - aheadSlackMs...startMs + heardWindowMs).contains(positionMs)
    }

    /// Returns the most replayed stretch's start in milliseconds, or `nil` when no peak stands out.
    public static func peakMs(heat: BestPartHeatmap, durationMs: Int64 = 0) -> Int64? {
        let duration = durationMs > 0 ? durationMs : heat.durationMs
        let count = heat.intensity.count
        let segment = heat.segmentMs
        guard duration >= minSongMs, count >= minMarkers, segment > 0 else { return nil }

        let smooth = smoothedCurve(heat.intensity, halfWindow: max(1, Int((smoothHalfMs / Double(segment)).rounded())))
        let trend = medianTrendCurve(smooth, halfWindow: max(3, Int((trendHalfMs / Double(segment)).rounded())))

        func rise(at index: Int) -> Float {
            smooth[index] / max(trend[index], trendFloor) - 1
        }

        let head = max(skipHeadMs, 2 * segment)
        let candidates = (0..<count).filter { index in
            let offset = Int64(index) * segment
            return offset >= head && offset <= duration - skipTailMs
        }
        guard let peak = candidates.max(by: { rise(at: $0) < rise(at: $1) }) else { return nil }
        let peakRise = rise(at: peak)
        guard peakRise >= minRise, (smooth[peak] - trend[peak]) >= minLift else { return nil }

        let floor = peakRise * 0.5
        var start = peak
        let candidateSet = Set(candidates)
        while candidateSet.contains(start - 1), rise(at: start - 1) >= floor {
            start -= 1
        }
        var jump = start
        for index in start...peak {
            let rawRise = heat.intensity[index] / max(trend[index], trendFloor) - 1
            if rawRise >= floor {
                jump = index
                break
            }
        }
        return Int64(jump) * segment
    }

    /// Returns the first repeated chorus block's start in milliseconds, or `nil` when nothing repeats.
    public static func chorusMs(lines: [BestPartTimedLine], durationMs: Int64) -> Int64? {
        if durationMs >= 1, durationMs < minSongMs { return nil }
        let timed = lines.filter {
            $0.timeMs >= 0 && !$0.isGap && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard timed.count >= 4 else { return nil }

        let keys = timed.map { normalize($0.text) }
        var counts: [String: Int] = [:]
        for key in keys where key.utf16.count >= 4 {
            counts[key, default: 0] += 1
        }
        guard let most = counts.values.max(), most >= 2 else { return nil }

        let limit = durationMs > 0 ? durationMs - skipTailMs : Int64.max
        guard let first = keys.indices.first(where: { index in
            counts[keys[index]] == most && timed[index].timeMs >= skipHeadMs && timed[index].timeMs <= limit
        }) else {
            return nil
        }

        var start = first
        while start - 1 >= 0 {
            let count = counts[keys[start - 1]] ?? 0
            if count < 2 || count < most - 1 { break }
            if timed[start - 1].timeMs < skipHeadMs || first - start >= 4 { break }
            start -= 1
        }
        return timed[start].timeMs
    }

    /// Pulls `targetMs` to a nearby lyric boundary (with a short lead-in) so jumps don't land mid-word.
    public static func snap(targetMs: Int64, lineStarts: [Int64]) -> Int64 {
        let candidate = lineStarts
            .filter { $0 >= targetMs - 4_000 && $0 <= targetMs + 1_500 }
            .min { lhs, rhs in
                let lhsScore = abs(lhs - targetMs) + (lhs > targetMs ? 1_500 : 0)
                let rhsScore = abs(rhs - targetMs) + (rhs > targetMs ? 1_500 : 0)
                return lhsScore < rhsScore
            }
        if let candidate {
            return max(0, candidate - 250)
        }
        return max(0, targetMs - 1_000)
    }

    /// Fallback jump point when neither replay heatmap nor synced lyrics yields a chorus.
    public static func fallbackMs(durationMs: Int64) -> Int64 {
        if durationMs <= 0 { return fallbackUnknownMs }
        if durationMs < minSongMs { return 0 }
        let proportional = Int64(Double(durationMs) * fallbackShare)
        return min(max(fallbackMinMs, proportional), durationMs - skipTailMs)
    }

    /// Chooses Best Part start from heatmap first, then synced chorus lyrics, else fallback.
    public static func pick(heat: BestPartHeatmap?, lines: [BestPartTimedLine], durationMs: Int64) -> BestPartStart {
        let lineStarts = lines.filter { $0.timeMs >= 0 && !$0.isGap }.map(\.timeMs)
        if let heat, let peak = peakMs(heat: heat, durationMs: durationMs) {
            return BestPartStart(startMs: snap(targetMs: peak, lineStarts: lineStarts), source: .heatmap)
        }
        if let chorus = chorusMs(lines: lines, durationMs: durationMs) {
            return BestPartStart(startMs: snap(targetMs: chorus, lineStarts: lineStarts), source: .lyrics)
        }
        return BestPartStart(startMs: fallbackMs(durationMs: durationMs), source: .fallback)
    }

    private static func smoothedCurve(_ values: [Float], halfWindow: Int) -> [Float] {
        let count = values.count
        return (0..<count).map { index in
            let lo = max(0, index - halfWindow)
            let hi = min(count - 1, index + halfWindow)
            var sum: Float = 0
            for cursor in lo...hi { sum += values[cursor] }
            return sum / Float(hi - lo + 1)
        }
    }

    private static func medianTrendCurve(_ smooth: [Float], halfWindow: Int) -> [Float] {
        let count = smooth.count
        return (0..<count).map { index in
            // Index 0 reflects initial play clicks, not replays.
            let lo = max(1, index - halfWindow)
            let hi = min(count - 1, index + halfWindow)
            let slice = smooth[lo...hi].sorted()
            return slice[slice.count / 2]
        }
    }

    private static func normalize(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}
