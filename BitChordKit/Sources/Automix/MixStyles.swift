/*
 * Automix's transition styles, as data: each is a set of lanes for the
 * outgoing and the incoming song, a few keyframes over the blend's 0...1
 * progress. One renderer (CrossfadeController) plays any of them, so a new
 * style is a new entry here and not new playback code.
 *
 * Ported from BitChord for Android's MixStyles.kt, so both mix a pair the
 * same way.
 *
 * Copyright (C) 2026 Kushagra Singh
 *
 * This program is free software: you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the Free
 * Software Foundation, either version 3 of the License, or (at your option)
 * any later version.
 */

import Foundation
import AudioDSP

public enum MixStyleID: String, Sendable, Hashable, CaseIterable {
    case seam
    case crossfade
    case softLanding = "soft-landing"
    case filterHandover = "filter-handover"
    case echoOut = "echo-out"
    case bassSwap = "bass-swap"
    case filterSweep = "filter-sweep"
    case earlyHandover = "early-handover"
    case quickSwap = "quick-swap"
    case beatEchoOut = "beat-echo-out"
}

public struct MixStyle: Sendable, Equatable {
    public let id: MixStyleID
    /// What the log calls it.
    public let name: String
    /// Needs both songs on one tempo: the incoming one is stretched onto the outgoing one.
    public var beatMatched = false
    /// Placed on the outgoing song's bars (needs its beat grid at the end), beat-matched or not.
    public var onGrid = false
    /// The blend's longest length in outgoing bars, for a style on the grid.
    public var bars: Int?
    /// The fewest bars it still works in; below it the planner takes a shorter style.
    public var minBars = 0
    /// The blend's length in seconds, for a style off the grid.
    public var seconds: Double?
    /// Where in the blend (0...1) the incoming song starts playing.
    public var inStartsAt = 0.0
    /// Where the bass changes hands (0...1); nil when it doesn't.
    public var bassSwapAt: Double?
    public let out: MixLanes
    public let into: MixLanes

    /// Whether the outgoing side leaves through the echo.
    public var echoes: Bool { out[.echo] != nil }

    public static func == (left: MixStyle, right: MixStyle) -> Bool { left.id == right.id }
}

extension MixStyle {
    private static let kill = -12.0
    private static let softKill = -9.0
    private static let openLow = MixLanes.openLow
    private static let openHigh = MixLanes.openHigh

    private static let equalOut = [MixKey(0, 1), MixKey(1, 0, .cos)]
    private static let equalIn = [MixKey(0, 0), MixKey(1, 1, .sin)]

    /// The bass changes hands over `width` of the blend, centred on `at`.
    private static func bassOut(_ at: Double, _ width: Double, _ depth: Double = kill) -> [MixKey] {
        [MixKey(0, 0), MixKey(at - width / 2, 0), MixKey(at + width / 2, depth)]
    }

    private static func bassIn(_ at: Double, _ width: Double, _ depth: Double = kill) -> [MixKey] {
        [MixKey(0, depth), MixKey(at - width / 2, depth), MixKey(at + width / 2, 0)]
    }

    public static func of(_ id: MixStyleID) -> MixStyle {
        switch id {
        case .seam: seam
        case .crossfade: crossfade
        case .softLanding: softLanding
        case .filterHandover: filterHandover
        case .echoOut: echoOut
        case .bassSwap: bassSwap
        case .filterSweep: filterSweep
        case .earlyHandover: earlyHandover
        case .quickSwap: quickSwap
        case .beatEchoOut: beatEchoOut
        }
    }

    /// A gapless join: the next song starts as this one's sound ends.
    static let seam = MixStyle(
        id: .seam, name: "gapless", seconds: 0.08,
        out: [.gain: [MixKey(0, 1), MixKey(1, 0)]],
        into: [.gain: [MixKey(0, 0), MixKey(1, 1)]]
    )

    static let crossfade = MixStyle(
        id: .crossfade, name: "crossfade", seconds: 8,
        out: .equalPowerOut, into: .equalPowerIn
    )

    /// For quiet, rubato or acoustic songs: this one rings out as it would on its own, the next one
    /// eases in under it and takes its lows only at the end.
    static let softLanding = MixStyle(
        id: .softLanding, name: "soft landing", seconds: 10,
        out: [.gain: [MixKey(0, 1), MixKey(0.6, 0.75), MixKey(1, 0, .cos)]],
        into: [
            .gain: [MixKey(0, 0), MixKey(1, 1, .in)],
            .low: [MixKey(0, -6), MixKey(0.7, -6), MixKey(1, 0)],
        ]
    )

    /// Two tempi that can't be matched: placed on this song's phrase, it drains out through a rising
    /// high-pass while the next opens from a low-pass.
    static let filterHandover = MixStyle(
        id: .filterHandover, name: "filter handover", onGrid: true, bars: 8, minBars: 2, bassSwapAt: 0.5,
        out: [
            .gain: equalOut,
            .highPass: [MixKey(0, openLow), MixKey(1, 1800)],
            .low: bassOut(0.5, 0.125),
        ],
        into: [
            .gain: equalIn,
            .lowPass: [MixKey(0, 350), MixKey(1, openHigh)],
            .low: bassIn(0.5, 0.125),
        ]
    )

    /// This song's last beats go into the echo and it thins and fades away under it; the next song
    /// starts on its own downbeat, at its own tempo, while the echo rings. The two overlap only once
    /// the outgoing one is thin and quieter: held at full level to the middle and then cut, it was
    /// heard as a loud moment and a cliff.
    static let echoOut = MixStyle(
        id: .echoOut, name: "echo out", onGrid: true, bars: 4, minBars: 2, inStartsAt: 0.4,
        out: [
            .echo: [MixKey(0, 0), MixKey(0.25, 0), MixKey(0.45, 0.8), MixKey(0.65, 0)],
            .gain: [MixKey(0, 1), MixKey(0.25, 1), MixKey(0.45, 0.7), MixKey(0.65, 0, .cos)],
            .highPass: [MixKey(0, openLow), MixKey(0.25, openLow), MixKey(0.45, 400, .in)],
        ],
        into: [
            .gain: [MixKey(0, 0), MixKey(0.4, 0), MixKey(0.7, 1, .sin)],
            .low: [MixKey(0, kill), MixKey(0.6, kill), MixKey(0.8, 0)],
        ]
    )

    /// The classic: a long equal-power blend on one tempo, the bass swapped halfway.
    static let bassSwap = MixStyle(
        id: .bassSwap, name: "bass swap", beatMatched: true, onGrid: true, bars: 16, minBars: 8, bassSwapAt: 0.5,
        out: [
            .gain: equalOut,
            .low: bassOut(0.5, 0.0625),
            .high: [MixKey(0, 0), MixKey(1, -8)],
        ],
        into: [
            .gain: equalIn,
            .low: bassIn(0.5, 0.0625),
            .high: [MixKey(0, -8), MixKey(1, 0)],
        ]
    )

    /// On one tempo: the next song comes up through an opening low-pass in the first half, this one
    /// leaves through a rising high-pass in the second.
    static let filterSweep = MixStyle(
        id: .filterSweep, name: "filter sweep", beatMatched: true, onGrid: true, bars: 8, minBars: 8, bassSwapAt: 0.5,
        out: [
            .gain: [MixKey(0, 1), MixKey(0.5, 0.9), MixKey(1, 0, .cos)],
            .highPass: [MixKey(0, openLow), MixKey(0.5, openLow), MixKey(1, 1800, .in)],
            .low: bassOut(0.5, 0.125),
        ],
        into: [
            .gain: [MixKey(0, 0), MixKey(0.5, 0.85, .sin), MixKey(1, 1)],
            .lowPass: [MixKey(0, 400), MixKey(0.6, openHigh, .out)],
            .low: bassIn(0.5, 0.125),
        ]
    )

    /// On one tempo, for an incoming song that starts strong: it takes over in the first third and
    /// this one's tail fades out under it.
    static let earlyHandover = MixStyle(
        id: .earlyHandover, name: "early handover", beatMatched: true, onGrid: true, bars: 8, minBars: 8, bassSwapAt: 0.3,
        out: [
            .gain: [MixKey(0, 1), MixKey(0.3, 0.8), MixKey(1, 0, .cos)],
            .low: bassOut(0.3, 0.125),
            .high: [MixKey(0, 0), MixKey(1, -10)],
        ],
        into: [
            .gain: [MixKey(0, 0), MixKey(0.3, 1, .sin)],
            .low: bassIn(0.3, 0.125),
        ]
    )

    /// On one tempo, short: for little room, or two vocals that mustn't overlap long.
    static let quickSwap = MixStyle(
        id: .quickSwap, name: "quick swap", beatMatched: true, onGrid: true, bars: 4, minBars: 1, bassSwapAt: 0.5,
        out: [
            .gain: equalOut,
            .low: bassOut(0.5, 0.2, softKill),
            .mid: [MixKey(0, 0), MixKey(1, -6)],
        ],
        into: [
            .gain: equalIn,
            .low: bassIn(0.5, 0.2, softKill),
        ]
    )

    /// On one tempo: this song's last beats go into the echo, in time with the next one, which drops
    /// in under the echo with its bass.
    static let beatEchoOut = MixStyle(
        id: .beatEchoOut, name: "echo out on the beat", beatMatched: true, onGrid: true, bars: 4, minBars: 2, bassSwapAt: 0.5,
        out: [
            .echo: [MixKey(0, 0), MixKey(0.3, 0), MixKey(0.5, 0.75), MixKey(0.6, 0)],
            .gain: [MixKey(0, 1), MixKey(0.5, 1), MixKey(0.6, 0, .in)],
            .highPass: [MixKey(0, openLow), MixKey(0.3, openLow), MixKey(0.55, 500, .in)],
        ],
        into: [
            .gain: [MixKey(0, 0), MixKey(0.4, 0.3), MixKey(0.6, 1, .sin)],
            .low: [MixKey(0, kill), MixKey(0.45, kill), MixKey(0.55, 0)],
        ]
    )
}
