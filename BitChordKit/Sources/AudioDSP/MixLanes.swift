/*
 * The lanes an Automix transition is written in, ported from BitChord for
 * Android's MixStyles.kt.
 *
 * Copyright (C) 2026 Kushagra Singh
 *
 * This program is free software: you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the Free
 * Software Foundation, either version 3 of the License, or (at your option)
 * any later version.
 */

import Foundation

/// What a lane drives: the fader (0...1), the three EQ bands (dB), the high-pass and low-pass
/// cutoffs (Hz), the echo send (0...1).
public enum MixLane: String, Sendable, Hashable, CaseIterable {
    case gain, low, mid, high, highPass, lowPass, echo

    /// The lane's value where a style doesn't name it.
    public var rest: Double {
        switch self {
        case .gain: 1
        case .low, .mid, .high, .echo: 0
        case .highPass: MixLanes.openLow
        case .lowPass: MixLanes.openHigh
        }
    }
}

/// How a lane travels from the previous key to this one.
public enum MixEase: Sendable, Hashable {
    case linear, `in`, out, cos, sin

    func shape(_ u: Double) -> Double {
        switch self {
        case .linear: u
        case .in: u * u
        case .out: 1 - (1 - u) * (1 - u)
        case .sin: Foundation.sin(u * .pi / 2)
        case .cos: 1 - Foundation.cos(u * .pi / 2)
        }
    }
}

/// One keyframe: `value` at blend progress `at` (0...1), reached from the key before along `ease`.
public struct MixKey: Sendable, Hashable {
    public var at: Double
    public var value: Double
    public var ease: MixEase

    public init(_ at: Double, _ value: Double, _ ease: MixEase = .linear) {
        self.at = at
        self.value = value
        self.ease = ease
    }
}

/// One side of a transition: what the outgoing (or the incoming) song does over the blend.
public struct MixLanes: Sendable, Hashable, ExpressibleByDictionaryLiteral {
    /// Cutoffs at which a filter does nothing.
    public static let openLow = 20.0
    public static let openHigh = 20_000.0

    /// The equal-power cross, the whole of a plain crossfade.
    public static let equalPowerOut: MixLanes = [.gain: [MixKey(0, 1), MixKey(1, 0, .cos)]]
    public static let equalPowerIn: MixLanes = [.gain: [MixKey(0, 0), MixKey(1, 1, .sin)]]

    private let keys: [MixLane: [MixKey]]

    public init(dictionaryLiteral elements: (MixLane, [MixKey])...) {
        keys = Dictionary(uniqueKeysWithValues: elements)
    }

    public subscript(lane: MixLane) -> [MixKey]? { keys[lane] }

    /// A lane's value at blend progress `x`. Before its first key it holds that key, after its last,
    /// the last. Cutoffs travel in octaves: a sweep even in hertz would sit near the top and then
    /// fall off a cliff.
    public func value(_ lane: MixLane, at x: Double) -> Double {
        guard let keys = keys[lane], let first = keys.first, let last = keys.last else { return lane.rest }
        if x <= first.at { return first.value }
        for (a, b) in zip(keys, keys.dropFirst()) where x <= b.at {
            let span = b.at - a.at
            let u = span > 0 ? b.ease.shape((x - a.at) / span) : 1
            if lane == .highPass || lane == .lowPass { return exp(log(a.value) + (log(b.value) - log(a.value)) * u) }
            return a.value + (b.value - a.value) * u
        }
        return last.value
    }
}
