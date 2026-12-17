import BitChordCore
import SwiftUI

// Ports the song row of ui/components/Common.kt (SongRow, ExplicitSongTitle) and the swipe-to-
// queue plumbing MainActivity.kt gave every list.

/// One track in a list: artwork (or a track number), title with the explicit badge, artist, and a
/// More button. The More button opens the song actions sheet, a hold opens the same rows as a
/// system context menu; a horizontal swipe queues the track (play next or add to queue, per the
/// setting); the playing track is highlighted.
struct SongRow: View {
    let song: Song
    /// Shown instead of the artwork on album pages (the track number).
    var number: Int?
    /// Replaces the artist line (e.g. "Song • Artist • 3:20" on search results).
    var subtitle: String?
    /// Whether the swipe queues the row. Off on the queue panel itself.
    var swipeToQueue = true
    let onTap: () -> Void

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @State private var swiping = false

    var body: some View {
        let isCurrent = player.currentSong?.isSameTrackAs(song) == true
        // A button, not a tap gesture, so the row highlights under the finger and clears when a
        // scroll or the held menu takes the touch. The More button sits over the row rather than
        // in its label, so it stays a button of its own.
        Button {
            // A swipe's release reaches the button too; it isn't a tap.
            if swiping { swiping = false } else { onTap() }
        } label: {
            row(isCurrent: isCurrent).contentShape(Rectangle())
        }
        .buttonStyle(SwipeableRowButtonStyle(swiping: swiping))
        .overlay(alignment: .trailing) { moreButton.padding(.trailing, AppTheme.gutter) }
        .songContextMenu(song)
        .modifier(SwipeToQueue(enabled: swipeToQueue, playNext: player.settings.swipeToPlayNext, swiping: $swiping) {
            player.queueFromSwipe(song)
        })
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("songRow")
        .accessibilityAction(named: Text(player.settings.swipeToPlayNext ? L10n.playNext : L10n.addToQueue)) {
            player.queueFromSwipe(song)
        }
    }

    private func row(isCurrent: Bool) -> some View {
        HStack(spacing: 12) {
            leading(isCurrent: isCurrent)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: AppTheme.Typeface.title, color: isCurrent ? .accentColor : .primary)
                Text(subtitle ?? song.artist)
                    .font(AppTheme.Typeface.bodySmall)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let duration = song.durationText, !duration.isEmpty, subtitle == nil {
                Text(duration)
                    .font(AppTheme.Typeface.bodySmall.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            // Holds the More button's place; the real one is laid over the row.
            moreButton.hidden().accessibilityHidden(true)
        }
        .padding(.horizontal, AppTheme.gutter)
        .padding(.vertical, 6)
    }

    private var moreButton: some View {
        Button {
            Haptics.shared.play(.tap)
            router.present(.songActions(song))
        } label: {
            Image(systemName: AppSymbol.more)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.more)
    }

    @ViewBuilder
    private func leading(isCurrent: Bool) -> some View {
        if let number {
            ZStack {
                if isCurrent {
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text("\(number)")
                        .font(AppTheme.Typeface.bodySmall.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 28)
        } else {
            ArtworkImage(song: song, pixels: ArtworkSize.row)
                .frame(width: 48, height: 48)
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: AppTheme.artCorner, style: .continuous).fill(.black.opacity(0.35))
                        Image(systemName: "waveform")
                            .foregroundStyle(.white)
                            .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                    }
                }
        }
    }
}

/// A title with YouTube Music's "E" badge when the track is explicit (Common.kt's
/// ExplicitSongTitle).
struct ExplicitSongTitle: View {
    let song: Song
    var font: Font = AppTheme.Typeface.title
    var color: Color = .primary

    var body: some View {
        HStack(spacing: 4) {
            Text(song.title)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
            if song.isExplicit == true {
                Image(systemName: AppSymbol.explicit)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Explicit")
            }
        }
    }
}

/// `SheetRowButtonStyle`'s highlight for a row that also swipes to queue: it drops as soon as the
/// swipe starts, as Apple Music's does. A drag doesn't end a Button's press, so the row says when.
struct SwipeableRowButtonStyle: ButtonStyle {
    let swiping: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed && !swiping ? 0.08 : 0))
    }
}

/// Swipe a row sideways to queue it: the row follows the finger, the queue glyph appears behind it,
/// and letting go past the threshold queues the track (MainActivity's swipe-to-queue). Works in any
/// container, not only a List, and ignores mostly vertical drags so scrolling is untouched.
struct SwipeToQueue: ViewModifier {
    let enabled: Bool
    let playNext: Bool
    /// True from the moment a sideways drag starts until just after it ends. A drag doesn't cancel a
    /// Button, so a row whose tap is one skips the tap while this is set.
    var swiping: Binding<Bool> = .constant(false)
    let action: () -> Void

    static let threshold: CGFloat = 80
    @State private var offset: CGFloat = 0
    @State private var armed = false

    func body(content: Content) -> some View {
        if enabled {
            content
                .offset(x: offset)
                .background(alignment: .leading) {
                    if offset > 4 {
                        Image(systemName: playNext ? AppSymbol.playNext : AppSymbol.addToQueue)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(armed ? Color.accentColor : .secondary)
                            .padding(.leading, AppTheme.gutter)
                            .scaleEffect(armed ? 1.15 : 1)
                    }
                }
                .modifier(SidewaysDrag(onMove: move, onEnd: end))
        } else {
            content
        }
    }

    private func move(_ dx: CGFloat) {
        if !swiping.wrappedValue { swiping.wrappedValue = true }
        offset = max(0, min(dx, Self.threshold * 1.4))
        let nowArmed = dx >= Self.threshold
        if nowArmed != armed {
            armed = nowArmed
            if nowArmed { Haptics.shared.play(.tick) }
        }
    }

    private func end(_ completed: Bool) {
        if armed && completed {
            Haptics.shared.play(.select)
            action()
        }
        armed = false
        withAnimation(.spring(duration: 0.3)) { offset = 0 }
        // After the release has reached the Button and been skipped.
        DispatchQueue.main.async { swiping.wrappedValue = false }
    }
}

/// A drag to the right over a row inside a scroll view. A SwiftUI drag gesture here stopped a fast
/// flick up the list from scrolling it (seen on iOS 27), so from iOS 18, where a UIKit recognizer
/// can sit on a SwiftUI view, a pan takes the touch only when it starts out sideways and leaves
/// every other drag to the scroll view.
private struct SidewaysDrag: ViewModifier {
    let onMove: (CGFloat) -> Void
    /// False when the system took the touch away.
    let onEnd: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.gesture(SidewaysPan(onMove: onMove, onEnd: onEnd))
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: 18)
                    .onChanged { value in
                        let dx = value.translation.width
                        guard dx > 0, abs(dx) > abs(value.translation.height) * 1.5 else { return }
                        onMove(dx)
                    }
                    .onEnded { _ in onEnd(true) }
            )
        }
    }
}

@available(iOS 18.0, *)
private struct SidewaysPan: UIGestureRecognizerRepresentable {
    let onMove: (CGFloat) -> Void
    let onEnd: (Bool) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return velocity.x > 0 && velocity.x > abs(velocity.y) * 1.5
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: onMove(recognizer.translation(in: recognizer.view).x)
        case .ended: onEnd(true)
        case .cancelled, .failed: onEnd(false)
        default: break
        }
    }
}
