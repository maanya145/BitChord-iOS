import BitChordCore
import SwiftUI

/// The mix view's content (Android's `MixViewContent`): the outgoing song, both decks, the incoming
/// song. Takes values only; ``MixView`` feeds it.
struct MixCard: View {
    /// Nil until the first plan is in: everything is a skeleton.
    var transition: MixTransition?
    var outgoingWave: MixWaveState = .loading
    var incomingWave: MixWaveState = .loading
    var outgoingColours: MixWaveColours = .standard
    var incomingColours: MixWaveColours = .standard
    /// How far the blend is, read every frame; nil when none is being heard.
    var progress: (() -> Double?)?
    var isPlaying = false

    static let width: CGFloat = 480

    var body: some View {
        VStack(spacing: 12) {
            MixDeckHeader(deck: transition?.outgoing)
                .padding(.horizontal, 14)
            MixDecks(
                transition: transition,
                outgoingWave: outgoingWave, incomingWave: incomingWave,
                outgoingColours: outgoingColours, incomingColours: incomingColours,
                progress: progress, isPlaying: isPlaying
            )
            MixDeckHeader(deck: transition?.incoming)
                .padding(.horizontal, 14)
        }
        .frame(idealWidth: Self.width, maxWidth: Self.width)
    }
}

/// One song beside its deck: cover, title and artist, and what was measured of it.
struct MixDeckHeader: View {
    /// Nil while it isn't known which song it is.
    let deck: MixTransition.Deck?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At the accessibility sizes the numbers would leave the title no room.
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 12) {
                if let deck {
                    ArtworkImage(song: deck.song, pixels: ArtworkSize.row, cornerRadius: 6)
                        .frame(width: 46, height: 46)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(deck.song.title)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(deck.song.artist)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .lineLimit(stacked ? 2 : 1)
                } else {
                    ShimmerBlock(cornerRadius: 6).frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 7) {
                        ShimmerBlock(cornerRadius: 4).frame(width: 150, height: 15)
                        ShimmerBlock(cornerRadius: 4).frame(width: 92, height: 12)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            numbers(alignment: stacked ? .leading : .trailing)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    private func numbers(alignment: HorizontalAlignment) -> some View {
        let analysing = deck?.isAnalysing ?? true
        return VStack(alignment: alignment, spacing: 5) {
            if analysing {
                ShimmerBlock(cornerRadius: 4).frame(width: 48, height: 13)
            } else if let bpm = deck?.bpm, bpm > 0 {
                Text(L10n.mixViewBpm(Int(bpm.rounded())))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
            }
            HStack(spacing: 8) {
                if analysing {
                    ShimmerBlock(cornerRadius: 4).frame(width: 24, height: 15)
                } else if let key = deck?.key, let tint = MixKeyTint.colour(for: key) {
                    Text(key)
                        .font(.caption2.bold())
                        .foregroundStyle(Color(white: 0.08))
                        .fixedSize()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(tint, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                if let duration = deck?.duration, duration > 0 {
                    Text(PlayerTime.format(duration))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
        .lineLimit(1)
    }
}

/// A Camelot key's colour as DJ software tints the wheel: a hue per number, minor keys paler.
enum MixKeyTint {
    /// Degrees, for 1 through 12.
    private static let hues: [Double] = [165, 135, 100, 55, 30, 10, 345, 310, 280, 245, 215, 190]

    /// Nil for anything that isn't a key on the wheel.
    static func colour(for key: String) -> Color? {
        guard let number = Int(key.dropLast()), (1...12).contains(number) else { return nil }
        let hue = hues[number - 1] / 360
        switch key.last {
        case "A": return Color(hue: hue, saturation: 0.32, brightness: 0.93)
        case "B": return Color(hue: hue, saturation: 0.62, brightness: 0.9)
        default: return nil
        }
    }
}

extension MixTransition {
    /// The blend's length for the chip: in bars where the beat is known, otherwise in seconds. Nil
    /// for a gapless join, and until both songs are measured, since the plan can still change.
    var lengthLabel: String? {
        guard !outgoing.isAnalysing, !incoming.isAnalysing else { return nil }
        guard beats > 0 else {
            let seconds = outEnd - outStart
            // A gapless join is drawn wider than it is, and has no length to speak of.
            return seconds < 1 ? nil : L10n.mixViewSeconds(Int(seconds.rounded()))
        }
        let bars = max(Int((Double(beats) / 4).rounded()), 1)
        return bars == 1 ? L10n.mixViewOneBar : L10n.mixViewBars(bars)
    }
}
