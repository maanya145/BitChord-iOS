// Share sheet rendering a Replay year story card at full 9:16 resolution with Save and Share actions.

import BitChordCore
import OSLog
import Replay
import SwiftUI
import Theming
import UIKit

private let replayYearShareLog = Logger(subsystem: "com.music.bitchord", category: "ReplayYearShareSheet")

struct ReplayYearShareSheet: View {
    let year: ReplayYearModel
    let slide: ReplayYearSlide

    @State private var rendered: UIImage?
    @State private var saved = false
    @State private var saveFailed = false
    @State private var saving = false
    @State private var failed = false

    private var canSave: Bool { rendered != nil && !saved && !saving }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.shareMyReplay)
                .font(.title.weight(.heavy))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 4)
            Text(L10n.replayShareCardDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
                if let rendered {
                    Image(uiImage: rendered)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else if failed {
                    Image(systemName: AppSymbol.error)
                        .font(.title2)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .aspectRatio(9.0 / 16.0, contentMode: .fit)
            .frame(maxWidth: 180)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .frame(maxWidth: .infinity)
            .padding(.top, 16)

            HStack(spacing: 12) {
                Button {
                    Task { await save() }
                } label: {
                    actionLabel(
                        title: saved ? L10n.saved : L10n.save,
                        symbol: saved ? "checkmark" : "square.and.arrow.down",
                        accent: false,
                        enabled: canSave
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .frame(maxWidth: .infinity)

                if let rendered {
                    ShareLink(
                        item: Image(uiImage: rendered),
                        preview: SharePreview(L10n.shareYourReplay, image: Image(uiImage: rendered))
                    ) {
                        actionLabel(title: L10n.share, symbol: "square.and.arrow.up", accent: true, enabled: true)
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                } else {
                    Button {} label: {
                        actionLabel(title: L10n.share, symbol: "square.and.arrow.up", accent: true, enabled: false)
                    }
                    .buttonStyle(.plain)
                    .disabled(true)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, 22)
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 20)
        .task { await renderStill() }
        .fittedSheet()
        .alert(L10n.failed, isPresented: $saveFailed) {
            Button(L10n.ok, role: .cancel) {}
        }
    }

    private func actionLabel(title: String, symbol: String, accent: Bool, enabled: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
            Text(title)
                .font(.body.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(accent ? .white : .primary)
        .frame(maxWidth: .infinity, minHeight: 50)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(accent ? AppTheme.accentRed : Color(.secondarySystemFill))
        )
        .opacity(enabled ? 1 : 0.45)
    }

    private func renderStill() async {
        guard rendered == nil else { return }
        let artUrl = (year.clips[slide]?.thumbnailUrl ?? year.summary.songs.first?.song.thumbnailUrl).flatMap(URL.init(string:))
        var palette: MeshPalette = .fallback
        if let artUrl {
            let model = MeshPaletteModel(cache: .shared)
            await model.load(artUrl, artPixels: ArtworkSize.row)
            palette = model.currentPalette(for: artUrl)
        }
        let urls = artworkURLsNeeded()
        var covers: [String: UIImage] = [:]
        await withTaskGroup(of: (String, UIImage?).self) { group in
            for url in urls {
                group.addTask { (url, await ReplayPoster.loadCover(url)) }
            }
            for await (url, image) in group {
                if let image { covers[url] = image }
            }
        }
        let card = ReplayYearCardStill(year: year, slide: slide, palette: palette, preloadedCovers: covers)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3.0
        renderer.isOpaque = true
        if let image = renderer.uiImage {
            rendered = image
        } else {
            failed = true
            replayYearShareLog.error("Failed rendering ReplayYearCardStill for slide \(String(describing: slide), privacy: .public)")
        }
    }

    private func artworkURLsNeeded() -> [String] {
        var urls: [String] = []
        func append(_ url: String?) {
            if let url, !urls.contains(url) { urls.append(url) }
        }
        switch slide {
        case .opener:
            year.summary.songs.compactMap(\.song.thumbnailUrl).prefix(21).forEach(append)
            year.summary.albums.compactMap(\.artworkUrl).prefix(10).forEach(append)
        case .busiestDay:
            append(year.data.busiestDaySong?.thumbnailUrl)
        case .artistReveal, .topArtists:
            year.summary.artists.prefix(5).map(\.artworkUrl).forEach(append)
        case .songReveal, .topSongs:
            year.summary.songs.prefix(5).map(\.song.thumbnailUrl).forEach(append)
        case .albums:
            year.summary.albums.prefix(5).map(\.artworkUrl).forEach(append)
        case .months:
            year.data.monthTops.map(\.song.song.thumbnailUrl).forEach(append)
        case .summary:
            append(year.summary.artists.first?.artworkUrl)
            append(year.summary.songs.first?.song.thumbnailUrl)
        default:
            break
        }
        return urls
    }

    private func save() async {
        guard let rendered, canSave else { return }
        saving = true
        saved = await ReplayPhotos.live(rendered)
        saveFailed = !saved
        saving = false
    }
}
