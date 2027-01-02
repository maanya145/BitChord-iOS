import SwiftUI
import Theming

/// Both waves over each other where the blend overlaps them, the frame and the faders across it, the
/// playhead, and the blend's length under them (Android's `MixDecks`).
struct MixDecks: View {
    var transition: MixTransition?
    var outgoingWave: MixWaveState
    var incomingWave: MixWaveState
    var outgoingColours: MixWaveColours
    var incomingColours: MixWaveColours
    var progress: (() -> Double?)?
    var isPlaying: Bool

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private static let top: CGFloat = 16
    private static let gap: CGFloat = 18
    /// The chip's room, growing with its text.
    @ScaledMetric(relativeTo: .footnote) private var bottom: CGFloat = 34

    var body: some View {
        // A phone on its side has not the height for full decks and both songs.
        let deck: CGFloat = verticalSizeClass == .compact ? 62 : 110
        VStack(spacing: Self.gap) {
            MixDeck(transition: transition, outgoing: true, wave: outgoingWave, colours: outgoingColours)
                .frame(height: deck)
            MixDeck(transition: transition, outgoing: false, wave: incomingWave, colours: incomingColours)
                .frame(height: deck)
        }
        .overlay {
            if let progress { MixPlayhead(progress: progress, moves: isPlaying).padding(.vertical, -6) }
        }
        .padding(.top, Self.top)
        .padding(.bottom, bottom)
        .background { well }
        .overlay(alignment: .bottom) { chip }
        // Time runs left to right whatever the language, as on the seek bar.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.automixOverview)
        .accessibilityValue(transition?.lengthLabel ?? "")
        .accessibilityIdentifier("mixView.decks")
    }

    /// Behind the overlap, from above the top deck to under the chip's middle.
    private var well: some View {
        GeometryReader { proxy in
            let box = MixGeometry(width: proxy.size.width)
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(ThemeColor(argb: 0xFF1E_1E1E).color.opacity(0.85))
                .frame(width: box.right - box.left, height: max(proxy.size.height - 20, 0))
                .offset(x: box.left)
        }
    }

    private var chip: some View {
        Group {
            if let length = transition?.lengthLabel {
                Text(length)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
            } else {
                ShimmerBlock(cornerRadius: 4).frame(width: 44, height: 13)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(ThemeColor(argb: 0xFF2A_2A2A).color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Where the blend sits across a deck: in the middle, with ``MixTransition/context`` of its own
/// length either side.
struct MixGeometry {
    let left: CGFloat
    let right: CGFloat

    init(width: CGFloat) {
        left = width * MixTransition.context / (1 + 2 * MixTransition.context)
        right = width - left
    }

    /// Where `fraction` of the blend is.
    func x(_ fraction: Double) -> CGFloat { left + (right - left) * fraction }
}

/// The moment being heard, through both decks at once.
private struct MixPlayhead: View {
    let progress: () -> Double?
    let moves: Bool

    var body: some View {
        TimelineView(.animation(paused: !moves)) { _ in
            let progress = progress()
            GeometryReader { proxy in
                // Gone at the blend's end, rather than parked there.
                if let progress, progress < 1 {
                    Rectangle()
                        .fill(.white.opacity(0.9))
                        .frame(width: 1.5)
                        .offset(x: MixGeometry(width: proxy.size.width).x(max(progress, 0)) - 0.75)
                }
            }
        }
    }
}

/// One song's wave, the beats and its fader over the blend, and a frame open towards its own side:
/// the outgoing song was already playing, the incoming one plays on.
private struct MixDeck: View {
    let transition: MixTransition?
    let outgoing: Bool
    let wave: MixWaveState
    let colours: MixWaveColours

    var body: some View {
        ZStack {
            beats
            waveform
            frame.stroke(ThemeColor(argb: 0xFF3A_9BDC).color, style: Self.line)
            MixFader(levels: (outgoing ? transition?.fadeOut : transition?.fadeIn) ?? [])
                .stroke(ThemeColor(argb: 0xFFF2_C230).color, style: Self.line)
        }
    }

    private static let line = StrokeStyle(lineWidth: 2.5, lineJoin: .round)

    private var frame: MixFrame { MixFrame(outgoing: outgoing) }

    private var beats: some View {
        Canvas { context, size in
            let box = MixGeometry(width: size.width)
            for (index, mark) in (transition?.beatMarks ?? []).enumerated() where (0...1).contains(mark) {
                let line = CGRect(x: box.x(mark) - 0.5, y: 0, width: 1, height: size.height)
                context.fill(Path(line), with: .color(.white.opacity(index.isMultiple(of: 4) ? 0.14 : 0.06)))
            }
        }
    }

    @ViewBuilder
    private var waveform: some View {
        let deck = outgoing ? transition?.outgoing : transition?.incoming
        if let transition, let deck, case .ready(let wave) = wave, !wave.low.isEmpty, wave.to > wave.from, deck.to > deck.from {
            Canvas { context, size in
                for column in MixWaveColumn.columns(of: wave, transition: transition, outgoing: outgoing, width: size.width) {
                    let layers = [(column.low, colours.low), (column.mid, colours.mid), (column.high, colours.high)]
                    for (peak, colour) in layers {
                        let extent = CGFloat(peak) * size.height / 2 * 0.86
                        guard extent > 0.3 else { continue }
                        let bar = CGRect(x: column.x, y: size.height / 2 - extent, width: column.width + 0.6, height: extent * 2)
                        context.fill(Path(bar), with: .color(colour.opacity(column.opacity)))
                    }
                }
            }
            // The cover's colours arrive a moment later: a new copy, so they fade in over the old.
            .id(colours)
            .transition(.opacity.animation(.easeInOut(duration: 0.9)))
        } else if deck?.isAnalysing ?? true || wave == .loading {
            ShimmerBlock(shape: MixSkeletonWave())
        } else {
            Rectangle().fill(colours.mid.opacity(0.35)).frame(height: 1)
        }
    }
}

/// One slice of a wave as it is drawn.
struct MixWaveColumn: Equatable {
    var x: CGFloat
    var width: CGFloat
    var low: Float
    var mid: Float
    var high: Float
    var opacity: Double

    /// The slices of `wave` that fall in the deck. Dim where the song isn't heard, following its
    /// fader through the blend, and without its lows while the other deck has the bass.
    static func columns(of wave: MixWave, transition: MixTransition, outgoing: Bool, width: CGFloat) -> [MixWaveColumn] {
        let deck = outgoing ? transition.outgoing : transition.incoming
        let fader = outgoing ? transition.fadeOut : transition.fadeIn
        let box = MixGeometry(width: width)
        let count = min(wave.low.count, wave.mid.count, wave.high.count)
        guard count > 0, deck.to > deck.from else { return [] }
        let seconds = (wave.to - wave.from) / Double(count)
        let scale = width / (deck.to - deck.from)
        let column = seconds * scale
        return (0..<count).compactMap { index in
            let x = (wave.from + Double(index) * seconds - deck.from) * scale
            guard x + column >= 0, x <= width else { return nil }
            let middle = x + column / 2
            let inBlend = (box.left...box.right).contains(middle)
            let place = (middle - box.left) / (box.right - box.left)
            let opacity = inBlend ? 0.55 + 0.45 * level(fader, at: place)
                : (outgoing ? middle > box.right : middle < box.left) ? 0.32 : 1
            // The bass belongs to one deck at a time across a swap.
            let hasLows = !inBlend || transition.bassSwapAt.map { outgoing ? place < $0 : place >= $0 } ?? true
            return MixWaveColumn(x: x, width: column, low: hasLows ? wave.low[index] : 0,
                                 mid: wave.mid[index], high: wave.high[index], opacity: opacity)
        }
    }

    /// `curve` at `place` 0...1, straight between its samples.
    private static func level(_ curve: [Double], at place: Double) -> Double {
        guard let last = curve.indices.last else { return 1 }
        let position = min(max(place, 0), 1) * Double(last)
        let index = Int(position)
        let next = min(index + 1, last)
        return curve[index] + (curve[next] - curve[index]) * (position - Double(index))
    }
}

private struct MixFrame: Shape {
    let outgoing: Bool

    func path(in rect: CGRect) -> Path {
        let box = MixGeometry(width: rect.width)
        var path = Path()
        path.move(to: CGPoint(x: box.left, y: outgoing ? 0 : rect.height))
        if !outgoing { path.addLine(to: CGPoint(x: box.left, y: 0)) }
        path.addLine(to: CGPoint(x: box.right, y: 0))
        if outgoing { path.addLine(to: CGPoint(x: box.right, y: rect.height)) }
        return path
    }
}

/// The fader's way through the blend, between the deck's middle line (full) and its floor (silent).
private struct MixFader: Shape {
    let levels: [Double]

    func path(in rect: CGRect) -> Path {
        guard levels.count > 1 else { return Path() }
        let box = MixGeometry(width: rect.width)
        return Path { path in
            path.addLines(levels.enumerated().map { index, level in
                CGPoint(x: box.x(Double(index) / Double(levels.count - 1)), y: rect.height * (1 - level / 2))
            })
        }
    }
}

/// A made-up but steady wave for the skeleton: a flat line reads as silence, this as one coming.
private struct MixSkeletonWave: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            for (index, x) in stride(from: 0, to: rect.width, by: 4).enumerated() {
                let step = Double(index)
                let extent = rect.height / 2 * 0.86 * (0.22 + 0.5 * abs(sin(step * 0.37) * cos(step * 0.113)))
                path.addRoundedRect(in: CGRect(x: x, y: rect.midY - extent, width: 2, height: extent * 2),
                                    cornerSize: CGSize(width: 1, height: 1))
            }
        }
    }
}
