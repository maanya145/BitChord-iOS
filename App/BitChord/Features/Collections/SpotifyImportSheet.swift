import BitChordCore
import InnerTube
import Integrations
import SwiftUI

/// Sheet for importing a public Spotify playlist into YouTube Music, or onto this device when signed
/// out (ports `SpotifyImportAlert.kt`).
/// Given a playlist already read (a Spotify page's tracks), it skips the link and imports that.
struct SpotifyImportSheet: View {
    private let preloaded: SpotifyPlaylistImporter.Playlist?

    init(playlist: SpotifyPlaylistImporter.Playlist? = nil) {
        preloaded = playlist
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    /// Android's IMPORT_LANGUAGES. They go into the search query, so they stay English.
    private static let languages = [
        "Tamil", "Telugu", "Kannada", "Malayalam", "Hindi", "English", "Multilingual", noPreference, manual,
    ]
    private static let noPreference = "No Preference"
    private static let manual = "Manual / Other"

    @State private var link = ""
    @State private var language = SpotifyImportSheet.noPreference
    @State private var typedLanguage = ""
    @State private var privacy = PlaylistPrivacy.private
    @State private var statusMessage: String?
    @State private var failed = false
    @State private var isWorking = false
    /// The songs that weren't found, once the playlist is made; the sheet then lists only these.
    @State private var unmatched: [SpotifyPlaylistImporter.Track]?

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var signedIn: Bool { store.service.isSignedIn }
    private var canImport: Bool {
        !isWorking && (preloaded != nil || !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let unmatched {
                    Section {
                        ForEach(Array(unmatched.enumerated()), id: \.offset) { _, track in
                            Text(track.artist.isEmpty ? track.title : "\(track.title) · \(track.artist)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text(L10n.spotifyImportUnmatched(unmatched.count))
                    }
                } else {
                    if let preloaded {
                        Section {
                            LabeledContent(preloaded.name, value: L10n.songCountPlural(preloaded.tracks.count))
                        }
                    } else {
                        Section {
                            TextField(L10n.spotifyImportHint, text: $link)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .submitLabel(.go)
                                .onSubmit { if canImport { Task { await runImport() } } }
                                .disabled(isWorking)
                        } footer: {
                            Text(signedIn ? L10n.spotifyImportDescription : L10n.spotifyImportDescriptionLocal)
                        }
                    }

                    Section {
                        Picker(L10n.spotifyImportLanguagePreference, selection: $language) {
                            ForEach(Self.languages, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.menu)
                        if language == Self.manual {
                            TextField(L10n.spotifyImportLanguageHint, text: $typedLanguage)
                                .submitLabel(.done)
                        }
                    }
                    .disabled(isWorking)

                    // Signed out it is saved on this device, which has no audience to choose
                    // (SpotifyImportAlert.kt).
                    if signedIn {
                        Section(L10n.whoCanSeeIt) {
                            Picker(L10n.whoCanSeeIt, selection: $privacy) {
                                // Android labels these with the enum's own English words too (Models.kt).
                                ForEach(PlaylistPrivacy.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .disabled(isWorking)
                        }
                    }

                    if let statusMessage {
                        Section {
                            HStack(spacing: 10) {
                                if isWorking { ProgressView() }
                                Text(statusMessage)
                                    .font(.footnote)
                                    .foregroundStyle(failed ? Color.red : Color.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.importSpotify)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if unmatched != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.done) { dismiss() }
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.cancel) { dismiss() }
                            .disabled(isWorking)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.spotifyImportButton) {
                            Task { await runImport() }
                        }
                        .disabled(!canImport)
                    }
                }
            }
            .onChange(of: link) {
                // Editing the link clears a failure, as Android's field does.
                if failed {
                    statusMessage = nil
                    failed = false
                }
            }
        }
        .interactiveDismissDisabled(isWorking)
        .accessibilityIdentifier("sheet.spotifyImport")
    }

    @MainActor
    private func runImport() async {
        isWorking = true
        failed = false
        statusMessage = preloaded.map { L10n.spotifyImportMatching(0, $0.tracks.count) } ?? L10n.spotifyImportFetching
        let repository = model.repository
        let router = model.router
        do {
            let playlist: SpotifyPlaylistImporter.Playlist
            if let preloaded {
                playlist = preloaded
            } else if let playlistId = SpotifyPlaylistImporter.parsePlaylistID(from: link) {
                playlist = try await SpotifyPlaylistImporter.fetchPlaylist(id: playlistId)
            } else {
                throw SpotifyPlaylistImporter.ImportError.invalidLink
            }
            let missed = try await SpotifyImport.run(playlist, language: language == Self.manual ? typedLanguage : language,
                                                     privacy: privacy, store: store, search: { query in
                // As ModuleAdapters' match does: nothing is searched while YouTube is refusing this network.
                try await YouTubeNetworkBlock.shared.waitForCooldown()
                return try await repository.searchSignedOut(query: query, filter: .songs).compactMap(\.song)
            }, progress: { done, total in
                statusMessage = L10n.spotifyImportMatching(done, total)
            }, open: { item in
                router.open(.playlist(browseId: item.browseId, seed: item))
            })
            if missed.isEmpty { dismiss() } else { unmatched = missed }
        } catch {
            statusMessage = SpotifyImport.message(for: error)
            failed = true
        }
        isWorking = false
    }
}
