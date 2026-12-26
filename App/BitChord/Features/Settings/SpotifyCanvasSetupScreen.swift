import BitChordCore
import SwiftUI

// Ports ui/screens/SpotifyCanvasAuthScreen.kt, opened from Settings › Appearance › "Set up Spotify
// Canvas" (under Animated cover art).

/// The sp_dc cookie Spotify Canvas needs, plus the Canvas behaviour switches. Save stores the
/// token and goes back, as Android's does.
struct SpotifyCanvasSetupScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var tokenInput = ""
    @State private var loaded = false
    @State private var cookieBeforeSignIn = ""
    @State private var signingIn = false

    var body: some View {
        @Bindable var settings = settings
        let connected = !settings.spotifySpdcToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        List {
            Section {
                Text(L10n.spotifyCanvasSetupDescription)
                    .font(.body)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 4))
            }
            Section {
                Button {
                    cookieBeforeSignIn = settings.spotifySpdcToken
                    signingIn = true
                } label: {
                    Label(connected ? L10n.connected : L10n.spotifySignIn, systemImage: connected ? "checkmark.circle.fill" : "person.crop.circle.badge.plus")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(red: 0.12, green: 0.84, blue: 0.38))
                        .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("spotifyCanvas.webSignIn")
                if connected {
                    Button(L10n.disconnect, role: .destructive) {
                        tokenInput = ""
                        SpotifyAccount.disconnect(settings)
                        Task { await app.spotifyTokens.reset() }
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("spotifyCanvas.disconnect")
                }
            }
            Section {
                SettingsToggleRow(title: L10n.spotifyCanvasAutoHide, subtitle: L10n.spotifyCanvasAutoHideSubtitle,
                                  enabled: !settings.disableSpotifyCanvas, isOn: $settings.spotifyCanvasAutoHide)
                SettingsToggleRow(title: L10n.prioritizeSpotifyCanvas, subtitle: L10n.prioritizeSpotifyCanvasSubtitle,
                                  enabled: !settings.disableSpotifyCanvas, isOn: $settings.prioritizeSpotifyCanvas)
                SettingsToggleRow(title: L10n.disableSpotifyCanvas, subtitle: L10n.disableSpotifyCanvasSubtitle,
                                  isOn: $settings.disableSpotifyCanvas)
                    .accessibilityIdentifier("spotifyCanvas.disable")
            } footer: {
                Text(L10n.spotifyCanvasSetupSteps)
            }
            Section {
                SecureField(L10n.spdcToken, text: $tokenInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.password)
                    .accessibilityIdentifier("spotifyCanvas.token")
            } header: {
                Text(L10n.spdcToken)
            }
            Section {
                Button {
                    settings.spotifySpdcToken = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task { await app.spotifyTokens.reset() }
                    dismiss()
                } label: {
                    Text(L10n.save)
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.spotifyCanvasSetup)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $signingIn, onDismiss: {
            guard settings.spotifySpdcToken != cookieBeforeSignIn else { return }
            tokenInput = settings.spotifySpdcToken
            Task { await app.spotifyTokens.reset() }
        }) {
            SpotifyLoginSheet()
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            tokenInput = settings.spotifySpdcToken
        }
    }
}
