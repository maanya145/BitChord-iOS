import SwiftUI
import WidgetKit

// Lock Screen (accessory) widgets. WidgetKit renders these in its own vibrant or accented mode, so
// they use only primary content, `widgetAccentable()` and `AccessoryWidgetBackground`, not colours.

/// The cover as a small tile; a note glyph when there is none.
private struct LockArt: View {
    var art: WidgetArt?

    var body: some View {
        if let art {
            Image(uiImage: art.cover)
                .resizable()
                .desaturatedForLock()
                .scaledToFill()
                .accessibilityLabel(SharedStrings.widgetArtwork)
        } else {
            Image(systemName: "music.note").accessibilityHidden(true)
        }
    }
}

private extension Image {
    /// Desaturated on iOS 18 so a Tinted or vibrant Lock Screen reads the cover as luminance.
    @ViewBuilder
    func desaturatedForLock() -> some View {
        if #available(iOS 18.0, *) {
            widgetAccentedRenderingMode(.desaturated)
        } else {
            self
        }
    }
}

/// accessoryInline: one line above the clock.
struct LockInlineWidgetView: View {
    var snapshot: NowPlayingSnapshot?

    var body: some View {
        let face = WidgetFace(snapshot)
        Label(face.pillTitle, systemImage: face.hasTrack && face.isPlaying ? "play.fill" : "music.note")
            .widgetURL(SharedConstants.openPlayerURL)
    }
}

/// accessoryCircular: the cover inside a progress ring.
struct LockCircularWidgetView: View {
    var snapshot: NowPlayingSnapshot?
    var art: WidgetArt?

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            LockArt(art: art)
                .frame(width: 30, height: 30)
                .clipShape(Circle())
            WidgetProgressBar(progress: snapshot?.progress ?? .paused(0))
                .progressViewStyle(.circular)
                .accessibilityHidden(true)
        }
        .widgetURL(SharedConstants.openPlayerURL)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WidgetFace(snapshot).pillTitle)
    }
}

/// accessoryRectangular: cover, title, artist and a progress bar.
struct LockRectangularWidgetView: View {
    var snapshot: NowPlayingSnapshot?
    var art: WidgetArt?

    var body: some View {
        let face = WidgetFace(snapshot)
        HStack(spacing: 8) {
            LockArt(art: art)
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(face.title)
                    .font(.headline)
                    .widgetAccentable()
                    .lineLimit(1)
                if face.hasTrack, let artist = face.artist {
                    Text(artist).font(.caption).lineLimit(1)
                }
                WidgetProgressBar(progress: snapshot?.progress ?? .paused(0))
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .widgetURL(SharedConstants.openPlayerURL)
        .accessibilityElement(children: .combine)
    }
}
