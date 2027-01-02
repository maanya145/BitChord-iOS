import BitChordCore
import Canvas
import InnerTube
import PlaybackQueue
import SwiftUI
import Theming

private extension AppleArtistArt.Colors {
    /// Keep the artist's hues while adapting text and surface brightness to the app theme.
    func palette(dark: Bool) -> ArtworkPalette {
        let base = ThemeColor(argb: background)
        let seed = ArtworkSeed(dominant: base, vibrant: ThemeColor(argb: accent ?? background),
                               edge: base, topBandLuminance: base.luminance)
        return seed.palette(dark: dark)
    }
}

/// An artist page (ports ui/screens/DetailScreen.kt's artist half, placed the way MainActivity.kt
/// places it).
///
/// The artist's portrait or video with their wordmark or name, subscriber and monthly-listener chips,
/// Subscribe (signed in, where the header offers it), the labelled Play pill and Shuffle; "About the
/// artist"; Top songs — up to twenty, paged sideways four to a column; then each release shelf
/// (Albums, Singles & EPs…) capped at five cards with "Show all" opening the whole shelf as a grid.
struct ArtistScreen: View {
    let browseId: String
    let seed: BrowseItem?

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var opened = false
    @State private var loadedListener: String?
    /// Whether the name has gone under the bar, read only by ``DetailBar``.
    @State private var bar = DetailBarState()
    @State private var activeShelf: HomeShelf?
    @State private var headerArt: HeaderArt?
    @State private var renderedVideo: String?
    @State private var loadedLogo: (url: URL, image: UIImage)?
    @State private var signature: (request: SignatureRequest, ink: SignatureInk)?

    private struct SignatureRequest: Equatable {
        let browseID: String
        let name: String
        let base: URL
    }

    private func signatureRequest(for page: DetailPage) -> SignatureRequest? {
        guard settings.signatureAPIEnabled, !page.songs.isLoading, !page.title.isEmpty,
              let base = ArtistSignatures.baseURL(settings.signatureAPIURL) else { return nil }
        return SignatureRequest(browseID: page.browseId, name: page.title, base: base)
    }

    private func ink(for page: DetailPage) -> SignatureInk? {
        // Wait for the logo decision so a fast signature never jumps from the header into About.
        guard headerArt?.browseId == page.browseId, let signature,
              signature.request == signatureRequest(for: page) else { return nil }
        return signature.ink
    }

    private struct HeaderArt {
        let browseId: String
        let portrait: String?
        let artwork: AppleArtistArt?
    }

    private var artwork: AppleArtistArt? {
        headerArt?.browseId == browseId ? headerArt?.artwork : nil
    }

    private var canvas: CanvasArtwork? { canvasAllowed ? artwork?.canvas : nil }

    private var colors: AppleArtistArt.Colors? {
        if let renderedVideo, renderedVideo == canvas?.url, let videoColors = artwork?.videoColors {
            return videoColors
        }
        return artwork?.portraitColors
    }

    private func playColor(on palette: ArtworkPalette) -> ThemeColor {
        guard let fill = artwork?.keyColor ?? colors?.accent else { return .white }
        let original = ThemeColor(argb: fill)
        // Preserve the editorial color whenever the capsule already stands out against the wash.
        for step in 0...10 {
            let candidate = original.mixed(with: palette.onBackground, fraction: Double(step) / 10)
            if candidate.contrastRatio(over: palette.wash) >= 3 { return candidate }
        }
        return palette.onBackground
    }

    private var canvasAllowed: Bool {
        !settings.disableArtistVideo && !systemReduceMotion && !settings.reduceAnimation &&
            model.network.status.isOnline &&
            CanvasPolicy.isAllowed(animatedCanvas: settings.animatedCanvas,
                                   canvasOverCellular: settings.canvasOverCellular,
                                   network: model.network.status)
    }

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    private var page: DetailPage {
        store.page(browseId) ?? DetailPage(
            browseId: browseId, title: seed?.title ?? "", subtitle: seed?.subtitle ?? "",
            thumbnailUrl: seed?.thumbnailUrl, songs: .loading, type: .artist
        )
    }


    var body: some View {
        let page = page
        // Motion preferences gate the video only. A still header has its own logo and colors.
        let requestID = model.network.status.isOnline && !page.songs.isLoading ? page.browseId : nil
        let signatureID = requestID == nil ? nil : signatureRequest(for: page)
        let editorial = colors?.palette(dark: colorScheme == .dark)
        ArtworkPaletteReader(artwork: editorial == nil ? portrait(for: page) : nil) { fallback in
            let palette = editorial ?? fallback
            GeometryReader { proxy in
                content(page: page, palette: palette, size: proxy.size, topInset: proxy.safeAreaInsets.top)
            }
            // Outside the scroll view, on a view that keeps the safe area: its origin is the bar's
            // bottom edge, where the name hands over (DetailTitleHandOff).
            .coordinateSpace(name: "artist")
            .background(ArtworkWash(palette: palette))
            .navigationDestination(item: $activeShelf) { shelf in
                ArtistShelfGridPage(shelf: shelf, palette: palette, onOpen: open)
                    .navigationTitle(shelf.title)
            }
        }
        .modifier(DetailBar(state: bar, title: page.title))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: requestID) {
            guard let requestID else {
                if headerArt?.browseId != page.browseId { headerArt = nil }
                return
            }
            do {
                let art = await AppleArtistArtRepository.shared.art(for: page)
                try Task.checkCancellation()
                // Keep the original portrait visible until its replacement has actually decoded.
                var portrait: String?
                if let url = art?.heroURL,
                   await ArtworkImageCache.shared.image(for: url, pixels: ArtworkSize.header) != nil {
                    portrait = url.absoluteString
                }
                try Task.checkCancellation()
                headerArt = HeaderArt(browseId: requestID, portrait: portrait, artwork: art)
            } catch {
                if !Task.isCancelled { DebugLog.w("ArtistScreen", "Artist artwork unavailable", error: error) }
            }
        }
        .task(id: signatureID) {
            guard let signatureID else {
                if signatureRequest(for: page) == nil { signature = nil }
                return
            }
            guard signature?.request != signatureID else { return }
            do {
                let result = await ArtistSignatures.shared.signature(for: signatureID.name, base: signatureID.base)
                try Task.checkCancellation()
                signature = result.map { (signatureID, $0) }
            } catch {
                if !Task.isCancelled { DebugLog.w("ArtistScreen", "Artist signature unavailable", error: error) }
            }
        }
        .task(id: artwork?.wordmark?.url) {
            guard let url = artwork?.wordmark?.url else {
                loadedLogo = nil
                return
            }
            guard loadedLogo?.url != url else { return }
            do {
                // The CDN can take a moment to produce a new PNG. Leave the name up meanwhile.
                for attempt in 0...2 {
                    if attempt > 0 { try await Task.sleep(for: .milliseconds(800)) }
                    let image = await ArtworkImageCache.shared.image(for: url)
                    try Task.checkCancellation()
                    if let image {
                        loadedLogo = (url, image)
                        return
                    }
                }
                DebugLog.d("ArtistScreen", "Wordmark unavailable, keeping the artist name")
            } catch {
                if !Task.isCancelled { DebugLog.w("ArtistScreen", "Wordmark loading failed", error: error) }
            }
        }
        .task(id: store.service.listenerKey) {
            let listener = store.service.listenerKey
            let needsLoad = !opened
                || loadedListener != listener
                || store.page(browseId) == nil
                || (store.page(browseId)?.songs.isLoading == true && !store.isPageLoading(browseId))
            guard needsLoad else { return }
            opened = true
            loadedListener = listener
            await Task { await store.openPage(browseId, seed: seed, type: .artist) }.value
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.artist")
    }

    @ViewBuilder
    private func content(page: DetailPage, palette: ArtworkPalette, size: CGSize, topInset: CGFloat) -> some View {
        let artHeight = detailArtHeight(size: size, topInset: topInset, isArtist: true)
        let songs = page.songs.value ?? []
        let aboutInk = artwork?.wordmark == nil ? nil : ink(for: page)
        ScrollView {
            // The header outside the lazy stack, so its scroll reading survives it going out of
            // sight (see AlbumPlaylistScreen).
            VStack(spacing: 0) {
            header(page: page, palette: palette, artHeight: artHeight, width: size.width)
            LazyVStack(spacing: 0) {
                if page.subscriberCountText != nil || page.monthlyListenerCount != nil {
                    statsRow(page: page, palette: palette)
                }
                if !songs.isEmpty {
                    actionRow(page: page, palette: palette, songs: songs)
                        // Halved when About follows directly; its own top inset makes up the rest.
                        .padding(.bottom, (page.description ?? "").isEmpty && aboutInk == nil ? 22 : 11)
                }
                if let description = page.description, !description.isEmpty {
                    AboutSection(title: L10n.aboutArtist, text: description, palette: palette)
                } else if aboutInk != nil {
                    DetailSectionHeading(title: L10n.aboutArtist, palette: palette)
                }
                if let aboutInk {
                    ArtistAutograph(ink: aboutInk, name: page.title, palette: palette, height: 56, inHeader: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, CollectionsMetrics.aboutGutter)
                        .padding(.vertical, 14)
                }
                switch page.songs {
                case .loading:
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(0..<4, id: \.self) { _ in SongRowSkeleton() }
                        ShelfSkeleton()
                    }
                case .error(let message):
                    MessageState(message: message, actionLabel: store.failedPages.contains(browseId) ? L10n.retry : nil,
                                 action: { Task { await store.openPage(browseId, seed: seed, type: .artist) } },
                                 textColor: palette.onBackgroundVariantColor)
                case .success(let all):
                    topSongs(CollectionsLimits.topSongs(of: all), page: page, palette: palette, width: size.width)
                }
                ForEach(Array(page.sections.enumerated()), id: \.offset) { _, shelf in
                    releaseShelf(shelf, palette: palette)
                        .padding(.top, 22)
                }
            }
            }
        }
        .collectionsListBottomInset()
        .ignoresSafeArea(edges: .top)
    }

    private func portrait(for page: DetailPage) -> String? {
        guard headerArt?.browseId == page.browseId else { return page.thumbnailUrl }
        return headerArt?.portrait ?? page.thumbnailUrl
    }

    private func header(page: DetailPage, palette: ArtworkPalette, artHeight: CGFloat, width: CGFloat) -> some View {
        let video = canvas
        return ZStack(alignment: .bottom) {
            DetailArtworkHeaderBackground(
                artwork: portrait(for: page), palette: palette, artHeight: artHeight,
                reduceBlur: settings.reduceDynamicBlur,
                canvas: video, canvasPlaying: !bar.scrolled,
                onCanvasRendered: { visible in
                    if visible { renderedVideo = video?.url }
                    else if renderedVideo == video?.url { renderedVideo = nil }
                }
            )
            Group {
                if let logo = artwork?.wordmark, let loadedLogo, loadedLogo.url == logo.url {
                    let maxHeight = artHeight * 0.30
                    Image(uiImage: loadedLogo.image)
                        .renderingMode(.original)
                        .resizable()
                        .scaledToFit()
                        .frame(width: min(width * 0.82, maxHeight * logo.aspect))
                        .frame(maxHeight: maxHeight, alignment: .bottom)
                        .shadow(color: .black.opacity(0.45), radius: 5, y: 2)
                        .padding(.bottom, 20)
                } else if artwork?.wordmark == nil, let ink = ink(for: page) {
                    ArtistAutograph(ink: ink, name: page.title, palette: palette, height: artHeight * 0.21, inHeader: true)
                        .frame(maxWidth: width * 0.574)
                        .padding(.bottom, 16)
                } else {
                    Text(page.title)
                        .font(CollectionsType.display)
                        .foregroundStyle(palette.onBackgroundColor)
                        .shadow(color: palette.washColor, radius: 4)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, CollectionsMetrics.headerGutter)
                        .padding(.top, 14)
                        .padding(.bottom, 7)
                }
            }
            .modifier(DetailTitleHandOff(state: bar, space: "artist", active: artHeight > 0))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(page.title))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("detail.title")
        }
    }

    private func statsRow(page: DetailPage, palette: ArtworkPalette) -> some View {
        HStack(spacing: 8) {
            if let subscribers = page.subscriberCountText {
                StatChip(symbol: "person.fill", text: L10n.subscribers(DetailText.leadingNumber(subscribers)), palette: palette)
            }
            if let listeners = page.monthlyListenerCount {
                StatChip(symbol: "waveform", text: L10n.monthlyListeners(DetailText.leadingNumber(listeners)), palette: palette)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, CollectionsMetrics.gutter)
        .padding(.bottom, 14)
    }

    private func actionRow(page: DetailPage, palette: ArtworkPalette, songs: [Song]) -> some View {
        let subscription = store.service.isSignedIn ? page.subscription : nil
        return HStack(spacing: 10) {
            // Subscribing sits where saving does on a release, with the same pair of icons.
            if let subscription {
                CircleIconButton(symbol: subscription.subscribed ? AppSymbol.check : AppSymbol.plus,
                                 label: subscription.subscribed ? L10n.unsubscribe : L10n.subscribe,
                                 haptic: subscription.subscribed ? .toggleOff : .toggleOn, identifier: "artist.subscribe") {
                    Task { await store.toggleSubscription(browseId) }
                }
            }
            PlayPill(fill: playColor(on: palette)) {
                player.play(songs, startAt: 0, source: source(page))
            }
            CircleIconButton(symbol: AppSymbol.shuffle, label: L10n.shuffle, haptic: .resume, identifier: "detail.shuffle") {
                player.shufflePlay(songs, source: source(page))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, CollectionsMetrics.headerGutter)
    }

    /// Twenty songs at most, four to a column, paged sideways so the release shelves stay in reach.
    private func topSongs(_ top: [Song], page: DetailPage, palette: ArtworkPalette, width: CGFloat) -> some View {
        let columns = CollectionsLimits.columns(of: top)
        let current = PlayingMatch.index(in: top, current: player.currentSong, preferredIndex: player.currentSong?.playbackSourceId == browseId ? player.currentIndex : nil)
        // Track columns leave the next one peeking in, the cue that the grid pages sideways.
        let columnWidth = max(min(width - CollectionsMetrics.gutter * 2 - 36, 420), 240)
        return VStack(alignment: .leading, spacing: 0) {
            DetailSectionHeading(title: L10n.topSongs, palette: palette)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { columnIndex, column in
                        VStack(spacing: 0) {
                            ForEach(Array(column.enumerated()), id: \.offset) { offset, song in
                                let index = columnIndex * CollectionsLimits.songsPerColumn + offset
                                CompactSongRow(song: song, isCurrent: current == index, palette: palette) {
                                    player.play(top, startAt: index, source: source(page))
                                } onMore: {
                                    model.router.present(.songActions(song))
                                }
                            }
                        }
                        .frame(width: columnWidth)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, CollectionsMetrics.gutter)
            }
            .scrollTargetBehavior(.viewAligned)
            .accessibilityIdentifier("artist.topSongs")
        }
    }

    private func releaseShelf(_ shelf: HomeShelf, palette: ArtworkPalette) -> some View {
        let (items, canShowAll) = CollectionsLimits.releaseRow(shelf.items)
        let playing = PlayingMatch.shelf(items, current: player.currentSong)
        return VStack(alignment: .leading, spacing: 0) {
            DetailSectionHeading(title: shelf.title, palette: palette, onShowAll: canShowAll ? { activeShelf = shelf } : nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(IndexedShelfItem.list(items)) { entry in
                        SectionCard(item: entry.item, isCurrent: playing.contains(entry.index), palette: palette)
                            .contentShape(Rectangle())
                            .onTapGesture { open(entry.item) }
                            .shelfCardContextMenu(entry.item)
                    }
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
            }
        }
    }

    private func source(_ page: DetailPage) -> QueueSource {
        QueueSource(title: page.title, type: .browse, id: browseId)
    }

    private func open(_ item: ShelfItem) {
        guard let route = Self.route(for: item) else { return }
        model.router.open(route)
    }

    /// Where a card on an artist page goes (MainActivity's `onSectionItemClick`): opened as an album
    /// unless its id says otherwise — `openDetail` runs the id through `browseTypeOf` first, so a
    /// "Fans might also like" artist or a "Featured on" playlist opens as what it is.
    static func route(for item: ShelfItem) -> AppRoute? {
        guard let id = item.browseId, !id.isEmpty else { return nil }
        let seed = BrowseItem(browseId: id, title: item.title, subtitle: item.subtitle, thumbnailUrl: item.thumbnailUrl,
                              type: BrowseType.of(browseId: id, fallback: .album))
        return AppRoute.browse(id, seed: seed)
    }
}

private struct ArtistAutograph: View {
    let ink: SignatureInk
    let name: String
    let palette: ArtworkPalette
    let height: CGFloat
    let inHeader: Bool

    var body: some View {
        let caption = String(format: L10n.tr("signed_by"), locale: LanguageBundle.locale, name)
        let width = height * CGFloat(ink.image.width) / CGFloat(ink.image.height)
        VStack(alignment: inHeader ? .center : .leading, spacing: 6) {
            Image(decorative: ink.image, scale: 1)
                .renderingMode(ink.isTemplate ? .template : .original)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: width, maxHeight: height, alignment: inHeader ? .center : .leading)
                .foregroundStyle(palette.onBackgroundColor)
                .shadow(color: palette.washColor, radius: inHeader ? 4 : 0)
            Text(caption)
                .font(.footnote.weight(.medium))
                .multilineTextAlignment(inHeader ? .center : .leading)
                .foregroundStyle(palette.onBackgroundColor)
        }
        .accessibilityElement(children: .combine)
    }
}

/// "1.2M subscribers" / "3.4M monthly listeners" (DetailScreen.kt's StatChip).
private struct StatChip: View {
    let symbol: String
    let text: String
    let palette: ArtworkPalette

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
            Text(text).font(CollectionsType.label).lineLimit(1).minimumScaleFactor(0.75)
        }
        .foregroundStyle(palette.onBackgroundVariantColor)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// A release shelf's "Show all" (DetailScreen.kt's ArtistShelfGridPage): the whole shelf as a grid,
/// on the page's own background.
struct ArtistShelfGridPage: View {
    @Environment(PlayerController.self) private var player
    let shelf: HomeShelf
    let palette: ArtworkPalette
    let onOpen: (ShelfItem) -> Void

    @State private var gridWidth: CGFloat = UIScreen.main.bounds.width

    var body: some View {
        let playing = PlayingMatch.shelf(shelf.items, current: player.currentSong)
        let available = gridWidth - CollectionsMetrics.gutter * 2
        let count = CollectionsMetrics.gridColumns(available: available)
        let columns = Array(repeating: GridItem(.flexible(), spacing: CollectionsMetrics.gridSpacing, alignment: .top), count: count)
        ScrollView {
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(IndexedShelfItem.list(shelf.items)) { entry in
                    SectionCard(item: entry.item, isCurrent: playing.contains(entry.index), palette: palette, width: nil)
                        .onTapGesture { onOpen(entry.item) }
                        .shelfCardContextMenu(entry.item)
                }
            }
            .padding(.horizontal, CollectionsMetrics.gutter)
            .padding(.vertical, 16)
        }
        .collectionsListBottomInset()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { gridWidth = width }
        }
        .background(palette.backgroundColor.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.artistShelf")
    }
}
