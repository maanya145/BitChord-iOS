#if DEBUG
import BitChordCore
import SwiftUI

/// Made-up transitions for screenshots, manual checks and tests: `-nowPlayingSheet mix -mixSample
/// planned|live|loading|unreadable` shows the mix view with one.
enum MixSample: String, CaseIterable {
    case planned, live, loading, unreadable

    static var requested: MixSample? {
        UserDefaults.standard.string(forKey: "mixSample").flatMap(MixSample.init(rawValue:))
    }

    @MainActor var card: MixCard {
        switch self {
        case .planned:
            return MixCard(transition: Self.transition(), outgoingWave: .ready(Self.wave(from: 170, seed: 0.31)),
                           incomingWave: .ready(Self.wave(from: 10, seed: 0.47)))
        case .live:
            var card = MixSample.planned.card
            card.progress = { 0.4 }
            return card
        case .loading:
            return MixCard(transition: Self.transition(analysing: true))
        case .unreadable:
            return MixCard(transition: Self.transition(), outgoingWave: .unavailable, incomingWave: .unavailable)
        }
    }

    /// Sixteen seconds at 120 bpm: eight bars, the bass changing decks halfway.
    static func transition(analysing: Bool = false) -> MixTransition {
        let context = 16 * MixTransition.context
        func deck(_ title: String, _ artist: String, bpm: Double, key: String, start: TimeInterval) -> MixTransition.Deck {
            MixTransition.Deck(
                song: Song(videoId: title, title: title, artist: artist), bpm: analysing ? nil : bpm, key: analysing ? nil : key,
                duration: 204, from: start - context, to: start + 16 + context, isAnalysing: analysing
            )
        }
        let steps = (0...32).map { Double($0) / 32 }
        return MixTransition(
            outgoing: deck("First song", "First artist", bpm: 120, key: "8A", start: 180),
            incoming: deck("Second song", "Second artist", bpm: 122, key: "9B", start: 20),
            outStart: 180, outEnd: 196, inStart: 20, inEnd: 36,
            beats: 32, beatMarks: steps.dropLast(),
            fadeOut: steps.map { cos($0 * .pi / 2) }, fadeIn: steps.map { sin($0 * .pi / 2) },
            bassSwapAt: 0.5
        )
    }

    private static func wave(from: TimeInterval, seed: Double) -> MixWave {
        let count = 480
        func band(_ height: Double, _ rate: Double) -> [Float] {
            (0..<count).map { Float(height * (0.45 + 0.55 * abs(sin(Double($0) * seed * rate)))) }
        }
        return MixWave(from: from, to: from + 36, low: band(0.95, 1), mid: band(0.6, 1.7), high: band(0.3, 2.3))
    }
}
#endif
