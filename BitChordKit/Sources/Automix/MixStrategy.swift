/*
 * Which transition style a pair of songs gets. Strategies are tried in order,
 * and the first whose gates pass picks one of its candidate styles: the
 * heaviest, a tie broken by a hash of the pair, so the same two songs always
 * mix the same way and different pairs vary. A style that doesn't fit the
 * room left is then swapped for a shorter one.
 *
 * Ported from BitChord for Android's MixStrategy.kt.
 *
 * Copyright (C) 2026 Kushagra Singh
 *
 * This program is free software: you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the Free
 * Software Foundation, either version 3 of the License, or (at your option)
 * any later version.
 */

import Foundation

/// What the planner knows about the pair, from both songs' analysis.
public struct PairFacts: Sendable, Equatable {
    /// Both songs are analysed.
    public var haveAnalysis: Bool
    /// The outgoing song has a usable beat grid at its end.
    public var outGrid: Bool
    /// Both grids are usable and the tempi close enough to stretch the incoming song onto the outgoing one.
    public var beatLocked: Bool
    /// Their keys clash on the Camelot wheel (both confidently read).
    public var keysClash: Bool
    /// Both songs are sung where they would overlap.
    public var vocalClash: Bool
    /// Either song has too loose a pulse for a groove mix: rubato, acoustic, ambient.
    public var soft: Bool
    /// The incoming song comes in at full energy.
    public var strongEntry: Bool
    /// Seconds of the outgoing song left from the earliest start to its audible end.
    public var runwaySeconds: Double
    /// Outgoing bars that fit in that room and under the length cap; 0 without a grid.
    public var barsAvailable: Int
    public var outID: String
    public var inID: String
}

public struct MixDecision: Sendable, Equatable {
    /// The style that plays.
    public var style: MixStyle
    /// The style the strategy picked, before any substitution.
    public var selected: MixStyleID
    /// The strategy that picked it, and why.
    public var strategy: String
    public var why: String
    /// "short-runway bass-swap → quick-swap" when the pick was swapped.
    public var substitute: String?
}

public enum MixStrategy {
    /// With less than this left there is no mix, only a gapless join.
    static let minRunwaySeconds = 1.5

    private struct Strategy {
        let name: String
        let why: String
        let candidates: [(id: MixStyleID, weight: Int)]
    }

    private static func strategy(for f: PairFacts) -> Strategy? {
        if f.soft {
            return Strategy(name: "soft", why: "a loose pulse: no beat mix", candidates: [(.softLanding, 1)])
        }
        if f.beatLocked, !f.keysClash, !f.vocalClash {
            return Strategy(
                name: "groove", why: "one tempo, keys and vocals clear",
                candidates: [(.bassSwap, 2), (.filterSweep, 2), (.earlyHandover, f.strongEntry ? 3 : 1)]
            )
        }
        if f.beatLocked {
            return Strategy(
                name: "groove-clash", why: "one tempo, but the keys or the vocals clash: kept short",
                candidates: [(.beatEchoOut, f.vocalClash ? 2 : 1), (.quickSwap, f.vocalClash ? 1 : 2)]
            )
        }
        if f.outGrid {
            return Strategy(
                name: "phrase", why: "tempi too far apart to match: placed on the phrase",
                candidates: f.vocalClash || f.keysClash
                    ? [(.echoOut, 2), (.filterHandover, 1)]
                    : [(.filterHandover, 2), (.echoOut, 1)]
            )
        }
        return nil
    }

    /// djb2 over the UTF-8 bytes of "out:in", as Android and the desktop hash a pair.
    static func pairHash(_ outID: String, _ inID: String) -> UInt32 {
        "\(outID):\(inID)".utf8.reduce(5381) { ($0 << 5) &+ $0 &+ UInt32($1) }
    }

    private static func pick(_ candidates: [(id: MixStyleID, weight: Int)], _ f: PairFacts) -> MixStyleID {
        let usable = candidates.filter {
            let style = MixStyle.of($0.id)
            return !style.onGrid || style.minBars <= f.barsAvailable
        }
        guard let top = usable.map(\.weight).max() else { return candidates[0].id }
        let tied = usable.filter { $0.weight == top }
        return tied[Int(pairHash(f.outID, f.inID)) % tied.count].id
    }

    public static func select(_ f: PairFacts) -> MixDecision {
        if f.runwaySeconds < minRunwaySeconds {
            return MixDecision(
                style: .seam, selected: .seam, strategy: "refused",
                why: String(format: "%.1f s left: gapless", locale: nil, f.runwaySeconds)
            )
        }
        if !f.haveAnalysis {
            return MixDecision(style: .crossfade, selected: .crossfade, strategy: "fallback", why: "not analysed in time")
        }
        guard let strategy = strategy(for: f) else {
            return MixDecision(
                style: .crossfade, selected: .crossfade, strategy: "fallback",
                why: "this song has no beat grid at its end"
            )
        }
        let selected = pick(strategy.candidates, f)
        var style = MixStyle.of(selected)
        var substitute: String?
        if style.onGrid, style.minBars > f.barsAvailable {
            let shorter: MixStyle = style.beatMatched && f.barsAvailable >= MixStyle.quickSwap.minBars ? .quickSwap : .crossfade
            substitute = "short-runway \(selected.rawValue) → \(shorter.id.rawValue)"
            style = shorter
        }
        return MixDecision(style: style, selected: selected, strategy: strategy.name, why: strategy.why, substitute: substitute)
    }
}
