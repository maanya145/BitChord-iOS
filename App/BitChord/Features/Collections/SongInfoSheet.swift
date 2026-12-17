import BitChordCore
import InnerTube
import SwiftUI

/// The song menu's "Song info" (ports ui/components/SongInfoDialog.kt): album, release date, views,
/// likes, comments and credits, as far as YouTube states them. A field YouTube does not state is
/// left out rather than shown blank; a failed load says so and offers Retry.
struct SongInfoSheet: View {
    let song: Song

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var phase = Phase.loading
    @State private var attempt = 0

    enum Phase: Equatable {
        case loading
        case loaded(SongInfo)
        case failed
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                SheetTrackHeader(song: song)
                SheetDivider()
                switch phase {
                case .loading:
                    ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                case .loaded(let info):
                    details(info)
                case .failed:
                    VStack(spacing: 12) {
                        Text(L10n.songInfoError)
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button(L10n.retry) { attempt += 1 }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("songInfo.retry")
                    }
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .padding(.horizontal, 22)
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDragIndicator(.visible)
        .task(id: attempt) { await load() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.songInfo")
        .inAppLayoutDirection()
    }

    @ViewBuilder
    private func details(_ info: SongInfo) -> some View {
        let locale = LanguageBundle.locale
        if let album = song.albumName ?? info.album {
            row(L10n.songInfoAlbum, album)
        }
        if let date = info.releaseDate {
            // The day is a calendar day, not an instant: read it in UTC so it cannot slip a day.
            row(L10n.songInfoReleaseDate, date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: locale, timeZone: .gmt)))
        }
        if let views = info.views {
            row(L10n.songInfoViews, views.formatted(.number.notation(.compactName).locale(locale)))
        }
        if let likes = info.likes { row(L10n.songInfoLikes, likes) }
        if let comments = info.comments { row(L10n.songInfoComments, comments) }
        ForEach(Array(info.credits.enumerated()), id: \.offset) { _, credit in
            row(credit.role, credit.names)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(CollectionsType.bodySmall)
                .foregroundStyle(.secondary)
            Text(value).font(CollectionsType.body)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        phase = .loading
        do {
            phase = .loaded(try await model.repository.songInfo(videoId: song.videoId))
        } catch {
            // The sheet went away, or Retry started a newer load (cancelled URLSession work arrives
            // as URLError.cancelled, not CancellationError): neither is a failure to show.
            if !Task.isCancelled { phase = .failed }
        }
    }
}
