// Publishes SCNet windows to a preallocated, nonblocking stereo mixer on each playback deck.
import AudioDSP
import AutomixAnalyzer
import Foundation
import os

public struct KaraokeWindow: Sendable {
    public let start: Double
    let frames: Int
    let shares: [UInt8]
    public var end: Double { start + Double(frames * 1024) / 44_100 }
}

public struct KaraokeMix: Sendable, Equatable {
    public var drums: Float = 1
    public var bass: Float = 1
    public var instruments: Float = 1
    public var vocals: Float = 0.2

    public init() {}

    fileprivate var levels: SIMD4<Float> {
        func clamp(_ value: Float) -> Float { value.isFinite ? min(1, max(0, value)) : 1 }
        return SIMD4(clamp(drums), clamp(bass), clamp(instruments), clamp(vocals))
    }
}

public final class KaraokeMixer: @unchecked Sendable {
    private struct State {
        var item: String?
        var windows: [KaraokeWindow] = []
        var levels = SIMD4<Float>(repeating: 1)
        var delay = 0.0
        var sourceEnd: Double?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    // Created once on the publisher thread and retained until the deck goes away.
    private var mixer: OpaquePointer?
    private let rendering = AtomicWord()
    public var needsRender: Bool { rendering.load() != 0 }
    // Used exclusively by the serialized render callbacks.
    private var playing: String?
    private var expected: Int64?
    private var levels = SIMD4<Float>(repeating: 1)
    private var active = false
    private var sourceEnd: Double?

    public init() {}
    deinit { bc_stem_destroy(mixer) }

    public func publish(item: String?, windows: [KaraokeWindow], mix: KaraokeMix, sourceEnd: Double? = nil) {
        state.withLock {
            if item != nil {
                if mixer == nil { mixer = bc_stem_create() }
                guard mixer != nil else { return }
                rendering.store(1)
            }
            if $0.item != item { $0.delay = 0 }
            $0.sourceEnd = sourceEnd
            $0.item = item
            $0.windows = windows
            $0.levels = mix.levels
        }
    }

    public func targets(_ item: String) -> Bool { state.withLock { $0.item == item } }
    public var latency: Double { state.withLock { $0.delay } }

    public func begin(item: String) {
        playing = item
        reset()
    }

    public func reset() {
        expected = nil
        sourceEnd = nil
        active = false
        _ = state.withLockIfAvailable {
            $0.delay = 0
            if $0.item == nil { rendering.store(0) }
        }
    }

    public func render(_ audio: DSPChannels, rate: Double, position: Int64?, end: Int64?, isEndOfStream: Bool = false) {
        guard let mixer, let playing, audio.frameCount > 0 else { return }
        // With no reliable advance warning, leave the final packet intact.
        if isEndOfStream {
            reset()
            return
        }
        guard audio.channelCount == 2, rate.isFinite, rate > 0, let start = position ?? expected else {
            reset()
            return
        }
        let finish = end.flatMap { $0 > start ? $0 : nil } ?? start + Int64(audio.frameCount)
        let step = Double(finish - start) / Double(audio.frameCount) / rate
        let offset = Double(start) / rate
        let discontinuity = expected.map { abs(start - $0) > 2 } ?? true
        expected = finish

        // On contention keep the same delay and let the dry signal through. Never block
        // the tap, retain an evicted window or free megabytes of shares on this thread.
        let rendered: Void? = state.withLockIfAvailable { control in
            guard control.item == playing else {
                // A normal mic stop can finish the ramp on this deck. Never
                // splice audio from before a seek or a different item.
                if active && !discontinuity {
                    active = process(audio, 0, audio.frameCount, rate, offset, step, nil, enabled: false) > 0
                } else {
                    active = false
                }
                if !active && control.item == nil { rendering.store(0) }
                control.delay = 0
                return
            }
            if !active || discontinuity { bc_stem_reset(self.mixer) }
            active = true
            levels = control.levels
            sourceEnd = control.sourceEnd
            var index = 0
            while index < audio.frameCount {
                let count = min(1024, audio.frameCount - index)
                let time = offset + Double(index) * step
                let centre = time - 1536 * step
                // Overlapping windows switch 250 ms into the newer segment.
                let window = control.windows.last { $0.start + 0.25 <= centre && centre < $0.end }
                    ?? control.windows.first { $0.start <= centre && centre < $0.end }
                // Drain over one hop before the final FFT window. Use source time
                // per output frame so rate changes preserve the full dry ending.
                let enabled = sourceEnd.map { time + Double(count + 4096 + 1024) * step < $0 } ?? true
                control.delay = step * process(audio, index, count, rate, time, step, window, enabled: enabled)
                index += count
            }
        }
        if rendered == nil && active {
            if discontinuity { bc_stem_reset(mixer) }
            let enabled = sourceEnd.map { offset + Double(audio.frameCount + 4096 + 1024) * step < $0 } ?? true
            _ = process(audio, 0, audio.frameCount, rate, offset, step, nil, enabled: enabled)
        }
    }

    private func process(_ audio: DSPChannels, _ index: Int, _ count: Int, _ rate: Double,
                         _ time: Double, _ step: Double, _ window: KaraokeWindow?, enabled: Bool = true) -> Double {
        withUnsafeBytes(of: levels) { raw in
            let gains = raw.bindMemory(to: Float.self).baseAddress
            let left = audio.base(of: 0) + index * audio.stride
            let right = audio.base(of: 1) + index * audio.stride
            if let window {
                return bc_stem_process(mixer, left, right, Int32(audio.stride), Int32(count), rate, time - window.start,
                                       step, window.shares, Int32(window.frames), gains, enabled)
            } else {
                return bc_stem_process(mixer, left, right, Int32(audio.stride), Int32(count), rate, time,
                                       step, nil, 0, gains, enabled)
            }
        }
    }
}
