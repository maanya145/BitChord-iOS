import BitChordCore
import Downloads
import Foundation
import Observation

// The state LocalMusicScreen.kt kept in `remember` blocks — which tab is up, the filter, the
// Downloads folder's long-press selection and the artist/album drill-down — with the rules its
// click handlers applied, pulled out of the view so they can be tested.

/// Strings the Downloads screens need that Android had no resource for (Downloads.xcstrings).
enum DownloadsText {
    static func tr(_ key: String) -> String {
        LanguageBundle.text(key, table: "Downloads")
    }

    static var noDownloadedTracks: String { tr("no_downloaded_tracks") }
    static var offlineBackup: String { tr("offline_backup") }
    static var offlineBackupSubtitle: String { tr("offline_backup_subtitle") }
    static var offlineBackupEmpty: String { tr("offline_backup_empty") }
    static var showCacheFolder: String { tr("show_cache_folder") }
    static var showCacheFolderSubtitle: String { tr("show_cache_folder_subtitle") }
    static var sortQualityDesc: String { tr("sort_quality_desc") }
    static var sortCustom: String { tr("sort_custom") }
    static var customReorder: String { tr("custom_reorder") }
    static var viewQuality: String { tr("view_quality") }
    static var importAudioFiles: String { tr("import_audio_files") }
    static var importShort: String { tr("import_short") }
    static var linkFolder: String { tr("link_folder") }
    static var folderPickerHint: String { tr("folder_picker_hint") }
    static var changeLinkedFolder: String { tr("change_linked_folder") }
    static var syncLinkedFolder: String { tr("sync_linked_folder") }
    static var unlinkFolder: String { tr("unlink_folder") }
    static var localFolderSubtitle: String { tr("local_folder_subtitle") }
    static var appleMusicLibrary: String { tr("apple_music_library") }
    static var appleMusicLibrarySubtitle: String { tr("apple_music_library_subtitle") }
    static var mediaLibraryDenied: String { tr("media_library_denied") }
    static var localSyncUpToDate: String { tr("local_sync_up_to_date") }
    static var openIosSettings: String { tr("open_ios_settings") }

    static func linkedFolderTitle(_ name: String) -> String { L10n.localFolderLinkedName(name) }
    static func localSyncAdded(_ count: Int) -> String { L10n.localSyncSongsAdded(count) }
    static func linkedFolderUnreadable(_ name: String) -> String { L10n.localFolderOpenFailed(name) }
}

/// What one LocalMusicScreen page is showing and what is selected on it.
@MainActor
@Observable
final class LocalMusicState {
    /// Only Local Music includes playlists and directories.
    enum Tab: Int, CaseIterable, Identifiable {
        case songs, artists, albums, playlists, folders
        static let basic: [Self] = [.songs, .artists, .albums]
        var id: Int { rawValue }

        var title: String {
            switch self {
            case .songs: return L10n.songs
            case .artists: return L10n.artists
            case .albums: return L10n.albums
            case .playlists: return L10n.playlists
            case .folders: return L10n.folders
            }
        }

        /// Rounded.MusicNote / Person / Album.
        var symbol: String {
            switch self {
            case .songs: return "music.note"
            case .artists: return "person.fill"
            case .albums: return "square.stack.fill"
            case .playlists: return "music.note.list"
            case .folders: return "folder.fill"
            }
        }
    }

    /// The inline song list for one artist or album, slid in over the tab content.
    struct DrillDown: Equatable {
        var label: String
        var songs: [Song]
        /// The release's own cover. Only a downloaded album or playlist has one worth showing — a
        /// tag-derived grouping's "artwork" is just whichever of its rows happened to be first.
        var artworkUrl: String?
        var playlistID: String? = nil
        var isLikedMusic: Bool { playlistID == LocalPlaylistStore.DevicePlaylist.likedID }
        var folderParent: String? = nil
        var isArtist = false
    }

    /// Whether this is the Downloads folder, where holding a row selects it.
    let isDownloads: Bool

    var tab: Tab = .songs
    /// Narrows whichever tab is showing — songs by title/artist/album, artists and albums by name.
    var query = ""
    private(set) var selectedIds: Set<String> = []
    /// Kept separately from the tracks selected: different albums can share tracks, so inferring an
    /// album's selection from its track ids made one held playlist appear to select unrelated albums.
    private var selectedAlbums: [String: Set<String>] = [:]
    /// Tracks chosen one by one, which stay selected when a release holding them is deselected.
    private var pickedIds: Set<String> = []
    private(set) var drillDown: DrillDown?
    private(set) var playlistID: String?
    private(set) var folderID: String?

    func openPlaylist(_ id: String) {
        drillDown = nil
        playlistID = id
    }

    init(isDownloads: Bool) {
        self.isDownloads = isDownloads
    }

    /// Deselect All keeps song taps in selection mode until the listener cancels.
    private(set) var isSelecting = false
    var inDrillDown: Bool { drillDown != nil || playlistID != nil || folderID != nil }

    /// A tab tap: switches, and always leaves a drill-down.
    func select(_ tab: Tab) {
        self.tab = tab
        leaveDrillDown()
    }

    func leaveDrillDown() {
        folderID = nil
        playlistID = nil
        drillDown = nil
    }

    /// Back (Android's BackHandlers): clears a selection first, then leaves a drill-down. False when
    /// there was nothing to undo and the page itself should close.
    func back() -> Bool {
        if isSelecting {
            clearSelection()
            return true
        }
        if inDrillDown {
            leaveDrillDown()
            return true
        }
        return false
    }

    func startSelection() {
        guard isDownloads else { return }
        isSelecting = true
    }

    func clearSelection() {
        isSelecting = false
        deselectAll()
    }

    func deselectAll() {
        selectedIds = []
        selectedAlbums = [:]
        pickedIds = []
    }

    func isSelected(_ song: Song) -> Bool { selectedIds.contains(song.videoId) }
    func isSelected(_ album: LocalAlbumGroup) -> Bool { selectedAlbums[album.key] != nil }

    func toggle(_ song: Song) {
        if selectedIds.contains(song.videoId) {
            selectedIds.remove(song.videoId)
            pickedIds.remove(song.videoId)
        } else {
            selectedIds.insert(song.videoId)
            pickedIds.insert(song.videoId)
        }
        if selectedIds.isEmpty { selectedAlbums = [:] }
    }

    func toggle(_ album: LocalAlbumGroup) {
        if selectedAlbums.removeValue(forKey: album.key) != nil {
            // A shared track stays selected as long as another selected release contains it.
            selectedIds = selectedAlbums.values.reduce(into: pickedIds) { $0.formUnion($1) }
            if selectedIds.isEmpty { clearSelection() }
        } else {
            _ = hold(album)
        }
    }

    // MARK: - Gestures

    /// A row tapped: while selecting it toggles, otherwise the caller plays. Returns true when the
    /// tap was taken as selection.
    func tap(_ song: Song) -> Bool {
        guard isSelecting else { return false }
        toggle(song)
        return true
    }

    /// A row held: in the Downloads folder that selects it (and, from the Songs tab, puts the page
    /// back on Songs out of any drill-down); elsewhere the caller opens the song menu. Returns true
    /// when the hold was taken as selection.
    func hold(_ song: Song, fromDrillDown: Bool) -> Bool {
        guard isDownloads else { return false }
        startSelection()
        selectedIds.insert(song.videoId)
        pickedIds.insert(song.videoId)
        if !fromDrillDown {
            tab = .songs
            leaveDrillDown()
        }
        return true
    }

    /// An album card tapped: toggles while selecting, otherwise drills in with the release's cover.
    func tap(_ album: LocalAlbumGroup) {
        if isSelecting {
            toggle(album)
        } else if album.folderParent != nil {
            folderID = album.key
        } else {
            drillDown = DrillDown(label: album.title, songs: album.songs, artworkUrl: album.thumbnailUrl)
        }
    }

    /// An album card held: selects every one of its tracks in the Downloads folder. False elsewhere,
    /// where the caller opens the album menu.
    func hold(_ album: LocalAlbumGroup) -> Bool {
        guard isDownloads else { return false }
        startSelection()
        let ids = Set(album.songs.map(\.videoId))
        selectedIds.formUnion(ids)
        selectedAlbums[album.key] = ids
        return true
    }

    /// An artist tapped: drills in. Artists have no cover of their own, so the header shows the
    /// person glyph.
    func open(_ artist: LocalArtistGroup) {
        drillDown = DrillDown(label: artist.name, songs: artist.songs, artworkUrl: nil, isArtist: true)
    }

    // MARK: - Selection bar

    func allSelected(of songs: [Song]) -> Bool {
        !songs.isEmpty && songs.allSatisfy { selectedIds.contains($0.videoId) }
    }

    func selectAll(_ songs: [Song], albums: [LocalAlbumGroup] = []) {
        startSelection()
        selectedIds = Set(songs.map(\.videoId))
        selectedAlbums = [:]
        pickedIds = albums.isEmpty ? selectedIds : []
        for album in albums { selectedAlbums[album.key] = Set(album.songs.map(\.videoId)) }
    }

    /// Exclude hidden search results and tracks outside the open album or artist.
    func selectionScope(_ listing: LocalMusicListing) -> [Song] {
        if let drillDown { return drillDown.songs }
        if tab == .albums { return listing.albums.flatMap(\.songs) }
        return listing.songs
    }

    func refreshSelection(available: [Song]) {
        let ids = Set(available.map(\.videoId))
        selectedIds.formIntersection(ids)
        pickedIds.formIntersection(ids)
        selectedAlbums = selectedAlbums.compactMapValues { tracks in
            let remaining = tracks.intersection(ids)
            return remaining.isEmpty ? nil : remaining
        }
        if var drill = drillDown {
            drill.songs.removeAll { !ids.contains($0.videoId) }
            drillDown = drill.songs.isEmpty ? nil : drill
            if drillDown == nil { clearSelection() }
        }
        if available.isEmpty { clearSelection() }
    }

    /// The selected rows, in `songs` order, and the selection cleared — what Delete and Upload hand on.
    func takeSelection(from songs: [Song]) -> [Song] {
        let chosen = songs.filter { selectedIds.contains($0.videoId) }
        clearSelection()
        return chosen
    }
}

/// The three tabs' contents for one folder, derived from its songs (LocalMusicScreen's `remember`
/// blocks over `sortedSongs` and `searchQuery`).
struct LocalMusicListing: Equatable {
    var sorted: [Song]
    var songs: [Song]
    var artists: [LocalArtistGroup]
    var albums: [LocalAlbumGroup]

    /// What the tabs are worked out from.
    struct Input: Equatable {
        var songs: [Song]
        var collections: [DownloadedCollection]
        var sort: LocalMusicSort
        var query: String
        var qualityOverrides: [String: LocalLibraryListing.QualityRank] = [:]
        var customOrder: [String] = []
    }

    init(songs all: [Song], collections: [DownloadedCollection], sort: LocalMusicSort, query: String,
         qualityOverrides: [String: LocalLibraryListing.QualityRank] = [:],
         customOrder: [String] = []) {
        sorted = LocalLibraryListing.sorted(all, by: sort, qualityOverrides: qualityOverrides,
                                            customOrder: customOrder)
        songs = LocalLibraryListing.songs(sorted, matching: query)
        artists = LocalLibraryListing.artists(in: sorted, matching: query)
        albums = LocalLibraryListing.albums(in: sorted, collections: collections, matching: query)
    }

    init(_ input: Input) {
        self.init(songs: input.songs, collections: input.collections, sort: input.sort,
                  query: input.query, qualityOverrides: input.qualityOverrides,
                  customOrder: input.customOrder)
    }
}

extension LocalMusicSort {
    /// LocalMusicSort.localizedLabel().
    var label: String {
        switch self {
        case .titleAsc: return L10n.sortTitleAscending
        case .titleDesc: return L10n.sortTitleDescending
        case .dateAdded: return L10n.sortDateAdded
        case .dateModified: return L10n.sortDateModified
        case .qualityDesc: return DownloadsText.sortQualityDesc
        case .custom: return DownloadsText.sortCustom
        }
    }
}
