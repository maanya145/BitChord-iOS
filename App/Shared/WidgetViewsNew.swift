// Style-aware Home Screen widget layouts (Artwork / Liquid Glass / Vinyl / Minimal, plus 4×4 Large) and Lock Screen widgets.

import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Style background helpers

/// Translucent album-tinted smoked glass backdrop used by the Liquid Glass style.
struct GlassBackground: View {
    var art: WidgetArt?

    var body: some View {
        Color.clear
            .overlay {
                if let art {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color(red: art.accentRed, green: art.accentGreen, blue: art.accentBlue).opacity(0.40),
                                Color(red: art.secondaryRed, green: art.secondaryGreen, blue: art.secondaryBlue).opacity(0.30),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(uiImage: art.body)
                            .resizable()
                            .widgetAccentedArt()
                            .scaledToFill()
                            .opacity(0.46)
                    }
                }
            }
            .overlay {
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.11),
                        Color.white.opacity(0.03),
                        Color.black.opacity(art == nil ? 0.22 : 0.30),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

/// Deep OLED obsidian card used by the Minimal style.
struct MinimalBackground: View {
    var body: some View {
        WidgetPalette.minimalSurface
            .accessibilityHidden(true)
    }
}

/// Compact rounded-square cover thumbnail with crisp border used across Glass and Minimal cards.
struct ArtThumbnail: View {
    var art: WidgetArt?
    var size: CGFloat
    var corner: CGFloat? = nil
    var translucentEmpty: Bool = false

    var body: some View {
        let radius = corner ?? max(8, size * 0.18)
        Group {
            if let art {
                Image(uiImage: art.cover)
                    .resizable()
                    .widgetAccentedArt()
                    .scaledToFill()
            } else if translucentEmpty {
                ZStack {
                    Color.white.opacity(0.12)
                    Image(systemName: "music.note")
                        .font(.system(size: max(16, size * 0.32), weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                }
            } else {
                WidgetPlaceholderArt()
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.8)
        }
        .accessibilityLabel(SharedStrings.widgetArtwork)
    }
}

// MARK: - Style background choosers

extension View {
    @ViewBuilder
    func styleBackground(
        _ style: WidgetStyle,
        art: WidgetArt?,
        band: CGFloat,
        canvas: WidgetCanvas,
        platterForLargeVinyl: Bool = false,
        idleWallpaper: UIImage? = nil,
        idleDimOpacity: Double = 0.16
    ) -> some View {
        if let idleWallpaper {
            self.widgetBackground(canvas) {
                TransparentIdleBackdrop(image: idleWallpaper, dimOpacity: idleDimOpacity)
            }
        } else {
            switch style {
            case .artwork:
                self.widgetBackground(canvas) { WidgetCoverBackdrop(art: art, band: band) }
            case .glass:
                self.widgetBackground(canvas, borderOpacity: 0.24, useGlassContainer: true) {
                    GlassBackground(art: art)
                }
            case .vinyl:
                if platterForLargeVinyl {
                    self.widgetBackground(canvas, borderOpacity: 0.10) { VinylPlatterBackground() }
                } else {
                    self.widgetBackground(canvas, borderOpacity: 0.09) { VinylSleeveBackground() }
                }
            case .minimal:
                self.widgetBackground(canvas, borderOpacity: 0.09) { MinimalBackground() }
            }
        }
    }

    @ViewBuilder
    func pillBackground(
        _ style: WidgetStyle,
        art: WidgetArt?,
        trackKey: String = "",
        animateTransitions: Bool = false,
        canvas: WidgetCanvas,
        idleWallpaper: UIImage? = nil,
        idleDimOpacity: Double = 0.16
    ) -> some View {
        if let idleWallpaper {
            self.widgetBackground(canvas) {
                TransparentIdleBackdrop(image: idleWallpaper, dimOpacity: idleDimOpacity)
            }
        } else {
            switch style {
            case .artwork:
                self.widgetBackground(canvas, borderOpacity: 0.10) {
                    WidgetPillBackdrop(art: art, trackKey: trackKey, animateTransitions: animateTransitions)
                }
            case .glass:
                self.widgetBackground(canvas, borderOpacity: 0.24, useGlassContainer: true) {
                    GlassBackground(art: art)
                }
            case .vinyl:
                self.widgetBackground(canvas, borderOpacity: 0.09) { VinylSleeveBackground() }
            case .minimal:
                self.widgetBackground(canvas, borderOpacity: 0.09) { MinimalBackground() }
            }
        }
    }
}

// MARK: - Compact (2×2)

/// A background-free small widget for StandBy. Keep the title and controls readable at a distance.
struct StandByWidgetContent: View {
    let face: WidgetFace
    let art: WidgetArt?
    let style: WidgetStyle

    var body: some View {
        VStack(spacing: 5) {
            if face.hasTrack {
                // Give the cover the space left after the text and transport, including on narrow displays.
                GeometryReader { proxy in
                    cover(size: min(proxy.size.height, proxy.size.width * 0.72))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .accessibilityHidden(true)
            } else {
                Image(systemName: "music.note")
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityHidden(true)
            }

            VStack(spacing: 1) {
                Text(face.title)
                    .font(.system(size: 17, weight: .bold))
                    .lineLimit(face.artist == nil ? 2 : 1)
                if let artist = face.artist {
                    Text(artist)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .minimumScaleFactor(0.82)
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)

            if face.hasTrack {
                if style == .glass {
                    WidgetProgressBar(progress: face.progress)
                }
                HStack(spacing: 0) {
                    WidgetControl(intent: PreviousTrackIntent(), symbol: "backward.fill",
                                  label: SharedStrings.widgetPrevious, opacity: face.opacity(.previous),
                                  isLive: face.hasTrack, glyph: 17, height: 36)
                    WidgetPlayControl(face: face, appearance: playAppearance, glyphSize: 17)
                    WidgetControl(intent: NextTrackIntent(), symbol: "forward.fill",
                                  label: SharedStrings.widgetNext, opacity: face.opacity(.next),
                                  isLive: face.hasTrack, glyph: 17, height: 36)
                }
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func cover(size: CGFloat) -> some View {
        if style == .vinyl, art != nil {
            VinylSleeveAndDiscView(art: art, sleeveSize: size)
        } else {
            ArtThumbnail(art: art, size: size, translucentEmpty: true)
                .overlay(alignment: .bottomTrailing) {
                    if style == .minimal {
                        Image(systemName: "waveform")
                            .font(.system(size: 13, weight: .bold))
                            .padding(4)
                            .background(WidgetPalette.crimson, in: Circle())
                            .offset(x: 5, y: 2)
                    }
                }
        }
    }

    private var playAppearance: WidgetPlayButtonAppearance {
        switch style {
        case .artwork, .vinyl: return .solidWhiteCircle(size: 36)
        case .glass: return .frostedCircle(size: 36)
        case .minimal: return .minimalCapsule(width: 46, height: 36)
        }
    }
}

struct StyledCompactContent: View {
    var face: WidgetFace
    var art: WidgetArt?
    var style: WidgetStyle

    var body: some View {
        switch style {
        case .artwork:
            VStack(alignment: .leading, spacing: 2) {
                Spacer(minLength: 0)
                Text(face.title)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)
                if face.hasTrack, let artist = face.artist {
                    Text(artist)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.white.opacity(0.76))
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .lineLimit(1)
                }
                HStack(spacing: 0) {
                    WidgetControl(intent: PreviousTrackIntent(), symbol: "backward.fill",
                                  label: SharedStrings.widgetPrevious,
                                  opacity: face.opacity(.previous), isLive: face.hasTrack, glyph: 15, height: 34)
                    WidgetControl(intent: TogglePlaybackIntent(), symbol: face.toggleSymbol,
                                  label: face.toggleLabel,
                                  opacity: face.opacity(.togglePlayPause), isLive: face.hasTrack, glyph: 19, height: 34)
                    WidgetControl(intent: NextTrackIntent(), symbol: "forward.fill",
                                  label: SharedStrings.widgetNext,
                                  opacity: face.opacity(.next), isLive: face.hasTrack, glyph: 15, height: 34)
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)

        case .glass:
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    ArtThumbnail(art: art, size: 44, corner: 11, translucentEmpty: true)
                        .shadow(color: .black.opacity(0.32), radius: 5, y: 2)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 2)
                Text(face.title)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if face.hasTrack, let artist = face.artist {
                    Text(artist)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
                }
                WidgetProgressBar(
                    progress: face.hasTrack ? face.progress : 0,
                    tint: .white.opacity(0.92),
                    height: 2.5
                )
                .padding(.top, 4)
                Spacer(minLength: 2)
                HStack {
                    WidgetControl(intent: PreviousTrackIntent(), symbol: "backward.fill",
                                  label: SharedStrings.widgetPrevious,
                                  opacity: face.opacity(.previous), isLive: face.hasTrack, glyph: 13.5, height: 30, fillsWidth: false)
                    Spacer(minLength: 0)
                    WidgetPlayControl(
                        face: face,
                        appearance: .frostedCircle(size: 30),
                        glyphSize: 12.5
                    )
                    Spacer(minLength: 0)
                    WidgetControl(intent: NextTrackIntent(), symbol: "forward.fill",
                                  label: SharedStrings.widgetNext,
                                  opacity: face.opacity(.next), isLive: face.hasTrack, glyph: 13.5, height: 30, fillsWidth: false)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

        case .minimal:
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    ArtThumbnail(art: art, size: 44, corner: 10, translucentEmpty: !face.hasTrack)
                        .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
                    Spacer(minLength: 0)
                    Image(systemName: "waveform")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(WidgetPalette.crimson)
                }
                Spacer(minLength: 2)
                Text(face.title)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if face.hasTrack, let artist = face.artist {
                    Text(artist)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                HStack {
                    WidgetControl(intent: PreviousTrackIntent(), symbol: "backward.fill",
                                  label: SharedStrings.widgetPrevious,
                                  opacity: face.opacity(.previous), isLive: face.hasTrack, glyph: 13.5, height: 30, fillsWidth: false)
                    Spacer(minLength: 0)
                    WidgetPlayControl(
                        face: face,
                        appearance: .minimalCapsule(width: 42, height: 28),
                        glyphSize: 12.5
                    )
                    Spacer(minLength: 0)
                    WidgetControl(intent: NextTrackIntent(), symbol: "forward.fill",
                                  label: SharedStrings.widgetNext,
                                  opacity: face.opacity(.next), isLive: face.hasTrack, glyph: 13.5, height: 30, fillsWidth: false)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

        case .vinyl:
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer(minLength: 0)
                    VinylSleeveAndDiscView(art: art, sleeveSize: 78)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(face.title)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if face.hasTrack, let artist = face.artist {
                            Text(artist)
                                .font(.system(size: 10.5, weight: .regular))
                                .foregroundStyle(.white.opacity(0.64))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    WidgetControl(intent: TogglePlaybackIntent(), symbol: face.toggleSymbol,
                                  label: face.toggleLabel,
                                  opacity: face.opacity(.togglePlayPause), isLive: face.hasTrack, glyph: 15, height: 28, fillsWidth: false)
                    WidgetControl(intent: NextTrackIntent(), symbol: "forward.fill",
                                  label: SharedStrings.widgetNext,
                                  opacity: face.opacity(.next), isLive: face.hasTrack, glyph: 13, height: 28, fillsWidth: false)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Wide (4×2)

struct StyledWideContent: View {
    var face: WidgetFace
    var art: WidgetArt?
    var style: WidgetStyle

    var body: some View {
        switch style {
        case .artwork:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(face.title)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if face.hasTrack, let artist = face.artist {
                            Text(artist)
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(.white.opacity(0.78))
                                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 6)
                    WidgetControl(intent: PreviousTrackIntent(), symbol: "backward.fill",
                                  label: SharedStrings.widgetPrevious,
                                  opacity: face.opacity(.previous), isLive: face.hasTrack, glyph: 16, height: 42, fillsWidth: false)
                    WidgetControl(intent: TogglePlaybackIntent(), symbol: face.toggleSymbol,
                                  label: face.toggleLabel,
                                  opacity: face.opacity(.togglePlayPause), isLive: face.hasTrack, glyph: 21, height: 42, fillsWidth: false)
                    WidgetControl(intent: NextTrackIntent(), symbol: "forward.fill",
                                  label: SharedStrings.widgetNext,
                                  opacity: face.opacity(.next), isLive: face.hasTrack, glyph: 16, height: 42, fillsWidth: false)
                }
                .frame(height: 60)
                .padding(.horizontal, 14)
            }

        case .glass, .minimal:
            let isMinimal = style == .minimal
            HStack(spacing: 14) {
                ArtThumbnail(art: art, size: 114, corner: 16, translucentEmpty: !face.hasTrack)
                    .shadow(color: .black.opacity(0.38), radius: 8, y: 4)

                VStack(alignment: .leading, spacing: 5) {
                    if isMinimal {
                        HStack(spacing: 5) {
                            Image(systemName: "waveform")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(WidgetPalette.crimson)
                            Text("BitChord")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white.opacity(0.60))
                        }
                        if !face.hasTrack {
                            Spacer(minLength: 0)
                        }
                    } else {
                        Spacer(minLength: 0)
                    }

                    Text(face.title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if face.hasTrack, let artist = face.artist {
                        Text(artist)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                    }

                    WidgetProgressBar(
                        progress: face.hasTrack ? face.progress : 0,
                        tint: isMinimal ? WidgetPalette.crimson : .white.opacity(0.92),
                        height: 3
                    )
                    .padding(.top, 2)

                    Spacer(minLength: 0)

                    HStack(spacing: 18) {
                        WidgetControl(intent: PreviousTrackIntent(), symbol: "backward.fill",
                                      label: SharedStrings.widgetPrevious,
                                      opacity: face.opacity(.previous), isLive: face.hasTrack, glyph: 15, height: 34, fillsWidth: false)
                        WidgetPlayControl(
                            face: face,
                            appearance: isMinimal ? .minimalCapsule(width: 44, height: 28) : .frostedCircle(size: 34),
                            glyphSize: 14
                        )
                        WidgetControl(intent: NextTrackIntent(), symbol: "forward.fill",
                                      label: SharedStrings.widgetNext,
                                      opacity: face.opacity(.next), isLive: face.hasTrack, glyph: 15, height: 34, fillsWidth: false)
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .vinyl:
            HStack(spacing: 12) {
                VinylSleeveAndDiscView(art: art, sleeveSize: 96)

                VStack(spacing: 6) {
                    Spacer(minLength: 0)
                    Text(face.title)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.center)
                    if face.hasTrack, let subtitle = face.subtitleWithAlbum {
                        Text(subtitle)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                            .multilineTextAlignment(.center)
                    }
                    WidgetProgressBar(progress: face.hasTrack ? face.progress : 0, tint: .white.opacity(0.88), height: 2.5)
                        .padding(.top, 2)

                    HStack(spacing: 18) {
                        WidgetControl(intent: PreviousTrackIntent(), symbol: "backward.fill",
                                      label: SharedStrings.widgetPrevious,
                                      opacity: face.opacity(.previous), isLive: face.hasTrack, glyph: 15, height: 32, fillsWidth: false)
                        WidgetControl(intent: TogglePlaybackIntent(), symbol: face.toggleSymbol,
                                      label: face.toggleLabel,
                                      opacity: face.opacity(.togglePlayPause), isLive: face.hasTrack, glyph: 20, height: 32, fillsWidth: false)
                        WidgetControl(intent: NextTrackIntent(), symbol: "forward.fill",
                                      label: SharedStrings.widgetNext,
                                      opacity: face.opacity(.next), isLive: face.hasTrack, glyph: 15, height: 32, fillsWidth: false)
                    }
                    .padding(.top, 2)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Pill (4×1)

private struct PillBeaconGlyph: View {
    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let outer = min(rect.width, rect.height) * 0.46
            context.fill(
                Path(ellipseIn: CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2)),
                with: .color(.white.opacity(0.96))
            )
            let ring = outer * 0.60
            context.stroke(
                Path(ellipseIn: CGRect(x: center.x - ring, y: center.y - ring, width: ring * 2, height: ring * 2)),
                with: .color(.black.opacity(0.65)),
                lineWidth: 1.3
            )
            let dot = outer * 0.22
            context.fill(
                Path(ellipseIn: CGRect(x: center.x - dot, y: center.y - dot, width: dot * 2, height: dot * 2)),
                with: .color(.black.opacity(0.75))
            )
        }
        .frame(width: 13.5, height: 13.5)
        .accessibilityHidden(true)
    }
}

private struct PillActionControl<Intent: AppIntent>: View {
    var intent: Intent
    var symbol: String
    var label: String
    var opacity: Double
    var isLive: Bool
    var glyph: CGFloat
    var weight: Font.Weight = .semibold
    var tint: Color = .white
    var highlightPill: Bool = false
    var size: CGSize = CGSize(width: 32, height: 28)
    var inlineAction: (() -> Void)?

    var body: some View {
        let icon = Image(systemName: symbol)
            .font(.system(size: glyph, weight: weight))
            .foregroundStyle(tint)
            .opacity(opacity)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: size.width, height: size.height)
            .background {
                if highlightPill {
                    Capsule()
                        .fill(.white.opacity(0.18))
                        .frame(width: max(26, size.width - 4), height: 24)
                }
            }
            .contentShape(Rectangle())

        if let inlineAction {
            Button(action: inlineAction) { icon }
                .buttonStyle(PillButtonPressStyle())
                .disabled(!isLive)
                .accessibilityLabel(label)
        } else if isLive {
            Button(intent: intent) { icon }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
        } else {
            icon.accessibilityLabel(label)
        }
    }
}

private struct PillButtonPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

struct StyledPillContent: View {
    var face: WidgetFace
    var art: WidgetArt?
    var style: WidgetStyle
    var interaction: PillWidgetInteraction? = nil

    var body: some View {
        let likeTint = (face.hasTrack && face.isLiked) ? WidgetPalette.crimson : .white.opacity(0.96)
        let likeSymbol = (face.hasTrack && face.isLiked) ? "hand.thumbsup.fill" : "hand.thumbsup"

        VStack(alignment: .leading, spacing: 0) {
            // Top bar: broadcast speaker indicator + live device route on left, interactive SharedStrings.widgetMediaOutput capsule on right.
            HStack(spacing: 6) {
                HStack(spacing: 5.5) {
                    PillBeaconGlyph()
                    Text(face.outputLabel)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.96))
                        .shadow(color: .black.opacity(0.40), radius: 2, y: 1)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                mediaOutputBadge(face)
            }

            Spacer(minLength: 2)

            // Crisp sharp white foreground metadata & live pipeline status.
            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text(face.title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 2.5, y: 1)
                        .lineLimit(1)
                    if face.statusKind == .loading && interaction != nil {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white.opacity(0.85))
                    }
                }
                if let sub = statusSubtitle {
                    Text(sub)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(face.statusKind == .failed ? Color(red: 1, green: 0.74, blue: 0.74) : .white.opacity(0.90))
                        .shadow(color: .black.opacity(0.40), radius: 2, y: 1)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 2)

            // Undulating wave seekbar + tabular timestamps.
            VStack(spacing: 1) {
                WidgetWavyProgressBar(
                    progress: face.hasTrack ? face.progress : 0,
                    art: style == .minimal ? nil : art,
                    isLive: face.hasTrack && face.statusKind != .failed,
                    isPlaying: face.hasTrack && face.isPlaying && face.statusKind == .playing,
                    wavePhase: face.elapsedSeconds * 1.15,
                    onSeek: interaction?.onSeek
                )

                HStack {
                    if interaction == nil, let interval = face.timerInterval {
                        Text(
                            timerInterval: interval,
                            pauseTime: nil,
                            countsDown: false,
                            showsHours: interval.upperBound.timeIntervalSince(interval.lowerBound) >= 3_600
                        )
                    } else {
                        Text(face.elapsedText)
                    }
                    Spacer(minLength: 0)
                    Text(face.durationText)
                }
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.84))
            }

            Spacer(minLength: 2)

            // Centered 5-control transport bar.
            HStack {
                PillActionControl(
                    intent: ToggleLikeIntent(),
                    symbol: likeSymbol,
                    label: face.likeLabel,
                    opacity: face.opacity(.like),
                    isLive: face.hasTrack,
                    glyph: 17.5,
                    tint: likeTint,
                    inlineAction: interaction?.onToggleLike
                )
                Spacer(minLength: 0)
                PillActionControl(
                    intent: PreviousTrackIntent(),
                    symbol: "backward.end.fill",
                    label: SharedStrings.widgetPrevious,
                    opacity: face.opacity(.previous),
                    isLive: face.hasTrack,
                    glyph: 16.5,
                    inlineAction: interaction?.onPrevious
                )
                Spacer(minLength: 0)
                PillActionControl(
                    intent: TogglePlaybackIntent(),
                    symbol: face.toggleSymbol,
                    label: face.toggleLabel,
                    opacity: face.opacity(.togglePlayPause),
                    isLive: face.hasTrack,
                    glyph: 22.5,
                    weight: .bold,
                    size: CGSize(width: 38, height: 30),
                    inlineAction: interaction?.onTogglePlayPause
                )
                Spacer(minLength: 0)
                PillActionControl(
                    intent: NextTrackIntent(),
                    symbol: "forward.end.fill",
                    label: SharedStrings.widgetNext,
                    opacity: face.opacity(.next),
                    isLive: face.hasTrack,
                    glyph: 16.5,
                    inlineAction: interaction?.onNext
                )
                Spacer(minLength: 0)
                PillActionControl(
                    intent: ToggleShuffleIntent(),
                    symbol: "shuffle",
                    label: face.shuffleLabel,
                    opacity: face.opacity(.shuffle),
                    isLive: face.hasTrack,
                    glyph: 15.5,
                    highlightPill: face.hasTrack && face.shuffleEnabled,
                    inlineAction: interaction?.onToggleShuffle
                )
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var statusSubtitle: String? {
        switch face.statusKind {
        case .idle: return nil
        case .loading: return face.statusDetail ?? SharedStrings.widgetLoading
        case .failed: return face.statusDetail ?? SharedStrings.widgetPlaybackUnavailable
        case .playing, .paused, .ended: return face.artist
        }
    }

    private func mediaOutputBadge(_ face: WidgetFace) -> some View {
        let label = Text(SharedStrings.widgetMediaOutput)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.96))
            .lineLimit(1)
            .padding(.horizontal, 11)
            .padding(.vertical, 4.5)
            .background(Color.black.opacity(0.28), in: Capsule())

        return Group {
            if let onOpenOutput = interaction?.onOpenOutput {
                Button(action: onOpenOutput) { label }
                    .buttonStyle(PillButtonPressStyle())
            } else {
                Link(destination: SharedConstants.audioOutputURL) { label }
            }
        }
        .accessibilityLabel(SharedStrings.widgetMediaOutputLabel(face.outputLabel))
    }
}

// MARK: - Style initializers

extension CompactWidgetView {
    init(snapshot: NowPlayingSnapshot?, art: WidgetArt?, style: WidgetStyle) {
        self.snapshot = snapshot
        self.art = art
        self.style = style
    }
}

extension WideWidgetView {
    init(snapshot: NowPlayingSnapshot?, art: WidgetArt?, style: WidgetStyle) {
        self.snapshot = snapshot
        self.art = art
        self.style = style
    }
}

extension PillWidgetView {
    init(snapshot: NowPlayingSnapshot?, art: WidgetArt?, style: WidgetStyle) {
        self.snapshot = snapshot
        self.art = art
        self.style = style
    }
}

// MARK: - Large Widget (4×4)

/// 4×4 large home-screen widget tailored specifically for Artwork, Liquid Glass, Vinyl Turntable, and Minimal.
struct LargeWidgetView: View {
    var snapshot: NowPlayingSnapshot?
    var art: WidgetArt?
    var style: WidgetStyle = .artwork
    var canvas: WidgetCanvas = .widgetKit
    var entryDate: Date = .now
    var idleWallpaper: UIImage? = nil
    var idleDimOpacity: Double = 0.16

    static let artworkBand: CGFloat = 114

    var body: some View {
        let face = WidgetFace(snapshot, at: entryDate)
        let likeTint = (face.hasTrack && face.isLiked) ? WidgetPalette.crimson : .white

        Group {
            switch style {
            case .artwork:
                VStack(alignment: .leading, spacing: 6) {
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(face.title)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                            .lineLimit(1)
                        if face.hasTrack, let subtitle = face.subtitleWithAlbum {
                            Text(subtitle)
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundStyle(.white.opacity(0.76))
                                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                                .lineLimit(1)
                        }
                    }
                    WidgetProgressBar(progress: face.hasTrack ? face.progress : 0, tint: .white.opacity(0.92), height: 3)
                        .padding(.top, 2)
                    fiveButtonTransport(face: face, likeTint: likeTint, playAppearance: .solidWhiteCircle(size: 42), playGlyph: 17)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)

            case .glass:
                VStack(spacing: 10) {
                    Spacer(minLength: 2)
                    ArtThumbnail(art: art, size: 138, corner: 20, translucentEmpty: !face.hasTrack)
                        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
                    Spacer(minLength: 2)
                    VStack(spacing: 2) {
                        Text(face.title)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if face.hasTrack, let subtitle = face.subtitleWithAlbum {
                            Text(subtitle)
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundStyle(.white.opacity(0.72))
                                .lineLimit(1)
                        }
                    }
                    .multilineTextAlignment(.center)
                    WidgetProgressBar(progress: face.hasTrack ? face.progress : 0, tint: .white.opacity(0.92), height: 3)
                    fiveButtonTransport(face: face, likeTint: likeTint, playAppearance: .frostedCircle(size: 42), playGlyph: 17)
                }
                .padding(16)

            case .vinyl:
                VStack(spacing: 8) {
                    Spacer(minLength: 0)
                    VinylTurntableDeckView(art: art, diameter: 158)
                    Spacer(minLength: 0)
                    VStack(spacing: 2) {
                        Text(face.title)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if face.hasTrack, let subtitle = face.subtitleWithAlbum {
                            Text(subtitle)
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                        }
                    }
                    .multilineTextAlignment(.center)
                    WidgetProgressBar(progress: face.hasTrack ? face.progress : 0, tint: .white.opacity(0.88), height: 3)
                    fiveButtonTransport(face: face, likeTint: likeTint, playAppearance: .frostedCircle(size: 40), playGlyph: 16)
                }
                .padding(16)

            case .minimal:
                VStack(spacing: 10) {
                    HStack {
                        Image(systemName: "waveform")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(WidgetPalette.crimson)
                        Text("BitChord")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.65))
                        Spacer(minLength: 0)
                    }
                    Spacer(minLength: 0)
                    ArtThumbnail(art: art, size: 132, corner: 18, translucentEmpty: !face.hasTrack)
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(face.title)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if face.hasTrack, let subtitle = face.subtitleWithAlbum {
                            Text(subtitle)
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundStyle(.white.opacity(0.66))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    WidgetProgressBar(progress: face.hasTrack ? face.progress : 0, tint: WidgetPalette.crimson, height: 3)
                    fiveButtonTransport(face: face, likeTint: likeTint, playAppearance: .minimalCapsule(width: 50, height: 34), playGlyph: 15)
                }
                .padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .styleBackground(
            style,
            art: art,
            band: Self.artworkBand,
            canvas: canvas,
            platterForLargeVinyl: true,
            idleWallpaper: snapshot == nil ? idleWallpaper : nil,
            idleDimOpacity: idleDimOpacity
        )
        .widgetURL(SharedConstants.openPlayerURL)
    }

    private func fiveButtonTransport(
        face: WidgetFace,
        likeTint: Color,
        playAppearance: WidgetPlayButtonAppearance,
        playGlyph: CGFloat
    ) -> some View {
        HStack {
            WidgetControl(
                intent: ToggleLikeIntent(),
                symbol: face.likeSymbol,
                label: face.likeLabel,
                opacity: face.opacity(.like),
                isLive: face.hasTrack,
                glyph: 18,
                height: 44,
                fillsWidth: false,
                tint: likeTint
            )
            Spacer(minLength: 0)
            WidgetControl(
                intent: PreviousTrackIntent(),
                symbol: "backward.fill",
                label: SharedStrings.widgetPrevious,
                opacity: face.opacity(.previous),
                isLive: face.hasTrack,
                glyph: 18,
                height: 44,
                fillsWidth: false
            )
            Spacer(minLength: 0)
            WidgetPlayControl(face: face, appearance: playAppearance, glyphSize: playGlyph)
            Spacer(minLength: 0)
            WidgetControl(
                intent: NextTrackIntent(),
                symbol: "forward.fill",
                label: SharedStrings.widgetNext,
                opacity: face.opacity(.next),
                isLive: face.hasTrack,
                glyph: 18,
                height: 44,
                fillsWidth: false
            )
            Spacer(minLength: 0)
            WidgetControl(
                intent: ToggleShuffleIntent(),
                symbol: "shuffle",
                label: face.shuffleLabel,
                opacity: face.opacity(.shuffle),
                isLive: face.hasTrack,
                glyph: 16,
                height: 44,
                fillsWidth: false,
                pillHighlight: face.hasTrack && face.shuffleEnabled
            )
        }
        .frame(height: 44)
    }
}

// MARK: - Lock Screen Inline

/// Lock Screen inline widget displayed above the clock (`♫ Track · Artist`).
struct LockInlineWidgetView: View {
    var snapshot: NowPlayingSnapshot?
    var lockStyle: LockWidgetStyle = .classic
    var canvas: WidgetCanvas = .widgetKit
    var entryDate: Date = .now

    var body: some View {
        let face = WidgetFace(snapshot, at: entryDate)
        let symbol: String = {
            guard face.hasTrack else { return "music.note" }
            if face.statusKind == .loading { return "ellipsis" }
            switch lockStyle {
            case .vinyl: return "opticaldisc.fill"
            case .waveform: return face.isPlaying ? "waveform" : "pause.fill"
            case .deck: return face.isPlaying ? "pause.circle" : "play.circle"
            case .classic, .minimal: return face.isPlaying ? "music.quarternote.3" : "music.note"
            }
        }()
        let headline: String = {
            guard face.hasTrack else { return SharedStrings.widgetNothingPlayed }
            if let artist = face.artist {
                return "\(face.title) · \(artist)"
            }
            return face.title
        }()

        Group {
            if canvas == .widgetKit {
                Label(headline, systemImage: symbol)
                    .containerBackground(.clear, for: .widget)
            } else {
                HStack(spacing: 5) {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                    Text(headline)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(.white.opacity(0.14), in: Capsule())
            }
        }
        .widgetURL(SharedConstants.openPlayerURL)
        .accessibilityLabel(face.pillTitle)
    }
}

// MARK: - Lock Screen Circular

/// Lock Screen circular widget: 5 distinct complication designs with real artwork & live progress ring.
struct LockCircularWidgetView: View {
    var snapshot: NowPlayingSnapshot?
    var art: WidgetArt?
    var lockStyle: LockWidgetStyle = .classic
    var canvas: WidgetCanvas = .widgetKit
    var entryDate: Date = .now

    var body: some View {
        let face = WidgetFace(snapshot, at: entryDate)
        let glyph = face.hasTrack ? face.toggleSymbol : "music.note"
        let ringProgress = face.hasTrack ? max(0.06, face.progress) : 0

        let badge = ZStack {
            switch lockStyle {
            case .classic:
                if let art {
                    Image(uiImage: art.cover)
                        .resizable()
                        .widgetAccentedArt()
                        .scaledToFill()
                        .frame(width: 46, height: 46)
                        .clipShape(Circle())
                    Circle().fill(.black.opacity(0.22))
                } else {
                    lockCircularSurface
                }
                lockRingTrack(progress: ringProgress, lineWidth: 3.5, padding: 2.5)
                lockCenterGlyphPill(symbol: glyph, glyphSize: 11.5, pillSize: 24)

            case .vinyl:
                VinylRecordDisc(art: art, diameter: 52)
                Circle().fill(.black.opacity(0.18))
                lockRingTrack(progress: ringProgress, lineWidth: 2.8, padding: 2.5)
                lockCenterGlyphPill(symbol: glyph, glyphSize: 11, pillSize: 22)

            case .deck:
                lockCircularSurface
                if let art {
                    ArtThumbnail(art: art, size: 32, corner: 7, translucentEmpty: true)
                        .opacity(0.92)
                }
                lockRingTrack(progress: ringProgress, lineWidth: 3, padding: 2.5)
                lockCenterGlyphPill(symbol: glyph, glyphSize: 11, pillSize: 22)

            case .waveform:
                lockCircularSurface
                Circle()
                    .trim(from: 0, to: 0.76)
                    .stroke(.white.opacity(0.22), style: StrokeStyle(lineWidth: 4.2, lineCap: .round))
                    .rotationEffect(.degrees(133))
                    .padding(3.5)
                if ringProgress > 0 {
                    Circle()
                        .trim(from: 0, to: 0.76 * ringProgress)
                        .stroke(.white.opacity(0.96), style: StrokeStyle(lineWidth: 4.2, lineCap: .round))
                        .rotationEffect(.degrees(133))
                        .padding(3.5)
                        .widgetAccentable()
                }
                Image(systemName: face.hasTrack && face.isPlaying ? "waveform" : glyph)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .widgetAccentable()
                Image(systemName: face.hasTrack ? glyph : "circle.fill")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.88))
                    .offset(y: 19)
                    .widgetAccentable()

            case .minimal:
                lockCircularSurface
                lockRingTrack(progress: ringProgress, lineWidth: 4.0, padding: 2)
                Image(systemName: glyph)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
                    .widgetAccentable()
            }
        }

        Group {
            if face.hasTrack {
                Button(intent: TogglePlaybackIntent()) { badge }
                    .buttonStyle(.plain)
            } else {
                badge
            }
        }
        .lockWidgetContainer(canvas: canvas, circular: true)
        .widgetURL(SharedConstants.openPlayerURL)
        .accessibilityLabel(face.hasTrack ? face.toggleLabel : SharedStrings.widgetNothingPlayed)
    }

    @ViewBuilder
    private var lockCircularSurface: some View {
        if canvas == .inline {
            Circle().fill(Color.white.opacity(0.14))
        } else {
            AccessoryWidgetBackground()
        }
    }

    @ViewBuilder
    private func lockCenterGlyphPill(symbol: String, glyphSize: CGFloat, pillSize: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(.black.opacity(0.62))
                .frame(width: pillSize, height: pillSize)
                .overlay {
                    Circle().strokeBorder(.white.opacity(0.24), lineWidth: 0.7)
                }
            Image(systemName: symbol)
                .font(.system(size: glyphSize, weight: .bold))
                .foregroundStyle(.white)
                .widgetAccentable()
        }
    }

    @ViewBuilder
    private func lockRingTrack(progress: Double, lineWidth: CGFloat, padding inset: CGFloat) -> some View {
        Circle()
            .stroke(.white.opacity(0.22), lineWidth: lineWidth)
            .padding(inset)
        if progress > 0 {
            Circle()
                .trim(from: 0, to: progress)
                .stroke(.white.opacity(0.96), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(inset)
                .widgetAccentable()
        }
    }
}

// MARK: - Lock Screen Rectangular

/// Lock Screen rectangular widget: 5 distinct high-contrast designs with real artwork, live progress & controls.
struct LockRectangularWidgetView: View {
    var snapshot: NowPlayingSnapshot?
    var art: WidgetArt?
    var lockStyle: LockWidgetStyle = .classic
    var canvas: WidgetCanvas = .widgetKit
    var entryDate: Date = .now

    var body: some View {
        let face = WidgetFace(snapshot, at: entryDate)

        Group {
            switch lockStyle {
            case .classic:
                classicLayout(face: face)
            case .vinyl:
                vinylLayout(face: face)
            case .deck:
                deckLayout(face: face)
            case .waveform:
                waveformLayout(face: face)
            case .minimal:
                minimalLayout(face: face)
            }
        }
        .lockWidgetContainer(canvas: canvas, circular: false)
        .widgetURL(SharedConstants.openPlayerURL)
        .accessibilityLabel(face.pillTitle)
    }

    private func classicLayout(face: WidgetFace) -> some View {
        HStack(spacing: 8) {
            LockArtTile(art: art, size: 38, corner: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(face.title)
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.84)
                if face.hasTrack, let artist = face.artist {
                    Text(artist)
                        .font(.system(size: 11, weight: .regular))
                        .opacity(0.80)
                        .lineLimit(1)
                        .allowsTightening(true)
                        .minimumScaleFactor(0.86)
                }
                LockProgressTrack(face: face, height: 3.5, canvas: canvas)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            LockTransportButton(
                intent: TogglePlaybackIntent(),
                symbol: face.toggleSymbol,
                label: face.toggleLabel,
                glyph: 12,
                frame: 24,
                enabled: face.hasTrack,
                opacity: face.opacity(.togglePlayPause)
            )
            .background(.white.opacity(0.14), in: Circle())
        }
    }

    private func vinylLayout(face: WidgetFace) -> some View {
        HStack(spacing: 8) {
            VinylRecordDisc(art: art, diameter: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text(face.title)
                    .font(.system(size: 12.5, weight: .bold))
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.84)
                HStack(spacing: 10) {
                    LockTransportButton(
                        intent: PreviousTrackIntent(),
                        symbol: "backward.fill",
                        label: SharedStrings.widgetPrevious,
                        glyph: 11,
                        frame: 20,
                        enabled: face.hasTrack && face.previousEnabled,
                        opacity: face.opacity(.previous)
                    )
                    LockTransportButton(
                        intent: TogglePlaybackIntent(),
                        symbol: face.toggleSymbol,
                        label: face.toggleLabel,
                        glyph: 12.5,
                        frame: 22,
                        enabled: face.hasTrack,
                        opacity: face.opacity(.togglePlayPause)
                    )
                    LockTransportButton(
                        intent: NextTrackIntent(),
                        symbol: "forward.fill",
                        label: SharedStrings.widgetNext,
                        glyph: 11,
                        frame: 20,
                        enabled: face.hasTrack && face.nextEnabled,
                        opacity: face.opacity(.next)
                    )
                }
                LockProgressTrack(face: face, height: 2.5, canvas: canvas)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func deckLayout(face: WidgetFace) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                LockArtTile(art: art, size: 18, corner: 4)
                Text(face.title)
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
                LockTransportButton(
                    intent: ToggleLikeIntent(),
                    symbol: face.likeSymbol,
                    label: face.likeLabel,
                    glyph: 11,
                    frame: 18,
                    enabled: face.hasTrack,
                    opacity: face.opacity(.like)
                )
            }

            HStack(spacing: 8) {
                LockTransportButton(
                    intent: PreviousTrackIntent(),
                    symbol: "backward.fill",
                    label: SharedStrings.widgetPrevious,
                    glyph: 11,
                    frame: 22,
                    enabled: face.hasTrack && face.previousEnabled,
                    opacity: face.opacity(.previous)
                )
                Button(intent: TogglePlaybackIntent()) {
                    Image(systemName: face.toggleSymbol)
                        .font(.system(size: 11.5, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
                        .background(.white.opacity(0.18), in: Capsule())
                        .widgetAccentable()
                }
                .buttonStyle(.plain)
                .disabled(!face.hasTrack)
                .opacity(face.opacity(.togglePlayPause))

                LockTransportButton(
                    intent: NextTrackIntent(),
                    symbol: "forward.fill",
                    label: SharedStrings.widgetNext,
                    glyph: 11,
                    frame: 22,
                    enabled: face.hasTrack && face.nextEnabled,
                    opacity: face.opacity(.next)
                )
            }

            LockProgressTrack(face: face, height: 2.5, canvas: canvas)
        }
    }

    private func waveformLayout(face: WidgetFace) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                LockArtTile(art: art, size: 18, corner: 4)
                LockSpectrumBars(isPlaying: face.hasTrack && face.isPlaying)
                Text(face.artist ?? face.statusDetail ?? SharedStrings.appName)
                    .font(.system(size: 11, weight: .semibold))
                    .opacity(0.84)
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.86)
                    .frame(maxWidth: .infinity, alignment: .leading)
                lockLiveTimer(face: face)
            }

            HStack(spacing: 6) {
                Text(face.title)
                    .font(.system(size: 12.5, weight: .bold))
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.84)
                    .frame(maxWidth: .infinity, alignment: .leading)
                LockTransportButton(
                    intent: TogglePlaybackIntent(),
                    symbol: face.toggleSymbol,
                    label: face.toggleLabel,
                    glyph: 11,
                    frame: 18,
                    enabled: face.hasTrack,
                    opacity: face.opacity(.togglePlayPause)
                )
            }

            LockProgressTrack(face: face, height: 5.5, canvas: canvas)
        }
    }

    private func minimalLayout(face: WidgetFace) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(face.title)
                    .font(.system(size: 17.5, weight: .bold))
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.80)
                    .frame(maxWidth: .infinity, alignment: .leading)

                LockTransportButton(
                    intent: TogglePlaybackIntent(),
                    symbol: face.toggleSymbol,
                    label: face.toggleLabel,
                    glyph: 16,
                    frame: 22,
                    enabled: face.hasTrack,
                    opacity: face.opacity(.togglePlayPause)
                )
            }

            if face.hasTrack, let artist = face.artist {
                Text(artist)
                    .font(.system(size: 14.5, weight: .medium))
                    .opacity(0.84)
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.84)
            }

            Spacer(minLength: 2)

            LockProgressTrack(face: face, height: 7.5, canvas: canvas)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func lockLiveTimer(face: WidgetFace) -> some View {
        Group {
            if !face.hasTrack {
                Text("0:00")
            } else if canvas == .widgetKit, let interval = face.timerInterval {
                Text(
                    timerInterval: interval,
                    pauseTime: nil,
                    countsDown: false,
                    showsHours: interval.upperBound.timeIntervalSince(interval.lowerBound) >= 3_600
                )
            } else {
                Text(face.elapsedText)
            }
        }
        .font(.system(size: 10.5, weight: .bold, design: .rounded))
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .opacity(face.hasTrack ? 0.94 : 0.60)
    }
}

// MARK: - Lock Screen Helpers

private struct LockArtTile: View {
    var art: WidgetArt?
    var size: CGFloat
    var corner: CGFloat
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        ArtThumbnail(art: art, size: size, corner: corner, translucentEmpty: true)
            .contrast(renderingMode == .vibrant && art != nil ? 1.08 : 1.0)
            .overlay {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(.white.opacity(0.24), lineWidth: 0.7)
            }
    }
}

private struct LockProgressTrack: View {
    var face: WidgetFace
    var height: CGFloat
    var canvas: WidgetCanvas

    var body: some View {
        // Avoid ProgressView(timerInterval:) inside WidgetRenderer scenes due to SwiftUI LinearProgressViewStyle NaN origin crashes.
        WidgetProgressBar(
            progress: face.hasTrack ? face.progress : 0,
            tint: .white.opacity(0.96),
            height: height,
            trackOpacity: 0.28
        )
        .widgetAccentable()
    }
}

private struct LockSpectrumBars: View {
    var isPlaying: Bool

    var body: some View {
        let heights: [CGFloat] = isPlaying ? [6, 11, 8] : [4, 4, 4]
        HStack(spacing: 1.8) {
            ForEach(0..<heights.count, id: \.self) { idx in
                Capsule()
                    .fill(.white.opacity(isPlaying ? 0.95 : 0.45))
                    .frame(width: 2.2, height: heights[idx])
            }
        }
        .frame(height: 12)
        .widgetAccentable()
        .accessibilityHidden(true)
    }
}

private struct LockTransportButton<I: AppIntent>: View {
    var intent: I
    var symbol: String
    var label: String
    var glyph: CGFloat
    var frame: CGFloat
    var enabled: Bool
    var opacity: Double

    var body: some View {
        Button(intent: intent) {
            Image(systemName: symbol)
                .font(.system(size: glyph, weight: .bold))
                .frame(width: frame, height: frame)
                .contentShape(Rectangle())
                .widgetAccentable()
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(opacity)
        .accessibilityLabel(label)
    }
}

private extension View {
    @ViewBuilder
    func lockWidgetContainer(canvas: WidgetCanvas, circular: Bool) -> some View {
        switch canvas {
        case .widgetKit:
            containerBackground(.clear, for: .widget)
        case .inline:
            if circular {
                self.clipShape(Circle())
            } else {
                self
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        Color.white.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(.white.opacity(0.14), lineWidth: 0.8)
                    }
                    .foregroundStyle(.white)
            }
        }
    }
}
