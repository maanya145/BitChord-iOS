// Settings sheet for selecting which user playlists stay automatically downloaded offline.

import BitChordCore
import SwiftUI

struct SyncedPlaylistsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    @State private var searchQuery = ""

    private var store: CollectionsStore { CollectionsStore.shared(for: app) }

    var body: some View {
        let playlists = filteredPlaylists
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if !app.accounts.isSignedIn {
                MessageState(message: L10n.librarySignInDescription)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if !store.playlists.isEmpty {
                    searchBar
                }
                ScrollView {
                    VStack(spacing: 0) {
                        if store.playlistsLoading && store.playlists.isEmpty {
                            ProgressView()
                                .frame(maxWidth: .infinity, minHeight: 140)
                        } else if store.playlists.isEmpty {
                            Text(L10n.noPlaylistsYet)
                                .font(CollectionsType.bodySmall)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 20)
                        } else if playlists.isEmpty {
                            Text(L10n.noResults)
                                .font(CollectionsType.bodySmall)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 20)
                        } else {
                            ForEach(playlists) { playlist in
                                playlistRow(playlist)
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await store.loadPlaylistsIfNeeded() }
        .inAppLayoutDirection()
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.syncedPlaylists)
                    .font(.title3.bold())
                Text(L10n.syncedPlaylistsHelp)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.done) { dismiss() }
                .font(.body.weight(.semibold))
        }
        .padding(.horizontal, 22)
        .padding(.top, 22)
        .padding(.bottom, 14)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: AppSymbol.search)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(L10n.search, text: $searchQuery)
                .font(CollectionsType.body)
                .submitLabel(.search)
            if !searchQuery.isEmpty {
                Button { searchQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.clearSearch)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var filteredPlaylists: [UserPlaylist] {
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return store.playlists }
        return store.playlists.filter { $0.title.localizedCaseInsensitiveContains(needle) }
    }

    private func playlistRow(_ playlist: UserPlaylist) -> some View {
        let selected = settings.isPlaylistSynced(playlist.browseId)
        return Button {
            Haptics.shared.play(.tick)
            let enabled = settings.togglePlaylistSynced(playlist.browseId)
            if enabled && !settings.autoSyncPlaylists {
                settings.autoSyncPlaylists = true
            }
        } label: {
            HStack(spacing: 14) {
                ArtworkImage(playlist.thumbnailUrl, pixels: ArtworkSize.row, cornerRadius: 7)
                    .artworkFrame(44, cornerRadius: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(playlist.title)
                        .font(CollectionsType.body)
                        .lineLimit(1)
                    if !playlist.subtitle.isEmpty {
                        Text(playlist.subtitle)
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
    }
}
