import BitChordCore
import PlaybackQueue
import SwiftUI

/// What the account has been listening to, most recent first (ports ui/screens/HistoryScreen.kt).
///
/// A plain list rather than a page with a header: no single cover stands for a history. Tapping a
/// row plays it with the rest of the history behind it — the list doubles as a queue already
/// approved once. Loaded on every visit; signed out, it says so.
struct HistoryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    var body: some View {
        let store = store
        List {
            switch store.history {
            case .loading:
                ForEach(0..<10, id: \.self) { _ in SongRowSkeleton() }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
            case .error(let message):
                MessageState(message: message, actionLabel: L10n.tryAgain) {
                    Task { await store.loadHistory() }
                }
                .listRowSeparator(.hidden)
            case .success(let songs):
                let current = PlayingMatch.index(in: songs, current: player.currentSong)
                // History is deduplicated by video ID. Keep row identity stable across removals.
                ForEach(Array(songs.enumerated()), id: \.element.videoId) { index, song in
                    CollectionsSongRow(song: song, isCurrent: current == index, swipeToQueue: false) {
                        player.play(songs, startAt: index, source: QueueSource(title: L10n.history, type: .history))
                    } onMore: {
                        model.router.present(.songActions(song))
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets())
                    .prefetchingCovers(after: index, in: songs) { [$0.thumbnailUrl] }
                    .swipeActions(edge: .leading) {
                        Button {
                            player.queueFromSwipe(song)
                        } label: {
                            let next = player.settings.swipeToPlayNext
                            Label(next ? L10n.playNext : L10n.addToQueue,
                                  systemImage: next ? AppSymbol.playNext : AppSymbol.addToQueue)
                        }
                        .tint(.blue)
                    }
                    .swipeActions(edge: .trailing) {
                        if store.canRemoveFromHistory(song) {
                            Button(role: .destructive) {
                                store.removeFromHistory(song)
                            } label: {
                                Label(L10n.removeFromHistory, systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .collectionsListBottomInset()
        .navigationTitle(L10n.history)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.service.listenerKey) { await store.loadHistory() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.history")
    }
}
