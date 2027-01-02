import BitChordCore
import Foundation
import Observation
import PlaybackQueue
import UIKit

// Ports MainActivity.kt's navigation state: the selected tab, what is open over each tab, the
// sheets, Now Playing, and the tab handler that clears every overlay (`onTabSelected`).

/// The app's navigation: one NavigationStack path per tab, one sheet, Now Playing.
@MainActor
@Observable
final class AppRouter {
    var selectedTab: AppTab = .home
    /// Last non-Search tab so tapping Back from an empty Search returns the user where they came from.
    private(set) var previousNonSearchTab: AppTab = .home
    /// Each tab's pushed pages. Kept per tab so switching tabs and back keeps your place.
    var paths: [AppTab: [AppRoute]] = [:]
    var sheet: AppSheet?
    /// Active browse id whose release-detail inline list search bar is expanded from the top bar.
    var detailSearchingBrowseId: String?
    var detailReorderingBrowseId: String?
    /// Screen-space frame of the card or button that triggered `.browseActions` or `.songActions`.
    private(set) var menuSourceFrame: CGRect?
    private(set) var menuShowsPreviewCard = true
    @ObservationIgnored private var armedMenuSourceFrame: CGRect?
    @ObservationIgnored private var armedMenuShowsPreviewCard = true
    let nowPlaying = PlayerDock()
    @ObservationIgnored private var deferredSheetTask: Task<Void, Never>?
    @ObservationIgnored private var trackLinkTask: Task<Void, Never>?

    /// A search the Search tab should run (a deep link, "Hey Siri, play …", an artist chip).
    /// SearchScreen takes it and clears it.
    var pendingSearch: PendingSearch?
    /// Bumped every time the Search tab is tapped: the field resets and takes focus, as on
    /// Android ("every search tab tap resets the field, focuses it, and opens the keyboard").
    private(set) var searchFocusRequest = 0
    /// A party invite waiting for the Listen Together screen to offer joining it.
    var pendingPartyInvite: ParsedInvite?

    struct PendingSearch: Hashable {
        var query: String
        /// Start the best match rather than showing the list (a spoken request).
        var play: Bool
    }

    struct ParsedInvite: Hashable {
        var code: String
        var server: String?
    }

    /// Opens a web page outside the app (a shared link's "Playing from").
    @ObservationIgnored var openExternalURL: @MainActor (URL) -> Void = { UIApplication.shared.open($0) }

    init() {}

    /// The path of `tab`, bindable for its NavigationStack.
    func path(for tab: AppTab) -> [AppRoute] {
        paths[tab] ?? []
    }

    func setPath(_ path: [AppRoute], for tab: AppTab) {
        paths[tab] = path
        if tab == selectedTab, path.last?.browseId != detailReorderingBrowseId {
            detailReorderingBrowseId = nil
        }
        if tab == selectedTab, let active = detailSearchingBrowseId {
            let stillOnRoute = switch path.last {
            case .album(let id, _), .playlist(let id, _): id == active
            default: false
            }
            if !stillOnRoute { detailSearchingBrowseId = nil }
        }
    }

    /// The tab bar: selects `tab`. Tapping the tab already showing pops it to its root, as iOS
    /// does; tapping Search always resets and focuses its field.
    func select(_ tab: AppTab) {
        if tab != selectedTab, selectedTab != .search {
            previousNonSearchTab = selectedTab
        }
        // Search always starts fresh, as Android's tab handler does: a page pushed over the last
        // search is not where tapping Search should land you.
        if tab == selectedTab || tab == .search {
            paths[tab] = []
        }
        selectedTab = tab
        detailSearchingBrowseId = nil
        detailReorderingBrowseId = nil
        if tab == .search { searchFocusRequest += 1 }
    }

    /// Leaves the Search tab back to whichever non-Search tab was active before it.
    func leaveSearch() {
        let target = previousNonSearchTab == .search ? .home : previousNonSearchTab
        paths[.search] = []
        detailSearchingBrowseId = nil
        selectedTab = target
    }

    /// A card opens its playlist first. The playlist's own menus edit the current page.
    func startPlaylistReorder(_ item: BrowseItem) {
        if paths[selectedTab]?.last?.browseId != item.browseId {
            open(.playlist(browseId: item.browseId, seed: item))
        }
        detailSearchingBrowseId = nil
        detailReorderingBrowseId = item.browseId
    }

    /// Pushes `route` on the current tab.
    func open(_ route: AppRoute) {
        detailSearchingBrowseId = nil
        paths[selectedTab, default: []].append(route)
    }

    /// Pushes `route` on `tab`, switching to it.
    func open(_ route: AppRoute, in tab: AppTab) {
        detailSearchingBrowseId = nil
        selectedTab = tab
        paths[tab, default: []].append(route)
    }

    func armMenuSourceFrame(_ frame: CGRect, showsPreviewCard: Bool = true) {
        guard !frame.isEmpty else { return }
        armedMenuSourceFrame = frame
        armedMenuShowsPreviewCard = showsPreviewCard
    }

    func present(_ sheet: AppSheet, sourceFrame: CGRect? = nil, showsPreviewCard: Bool = true) {
        deferredSheetTask?.cancel()
        deferredSheetTask = nil
        if let sourceFrame, !sourceFrame.isEmpty {
            menuSourceFrame = sourceFrame
            menuShowsPreviewCard = showsPreviewCard
            armedMenuSourceFrame = nil
            armedMenuShowsPreviewCard = true
        } else if sheet.supportsMenuAnchor {
            menuSourceFrame = armedMenuSourceFrame
            menuShowsPreviewCard = armedMenuShowsPreviewCard
            armedMenuSourceFrame = nil
            armedMenuShowsPreviewCard = true
        } else {
            menuSourceFrame = nil
            menuShowsPreviewCard = true
            armedMenuSourceFrame = nil
            armedMenuShowsPreviewCard = true
        }
        self.sheet = sheet
    }

    /// Presents `sheet` after any currently active popover or modal finishes dismissing, preventing
    /// UIKit from dropping the presentation when a caller closes itself in the same turn.
    func presentAfterTransition(_ sheet: AppSheet) {
        deferredSheetTask?.cancel()
        armedMenuSourceFrame = nil
        armedMenuShowsPreviewCard = true
        menuSourceFrame = nil
        menuShowsPreviewCard = true
        self.sheet = nil
        deferredSheetTask = Task { @MainActor [weak self] in
            // Allow SwiftUI to begin the outgoing popover/sheet dismissal before polling UIKit.
            try? await Task.sleep(for: .milliseconds(50))
            let deadline = ContinuousClock.now + .milliseconds(900)
            while ContinuousClock.now < deadline {
                guard !Task.isCancelled else { return }
                if !Self.hasActiveModalPresentation() { break }
                try? await Task.sleep(for: .milliseconds(40))
            }
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self else { return }
            self.sheet = sheet
            self.deferredSheetTask = nil
        }
    }

    func dismissSheet() {
        deferredSheetTask?.cancel()
        deferredSheetTask = nil
        armedMenuSourceFrame = nil
        armedMenuShowsPreviewCard = true
        menuSourceFrame = nil
        menuShowsPreviewCard = true
        sheet = nil
    }

    static func hasActiveModalPresentation() -> Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first
        return window?.rootViewController?.presentedViewController != nil
    }

    /// Settings, unless the tab already has it open: a second one is never stacked on the first.
    func openSettings() {
        if !path(for: selectedTab).contains(.settings) { open(.settings) }
    }

    func popToRoot() {
        detailSearchingBrowseId = nil
        paths[selectedTab] = []
    }

    /// The page "Playing from" goes back to (MainActivity's `onOpenPlaybackSource`).
    func openPlaybackSource(_ source: QueueSource) {
        nowPlaying.close()
        switch source.type {
        case .search:
            // Android only selects the tab. The title is the word "Search" (or a tapped recent's
            // own title), not a query to run again.
            selectedTab = .search
            paths[.search] = []
        case .home:
            selectedTab = .home
        case .explore:
            selectedTab = .explore
        case .history:
            returnTo(.history)
        case .replay:
            returnTo(.replay)
        case .sharedLink:
            // The id is a video id, not a browse id: Android sends it to the track's own page on
            // YouTube Music.
            guard let id = source.id, !id.isEmpty,
                  let url = URL(string: "https://music.youtube.com/watch?v=\(id)") else { return }
            openExternalURL(url)
        case .browse, .queue:
            guard let id = source.id, !id.isEmpty else { return }
            returnTo(AppRoute.browse(id))
        }
    }

    /// Goes back to `route` when it is already in this tab's history (usually the page a song was
    /// played from, right under the player) rather than stacking a second copy; opens it otherwise.
    private func returnTo(_ route: AppRoute) {
        if let index = paths[selectedTab]?.lastIndex(where: { $0.page == route.page }) {
            paths[selectedTab]?.removeSubrange((index + 1)...)
        } else {
            open(route)
        }
    }

    /// Routes a deep link. Playback requests go to `player` through `resolveTrack`, which looks
    /// the track up so it has a title and artwork before it starts.
    func handle(
        _ link: DeepLink,
        player: PlayerController?,
        resolveTrack: @escaping @MainActor (String) async -> Song?
    ) {
        // A song still being looked up must not play over what was asked for after it.
        trackLinkTask?.cancel()
        switch link {
        case .page(let browseId):
            nowPlaying.close()
            sheet = nil
            open(AppRoute.browse(browseId))
        case .route(let route):
            nowPlaying.close()
            sheet = nil
            // A screen link arriving while its page is already on top (a Shortcut tapped twice)
            // must not stack a second copy of it.
            if paths[selectedTab]?.last?.page != route.page { open(route) }
        case .search(let query, let play):
            nowPlaying.close()
            sheet = nil
            if query.isEmpty {
                pendingSearch = nil
                select(.search)
                return
            }
            selectedTab = .search
            paths[.search] = []
            pendingSearch = PendingSearch(query: query, play: play)
        case .party(let code, let server):
            nowPlaying.close()
            sheet = nil
            pendingPartyInvite = ParsedInvite(code: code, server: server)
            if paths[selectedTab]?.last != .listenTogether { open(.listenTogether) }
        case .player:
            // The cover is presented by the same host as any sheet, and SwiftUI presents one thing
            // at a time: an open sheet would keep the player off the screen until it was dismissed.
            // Nothing to present, and the open sheet is left alone.
            if player?.currentSong != nil {
                sheet = nil
                nowPlaying.open()
            }
        case .audioOutput:
            present(.audioOutput)
        case .resume:
            player?.play()
        case .track(let videoId):
            sheet = nil
            trackLinkTask = Task { @MainActor in
                let song = await resolveTrack(videoId)
                guard !Task.isCancelled else { return }
                guard let song else {
                    player?.notice = QueueNotice(message: L10n.couldntOpenLink, symbol: AppSymbol.error)
                    return
                }
                player?.playSong(song, source: QueueSource(title: L10n.sharedLink, type: .sharedLink, id: videoId))
                self.nowPlaying.open()
            }
        }
    }
}
