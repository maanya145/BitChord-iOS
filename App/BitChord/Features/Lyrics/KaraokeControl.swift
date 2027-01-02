// Lyrics microphone and live four-part mixer for the active playback session.
import Automix
import BitChordCore
import SwiftUI

struct KaraokeControl: View {
    let app: AppModel
    @Environment(\.lyricsPanelChrome) private var chrome
    @State private var confirming = false

    var body: some View {
        let active = app.player.karaoke != nil
        Button {
            chrome.onKaraokeInteraction(false)
            if let session = app.player.karaoke {
                session.stop()
            } else if app.settings.pureAudio {
                explain("karaoke_pure")
            } else if app.player.isInParty {
                explain("karaoke_party")
            } else if let reason = app.player.karaokeSafety.startFailure {
                explain(reason)
            } else if app.karaokeModel.isInstalled {
                start()
            } else {
                confirming = true
            }
        } label: {
            Image(systemName: "mic.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? .black : .white.opacity(0.85))
                .frame(width: 34, height: 34)
                .background {
                    if active {
                        Circle().fill(.white)
                    } else {
                        PlayerGlassFill(shape: Circle(), fill: .white.opacity(0.04),
                                        tint: .black.opacity(0.32), fallback: .white.opacity(0.18))
                    }
                }
                .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr(active ? "karaoke_stop" : "karaoke_start"))
        .accessibilityIdentifier("lyrics.karaoke")
        .alert(L10n.tr("karaoke_download"), isPresented: $confirming) {
            Button(L10n.cancel, role: .cancel) {}
            Button(L10n.tr("karaoke_confirm")) { start() }
        } message: {
            Text(L10n.tr("karaoke_explain"))
        }
        .onChange(of: confirming) { _, open in chrome.onKaraokeInteraction(open) }
        .onDisappear { chrome.onKaraokeInteraction(false) }
    }

    private func start() {
        guard app.settings.karaokeFeature else { return }
        if let reason = app.player.karaokeSafety.startFailure { return explain(reason) }
        var mix = KaraokeMix()
        mix.vocals = app.settings.karaokeVocals
        mix.drums = app.settings.karaokeDrums
        mix.bass = app.settings.karaokeBass
        mix.instruments = app.settings.karaokeInstruments
        if !app.startKaraoke(mix: mix) { explain("karaoke_not_on_output") }
    }

    private func explain(_ key: String) {
        app.player.notice = QueueNotice(message: L10n.tr(key), symbol: "mic.slash")
    }
}

struct KaraokeLevels: View {
    let session: KaraokePlayback
    @Environment(AppSettings.self) private var settings
    @Environment(\.lyricsPanelChrome) private var chrome

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        ViewThatFits(in: .vertical) {
            rows.fixedSize(horizontal: false, vertical: true)
            ScrollView { rows }
        }
        .padding(.vertical, 8)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(maxWidth: 246)
        .foregroundStyle(.white)
        .background {
            PlayerGlassFill(shape: shape, fill: .black.opacity(0.28),
                            tint: .black.opacity(0.52), fallback: .black.opacity(0.85))
        }
        .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
        .onDisappear { chrome.onKaraokeInteraction(false) }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            if !session.ready {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(.white)
                    Text(L10n.tr("karaoke_preparing")).font(.caption)
                }
                .padding(.vertical, 6)
            }
            row("vocals", "mic.fill", \.vocals, \.karaokeVocals)
            row("drums", "metronome.fill", \.drums, \.karaokeDrums)
            row("bass", "guitars.fill", \.bass, \.karaokeBass)
            row("other", "pianokeys", \.instruments, \.karaokeInstruments)
        }
    }

    private func row(_ name: String, _ symbol: String, _ part: WritableKeyPath<KaraokeMix, Float>,
                     _ saved: ReferenceWritableKeyPath<AppSettings, Float>) -> some View {
        KaraokeLevel(label: L10n.tr("karaoke_stem_" + name), symbol: symbol,
                     level: Binding(get: { session.mix[keyPath: part] }, set: { value in
                         session.mix[keyPath: part] = value
                         settings[keyPath: saved] = value
                     }), interaction: chrome.onKaraokeInteraction)
    }
}

private struct KaraokeLevel: View {
    let label: String
    let symbol: String
    @Binding var level: Float
    let interaction: (Bool) -> Void
    @State private var previous: Float = 1

    var body: some View {
        HStack(spacing: 4) {
            VStack(spacing: 0) {
                HStack {
                    Text(label).lineLimit(1).minimumScaleFactor(0.75)
                    Spacer()
                    Text(level, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
                .font(.caption.weight(.medium))
                .accessibilityHidden(true)
                Slider(value: $level, in: 0...1, step: 0.01, onEditingChanged: { editing in
                    // Where the drag began, for the button to come back to if it ends at zero.
                    if editing, level > 0 { previous = level }
                    interaction(editing)
                })
                    .tint(.white)
                    .controlSize(.small)
                    .accessibilityLabel(label)
            }
            Button {
                interaction(false)
                if level > 0 {
                    previous = level
                    level = 0
                } else {
                    level = previous
                }
                Haptics.shared.play(.select)
            } label: {
                Image(systemName: level == 0 ? "speaker.slash.fill" : symbol)
                    .font(.system(size: 15))
                    .frame(width: 34, height: 34)
                    .background(.white.opacity(level == 0 ? 0.06 : 0.18), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityValue(Text(level, format: .percent.precision(.fractionLength(0))))
            .accessibilityAddTraits(.isToggle)
        }
    }
}
