// Offers the optional Karaoke controls without downloading or starting the model.
import BitChordCore
import SwiftUI

struct KaraokeSetting: View {
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerController.self) private var player
    @State private var confirming = false

    var body: some View {
        let unavailable = player.karaokeSafety.tooSlow
        SettingsToggleRow(
            symbol: "mic.fill", title: L10n.tr("karaoke_setting"),
            subtitle: L10n.tr(unavailable ? "karaoke_setting_unsupported" : "karaoke_setting_subtitle"),
            badge: L10n.beta, enabled: !unavailable,
            isOn: Binding(get: { settings.karaokeFeature && !unavailable }, set: { enabled in
                if enabled {
                    confirming = true
                } else {
                    settings.karaokeFeature = false
                    player.karaoke?.stop()
                }
            })
        )
        .accessibilityIdentifier("settings.karaoke")
        .alert(L10n.tr("karaoke_enable_title"), isPresented: $confirming) {
            Button(L10n.cancel, role: .cancel) {}
            Button(L10n.tr("karaoke_enable")) { settings.karaokeFeature = true }
        } message: {
            Text(L10n.tr("karaoke_enable_warning"))
        }
    }
}
