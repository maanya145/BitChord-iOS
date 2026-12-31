// Edits a playlist's running order in place, committing the draft only on Save.

import BitChordCore
import SwiftUI
import Theming

struct PlaylistReorderView: View {
    let page: DetailPage
    let palette: ArtworkPalette
    let bottomInset: CGFloat

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var entries: [Song] = []
    // Original offsets identify occurrences even when two rows have identical song metadata.
    @State private var order: [Int] = []
    @State private var loading = true
    @State private var loadFailed = false
    @State private var saving = false
    @State private var saveFailed = false
    @State private var listener: String?

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var canSave: Bool { !saving && !loading && !order.elementsEqual(entries.indices) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(palette.dividerColor)
            if saveFailed {
                Text(L10n.reorderFailed)
                    .font(.subheadline)
                    .padding(.vertical, 8)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(palette.onBackgroundColor)
        .task(id: page.browseId) { await load() }
        .onChange(of: store.service.listenerKey) { close() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.playlistReorder")
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button(action: close) {
                Image(systemName: AppSymbol.close)
                    .font(.title3.weight(.medium))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(saving)
            .accessibilityLabel(L10n.cancel)
            .accessibilityIdentifier("playlistReorder.cancel")
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.reorderSongs)
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(page.title)
                    .font(.subheadline)
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                saving = true
                saveFailed = false
                Task { await save() }
            } label: {
                Text(L10n.save)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(canSave ? Color.black : palette.onBackgroundVariantColor)
                    .opacity(saving ? 0 : 1)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 44)
                    .background(Color.white.opacity(canSave ? 1 : 0.16), in: Capsule())
                    .overlay {
                        if saving { ProgressView().tint(palette.onBackgroundColor) }
                    }
            }
            .disabled(!canSave)
            .accessibilityIdentifier("playlistReorder.save")
        }
        .buttonStyle(.plain)
        .padding(.leading, 8)
        .padding(.trailing, 20)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            ProgressView().tint(palette.onBackgroundColor)
        } else if loadFailed {
            VStack(spacing: 12) {
                Text(L10n.somethingWentWrong)
                Button(L10n.retry) { Task { await load() } }
                    .buttonStyle(.bordered)
            }
        } else if order.isEmpty {
            MessageState(message: L10n.noTracksHere)
        } else {
            List {
                ForEach(order, id: \.self) { index in
                    ReorderTrackRow(song: entries[index], palette: palette)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 12))
                        .listRowSeparatorTint(palette.dividerColor)
                        .deleteDisabled(true)
                        .moveDisabled(saving || order.count < 2)
                }
                .onMove { offsets, destination in
                    guard !saving else { return }
                    Haptics.shared.play(.select)
                    order.move(fromOffsets: offsets, toOffset: destination)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, bottomInset, for: .scrollContent)
            .environment(\.editMode, .constant(.active))
            .accessibilityIdentifier("playlistReorder.list")
        }
    }

    private func load() async {
        loading = true
        loadFailed = false
        listener = store.service.listenerKey
        defer { loading = false }
        do {
            let songs = try await store.playlistEntries(page.browseId)
            try Task.checkCancellation()
            entries = songs
            order = Array(songs.indices)
        } catch {
            guard !Task.isCancelled else { return }
            DebugLog.w("PlaylistReorder", "Unable to load the original order", error: error)
            loadFailed = true
        }
    }

    private func save() async {
        defer { saving = false }
        do {
            try await store.savePlaylistOrder(page.browseId, listener: listener, entries: entries, order: order)
            settings.setDetailSongSort(.default, for: page.browseId)
            close()
        } catch {
            DebugLog.w("PlaylistReorder", "Unable to save the new order", error: error)
            saveFailed = true
        }
    }

    private func close() {
        guard model.router.detailReorderingBrowseId == page.browseId else { return }
        model.router.detailReorderingBrowseId = nil
    }
}

private struct ReorderTrackRow: View {
    let song: Song
    let palette: ArtworkPalette

    var body: some View {
        HStack(spacing: 12) {
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                .trackThumbnailFrame(isVideo: song.isVideo, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: CollectionsType.title)
                    .foregroundStyle(palette.onBackgroundColor)
                HStack(spacing: 6) {
                    Text(song.artist)
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(palette.onBackgroundVariantColor)
                        .lineLimit(1)
                    if let duration = song.durationText, !duration.isEmpty {
                        Text("· \(duration)")
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(palette.onBackgroundVariantColor)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}
