import BitChordCore
import InnerTube
import os
import PlaybackQueue
import Replay
import SwiftUI

private let homeScreenLog = Logger(subsystem: "com.music.bitchord", category: "HomeScreen")

/// Home (ports ui/screens/HomeScreen.kt and how MainActivity.kt places it on the Home tab).
///
/// The header, optional sign-in banner and category chips precede the feed. Selecting a category
/// replaces Speed dial, Top Picks and the regular shelves until the listener clears it.
/// Recents keeps its own layout toggle. With no leading section, the first shelf uses large cards.
/// More shelves load near the end, and pulling down refreshes in place.
///
/// Tapping a song card plays it as a one-off (MainActivity's `playRadio`: it plays, the listener's
/// queue follows, AutoPlay carries on); tapping any other card opens its page. Holding a card opens
/// the song or album/playlist menu (none for artists). The wave mark and the Replay badge sit in the
/// top bar's leading end, level with the account photo.
struct HomeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @State private var categoryFeed: HomeFeedModel?
    @State private var categoryTask: Task<Void, Never>?
    @State private var topPicks = TopPicksModel()
    @State private var homeMoods = TopPickMood.coreMoods.shuffled()
    @State private var replayBadgeTask: Task<Void, Never>?
    @State private var replayYear: ReplayYearModel?
    @State private var presentedReplayYear: PresentedReplayYear?
    @State private var isScrolling = false
    /// Set once the page has moved up from its top. Read only by ``HomeHeader``, so flipping it
    /// mid-scroll doesn't rebuild the feed.
    @State private var headerState = DetailBarState()
    /// The shelves on screen (by `feedKey`), so paging only runs while the tail is in view.
    @State private var onScreen: Set<String> = []
    @State private var contentWidth: CGFloat = UIScreen.main.bounds.width

    private static let pageSpace = "home.page"

    private var homeFeed: HomeFeedModel { model.homeFeed }
    private var feed: HomeFeedModel { categoryFeed ?? homeFeed }
    private var showTopPicks: Bool {
        categoryFeed == nil && !settings.hideTopPicks && settings.homeLayout.isVisible(HomeLayout.topPicks)
    }
    private var loadingRecents: Bool {
        !settings.hideRecents && settings.homeLayout.isVisible(HomeLayout.recents) && feed.recentlyPlayedLoading
    }

    var body: some View {
        ScrollViewReader { proxy in
            homeScroll
                .onChange(of: categoryFeed?.category) { _, _ in
                    proxy.scrollTo("home.top", anchor: .top)
                }
        }
    }

    private var homeScroll: some View {
        let state = feed.state
        let sections = HomeFeedSections(feed: feed, settings: settings)
        let defaultOrder = settings.homeLayout.sections.isEmpty
        let dialLoading = defaultOrder && categoryFeed == nil && settings.homeSpeedDial &&
            feed.awaitingInitialHome && sections.speedDialKey == nil
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear
                    .frame(height: 8)
                    .id("home.top")
                    .onGeometryChange(for: Bool.self) {
                        $0.frame(in: .named(Self.pageSpace)).minY < -8
                    } action: { headerState.scrolled = $0 }
                if !model.accounts.isSignedIn {
                    SignInBanner { model.router.present(.googleSignIn) }
                        .padding(.bottom, 8)
                }
                if !settings.hideHomeChips, !homeFeed.chips.isEmpty {
                    HomeChipRow(chips: homeFeed.chips, selected: categoryFeed?.category, onSelect: selectCategory)
                }
                if dialLoading {
                    SpeedDialShelf(shelf: nil, width: contentWidth,
                                   onOpen: { openItem($0, shelfTitle: L10n.speedDial) }, onMenu: openMenu)
                }
                if state.value == nil, defaultOrder || state.errorMessage != nil { topPicksSection }
                // Each state gets a container of its own. The shell's version switched states
                // inside one LazyVStack, skeletons as `ForEach(0..<4, id: \.self)` and shelves as
                // `ForEach(…, id: \.offset)`: the same ids, so the lazy stack kept the skeleton
                // rows it already had and Home stayed on its skeleton over a loaded feed.
                switch state {
                case .loading:
                    VStack(alignment: .leading, spacing: 0) {
                        if defaultOrder && loadingRecents {
                            RecentsSkeleton(listLayout: settings.homeRecentsViewType == .list, width: contentWidth)
                            // Recents owns the leading layout while it loads, so the feed
                            // behind it starts with ordinary shelves rather than a hero.
                            FeedSkeleton(firstIsHero: false, width: contentWidth)
                        } else {
                            FeedSkeleton(firstIsHero: categoryFeed == nil && !showTopPicks && !dialLoading, width: contentWidth)
                        }
                    }
                    .transition(.opacity)
                case .error(let message):
                    BrowseMessage(message: message, actionTitle: L10n.retry) { reload() }
                    // The feed needs a connection; what's already on the device doesn't.
                    Button(DownloadsText.offlineBackup) { model.router.open(.offlineBackup) }
                        .font(BrowseFont.title)
                        .buttonStyle(MonochromeCapsuleButtonStyle())
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("home.offlineBackup")
                case .success:
                    shelfList(sections, width: contentWidth)
                }
            }
            .frame(width: contentWidth, alignment: .leading)
            .padding(.bottom, 16)
        }
        // On the scroll view, which keeps the safe area: its origin is the top bar's bottom edge.
        .coordinateSpace(.named(Self.pageSpace))
        .collectionsListBottomInset()
        .modifier(ScrollPauseTrackingModifier(isScrolling: $isScrolling))
        // The page's own width, not the content's: a scroll view is as wide as what it holds, so
        // measuring that would only read `contentWidth` back and rotation would never change it.
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { contentWidth = width }
        }
        .refreshable {
            if let categoryFeed {
                await Task { await categoryFeed.loadCategory(model.repository) }.value
                return
            }
            // Give each Home refresh a different leading card, even if the shuffle repeats it.
            var nextMoods = homeMoods.shuffled()
            if nextMoods.count > 1, nextMoods.first == homeMoods.first {
                nextMoods.swapAt(0, 1)
            }
            homeMoods = nextMoods
            let listener = model.accounts.listenerKey
            await homeFeed.refresh(model.repository, listener: listener, signedIn: model.accounts.isSignedIn)
            if listener == model.accounts.listenerKey { refreshTopPicks(force: true) }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { headerItem }
        .modifier(SoftTopEdge())
        .task {
            #if DEBUG
            if BrowseDebugLaunch.take("explore") != nil || BrowseDebugLaunch.target == "moodGenre" {
                model.router.select(.explore)
            } else if BrowseDebugLaunch.target?.hasPrefix("radio") == true {
                model.router.select(.radio)
                if BrowseDebugLaunch.target == "radio" { _ = BrowseDebugLaunch.take("radio") }
            } else if let query = BrowseDebugLaunch.take("search:") {
                model.router.select(.search)
                model.router.pendingSearch = AppRouter.PendingSearch(query: query, play: false)
            } else if BrowseDebugLaunch.target?.hasPrefix("typing:") == true {
                model.router.select(.search)
            } else if BrowseDebugLaunch.take("recents") != nil {
                for song in BrowseDebugLaunch.sampleRecents { model.searchHistory.record(SearchHistoryEntity(song: song)) }
                model.searchHistory.record(SearchHistoryEntity(item: BrowseItem(
                    browseId: "UC_kRDKYrUlrbtrSiyu5Tflg", title: "Daft Punk", subtitle: "", thumbnailUrl: nil, type: .artist)))
                model.router.select(.search)
            }
            if SocialDebugLaunch.yearSlideIndex != nil && presentedReplayYear == nil {
                presentedReplayYear = PresentedReplayYear(model: SocialSamples.yearModel())
            }
            #endif
        }
        .task(id: model.accounts.listenerKey) {
            // A different listener (sign-in, profile switch, sign-out) gets their own feed.
            if !homeFeed.isLoaded(for: model.accounts.listenerKey) {
                selectCategory(nil)
                reload()
            }
            refreshReplayBadge()
            refreshTopPicks()
        }
        .onChange(of: homeFeed.chips) { _, chips in
            // A regular Home refresh can finish after the listener has picked a category.
            if let selected = categoryFeed?.category, !chips.contains(selected) {
                selectCategory(nil)
            }
        }
        .onChange(of: settings.hideHomeChips, initial: true) { _, hidden in
            if hidden, categoryFeed != nil { selectCategory(nil) }
        }
        .onChange(of: homeFeed.state.value?.count ?? 0) { _, _ in
            refreshTopPicks()
        }
        .onChange(of: showTopPicks) { _, visible in
            if visible { refreshTopPicks() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refreshReplayBadge()
                refreshTopPicks()
            }
        }
        .fullScreenCover(item: $presentedReplayYear) { presented in
            ReplayYearStories(year: presented.model) {
                presentedReplayYear = nil
            }
        }
        // A container: without this the screen identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.home")
    }

    @ToolbarContentBuilder
    private var headerItem: some ToolbarContent {
        if #available(iOS 26, *) {
            // A mark and a badge, not one glass control.
            ToolbarItem(placement: .topBarLeading) { homeHeader }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarLeading) { homeHeader }
        }
    }

    private var homeHeader: some View {
        HomeHeader(state: headerState, badge: replayBadge) {
            guard let replayYear else { return }
            model.player.pause()
            presentedReplayYear = PresentedReplayYear(model: replayYear)
        }
    }

    @ViewBuilder
    private var topPicksSection: some View {
        if showTopPicks {
            if let picks = topPicks.picks, !picks.isEmpty {
                TopPicksShelf(
                    picks: picks,
                    width: contentWidth,
                    listenerName: model.accounts.activeProfile?.name,
                    pausedForScroll: isScrolling,
                    onTap: openTopPick,
                    onMenu: openTopPickMenu
                )
            } else if topPicks.picks == nil && topPicks.loading {
                TopPicksSkeletonShelf(width: contentWidth)
            }
        }
    }

    private var replayBadge: ReplayYearBadge? {
        guard let replayYear else { return nil }
        return ReplayYearBadge(
            year: replayYear.year,
            artworkUrl: replayYear.summary.songs.first?.song.thumbnailUrl,
            contentDescription: BrowseStrings.replayYearOpen(String(replayYear.year))
        )
    }

    private func refreshReplayBadge() {
        replayBadgeTask?.cancel()
        guard let shownYear = ReplayYearModel.yearShown() else {
            replayYear = nil
            return
        }
        let stats = model.replayStats
        let facts = model.replayFacts
        replayBadgeTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(replayYear == nil ? 900 : 0))
                let built = await Task.detached(priority: .userInitiated) {
                    let data = stats.yearData(for: shownYear)
                    return data.summary.isEmpty ? nil : ReplayYearModel(data: data, facts: facts)
                }.value
                guard !Task.isCancelled else { return }
                replayYear = built
            } catch is CancellationError {
                return
            } catch {
                homeScreenLog.debug("Replay year badge refresh failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func refreshTopPicks(force: Bool = false) {
        guard showTopPicks else { return }
        topPicks.loadIfNeeded(
            catalog: model.repository,
            homeShelves: homeFeed.state.value ?? [],
            listener: model.accounts.listenerKey,
            signedIn: model.accounts.isSignedIn,
            stats: model.replayStats,
            force: force
        )
    }

    private func shelfList(_ sections: HomeFeedSections, width: CGFloat) -> some View {
        let shelves = sections.shelves
        let rows = sections.rows.filter {
            $0.key != HomeLayout.topPicks || topPicks.loading || !(topPicks.picks?.isEmpty ?? true)
        }
        return LazyVStack(alignment: .leading, spacing: 0) {
            if categoryFeed != nil, shelves.isEmpty, feed.continuation == nil {
                BrowseMessage(message: L10n.homeChipEmpty)
            }
            ForEach(rows) { row in
                if row.key == HomeLayout.topPicks {
                    topPicksSection
                } else if row.key == HomeLayout.moods {
                    moodShelf
                } else if let index = sections.shelfIndices[row.key] {
                    let shelf = shelves[index]
                    shelfView(shelf, width: width, first: row.key == rows.first?.key,
                              speedDial: row.key == sections.speedDialKey)
                        .onAppear {
                            onScreen.insert(shelf.feedKey)
                            loadMoreIfNearEnd()
                        }
                        .onDisappear { onScreen.remove(shelf.feedKey) }
                        .prefetchingShelfCovers(after: index, in: shelves)
                } else if row.key == HomeLayout.recents && loadingRecents {
                    RecentsSkeleton(listLayout: settings.homeRecentsViewType == .list, width: width)
                }
            }
            if feed.loadingMore {
                ShelfCardsSkeleton()
            } else if feed.pageFailed {
                Button(L10n.retry) {
                    let page = feed
                    Task { await page.loadMore(model.repository) }
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
            }
        }
        .id(categoryFeed?.category)
        .onChange(of: shelves.map(\.feedKey), initial: true) { _, _ in
            loadMoreIfNearEnd()
        }
        .onChange(of: feed.loadingMore) { _, busy in
            // A page that settled with the tail still on screen asks for the next one straight
            // away (HomeScreen.kt restarts its check on `loadingMore`). Only with the tail in view:
            // asking whenever a page settled would walk the whole feed with the reader at the top.
            if !busy && !feed.pageFailed { loadMoreIfNearEnd() }
        }
        .onChange(of: feed.refreshing) { _, busy in
            if !busy { loadMoreIfNearEnd() }
        }
        .onChange(of: feed.continuation) { _, token in
            if token != nil { loadMoreIfNearEnd() }
        }
    }

    @ViewBuilder
    private var moodShelf: some View {
        if categoryFeed == nil && !settings.hideHomeMoods {
            FindYourMoodShelf(
                moods: homeMoods,
                onMoodTap: { mood, title in
                    openTopPick(TopPicksModel.moodStation(for: mood), title: title)
                },
                onShowAll: { model.router.open(.moodGrid) }
            )
        }
    }

    @ViewBuilder
    private func shelfView(_ shelf: HomeShelf, width: CGFloat, first: Bool, speedDial: Bool) -> some View {
        let open: (ShelfItem) -> Void = { item in openItem(item, shelfTitle: shelf.title) }
        if speedDial {
            SpeedDialShelf(shelf: shelf, width: width,
                           onOpen: { openItem($0, shelfTitle: L10n.speedDial) }, onMenu: openMenu)
        } else if categoryFeed == nil && shelf.feedKey == HomeLayout.recents {
            RecentShelf(shelf: shelf, width: width, onOpen: open, onMenu: openMenu)
        } else if first && categoryFeed == nil {
            HeroShelf(shelf: shelf, width: width, onOpen: open, onMenu: openMenu)
        } else {
            HomeShelfRow(shelf: shelf, onOpen: open, onMenu: openMenu)
        }
    }

    private func selectCategory(_ chip: HomeChip?) {
        categoryTask?.cancel()
        categoryTask = nil
        onScreen.removeAll()
        guard let chip else {
            categoryFeed = nil
            return
        }
        let page = HomeFeedModel(category: chip)
        categoryFeed = page
        let catalog = model.repository
        categoryTask = Task { await page.loadCategory(catalog) }
    }

    private func reload() {
        if let chip = categoryFeed?.category {
            selectCategory(chip)
            return
        }
        let catalog = model.repository
        let listener = model.accounts.listenerKey
        let signedIn = model.accounts.isSignedIn
        onScreen.removeAll()
        // Unstructured, like Android's viewModelScope: leaving the tab mid-load must not cancel
        // the requests and strand the page on its skeleton.
        Task { await homeFeed.load(catalog, listener: listener, signedIn: signedIn) }
    }

    /// HomeScreen.kt's paging check: nothing in flight (a continuation page or a first-page
    /// request), a page left to ask for, and one of the last three shelves on screen.
    private func loadMoreIfNearEnd() {
        let page = feed
        guard !page.loadingMore, !page.refreshing, page.continuation != nil else { return }
        if page.pageFailed { return }
        let shelves = HomeFeedSections(feed: page, settings: settings).shelves
        // Every shelf so far hidden by the listener: the next page may hold one that shows.
        guard shelves.isEmpty || shelves.suffix(3).contains(where: { onScreen.contains($0.feedKey) }) else { return }
        let catalog = model.repository
        Task { await page.loadMore(catalog) }
    }

    /// MainActivity's Home `onItemClick`: a song card starts a one-off from itself; any other card
    /// opens its page.
    private func openItem(_ item: ShelfItem, shelfTitle: String) {
        BrowseNavigator(app: model).openCard(item, source: QueueSource(title: shelfTitle, type: .home))
    }

    /// MainActivity's `onShelfLongPress`.
    private func openMenu(_ item: ShelfItem) {
        BrowseNavigator(app: model).openCardMenu(item)
    }

    private func openTopPick(_ pick: TopPick, title: String) {
        if pick.kind == .latestRelease, let browseId = pick.browseId {
            let item = BrowseItem(
                browseId: browseId,
                title: pick.title,
                subtitle: pick.subtitle,
                thumbnailUrl: pick.images.first,
                type: BrowseType.of(browseId: browseId)
            )
            model.router.open(AppRoute.item(item))
            return
        }
        let catalog = model.repository
        let signedIn = model.accounts.isSignedIn
        TopPicksModel.stationTask?.cancel()
        TopPicksModel.stationTask = Task {
            let songs = await TopPicksModel.stationQueue(for: pick, catalog: catalog, signedIn: signedIn)
            guard !Task.isCancelled else { return }
            if songs.isEmpty {
                model.player.notice = QueueNotice(message: L10n.couldntLoadTracks, symbol: AppSymbol.error)
                homeScreenLog.debug("Top Pick station queue returned empty for \(title, privacy: .public)")
            } else {
                model.player.play(songs, source: QueueSource(title: title, type: .home))
            }
        }
    }

    private func openTopPickMenu(_ pick: TopPick) {
        guard let item = pick.releaseCard else { return }
        BrowseNavigator(app: model).openCardMenu(item)
    }
}

private struct PresentedReplayYear: Identifiable {
    let id = UUID()
    let model: ReplayYearModel
}

private struct ScrollPauseTrackingModifier: ViewModifier {
    @Binding var isScrolling: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                let scrolling = phase.isScrolling
                if scrolling != isScrolling {
                    isScrolling = scrolling
                }
            }
        } else {
            content
        }
    }
}

extension HomeShelf {
    /// A shelf's identity in a feed: titles are unique there (the feed de-duplicates by title).
    var feedKey: String {
        ShelfLocalization.title(title) == L10n.shelfRecents ? "recents" : title.lowercased()
    }
}

/// Common.kt's `SignInBanner`: a rounded panel inviting the guest to sign in.
struct SignInBanner: View {
    let onSignIn: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Side by side as on Android; at the accessibility text sizes the button drops under the
        // text, or the pair runs off the screen's edge.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.signInYoutubeMusic)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                Text(L10n.personalizedRecommendations)
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.signIn, action: onSignIn)
                .font(BrowseFont.label)
                .buttonStyle(MonochromeCapsuleButtonStyle(horizontalPadding: 16, verticalPadding: 8))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture(perform: onSignIn)
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSignIn() }
        .accessibilityIdentifier("home.signInBanner")
    }
}

/// Common.kt's `MessageState`: a centred line of text and, optionally, one action under it.
struct BrowseMessage: View {
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, BrowseMetrics.gutter + 12)
        .padding(.vertical, 48)
        .accessibilityIdentifier("browse.message")
    }
}

/// The soft fade under the top bar that every other tab has. Left to choose, iOS 26 draws a hard
/// edged bar on Home, because its header sits in the bar without glass.
private struct SoftTopEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
    }
}

/// The wave mark and the Replay badge. They leave the top bar as the page scrolls up and come back
/// at its top.
private struct HomeHeader: View {
    let state: DetailBarState
    let badge: ReplayYearBadge?
    let onReplay: () -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = !state.scrolled
        HStack(alignment: .center, spacing: 14) {
            WaveMark(height: 31, tint: .primary)
            if let badge {
                ReplayYearButton(badge: badge, height: 22, visible: shown, onOpen: onReplay)
            }
        }
        .fixedSize()
        .opacity(shown ? 1 : 0)
        .animation(reduceMotion || settings.reduceAnimation ? nil : .easeInOut(duration: 0.2), value: shown)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
    }
}
