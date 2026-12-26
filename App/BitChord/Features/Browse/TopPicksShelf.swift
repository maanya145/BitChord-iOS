// Home's "Top Picks for You" 3:4 portrait shelf, "Find Your Mood" square shelf, and the full Moods & Activities grid.

import BitChordCore
import Canvas
import InnerTube
import os
import PlaybackQueue
import SwiftUI

private let moodGridLog = Logger(subsystem: "com.music.bitchord", category: "MoodGridScreen")

/// Layout constants aligned with Android's `TopPicksShelf.kt`.
enum TopPicksMetrics {
    static let portraitAspect: CGFloat = 0.75
    static let cardFraction: CGFloat = 0.60
    static let cardMaxWidth: CGFloat = 280
    static let cornerRadius: CGFloat = 12
    static let cardSpacing: CGFloat = 14

    static func cardWidth(_ available: CGFloat) -> CGFloat {
        min(available * cardFraction, cardMaxWidth)
    }
}

extension TopPick {
    /// The latest release as a card with a menu; nil for the other picks.
    var releaseCard: ShelfItem? {
        guard kind == .latestRelease, let browseId else { return nil }
        return ShelfItem(title: title, subtitle: subtitle, thumbnailUrl: images.first, videoId: nil, browseId: browseId)
    }
}

/// Horizontal row of tall `3:4` personalized portrait cards at the top of Home (`TopPicksShelf`).
struct TopPicksShelf: View {
    let picks: [TopPick]
    let width: CGFloat
    let listenerName: String?
    let pausedForScroll: Bool
    let onTap: (TopPick, String) -> Void
    let onMenu: (TopPick) -> Void

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var canvases: [String: CanvasArtwork] = [:]

    private var animateMotion: Bool {
        !settings.reduceAnimation && !reduceMotion
    }

    var body: some View {
        let cardWidth = TopPicksMetrics.cardWidth(width)
        VStack(alignment: .leading, spacing: 0) {
            BrowseSectionHeader(title: BrowseStrings.topPicksForYou)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: TopPicksMetrics.cardSpacing) {
                    ForEach(picks) { pick in
                        pickRow(pick: pick, cardWidth: cardWidth)
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            }
            .scrollClipDisabled()
        }
        .padding(.bottom, BrowseMetrics.shelfBottom)
        .task(id: CanvasQuery(ids: picks.map(\.id), allowed: canAnimateCanvas && !reduceMotion && !settings.reduceAnimation,
                              artistDisabled: settings.disableArtistVideo,
                              spotifyFirst: settings.prioritizeSpotifyCanvas, spotifyDisabled: settings.disableSpotifyCanvas)) {
            await loadCanvases()
        }
    }

    @ViewBuilder
    private func pickRow(pick: TopPick, cardWidth: CGFloat) -> some View {
        let text = cardText(for: pick)
        let useStillPortrait = pick.kind == .featuredArtist && settings.disableArtistVideo
        TopPickCardView(
            pick: pick,
            eyebrow: text.eyebrow,
            title: text.title,
            subtitle: text.subtitle,
            width: cardWidth,
            animate: animateMotion && !pausedForScroll,
            animateCanvas: animateMotion && canAnimateCanvas,
            pausedForScroll: pausedForScroll,
            canvas: useStillPortrait ? nil : canvases[pick.id]
        )
        .contentShape(Rectangle())
        .onTapGesture {
            Haptics.shared.play(.tap)
            onTap(pick, text.title)
        }
        .heldContextMenu(pick.releaseCard.flatMap(HeldMenu.of))
        .accessibilityAddTraits(.isButton)
        .accessibilityElement(children: .combine)
        .accessibilityAction {
            Haptics.shared.play(.tap)
            onTap(pick, text.title)
        }
        .accessibilityActions {
            if pick.kind == .latestRelease {
                Button(L10n.more) { onMenu(pick) }
            }
        }
        .accessibilityIdentifier("topPickCard")
    }

    private struct CanvasQuery: Equatable {
        let ids: [String]
        let allowed: Bool
        let artistDisabled: Bool
        let spotifyFirst: Bool
        let spotifyDisabled: Bool
    }

    private var canAnimateCanvas: Bool {
        CanvasPolicy.isAllowed(
            animatedCanvas: settings.animatedCanvas,
            canvasOverCellular: settings.canvasOverCellular,
            network: model.network.status
        )
    }

    private func loadCanvases() async {
        guard canAnimateCanvas, !reduceMotion, !settings.reduceAnimation else {
            canvases.removeAll()
            return
        }
        if settings.disableSpotifyCanvas {
            canvases = canvases.filter { $0.value.source != .spotify }
        }
        let ids = Set(picks.map(\.id))
        canvases = canvases.filter { ids.contains($0.key) }
        for pick in picks {
            if Task.isCancelled { return }
            if pick.kind == .featuredArtist, !settings.disableArtistVideo, let channel = pick.artistBrowseId {
                let art = await AppleArtistArtRepository.shared.art(channel: channel, artist: pick.title, titles: pick.hints)
                guard !Task.isCancelled else { return }
                canvases[pick.id] = art?.canvas
            }
            guard pick.kind == .latestRelease else { continue }
            let artist = pick.artistName ?? ""
            guard !pick.title.isEmpty, !artist.isEmpty else { continue }
            if let found = await model.canvas.canvasForAlbum(
                pick.title,
                artist: artist,
                spotifyFirst: settings.prioritizeSpotifyCanvas
            ) {
                guard !Task.isCancelled else { return }
                canvases[pick.id] = found
            }
        }
    }

    private func cardText(for pick: TopPick) -> (eyebrow: String, title: String, subtitle: String) {
        let artist = pick.artistName ?? ""
        switch pick.kind {
        case .latestRelease:
            return (
                BrowseStrings.topPickNewFrom(artist),
                pick.title,
                ShelfLocalization.cardSubtitle(pick.subtitle)
            )
        case .personalStation:
            let firstWord = listenerName?.split(separator: " ").first.map(String.init)
            let nameTitle = (firstWord?.isEmpty == false)
                ? BrowseStrings.topPickNamedStation(firstWord!)
                : BrowseStrings.topPickYourStation
            return (BrowseStrings.topPickMadeForYou, nameTitle, "")
        case .mood:
            let mood = pick.mood ?? .feelGood
            return (BrowseStrings.topPickMoodForYou, BrowseStrings.moodTitle(mood), BrowseStrings.moodLine(mood))
        case .artistAndSimilar:
            return (BrowseStrings.topPickFeaturing(artist), BrowseStrings.topPickAndSimilar(artist), "")
        case .featuredArtist:
            return (BrowseStrings.topPickFeaturing(artist), pick.title, pick.subtitle)
        case .newReleaseMix:
            return (BrowseStrings.topPickMadeForYou, pick.title, pick.subtitle)
        case .discoveryStation:
            return (BrowseStrings.topPickMadeForYou, BrowseStrings.topPickDiscoveryStation, "")
        }
    }
}

/// Placeholder skeleton matching Top Picks dimensions while picks load.
struct TopPicksSkeletonShelf: View {
    let width: CGFloat

    var body: some View {
        let cardWidth = TopPicksMetrics.cardWidth(width)
        VStack(alignment: .leading, spacing: 0) {
            SectionHeaderSkeleton()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: TopPicksMetrics.cardSpacing) {
                    ForEach(0..<2, id: \.self) { _ in
                        ShimmerBlock(cornerRadius: TopPicksMetrics.cornerRadius)
                            .frame(width: cardWidth, height: cardWidth / TopPicksMetrics.portraitAspect)
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            }
            .scrollDisabled(true)
        }
        .padding(.bottom, BrowseMetrics.shelfBottom)
        .accessibilityHidden(true)
    }
}

private struct TopPickCardView: View {
    let pick: TopPick
    let eyebrow: String
    let title: String
    let subtitle: String
    let width: CGFloat
    let animate: Bool
    let animateCanvas: Bool
    let pausedForScroll: Bool
    let canvas: CanvasArtwork?

    private static let photoEyebrow = Color.white.opacity(0.65)

    var body: some View {
        let height = width / TopPicksMetrics.portraitAspect
        let shape = RoundedRectangle(cornerRadius: TopPicksMetrics.cornerRadius, style: .continuous)

        ZStack(alignment: .bottomLeading) {
            cardBackground
                .overlay(alignment: .topTrailing) {
                    if showBrandMark {
                        WaveMark(height: 15, tint: .white)
                            .padding(.top, 12)
                            .padding(.trailing, 12)
                    }
                }

            VStack(alignment: .leading, spacing: 2) {
                if !eyebrow.isEmpty {
                    Text(eyebrow)
                        .font(AppTheme.Typeface.styled(.subheadline, .medium))
                        .foregroundStyle(eyebrowColor)
                        .lineLimit(1)
                }
                Text(title)
                    .font(AppTheme.Typeface.styled(.headline, .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.86))
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .frame(width: width, height: height)
        .background(Color(.secondarySystemBackground))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        .contentShape(shape)
    }

    @ViewBuilder
    private var cardBackground: some View {
        switch pick.kind {
        case .personalStation:
            PersonalStationArt(animate: animate)
        case .discoveryStation:
            DiscoveryStationArt(animate: animate)
        case .mood:
            MoodArt(mood: pick.mood ?? .feelGood, square: false, animate: animate)
        case .artistAndSimilar:
            ArtistCollageArt(
                images: pick.images,
                palette: CollagePalette.forName(pick.artistName ?? "")
            )
        case .latestRelease, .newReleaseMix:
            TopPickReleaseArt(
                artworkUrl: pick.images.first,
                canvas: pick.kind == .latestRelease ? canvas : nil,
                animateCanvas: animateCanvas,
                pausedForScroll: pausedForScroll
            )
        case .featuredArtist:
            TopPickArtistPortraitArt(
                artworkUrl: pick.images.first,
                canvas: canvas,
                animateCanvas: animateCanvas,
                pausedForScroll: pausedForScroll
            )
        }
    }

    private var showBrandMark: Bool {
        switch pick.kind {
        case .personalStation, .discoveryStation, .mood, .artistAndSimilar:
            return true
        case .latestRelease, .newReleaseMix, .featuredArtist:
            return false
        }
    }

    private var eyebrowColor: Color {
        switch pick.kind {
        case .personalStation: return Color(red: 1.0, green: 0.82, blue: 0.85)
        case .discoveryStation: return Color(red: 0.80, green: 0.74, blue: 1.0)
        case .mood: return MoodArtStyle.forMood(pick.mood ?? .feelGood).eyebrow
        case .artistAndSimilar: return CollagePalette.forName(pick.artistName ?? "").eyebrow
        case .latestRelease, .newReleaseMix, .featuredArtist: return Self.photoEyebrow
        }
    }
}

// MARK: - Find Your Mood Row & Grid Page

/// Seven core Apple Music mood stations rendered after the lead Home shelf (`FindYourMoodShelf`).
struct FindYourMoodShelf: View {
    let moods: [TopPickMood]
    let onMoodTap: (TopPickMood, String) -> Void
    let onShowAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrowseSectionHeader(
                title: BrowseStrings.findYourMood,
                trailing: AnyView(
                    Button(L10n.showAll) {
                        Haptics.shared.play(.tap)
                        onShowAll()
                    }
                    .font(BrowseFont.titleSmall)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("home.findYourMoodShowAll")
                )
            )
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: BrowseMetrics.cardSpacing) {
                    ForEach(moods) { mood in
                        MoodTileCard(mood: mood, width: BrowseMetrics.shelfCardWidth) {
                            Haptics.shared.play(.tap)
                            onMoodTap(mood, BrowseStrings.moodTitle(mood))
                        }
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            }
            .scrollClipDisabled()
            .id(moods) // Start at the leading edge whenever Home shuffles this row.
        }
        .padding(.bottom, BrowseMetrics.shelfBottom)
    }
}

/// Full grid of all 28 moods and activities opened from `Find Your Mood -> Show all`.
struct MoodGridScreen: View {
    @Environment(AppModel.self) private var model

    private static let spacing: CGFloat = 14
    private let columns = [
        GridItem(.adaptive(minimum: 145, maximum: 190), spacing: spacing)
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(TopPickMood.allCases) { mood in
                    MoodTileCard(mood: mood, width: nil) {
                        Haptics.shared.play(.tap)
                        startMoodStation(mood)
                    }
                }
            }
            .padding(.horizontal, BrowseMetrics.gutter)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .collectionsListBottomInset()
        .navigationTitle(BrowseStrings.findYourMood)
        .navigationBarTitleDisplayMode(.large)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.moodGrid")
    }

    private func startMoodStation(_ mood: TopPickMood) {
        let title = BrowseStrings.moodTitle(mood)
        let pick = TopPicksModel.moodStation(for: mood)
        let catalog = model.repository
        let signedIn = model.accounts.isSignedIn
        TopPicksModel.stationTask?.cancel()
        TopPicksModel.stationTask = Task {
            let songs = await TopPicksModel.stationQueue(for: pick, catalog: catalog, signedIn: signedIn)
            guard !Task.isCancelled else { return }
            if songs.isEmpty {
                model.player.notice = QueueNotice(message: L10n.couldntLoadTracks, symbol: AppSymbol.error)
                moodGridLog.debug("Mood station queue returned empty for \(title, privacy: .public)")
            } else {
                model.player.play(songs, source: QueueSource(title: title, type: .home))
            }
        }
    }
}

private struct MoodTileCard: View {
    let mood: TopPickMood
    let width: CGFloat?
    let onTap: () -> Void

    var body: some View {
        let title = BrowseStrings.moodTitle(mood)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 0) {
                MoodArt(mood: mood, square: true, animate: false)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .topTrailing) {
                        WaveMark(height: 11, tint: .white)
                            .padding(.top, 8)
                            .padding(.trailing, 8)
                    }
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))

                Text(title)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.top, 10)
            }
            .frame(width: width, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("moodTile.\(mood.rawValue)")
    }
}
