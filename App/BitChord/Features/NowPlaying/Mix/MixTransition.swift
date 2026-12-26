import BitChordCore
import Foundation

/// One Automix transition laid out for the mix view: both songs, where the blend sits in each, its
/// beats and the faders it rides (port of Android's `MixTransitionView`).
struct MixTransition: Equatable {
    /// How much of the blend's own length the view shows either side of it.
    static let context = 0.24

    struct Deck: Equatable {
        var song: Song
        /// Nil while the song isn't measured.
        var bpm: Double?
        /// Camelot key ("8A"), nil while it isn't measured.
        var key: String?
        /// Seconds; 0 when unknown.
        var duration: TimeInterval
        /// The stretch of the song the deck shows, in its own seconds: the blend plus ``context`` of
        /// it either side. Can start before 0 or run past the end.
        var from: TimeInterval
        var to: TimeInterval
        /// Still being measured: the deck shows a skeleton and no numbers.
        var isAnalysing: Bool
    }

    var outgoing: Deck
    var incoming: Deck
    /// The blend itself, in each song's own seconds.
    var outStart: TimeInterval
    var outEnd: TimeInterval
    var inStart: TimeInterval
    var inEnd: TimeInterval
    /// The blend's length in the outgoing song's beats; 0 when its tempo isn't known.
    var beats: Int
    /// The outgoing song's beats across the blend, each 0...1.
    var beatMarks: [Double]
    /// Both faders sampled evenly across the blend, each value 0...1.
    var fadeOut: [Double]
    var fadeIn: [Double]
    /// Where in the blend the bass changes decks, 0...1; nil when it doesn't.
    var bassSwapAt: Double?
}

/// A stretch of a song as three bands of loudness, for one deck of the mix view.
struct MixWave: Equatable {
    /// The stretch it covers, in the song's own seconds.
    var from: TimeInterval
    var to: TimeInterval
    /// Evenly spaced peaks across it, all the same length: 0...1, with the odd one up to 1.08.
    var low: [Float]
    var mid: [Float]
    var high: [Float]
}

/// Where a deck's wave stands.
enum MixWaveState: Equatable {
    /// Being measured or read: a skeleton.
    case loading
    case ready(MixWave)
    /// It could not be read: a flat line.
    case unavailable
}
