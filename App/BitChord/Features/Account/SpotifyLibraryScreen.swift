import BitChordCore
import Canvas
import Integrations
import SwiftUI

/// Connected Spotify account's playlists (ports `SpotifyLibraryScreen.kt`), opened from Account &
/// integrations and from the Library. A playlist opens as an ordinary playlist page.
struct SpotifyLibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    @State private var playlists: [SpotifyLibraryPlaylist] = []
    @State private var errorMessage: String?
    @State private var showingLogin = false
    @State private var showingTokenSetup = false

    var body: some View {
        List {
            Section {
                EmptyView()
            } header: {
                HStack(spacing: 12) {
                    SpotifyTitleMark()
                    Text(L10n.spotify)
                        .font(AppTheme.Typeface.display)
                        .foregroundStyle(Color(.label))
                }
                .textCase(nil)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 14, trailing: 4))
            }

            if !SpotifyAccount.isConnected(settings) {
                disconnectedSection
            } else {
                connectedSections
            }
        }
        .settingsGroupList()
        .contentMargins(.bottom, 24, for: .scrollContent)
        .navigationTitle(L10n.spotify)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: settings.spotifySpdcToken) {
            await loadPlaylists()
        }
        .refreshable {
            await loadPlaylists()
        }
        .sheet(isPresented: $showingLogin) {
            SpotifyLoginSheet()
        }
        .navigationDestination(isPresented: $showingTokenSetup) {
            SpotifyCanvasSetupScreen()
        }
        .accessibilityIdentifier("screen.spotify")
    }

    /// As Android: a failure shows above whatever list is already loaded, so a refresh that fails
    /// (an expired sign-in, a rate limit) says so instead of leaving the old list looking current.
    @ViewBuilder
    private var connectedSections: some View {
        if let errorMessage {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button(L10n.retry) {
                        Task { await loadPlaylists() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 6)
            }
        }
        if playlists.isEmpty {
            if errorMessage == nil {
                // Never empty once loaded: Liked Songs always leads the list.
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(L10n.spotifyLibrarySubtitle)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                }
            }
        } else {
            Section(L10n.spotifyLibrarySubtitle) {
                ForEach(playlists) { playlist in
                    Button {
                        model.router.open(Self.route(for: playlist))
                    } label: {
                        SpotifyPlaylistRow(playlist: playlist)
                    }
                    .buttonStyle(SettingsRowButtonStyle())
                }
            }
        }
    }

    /// The playlist page a row opens (MainActivity's `onOpenPlaylist`): Spotify's id under the
    /// Spotify page prefix, seeded with the row's name, owner (or "Spotify") and cover.
    static func route(for playlist: SpotifyLibraryPlaylist) -> AppRoute {
        let browseId = SpotifyPage.prefix + playlist.id
        let seed = BrowseItem(browseId: browseId, title: playlist.name, subtitle: playlist.owner ?? L10n.spotify,
                              thumbnailUrl: playlist.imageUrl, type: .playlist)
        return .playlist(browseId: browseId, seed: seed)
    }

    @ViewBuilder
    private var disconnectedSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.spotifyConnectSubtitle)
                    .font(.body)
                    .foregroundStyle(.secondary)
                Button {
                    showingLogin = true
                } label: {
                    Text(L10n.spotifySignIn)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("spotify.signIn")

                Button {
                    showingTokenSetup = true
                } label: {
                    Text(L10n.spotifyUseSpdcToken)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("spotify.useToken")
            }
            .controlSize(.large)
            .padding(.vertical, 6)
        }
    }

    @MainActor
    private func loadPlaylists() async {
        guard SpotifyAccount.isConnected(settings) else {
            playlists = []
            errorMessage = nil
            return
        }
        errorMessage = nil
        let library = SpotifyLibrary(auth: SpotifyTokenStoreAdapter(store: model.canvas.spotifyTokens),
                                     session: BitChordHTTP.session)
        do {
            playlists = try await library.playlists()
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// Android's spotify_logo beside the screen's title, in the label colour. A fixed 38 pt, as there,
/// because the title's display face is a fixed size too.
private struct SpotifyTitleMark: View {
    var body: some View {
        Image("SpotifyLogo")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .foregroundStyle(Color(.label))
            .frame(width: 38, height: 38)
            .accessibilityHidden(true)
    }
}

private struct SpotifyPlaylistRow: View {
    let playlist: SpotifyLibraryPlaylist

    var body: some View {
        HStack(spacing: 12) {
            CroppedArtwork(raw: playlist.imageUrl, pixels: ArtworkSize.row, width: 48, cornerRadius: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let owner = playlist.owner, !owner.isEmpty {
                    Text(owner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            SettingsChevron()
        }
        .contentShape(Rectangle())
    }
}

/// The library's tokens come from the store Canvas already keeps, so one cookie mints one token
/// for both.
struct SpotifyTokenStoreAdapter: SpotifyLibraryAuth {
    let store: CanvasSpotifyTokenStore

    func tokens() async -> SpotifyLibraryTokens? {
        guard let bearer = await store.accessToken(respectingDisableSwitch: false), !bearer.isEmpty else { return nil }
        let clientToken = await store.clientToken(respectingDisableSwitch: false)
        return SpotifyLibraryTokens(bearer: bearer, clientToken: clientToken)
    }
}
