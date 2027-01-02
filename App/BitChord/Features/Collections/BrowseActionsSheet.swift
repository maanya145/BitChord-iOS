import BitChordCore
import Integrations
import Canvas
import PlaybackQueue
import SwiftUI
import UIKit

/// The album or playlist menu (ports ui/components/BrowseActionsSheet.kt, with the callbacks
/// MainActivity.kt wires into it).
///
/// Opened from a release page's own More circle, a Search row's More action, a hold on a surface the
/// held menu (``browseContextMenu(_:)``, the same rows) has not reached yet, or that menu's Rename.
/// From a card: Play, Shuffle, Play next, Add to queue, Download all, Open, Share, Pin; from the page itself Play,
/// Shuffle and Open are the buttons beside the one that opened it, so they are left off. The
/// account's own playlists and those kept on this device add Rename (a panel in place) and Delete
/// (asked a second time, in place: the one loss in the app a second tap can't undo); a device
/// playlist also has Download all but no Share; a release downloaded whole adds Delete download.
/// A Spotify page's menu acts only on the rows already matched, shares Spotify's own link, has no
/// Pin, and offers Import (a YouTube Music playlist of it, in place) once every track is read.
/// Every row closes the menu first — the tracks may still have to be fetched.
struct BrowseActionsSheet: View {
    let item: BrowseItem
    var showsHeader: Bool = true
    var embeddedInOverlay: Bool = false

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var confirmingDelete = false
    @State private var confirmingDeleteDownload = false
    /// The Spotify page's tracks, once Import is chosen: the import form shows in place.
    @State private var importing: SpotifyPlaylistImporter.Playlist?

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    /// Rows supplied by an open page or a held Local Music group.
    private var context: [Song]? {
        guard let pending = store.pageMenuContext, pending.browseId == item.browseId else { return nil }
        return pending.songs
    }

    /// False when opened from the page it would navigate to (BrowseTarget's `fromCard`).
    private var fromCard: Bool { context == nil }
    private var localGroup: Bool { item.browseId == LocalBrowseID.all && context != nil }
    private var songs: [Song] { context ?? [] }
    private var pageSort: SongSort { fromCard ? .default : settings.detailSongSort(for: item.browseId) }
    private var remote: Bool { !LocalBrowseID.isLocal(item.browseId) }
    /// Whose playlist this is, read live: only a playlist the account made can be edited or deleted,
    /// and the answer for a card arrives after the sheet is up.
    private var playlist: UserPlaylist? {
        store.service.isSignedIn ? store.editablePlaylist(item.browseId) : nil
    }
    /// A playlist kept on this device: the listener's to rename and delete, signed in or out.
    private var device: DevicePlaylist? { store.devicePlaylists.playlists.first { $0.browseId == item.browseId } }
    private var pinnableId: String? { item.type == .playlist && !SpotifyPage.isPage(item.browseId) ? item.browseId : nil }
    private var shareURL: URL? {
        if SpotifyPage.isPage(item.browseId) { return SpotifyPage.shareURL(item.browseId) }
        guard item.type == .album || item.type == .playlist else { return nil }
        return DetailText.shareURL(browseId: item.browseId, type: item.type)
    }
    private var downloadId: String? { store.service.downloadRecordId(for: item.browseId) }

    /// `renaming` opens on the rename form: the held menu's Rename, since a menu has no room for a
    /// text field. Back from the form shows the rows.
    init(item: BrowseItem, renaming: Bool = false) {
        self.item = item
        _renaming = State(initialValue: renaming)
    }

    init(item: BrowseItem, embeddedInOverlay: Bool) {
        self.init(item: item)
        showsHeader = !embeddedInOverlay
        self.embeddedInOverlay = embeddedInOverlay
    }

    var body: some View {
        Group {
            if let importing {
                SpotifyImportSheet(playlist: importing)
            } else if renaming, let playlist {
                RenamePlaylistForm(playlist: playlist, onBack: { renaming = false }) { name in
                    close()
                    Task { await store.renamePlaylist(playlist, to: name) }
                }
            } else if renaming, let device {
                // The form takes a YouTube playlist; Android hands it the same wrapper.
                RenamePlaylistForm(playlist: UserPlaylist(playlistId: device.id, title: device.title, subtitle: "", thumbnailUrl: nil),
                                   onBack: { renaming = false }) { name in
                    close()
                    store.renameDevicePlaylist(device.browseId, to: name)
                }
            } else {
                ScrollView {
                    VStack(spacing: 0) { rows }
                        .padding(.top, 12)
                        .padding(.bottom, 24)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDragIndicator(.visible)
        .onDisappear {
            store.pageMenuContext = nil
        }
        .task(id: item.browseId) {
            guard !localGroup else { return }
            await store.loadPlaylistsIfNeeded()
            await store.resolvePlaylistOwnership(item.browseId)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.browseActions")
        .inAppLayoutDirection()
    }

    @ViewBuilder
    private var rows: some View {
        if showsHeader || localGroup {
            BrowseSheetHeader(item: item, songCount: songs.count)
            SheetDivider()
        }
        if !fromCard { addToPlaylistsRow }
        if fromCard || localGroup {
            SheetActionRow(symbol: AppSymbol.play, label: L10n.play, identifier: "browseActions.play") {
                let ordered = localGroup
                act { tracks in
                    if ordered { player.queue.setShuffleForNextQueue(false) }
                    player.play(tracks, startAt: 0, source: source)
                }
            }
            SheetActionRow(symbol: AppSymbol.shuffle, label: L10n.shuffle, identifier: "browseActions.shuffle") {
                // Shuffle goes on before the queue is built, so it is built shuffled.
                act { player.shufflePlay($0, source: source) }
            }
            if embeddedInOverlay { overlayDivider }
        }
        if fromCard { addToPlaylistsRow }
        SheetActionRow(symbol: AppSymbol.playNext, label: L10n.playNext, identifier: "browseActions.playNext") {
            act { player.playNext($0) }
        }
        SheetActionRow(symbol: AppSymbol.addToQueue, label: L10n.addToQueue, identifier: "browseActions.addToQueue") {
            act { player.addToQueue($0) }
        }
        if remote || device != nil {
            downloadAllRow
        }
        if remote, item.type == .playlist, !SpotifyPage.isPage(item.browseId) {
            autoSyncRow
        }
        if store.isPlaylistReorderable(item.browseId), context == nil || songs.count >= 2 {
            SheetActionRow(symbol: "arrow.up.and.down.text.horizontal", label: L10n.reorderSongs, identifier: "browseActions.reorder") {
                close()
                model.router.startPlaylistReorder(item)
            }
        }
        if let playlist, let listener = store.service.listenerKey, store.service.playlistEditor != nil {
            SheetActionRow(symbol: "pencil", label: L10n.tr("edit_playlist"), identifier: "browseActions.editPlaylist") {
                close()
                model.router.presentAfterTransition(.editPlaylist(playlist, listener: listener))
            }
        }
        if let playlist = store.spotifyPlaylist(item.browseId) {
            SheetActionRow(symbol: AppSymbol.playlistAdd, label: L10n.spotifyImportTitle, identifier: "browseActions.spotifyImport") {
                importing = playlist
            }
        }
        if fromCard {
            SheetActionRow(symbol: AppSymbol.chevronRight, label: DetailText.openLabel(of: item.type), identifier: "browseActions.open") {
                close()
                model.router.open(AppRoute.item(item))
            }
        }
        if remote, let url = shareURL {
            ShareLink(item: url, subject: Text(item.title)) {
                SheetActionRowLabel(symbol: AppSymbol.share, label: L10n.share)
            }
            .buttonStyle(SheetRowButtonStyle())
            .accessibilityIdentifier("browseActions.share")
        }
        if let pinnableId {
            let pinned = settings.pinnedPlaylists.contains(pinnableId)
            SheetActionRow(symbol: pinned ? "pin.slash" : AppSymbol.pin, label: pinned ? L10n.unpin : L10n.pin, identifier: "browseActions.pin") {
                // Pinning touches only this device's Library order, never the account. Past the cap
                // it is refused rather than evicting a pin made on purpose.
                let nowPinned = settings.togglePinnedPlaylist(pinnableId)
                if !nowPinned && !pinned {
                    player.notice = QueueNotice(message: L10n.pinnedPlaylistLimit(AppSettings.maxPinnedPlaylists), symbol: AppSymbol.pin)
                }
                close()
            }
        }
        if playlist != nil || device != nil {
            SheetActionRow(symbol: "pencil", label: L10n.rename, identifier: "browseActions.rename") {
                confirmingDelete = false
                confirmingDeleteDownload = false
                renaming = true
            }
            if confirmingDelete {
                SheetActionRow(symbol: "trash.fill", label: L10n.deletePlaylistConfirmation(item.title), tint: .red,
                               identifier: "browseActions.confirmDelete") {
                    if let device {
                        close()
                        store.deleteDevicePlaylist(device.browseId)
                    } else if let playlist {
                        close()
                        Task { await store.deletePlaylist(playlist) }
                    }
                }
            } else {
                SheetActionRow(symbol: "trash", label: L10n.deletePlaylist, identifier: "browseActions.delete") {
                    withAnimation { confirmingDelete = true }
                }
            }
        }
        if let downloadId {
            if confirmingDeleteDownload {
                SheetActionRow(symbol: "trash.fill", label: L10n.deleteDownloadConfirmation(item.title), tint: .red,
                               identifier: "browseActions.confirmDeleteDownload") {
                    close()
                    store.service.deleteDownloadedCollection(downloadId)
                }
            } else {
                SheetActionRow(symbol: "trash", label: L10n.deleteDownload, identifier: "browseActions.deleteDownload") {
                    withAnimation { confirmingDeleteDownload = true }
                }
            }
        } else if store.service.localPlaylist(item.browseId) != nil {
            if confirmingDelete {
                SheetActionRow(symbol: "trash.fill", label: L10n.deletePlaylistConfirmation(item.title), tint: .red,
                               identifier: "browseActions.confirmDeleteLocalPlaylist") {
                    close()
                    store.deleteLocalPlaylist(item.browseId)
                }
            } else {
                SheetActionRow(symbol: "trash", label: L10n.deletePlaylist, identifier: "browseActions.deleteLocalPlaylist") {
                    withAnimation { confirmingDelete = true }
                }
            }
        }
    }

    private var overlayDivider: some View {
        SheetDivider(color: Color.primary.opacity(0.09), vertical: 3)
            .padding(.horizontal, 18)
    }

    /// Add a release's tracks to the signed-in account's playlists. The menu closes and fetches
    /// tracks for a card that has no page context. The picker opens only when tracks are available.
    @ViewBuilder
    private var addToPlaylistsRow: some View {
        if item.type == .album || item.type == .playlist,
           remote, !SpotifyPage.isPage(item.browseId), store.service.isSignedIn {
            SheetActionRow(symbol: AppSymbol.playlistAdd, label: L10n.addToPlaylist, identifier: "browseActions.addToPlaylist") {
                act { tracks in
                    guard !tracks.isEmpty else { return }
                    model.router.present(.playlistPicker(tracks))
                }
            }
        }
    }

    /// Says which of the three it is — this is where a release is downloaded from, and a menu that
    /// can't say "already on the device" leaves the question open. The tap is live in every state:
    /// the queue leaves a saved, queued or running track alone.
    private var downloadAllRow: some View {
        let service = store.service
        let waiting = service.releaseIsDownloading(item.browseId)
        // Every one of its tracks saved; unknown (not "no") for a card whose page was never opened.
        let downloaded = !waiting && !songs.isEmpty && songs.allSatisfy { service.isDownloaded($0.videoId) }
        return SheetActionRow(
            symbol: waiting ? AppSymbol.clock : downloaded ? AppSymbol.check : AppSymbol.download,
            label: L10n.downloadAll,
            value: waiting ? L10n.downloading : downloaded ? L10n.downloaded : nil,
            identifier: "browseActions.downloadAll"
        ) {
            if SpotifyPage.isPage(item.browseId) {
                let sort = pageSort
                let model = model
                let session = model.settings.spotifySpdcToken
                let store = store
                close()
                Task {
                    await store.downloadSpotifyPlaylist(item, sort: sort) {
                        model.settings.spotifySpdcToken == session
                    }
                }
            } else {
                act { store.downloadAll($0, item: item) }
            }
        }
    }

    private var autoSyncRow: some View {
        let synced = settings.autoSyncPlaylists && settings.isPlaylistSynced(item.browseId)
        return SheetActionRow(
            symbol: "arrow.triangle.2.circlepath",
            label: L10n.autoSyncPlaylist,
            value: synced ? L10n.enabled : L10n.off,
            tint: synced ? Color.accentColor : nil,
            identifier: "browseActions.autoSync"
        ) {
            Haptics.shared.play(synced ? .toggleOff : .toggleOn)
            if synced {
                settings.setPlaylistSynced(item.browseId, synced: false)
            } else {
                settings.autoSyncPlaylists = true
                settings.setPlaylistSynced(item.browseId, synced: true)
            }
            close()
        }
    }

    private var source: QueueSource {
        QueueSource(title: item.title, type: .browse, id: item.browseId)
    }

    /// Closes the menu, then hands `action` the release's tracks (fetched first for a card).
    private func act(_ action: @escaping ([Song]) -> Void) {
        let known = songs
        let sort = pageSort
        close()
        Task {
            switch await store.songs(for: item, known: known, sort: sort) {
            case .success(let tracks): action(tracks)
            case .failure(let error): store.notify(error.text, AppSymbol.error)
            }
        }
    }

    private func close() {
        model.router.dismissSheet()
        dismiss()
    }
}

/// Which release the sheet is about: the same row the card was (BrowseActionsSheet.kt's
/// BrowseSheetHeader). A card with no subtitle says what kind of thing it is, or failing that how
/// many tracks it has.
struct BrowseSheetHeader: View {
    let item: BrowseItem
    let songCount: Int

    var body: some View {
        HStack(spacing: 14) {
            ArtworkImage(item.thumbnailUrl, pixels: ArtworkSize.row, cornerRadius: item.type == .artist ? 26 : AppTheme.artCorner)
                .artworkFrame(52, cornerRadius: item.type == .artist ? 26 : AppTheme.artCorner)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(CollectionsType.title)
                    .lineLimit(1)
                Text(subtitle)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var subtitle: String {
        if !item.subtitle.isEmpty { return item.subtitle }
        if let noun = DetailText.label(of: item.type) { return noun.capitalized(with: LanguageBundle.locale) }
        return songCount > 0 ? L10n.songCountPlural(songCount) : ""
    }
}

final class MenuFrameBox {
    var rect: CGRect = .zero
}

/// Button that captures its screen frame and arms `AppRouter` immediately before running `action`.
struct MenuAnchorButton<Label: View>: View {
    var showsPreviewCard: Bool = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @Environment(AppRouter.self) private var router: AppRouter?
    @State private var frameBox = MenuFrameBox()

    var body: some View {
        Button {
            router?.armMenuSourceFrame(frameBox.rect, showsPreviewCard: showsPreviewCard)
            action()
        } label: {
            label()
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
            frameBox.rect = rect
        }
    }
}

/// The release menu a button opens (Android's `IosMenuPopover`), over the page it belongs to. A hold
/// opens the system's menu instead (``browseContextMenu(_:)``).
struct FrostedBrowseMenuOverlay: View {
    let item: BrowseItem
    var sourceFrame: CGRect? = nil
    var isExpanded: Bool = true
    var onDismiss: (() -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var measuredCardSize: CGSize = .zero
    @State private var measuredMenuSize: CGSize = .zero

    private static let signatureStationTitles: Set<String> = [
        "my supermix", "discover mix", "new release mix", "replay mix", "archive mix", "liked music",
    ]

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var reduceMotion: Bool { settings.reduceAnimation || systemReduceMotion }
    private var isFromCard: Bool {
        guard let pending = store.pageMenuContext else { return true }
        return pending.browseId != item.browseId
    }
    private var isSignatureStation: Bool {
        Self.signatureStationTitles.contains(item.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    var body: some View {
        let dark = colorScheme == .dark
        let reduceBlur = settings.reduceDynamicBlur
        GeometryReader { proxy in
            let overlayGlobal = proxy.frame(in: .global)
            let localAnchor = sourceFrame.flatMap { rect -> CGRect? in
                guard !rect.isEmpty else { return nil }
                return CGRect(
                    x: rect.minX - overlayGlobal.minX,
                    y: rect.minY - overlayGlobal.minY,
                    width: rect.width,
                    height: rect.height
                )
            }
            let layout = FrostedMenuPlacement.compute(
                containerSize: proxy.size,
                safeInsets: proxy.safeAreaInsets,
                anchor: localAnchor,
                hasCard: isFromCard,
                isStation: isSignatureStation,
                measuredCard: measuredCardSize,
                measuredMenu: measuredMenuSize
            )

            ZStack(alignment: .topLeading) {
                Color.black.opacity(dark ? 0.30 : 0.14)
                    .opacity(isExpanded ? 1 : 0)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { dismissOverlay() }

                if isFromCard {
                    let initialCardScale: CGFloat = localAnchor != nil ? 0.94 : 0.84
                    cardPreview(dark: dark, reduceBlur: reduceBlur, stationSide: layout.stationSide, maxWidth: layout.menuWidth)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                            if size.width > 0, size.height > 0 { measuredCardSize = size }
                        }
                        .scaleEffect(isExpanded || reduceMotion ? 1.0 : initialCardScale, anchor: .center)
                        .opacity(isExpanded ? 1 : 0)
                        .offset(
                            x: isExpanded || reduceMotion ? 0 : layout.travelDx,
                            y: isExpanded || reduceMotion ? 0 : layout.travelDy
                        )
                        .position(x: layout.cardCenterX, y: layout.cardCenterY)
                }

                menuPanel(dark: dark, reduceBlur: reduceBlur, width: layout.menuWidth, maxHeight: layout.maxMenuHeight)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        if size.width > 0, size.height > 0 { measuredMenuSize = size }
                    }
                    .scaleEffect(
                        isExpanded || reduceMotion ? 1.0 : 0.56,
                        anchor: UnitPoint(x: layout.alignEnd ? 1 : 0, y: layout.menuBelow ? 0 : 1)
                    )
                    .opacity(isExpanded ? 1 : 0)
                    .offset(
                        x: isExpanded || reduceMotion ? 0 : layout.travelDx,
                        y: isExpanded || reduceMotion ? 0 : layout.travelDy
                    )
                    .position(x: layout.menuCenterX, y: layout.menuCenterY)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .inAppLayoutDirection()
        .accessibilityAction(.escape) { dismissOverlay() }
    }

    @ViewBuilder
    private func cardPreview(dark: Bool, reduceBlur: Bool, stationSide: CGFloat, maxWidth: CGFloat) -> some View {
        let plateShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let rimColor = dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
        Button {
            dismissOverlay()
            router.open(AppRoute.item(item))
        } label: {
            if isSignatureStation {
                stationPreview(side: stationSide)
                    .padding(6)
                    .background { smokedGlassSurface(shape: plateShape, dark: dark, reduceBlur: reduceBlur) }
                    .clipShape(plateShape)
                    .overlay(plateShape.strokeBorder(rimColor, lineWidth: 0.65))
            } else {
                releasePreview(shape: plateShape, dark: dark, reduceBlur: reduceBlur, maxWidth: maxWidth)
            }
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.46), radius: 22, y: 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.title)
    }

    private func stationPreview(side: CGFloat) -> some View {
        let tileShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Color(.secondarySystemFill)
            .frame(width: side, height: side)
            .overlay {
                ArtworkImage(item.thumbnailUrl, pixels: 48, cornerRadius: 0)
                    .scaleEffect(1.5)
                    .blur(radius: 24, opaque: true)
                    .clipped()
            }
            .overlay { Color.black.opacity(0.18) }
            .overlay {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    WaveMark(height: side * 0.27, tint: .white)
                    Spacer(minLength: 0)
                    Text(item.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 9)
                }
            }
            .clipShape(tileShape)
    }

    private func releasePreview(shape: RoundedRectangle, dark: Bool, reduceBlur: Bool, maxWidth: CGFloat) -> some View {
        HStack(spacing: 12) {
            ArtworkImage(item.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: 10)
                .artworkFrame(72, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(CollectionsType.title)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(10)
        .frame(width: maxWidth, alignment: .leading)
        .background { smokedGlassSurface(shape: shape, dark: dark, reduceBlur: reduceBlur) }
        .clipShape(shape)
        .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08), lineWidth: 0.65))
    }

    private func menuPanel(dark: Bool, reduceBlur: Bool, width: CGFloat, maxHeight: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        let rimColor = dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)

        return BrowseActionsSheet(item: item, embeddedInOverlay: true)
            .frame(width: width)
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .background { smokedGlassSurface(shape: shape, dark: dark, reduceBlur: reduceBlur) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(rimColor, lineWidth: 0.65))
            .shadow(color: .black.opacity(0.48), radius: 26, y: 14)
    }

    @ViewBuilder
    private func smokedGlassSurface(shape: RoundedRectangle, dark: Bool, reduceBlur: Bool) -> some View {
        FrostedMenuSurface(shape: shape, dark: dark, reduceBlur: reduceBlur)
    }

    private func dismissOverlay() {
        if let onDismiss {
            onDismiss()
        } else {
            router.dismissSheet()
        }
    }
}

/// Smoked dark/light glass plate shared by floating browse and song context menus.
struct FrostedMenuSurface: View {
    var glass = GlassAppearance()
    let shape: RoundedRectangle
    let dark: Bool
    let reduceBlur: Bool

    var body: some View {
        let solid = reduceBlur || glass.solid
        let baseFill: Color = if dark {
            Color.black.opacity(solid ? 0.90 : 0.48)
        } else {
            Color.white.opacity(solid ? 0.94 : 0.72)
        }
        if solid {
            shape.fill(baseFill)
        } else {
            shape.fill(.regularMaterial).overlay(shape.fill(baseFill))
        }
    }
}

struct FrostedMenuPlacement {
    let stationSide: CGFloat
    let menuWidth: CGFloat
    let maxMenuHeight: CGFloat
    let cardCenterX: CGFloat
    let cardCenterY: CGFloat
    let menuCenterX: CGFloat
    let menuCenterY: CGFloat
    let alignEnd: Bool
    let menuBelow: Bool
    let travelDx: CGFloat
    let travelDy: CGFloat

    static func compute(
        containerSize: CGSize,
        safeInsets: EdgeInsets,
        anchor: CGRect?,
        hasCard: Bool,
        isStation: Bool,
        measuredCard: CGSize,
        measuredMenu: CGSize,
        preferredMenuWidth: CGFloat = 268
    ) -> FrostedMenuPlacement {
        let width = max(containerSize.width, 320)
        let height = containerSize.height
        let margin: CGFloat = 16
        let gap: CGFloat = 10
        let safeTop = safeInsets.top + 10
        let safeBottom = height - safeInsets.bottom - 10
        let menuWidth = min(preferredMenuWidth, max(236, width - margin * 2))

        let stationSide: CGFloat = if isStation, let anchor, anchor.width >= 88 {
            min(148, max(108, anchor.width))
        } else {
            118
        }
        let fallbackCard = isStation
            ? CGSize(width: stationSide + 12, height: stationSide + 12)
            : CGSize(width: menuWidth, height: 92)
        let cardSize = measuredCard.width > 0 && measuredCard.height > 0 ? measuredCard : fallbackCard
        let maxMenuHeight = max(0, safeBottom - safeTop - (hasCard ? cardSize.height + gap : 0))
        let estMenuHeight = measuredMenu.height > 0 ? min(measuredMenu.height, maxMenuHeight) : min(420, maxMenuHeight)

        guard let anchor, !anchor.isEmpty else {
            let groupHeight = (hasCard ? cardSize.height + gap : 0) + estMenuHeight
            let startY = min(
                max(safeTop, (height - groupHeight) / 2),
                max(safeTop, safeBottom - groupHeight)
            )
            let groupLeading = max(margin, (width - menuWidth) / 2)
            let cardX = groupLeading + cardSize.width / 2
            let cardY = startY + cardSize.height / 2
            let menuY = (hasCard ? startY + cardSize.height + gap : startY) + estMenuHeight / 2
            return FrostedMenuPlacement(
                stationSide: stationSide,
                menuWidth: menuWidth,
                maxMenuHeight: maxMenuHeight,
                cardCenterX: cardX,
                cardCenterY: cardY,
                menuCenterX: groupLeading + menuWidth / 2,
                menuCenterY: menuY,
                alignEnd: false,
                menuBelow: true,
                travelDx: 0,
                travelDy: 14
            )
        }

        let cardLeft = min(
            max(margin, anchor.midX - cardSize.width / 2),
            max(margin, width - margin - cardSize.width)
        )
        let idealTop = min(
            max(safeTop, anchor.minY - (isStation ? 6 : 4)),
            max(safeTop, safeBottom - cardSize.height)
        )

        var cardTop = idealTop
        let menuBelow: Bool
        if !hasCard {
            let anchorAlignEnd = anchor.midX > width / 2
            let anchorBelow = anchor.midY < height / 2
            let rawLeft = anchorAlignEnd ? (anchor.maxX - menuWidth) : anchor.minX
            let anchoredMenuLeft = min(
                max(margin, rawLeft),
                max(margin, width - margin - menuWidth)
            )
            let anchoredMenuTop = anchorBelow
                ? min(max(safeTop, anchor.maxY + 8), max(safeTop, safeBottom - estMenuHeight))
                : max(safeTop, min(safeBottom - estMenuHeight, anchor.minY - 8 - estMenuHeight))
            return FrostedMenuPlacement(
                stationSide: stationSide,
                menuWidth: menuWidth,
                maxMenuHeight: maxMenuHeight,
                cardCenterX: width / 2,
                cardCenterY: height / 2,
                menuCenterX: anchoredMenuLeft + menuWidth / 2,
                menuCenterY: anchoredMenuTop + estMenuHeight / 2,
                alignEnd: anchorAlignEnd,
                menuBelow: anchorBelow,
                travelDx: 0,
                travelDy: 0
            )
        }
        if idealTop + cardSize.height + gap + estMenuHeight <= safeBottom {
            menuBelow = true
        } else if idealTop - gap - estMenuHeight >= safeTop {
            menuBelow = false
        } else {
            menuBelow = true
            cardTop = max(safeTop, safeBottom - estMenuHeight - gap - cardSize.height)
        }

        let cardCenterX = cardLeft + cardSize.width / 2
        let cardCenterY = cardTop + cardSize.height / 2
        let alignEnd = cardCenterX > width / 2
        let rawMenuLeft = alignEnd ? (cardLeft + cardSize.width - menuWidth) : cardLeft
        let menuLeft = min(
            max(margin, rawMenuLeft),
            max(margin, width - margin - menuWidth)
        )
        let menuTop = menuBelow ? (cardTop + cardSize.height + gap) : (cardTop - gap - estMenuHeight)

        return FrostedMenuPlacement(
            stationSide: stationSide,
            menuWidth: menuWidth,
            maxMenuHeight: maxMenuHeight,
            cardCenterX: cardCenterX,
            cardCenterY: cardCenterY,
            menuCenterX: menuLeft + menuWidth / 2,
            menuCenterY: menuTop + estMenuHeight / 2,
            alignEnd: alignEnd,
            menuBelow: menuBelow,
            travelDx: anchor.midX - cardCenterX,
            travelDy: anchor.midY - cardCenterY
        )
    }
}
