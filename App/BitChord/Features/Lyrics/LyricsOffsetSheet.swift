import BitChordCore
import Lyrics
import SwiftUI

/// The lyrics offset's controls, apart from the view so the rules are testable (Android:
/// LyricsOffsetSheet.kt writing `AppSettings.lyricsOffsetMs`). Positive values delay the lyrics:
/// +500 ms moves the highlight later.
///
/// The offset is every song's, or the playing song's alone: a song whose lyrics were timed against
/// another cut needs its own, kept for the provider it was set on (``LyricsSession``).
@MainActor
struct LyricsOffsetControl {
    let settings: AppSettings
    /// The playing song's lyrics; without them only the shared offset can be set.
    var session: LyricsSession?

    /// The offset in force for the lyrics showing now.
    var offsetMs: Int { session?.offsetMs(global: settings.lyricsOffsetMs) ?? settings.lyricsOffsetMs }
    /// Whether the controls set this song's offset rather than every song's.
    var perSong: Bool { session?.songOffsetMs != nil }
    var canSetPerSong: Bool { session?.canHoldSongOffset ?? false }
    var readout: String { LyricsOffset.formatted(offsetMs, locale: LanguageBundle.locale) }
    var canDecrease: Bool { LyricsOffset.canDecrease(offsetMs) }
    var canIncrease: Bool { LyricsOffset.canIncrease(offsetMs) }
    var canReset: Bool { offsetMs != 0 }
    var fraction: Double { Double(LyricsOffset.fraction(forOffset: offsetMs)) }

    func decrease() { set(LyricsOffset.decreased(offsetMs)) }
    func increase() { set(LyricsOffset.increased(offsetMs)) }
    func reset() { set(0) }
    /// The slider snaps to the buttons' 100 ms step.
    func setFraction(_ fraction: Double) {
        let snapped = LyricsOffset.offset(forFraction: Float(fraction))
        if snapped != offsetMs { set(snapped) }
    }

    /// "This song" starts the song's own offset from the one in force now; "All songs" drops it,
    /// so the song follows the shared one again.
    func setPerSong(_ on: Bool) {
        guard on != perSong, let session, canSetPerSong else { return }
        session.setSongOffset(on ? offsetMs : nil)
    }

    private func set(_ ms: Int) {
        if perSong, let session {
            session.setSongOffset(ms)
        } else {
            settings.lyricsOffsetMs = ms
        }
    }
}

/// A player drawer for shifting synced lyrics against the playback clock (ports
/// ui/player/LyricsOffsetSheet.kt): the title and what the number means, whether it is this song's
/// or every song's, the readout, − / slider / +, and Reset under the card.
///
/// Android draws its own frosted drawer with a grab handle and drag-to-dismiss; the system sheet
/// is that control on iOS, so the handle is the sheet's drag indicator. Like every player drawer
/// it is dark whatever the app theme — it rises over the player.
struct LyricsOffsetSheet: View {
    var tintWash: Color? = nil
    @State private var contentHeight: CGFloat = 360
    @Environment(AppSettings.self) private var settings
    @Environment(LyricsSession.self) private var injectedSession: LyricsSession?
    @Environment(AppModel.self) private var app: AppModel?

    /// 19 sp on Android, so it grows with the reader's text size like the rest of the drawer.
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 19

    var body: some View {
        let control = LyricsOffsetControl(settings: settings, session: injectedSession ?? app?.currentLyrics.session)
        // Scrolls only when the text is too large for the drawer, so Reset can't be pushed out of it.
        ScrollView {
            VStack(spacing: 0) {
                Text(L10n.lyricsOffset)
                    .font(.system(size: titleSize, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.lyricsOffsetDescription)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 4)
                    .padding(.top, 3)
                    .padding(.bottom, 14)

                HStack(spacing: 8) {
                    OffsetScopePill(label: L10n.lyricsOffsetThisSong, selected: control.perSong, enabled: control.canSetPerSong) {
                        control.setPerSong(true)
                    }
                    .accessibilityIdentifier("lyricsOffset.thisSong")
                    OffsetScopePill(label: L10n.lyricsOffsetAllSongs, selected: !control.perSong, enabled: true) {
                        control.setPerSong(false)
                    }
                    .accessibilityIdentifier("lyricsOffset.allSongs")
                }
                .padding(.bottom, 10)

                VStack(spacing: 8) {
                    Text(control.readout)
                        .font(.system(.title, design: .default, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .contentTransition(.numericText(value: Double(control.offsetMs)))
                        .animation(.snappy, value: control.offsetMs)
                        .accessibilityIdentifier("lyricsOffset.readout")
                    HStack(spacing: 8) {
                        OffsetStepButton(label: "−", accessibility: L10n.decreaseLyricsOffset, enabled: control.canDecrease) {
                            Haptics.shared.play(.select)
                            control.decrease()
                        }
                        .accessibilityIdentifier("lyricsOffset.decrease")
                        // Android's ThinSlider; the system slider is its iOS counterpart.
                        Slider(value: Binding(get: { control.fraction }, set: { control.setFraction($0) }), in: 0...1)
                            .tint(.white)
                            .accessibilityLabel(L10n.lyricsOffset)
                            .accessibilityValue(control.readout)
                        OffsetStepButton(label: "+", accessibility: L10n.increaseLyricsOffset, enabled: control.canIncrease) {
                            Haptics.shared.play(.select)
                            control.increase()
                        }
                        .accessibilityIdentifier("lyricsOffset.increase")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                Button {
                    Haptics.shared.play(.tap)
                    control.reset()
                } label: {
                    Text(L10n.lyricsOffsetReset)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(control.canReset ? 0.8 : 0.35))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!control.canReset)
                .padding(.top, 12)
                .accessibilityIdentifier("lyricsOffset.reset")
            }
            .padding(.horizontal, 16)
            .padding(.top, 22)
            .padding(.bottom, 20)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: 640)
        .environment(\.colorScheme, .dark)
        .presentationDragIndicator(.visible)
        .presentationDetents([.height(contentHeight)])
        .presentationBackground { PlayerDrawerBackground().overlay(tintWash?.opacity(0.18)) }
        // A container: without this the identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics.offsetSheet")
    }
}

private struct OffsetStepButton: View {
    let label: String
    let accessibility: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.title2.weight(.regular))
                .foregroundStyle(.white.opacity(enabled ? 0.85 : 0.25))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(accessibility)
    }
}

/// Whose offset the controls set: this song's alone, or the one every song shares.
private struct OffsetScopePill: View {
    let label: String
    let selected: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.shared.play(.select)
            action()
        } label: {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(!enabled ? 0.35 : selected ? 1 : 0.6))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(.white.opacity(selected ? 0.10 : 0.05), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The dark frosted ground every player drawer stands on (Android: HazeMaterials.regular over
/// #141414, then #121212 at 90 %; solid #121212 with Reduce dynamic blur).
struct PlayerDrawerBackground: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ZStack {
            if settings.reduceDynamicBlur {
                Color(red: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255)
            } else {
                ScrubbedBlurView(style: .dark, intensity: 0.48)
                Color(red: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255).opacity(0.72)
            }
        }
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
    }
}
