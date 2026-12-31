import BitChordCore
import SwiftUI

// #385: what a held item becomes above its system context menu, as in Apple Music: the cover, the
// title, and one or two quieter lines. The menu shows it at its own size, so it is drawn small;
// handing the menu a full-width row instead had the system shrink it to a blank bar on an iPad.

/// What a held item's card says: a song (a Search row, the top result, a song card) or a release.
struct HeldItemCardContent: Equatable {
    /// The raw artwork string the item's row draws, so the card shows the cover the row loaded.
    var artwork: String?
    var title: String
    var isExplicit: Bool
    /// At most two, each cut to one line (two at accessibility text sizes).
    var lines: [String]

    /// Title, artist, then the album when the song has one (``SheetTrackHeader`` plus the album).
    init(song: Song) {
        artwork = song.thumbnailUrl
        title = song.title
        isExplicit = song.isExplicit == true
        lines = [song.artist] + [SongMenuModel.nonEmpty(song.albumName)].compactMap { $0 }
    }

    /// An album or playlist: title, then the subtitle its row shows, or what it is when YouTube sent
    /// none (``BrowseSheetHeader``). Square, as every release with a menu is; an artist has none.
    init(item: BrowseItem) {
        artwork = item.thumbnailUrl
        title = item.title
        isExplicit = false
        let subtitle = item.subtitle.trimmingCharacters(in: .whitespaces)
        lines = [subtitle.isEmpty ? DetailText.label(of: item.type)?.capitalized(with: LanguageBundle.locale) : subtitle]
            .compactMap { $0 }
    }
}

struct HeldItemCard: View {
    /// Fits an iPhone with room either side, near Apple Music's 325 pt for a long title.
    static let maxWidth: CGFloat = 340
    static let cover: CGFloat = 88

    let content: HeldItemCardContent
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The card rung, laid over the row's cover once it has loaded.
    @State private var sharp: UIImage?

    init(_ content: HeldItemCardContent) {
        self.content = content
    }

    var body: some View {
        WidthUpToIdeal(cap: Self.maxWidth) {
            HStack(spacing: 14) {
                // The row's own decode size, so the cover is already in memory and never flashes;
                // 160 px is soft at 88 pt on a 3x screen, so the card rung replaces it when it lands.
                ArtworkImage(content.artwork, pixels: ArtworkSize.row)
                    .overlay {
                        if let sharp {
                            ArtworkImage(image: sharp).transition(.opacity)
                        }
                    }
                    .artworkFrame(Self.cover, cornerRadius: AppTheme.artCorner)
                    .task(id: content.artwork) { await loadSharpCover() }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(content.title)
                            .font(CollectionsType.title)
                            .lineLimit(lineLimit)
                        if content.isExplicit {
                            Image(systemName: AppSymbol.explicit)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(L10n.explicit)
                        }
                    }
                    // By position: a self-titled album repeats the artist's name.
                    ForEach(content.lines.prefix(2).indices, id: \.self) { index in
                        Text(content.lines[index])
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(lineLimit)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .accessibilityElement(children: .combine)
    }

    /// One line each, as Apple Music; at accessibility sizes one line holds a word or two.
    private var lineLimit: Int { typeSize.isAccessibilitySize ? 2 : 1 }

    /// The card rung over the row's cover: at once when it is in memory, else faded in when it
    /// lands. The row's cover stays underneath throughout, so nothing flashes.
    private func loadSharpCover() async {
        let url = Artwork.resized(content.artwork, to: ArtworkSize.card).flatMap(URL.init(string:))
        sharp = url.flatMap { ArtworkImageCache.shared.memoryImage(for: $0, pixels: ArtworkSize.card) }
        guard let url, sharp == nil else { return }
        let fetched = await ArtworkImageCache.shared.image(for: url, pixels: ArtworkSize.card)
        guard !Task.isCancelled, let fetched else { return }
        withAnimation(.easeOut(duration: 0.2)) { sharp = fetched }
    }
}

/// Proposes its content the content's own ideal width, capped: short text gets a narrow card, long
/// text is cut at the cap. A plain `frame(maxWidth:)` cannot do this when the menu proposes no size.
private struct WidthUpToIdeal: Layout {
    let cap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let width = min(content.sizeThatFits(.unspecified).width, cap, proposal.width ?? .infinity)
        return content.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
