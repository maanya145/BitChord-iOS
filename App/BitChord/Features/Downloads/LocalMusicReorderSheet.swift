// Lets each music folder save a custom track order by dragging rows.

import BitChordCore
import SwiftUI

struct LocalMusicReorderSheet: View {
    let title: String
    let songs: [Song]
    let symbol: String
    let onReorder: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var rows: [Song] = []

    private var canMove: Bool { rows.count >= 2 }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Color.primary.opacity(0.08))
            content
        }
        .background {
            if colorScheme == .dark {
                PlayerSheetGlassBackdrop(tintWash: nil)
            } else {
                Rectangle().fill(.regularMaterial).ignoresSafeArea()
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            rows = songs
        }
        .onChange(of: songs.map(\.videoId)) { _, newIds in
            if newIds != rows.map(\.videoId) {
                rows = songs
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.localMusicReorder")
        .inAppLayoutDirection()
    }

    private var header: some View {
        let subtitle = rows.count >= 2
            ? "\(L10n.songCountPlural(rows.count)) · \(L10n.dragToReorder)"
            : L10n.songCountPlural(rows.count)

        return HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.85) : Color.primary.opacity(0.8))
                .frame(width: 44, height: 44)
                .liquidGlassSurface(in: RoundedRectangle(cornerRadius: AppTheme.artCorner, style: .continuous), interactive: false)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.bold())
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Haptics.shared.play(.tap)
                dismiss()
            } label: {
                Text(L10n.done)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .liquidGlassSurface(in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("localMusicReorder.done")
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private var content: some View {
        if rows.isEmpty {
            MessageState(message: L10n.noTracksHere)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(rows, id: \.videoId) { song in
                    LocalReorderTrackRow(song: song)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 12))
                        .listRowSeparatorTint(.primary.opacity(0.08))
                        .deleteDisabled(true)
                        .moveDisabled(!canMove)
                }
                .onMove { offsets, destination in
                    guard canMove else { return }
                    Haptics.shared.play(.select)
                    rows.move(fromOffsets: offsets, toOffset: destination)
                    onReorder(rows.map(\.videoId))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, canMove ? .constant(.active) : .constant(.inactive))
            .accessibilityIdentifier("localMusicReorder.list")
        }
    }
}

private struct LocalReorderTrackRow: View {
    let song: Song

    var body: some View {
        HStack(spacing: 12) {
            LocalArtwork(song: song)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: CollectionsType.title)
                HStack(spacing: 6) {
                    Text(song.artist)
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let duration = song.durationText, !duration.isEmpty {
                        Text("· \(duration)")
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}
