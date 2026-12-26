// Browses cached audio by song, artist and album, with offline-aware playback of the visible results.

import BitChordCore
import Combine
import Downloads
import NetworkLibrary
import PlaybackQueue
import Sources
import SwiftUI

private typealias CachedRow = OfflineBackup.CachedSong

/// The three rounded storage bars on Android's Library row and cache cover.
struct CacheStorageMark: View {
    var body: some View {
        Canvas { context, size in
            let unit = size.width / 20
            var bars = Path()
            for index in 0..<3 {
                let y = CGFloat(index) * 6 * unit
                bars.addRoundedRect(in: CGRect(x: 0, y: y, width: size.width, height: 4 * unit),
                                    cornerSize: CGSize(width: 2 * unit, height: 2 * unit))
                bars.addRect(CGRect(x: 2 * unit, y: y + unit, width: 2 * unit, height: 2 * unit))
            }
            context.fill(bars, with: .foreground, style: FillStyle(eoFill: true))
        }
        .aspectRatio(1.25, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

private extension CachedMusicSort {
    var label: String {
        switch self {
        case .local(let sort): sort.label
        case .recent: L10n.sortRecentlyCached
        case .largest: L10n.sortLargestFirst
        }
    }

    var localSort: LocalMusicSort? {
        if case .local(let sort) = self { return sort }
        return nil
    }

    var needsFileMetadata: Bool {
        switch self {
        case .local(.dateAdded), .local(.dateModified), .local(.qualityDesc): true
        default: false
        }
    }

    func ordered(_ rows: [CachedRow], customOrder: [String],
                 quality: [String: LocalLibraryListing.QualityRank]) -> [CachedRow] {
        switch self {
        case .recent: return rows
        case .largest: return rows.sorted { $0.bytes > $1.bytes }
        case .local(let sort):
            let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // Only the sorting copy carries file dates and inferred format, never the playback queue.
            let songs = rows.map { row in
                var song = row.song
                song.localDateAddedSeconds = row.added.map { Int64($0.timeIntervalSince1970) }
                song.localDateModifiedSeconds = row.modified.map { Int64($0.timeIntervalSince1970) }
                if sort == .qualityDesc {
                    let seconds = DetailText.seconds(song.durationText)
                    var format = song.downloadFormat ?? row.qualityFile.mimeType ?? ""
                    if let length = row.qualityFile.contentLength, length > 0, seconds > 0 {
                        // A partial track's stored byte count is never a measure of its bitrate.
                        let kbps = Int((Double(length) * 8 / Double(seconds) / 1_000).rounded())
                        format += " \(kbps) kbps"
                    }
                    song.downloadFormat = format
                }
                return song
            }
            return LocalLibraryListing.sorted(songs, by: sort, qualityOverrides: quality, customOrder: customOrder)
                .compactMap { byID[$0.videoId] }
        }
    }
}

/// Keep the group identity across cache changes, so a detail page never plays an evicted snapshot.
private enum CacheGroup: Hashable {
    case artist(String)
    case album(String)

    var title: String {
        switch self {
        case .artist(let name), .album(let name): name
        }
    }

    static func artist(for song: Song) -> Self {
        let name = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return .artist(name.isEmpty ? L10n.unknownArtist : name)
    }

    static func album(for song: Song) -> Self? {
        guard let name = song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return .album(name)
    }

    func contains(_ song: Song) -> Bool {
        switch self {
        case .artist: Self.artist(for: song) == self
        case .album: Self.album(for: song) == self
        }
    }
}

private struct CacheListing {
    struct Group: Identifiable {
        let id: CacheGroup
        let rows: [CachedRow]
        let bytes: Int64
    }

    let groups: [Group]
    let songs: [CachedRow]
    let bytes: Int64

    init(ordered: [CachedRow], tab: LocalMusicState.Tab, group: CacheGroup?, query: String, sort: CachedMusicSort) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if tab == .songs {
            groups = []
            songs = ordered.filter { row in
                (group?.contains(row.song) ?? true) && (term.isEmpty || LocalLibraryListing.matches(row.song, query: term))
            }
        } else {
            // Match Downloads: filter group names, retaining all tracks in each matching group.
            var keys: [CacheGroup] = []
            var buckets: [CacheGroup: [CachedRow]] = [:]
            for row in ordered {
                guard let key = tab == .artists ? CacheGroup.artist(for: row.song) : CacheGroup.album(for: row.song) else { continue }
                if buckets[key] == nil { keys.append(key) }
                buckets[key, default: []].append(row)
            }
            var sections = keys.compactMap { key -> Group? in
                guard let songs = buckets[key] else { return nil }
                let artist = tab == .albums ? songs.first?.song.artist ?? "" : ""
                guard term.isEmpty || key.title.range(of: term, options: .caseInsensitive) != nil
                        || artist.range(of: term, options: .caseInsensitive) != nil else { return nil }
                return Group(id: key, rows: songs, bytes: songs.reduce(0) { $0 + $1.bytes })
            }
            switch sort {
            case .largest: sections.sort { $0.bytes > $1.bytes }
            case .local(.titleAsc): sections.sort { $0.id.title.localizedStandardCompare($1.id.title) == .orderedAscending }
            case .local(.titleDesc): sections.sort { $0.id.title.localizedStandardCompare($1.id.title) == .orderedDescending }
            default: break
            }
            groups = sections
            songs = sections.flatMap(\.rows)
        }
        bytes = songs.reduce(0) { $0 + $1.bytes }
    }
}

private struct CacheLoadKey: Equatable {
    let saved: [String: String]
    let includeFileMetadata: Bool
    let currentTrack: String?
}

private struct CacheSortInput: Equatable {
    let rows: [CachedRow]
    let sort: CachedMusicSort
    let order: [String]
    let quality: [String: LocalLibraryListing.QualityRank]
}

private struct CacheQualityInput: Hashable {
    let id: String
    let url: URL
    let modified: Date?
}

/// Keep completed inspections across task cancellation without sorting the list after each file.
private actor CacheInspections {
    private var ranks: [CacheQualityInput: LocalLibraryListing.QualityRank] = [:]

    func inspect(_ inputs: [CacheQualityInput], songs: [String: Song]) async throws -> [String: LocalLibraryListing.QualityRank] {
        try Task.checkCancellation()
        let current = Set(inputs)
        ranks = ranks.filter { current.contains($0.key) }
        var result: [String: LocalLibraryListing.QualityRank] = [:]
        for input in inputs {
            try Task.checkCancellation()
            if ranks[input] == nil, let song = songs[input.id] {
                let specs = await DownloadedAudioInspector.shared.inspect(song, fileURL: input.url)
                try Task.checkCancellation()
                guard specs.tier != .unknown else { continue }
                ranks[input] = .init(tier: specs.tier.sortOrder, bitDepth: specs.bitDepth ?? 0,
                                     sampleRateHz: specs.sampleRateHz ?? 0, kbps: specs.effectiveKbps ?? 0)
            }
            result[input.id] = ranks[input]
        }
        return result
    }
}

struct OfflineBackupScreen: View {
    @State private var destination: CacheGroup?

    var body: some View {
        CachedSongsPage(open: { destination = $0 })
            .navigationDestination(item: $destination) { target in
                CachedSongsPage(group: target)
            }
    }
}

private struct CachedSongsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(AppSettings.self) private var settings
    @State private var sortedRows = ViewMemo<CacheSortInput, [CachedRow]>()
    @State private var showNavTitle = false
    @State private var rows: [CachedRow]?
    @State private var places = OfflineBackup.Places()
    @State private var tab: LocalMusicState.Tab = .songs
    @State private var query = ""
    @State private var searching = false
    @State private var showingReorder = false
    @State private var inspections = CacheInspections()
    @State private var quality: [String: LocalLibraryListing.QualityRank] = [:]
    @FocusState private var searchFocused: Bool
    var group: CacheGroup? = nil
    var open: ((CacheGroup) -> Void)? = nil

    private var sort: CachedMusicSort { settings.cachedMusicSort }

    private var qualityInputs: [CacheQualityInput] {
        guard sort == .local(.qualityDesc) else { return [] }
        return (rows ?? []).compactMap { row in
            guard let url = row.qualityFile.inspectionURL else { return nil }
            return CacheQualityInput(id: row.id, url: url, modified: row.qualityFile.modified)
        }
    }

    var body: some View {
        let loadKey = CacheLoadKey(saved: model.downloadLibrary.saved, includeFileMetadata: sort.needsFileMetadata,
                                   currentTrack: player.currentSong?.videoId)
        let input = CacheSortInput(rows: rows ?? [], sort: sort, order: settings.cachedMusicOrder, quality: quality)
        let ordered = sortedRows.value(for: input) {
            $0.sort.ordered($0.rows, customOrder: $0.order, quality: $0.quality)
        }
        let inputs = qualityInputs
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 1).id("cacheTop")
                    if rows != nil {
                        contents(CacheListing(ordered: ordered, tab: tab, group: group, query: query, sort: sort))
                    } else {
                        ForEach(0..<10, id: \.self) { _ in SongRowSkeleton() }
                    }
                }
            }
            .coordinateSpace(name: "cachedSongsScroll")
            .collectionsListBottomInset()
            .scrollDismissesKeyboard(.interactively)
            .modifier(FolderSearchScroll(reader: proxy, searching: searching, focus: $searchFocused))
            .onChange(of: sort) { proxy.scrollTo(searching ? "localSearch" : "cacheTop", anchor: .top) }
        }
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .background { FolderBackdrop() }
        .navigationTitle(group?.title ?? (showNavTitle ? DownloadsText.offlineBackup : ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !ordered.isEmpty || searching {
                    FolderSearchToggle(searching: $searching, query: $query, focus: $searchFocused,
                                       identifier: "cachedSongs.searchToggle")
                }
                Menu {
                    Section {
                        FolderSortChoices(selection: sort.localSort) { settings.cachedMusicSort = .local($0) }
                        ForEach([CachedMusicSort.recent, .largest], id: \.self) { option in
                            Button {
                                settings.cachedMusicSort = option
                            } label: {
                                if sort == option {
                                    Label(option.label, systemImage: AppSymbol.check)
                                } else {
                                    Text(option.label)
                                }
                            }
                        }
                    }
                    Section {
                        FolderLayoutActions(viewType: settings.cachedMusicViewType, identifier: "cachedSongs",
                                            onSwitch: { settings.cachedMusicViewType = $0 },
                                            onReorder: ordered.isEmpty || group != nil ? nil : { showingReorder = true })
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                }
                .accessibilityLabel(L10n.sortMusic)
                .accessibilityValue(sort.label)
                .accessibilityIdentifier("cachedSongs.sort")
                if !model.router.path(for: model.router.selectedTab).contains(where: \.isSettingsOrAccount) {
                    TopBarAccountButton()
                }
            }
        }
        .sheet(isPresented: $showingReorder) {
            LocalMusicReorderSheet(title: DownloadsText.offlineBackup, songs: ordered.map(\.song),
                                   symbol: "server.rack") { ids in
                settings.cachedMusicOrder = ids
                settings.cachedMusicSort = .local(.custom)
            }
        }
        .task(id: inputs) {
            do {
                let songs = inputs.isEmpty ? [:] : Dictionary(ordered.map { ($0.id, $0.song) }, uniquingKeysWith: { first, _ in first })
                let ranks = try await inspections.inspect(inputs, songs: songs)
                try Task.checkCancellation()
                if !quality.isEmpty || !ranks.isEmpty { quality = ranks }
            } catch is CancellationError {
                return
            } catch {
                DebugLog.e("AudioCache", "Could not inspect cached audio quality", error: error)
            }
        }
        // Reloaded when the track changes (the one that just finished is usually whole by then),
        // without reordering what is on screen: playing from this list must not reshuffle it.
        // A successful download also moves its row out of this folder even when the cache stays unchanged.
        .task(id: loadKey) {
            for await _ in model.offlineBackup.changes.values {
                await reload(includeFileMetadata: loadKey.includeFileMetadata)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.offlineBackup")
    }

    private func reload(includeFileMetadata: Bool) async {
        let fresh = await model.offlineBackup.cachedSongs(includeFileMetadata: includeFileMetadata)
        guard !Task.isCancelled else { return }
        let byID = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rows = OfflineBackup.ordered(fresh.map(\.song), places: &places).compactMap { byID[$0.videoId] }
    }

    @ViewBuilder
    private func contents(_ listing: CacheListing) -> some View {
        let songs = listing.songs.map(\.song)
        let current = PlayingMatch.index(in: songs, current: player.currentSong).map { listing.songs[$0].id }
        let metadata = [L10n.trackCountPlural(songs.count), songs.playtime,
                        ByteCountFormatter.string(fromByteCount: listing.bytes, countStyle: .file)]
            .compactMap { $0 }.joined(separator: " · ")
        VStack(spacing: 0) {
            if group == nil {
                folderHeader
            }
            if !songs.isEmpty {
                Text(metadata)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 5)
                HStack(spacing: 12) {
                    PlayPill(expanded: true, size: 48) { play(listing.songs) }
                    DetailSecondaryPill(symbol: AppSymbol.shuffle, label: L10n.shuffle, size: 48, identifier: "cachedSongs.shuffle") {
                        play(listing.songs, shuffle: true)
                    }
                    CacheDownloadButton(rows: listing.songs, folder: true)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 12)
                .frame(maxWidth: 480)
                .padding(.top, 16)
            }
            if searching {
                FolderSearchField(query: $query, searching: $searching, focus: $searchFocused,
                                  identifier: "cachedSongs.search")
                    .padding(.horizontal, -AppTheme.gutter)
                    .id("localSearch")
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if group == nil, rows?.isEmpty == false {
                PillSegmentedControl(options: LocalMusicState.Tab.basic.map {
                    PillSegmentedOption(value: $0, title: $0.title, accessibilityIdentifier: "cachedSongs.tab.\($0)")
                }, selection: tab, highContrast: true) { tab = $0 }
                .frame(maxWidth: 480)
                .padding(.top, 16)
            }
        }
        .padding(.horizontal, AppTheme.gutter)
        .padding(.bottom, 12)

        if listing.songs.isEmpty {
            let emptyMessage = tab == .albums && rows?.isEmpty == false ? L10n.noAlbumMetadata : DownloadsText.offlineBackupEmpty
            MessageState(message: query.isEmpty ? emptyMessage : L10n.nothingMatches(query))
        } else if settings.cachedMusicViewType == .grid {
            let columns = [GridItem(.adaptive(minimum: tab == .artists ? 130 : 140), spacing: 12, alignment: .top)]
            LazyVGrid(columns: columns, spacing: 16) {
                if tab == .songs {
                    ForEach(listing.songs) { row in
                        songCard(row, in: listing.songs, current: current == row.id)
                    }
                } else {
                    ForEach(listing.groups) { section in
                        groupCard(section)
                    }
                }
            }
            .padding(.horizontal, AppTheme.gutter)
            .accessibilityIdentifier("cachedSongs.grid")
        } else {
            LazyVStack(spacing: 0) {
                if tab == .songs {
                    ForEach(listing.songs) { row in
                        CachedSongRow(row: row, source: sourceName(for: row), current: current == row.id) {
                            play(listing.songs, startingAt: row)
                        }
                        if row.id != listing.songs.last?.id { RowDivider(color: Color(.separator).opacity(0.5)) }
                    }
                } else {
                    ForEach(listing.groups) { section in
                        groupRow(section)
                        if section.id != listing.groups.last?.id { RowDivider(color: Color(.separator).opacity(0.5)) }
                    }
                }
            }
        }
    }

    private func songCard(_ row: CachedRow, in songs: [CachedRow], current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            LocalSongCard(song: row.song, isCurrent: current) {
                play(songs, startingAt: row)
            }
            .songContextMenu(row.song, isCached: true)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(sourceName(for: row)).foregroundStyle(.secondary).lineLimit(1)
                    if row.isComplete {
                        Text(ByteCountFormatter.string(fromByteCount: row.bytes, countStyle: .file))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(L10n.cachedSongPartial).foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .padding(.leading, 4)
                Spacer(minLength: 0)
                CacheDownloadButton(rows: [row], folder: false)
            }
        }
    }

    private func groupCard(_ section: CacheListing.Group) -> some View {
        Button {
            openGroup(section.id)
        } label: {
            VStack(alignment: tab == .artists ? .center : .leading, spacing: 0) {
                LocalArtwork(song: section.rows.first?.song, pixels: ArtworkSize.card,
                             cornerRadius: tab == .artists ? 0 : 12, placeholderSymbol: tab.symbol)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(tab == .artists ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 12)))
                    .padding(.horizontal, tab == .artists ? 8 : 0)
                Text(section.id.title).font(CollectionsType.title).lineLimit(1).padding(.top, 8)
                Text(storageSummary(count: section.rows.count, bytes: section.bytes))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(4)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("cachedSongs.group")
    }

    private func openGroup(_ id: CacheGroup) {
        searchFocused = false
        open?(id)
    }

    private var folderHeader: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                CacheStorageMark()
                    .frame(width: proxy.size.width * 0.30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .aspectRatio(1, contentMode: .fit)
            .containerRelativeFrame(.horizontal) { width, _ in
                min(width * 0.76, verticalSizeClass == .compact ? 140 : 310)
            }
            .modifier(FolderCoverStyle())

            Text(DownloadsText.offlineBackup)
                .font(CollectionsType.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 18)
                .onGeometryChange(for: Bool.self) { $0.frame(in: .named("cachedSongsScroll")).maxY < 12 } action: {
                    showNavTitle = $0
                }
            Text(DownloadsText.offlineBackupSubtitle)
                .font(.body)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.top, 2)
        }
        .multilineTextAlignment(.center)
        .padding(.top, 6)
    }

    private func groupRow(_ section: CacheListing.Group) -> some View {
        Button {
            openGroup(section.id)
        } label: {
            HStack(spacing: 14) {
                LocalArtwork(song: section.rows.first?.song, cornerRadius: tab == .artists ? 25 : AppTheme.artCorner,
                             placeholderSymbol: tab.symbol)
                    .frame(width: 50, height: 50)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(section.id.title).font(.callout.weight(.semibold)).lineLimit(1)
                    if tab == .albums, let artist = section.rows.first?.song.artist, !artist.isEmpty {
                        Text(artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text(storageSummary(count: section.rows.count, bytes: section.bytes))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: AppSymbol.chevronRight)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, AppTheme.gutter)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("cachedSongs.group")
    }

    private func storageSummary(count: Int, bytes: Int64) -> String {
        L10n.songCountPlural(count) + " · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func play(_ rows: [CachedRow], startingAt row: CachedRow? = nil, shuffle: Bool = false) {
        let playable = model.network.status.isOnline ? rows : rows.filter(\.isComplete)
        guard let target = row ?? playable.first, let index = playable.firstIndex(where: { $0.id == target.id }) else {
            player.notice = QueueNotice(message: L10n.cachedSongNeedsConnection, symbol: "wifi.slash")
            return
        }
        let source = QueueSource(title: group?.title ?? DownloadsText.offlineBackup, type: .browse, id: LocalBrowseID.offlineBackup)
        let songs = playable.map(\.song)
        if shuffle {
            player.shufflePlay(songs, source: source)
        } else {
            player.play(songs, startAt: index, source: source)
        }
    }

    private func sourceName(for row: OfflineBackup.CachedSong) -> String {
        let key = row.source.key
        if SmbConfig.isSmbId(key.trackID) { return L10n.smb }
        if WebDavConfig.isWebDavId(key.trackID) { return L10n.webdav }
        if let source = SourceRegistry.parseTrackKey(row.song.videoId) {
            if let config = model.sourceRegistry.config(source.configId) { return config.displayName }
            return row.source.origin?.sourceKind?.label ?? L10n.unknownSource
        }
        if let origin = row.source.origin {
            if origin == .youtube { return "YouTube" }
            return origin.sourceKind?.label ?? L10n.unknownSource
        }
        // Older indexes only identify YouTube's own variants. An upgrade or substitute
        // key can refer to multiple providers, so its source cannot be inferred.
        switch key.rendition {
        case "opus", "premium", "premium-opus": return "YouTube"
        case nil where key.trackID.utf8.count == 11: return "YouTube"
        default: return L10n.unknownSource
        }
    }
}

/// Keep the download and menu targets outside the play gesture.
private struct CachedSongRow: View {
    let row: CachedRow
    let source: String
    let current: Bool
    let onPlay: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player

    var body: some View {
        let song = row.song
        let summary = source + " · " + ByteCountFormatter.string(fromByteCount: row.bytes, countStyle: .file)
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                    .trackThumbnailFrame(isVideo: song.isVideo, height: 50)
                    .playingOverlay(current)
                VStack(alignment: .leading, spacing: 2) {
                    ExplicitSongTitle(song: song, font: CollectionsType.title, color: .primary)
                    HStack(spacing: 5) {
                        ViewThatFits(in: .horizontal) {
                            Text(song.artist.isEmpty ? summary : song.artist + " · " + summary)
                                .fixedSize(horizontal: true, vertical: false)
                            HStack(spacing: 4) {
                                if !song.artist.isEmpty {
                                    Text(song.artist)
                                    Text("·")
                                }
                                Text(source)
                            }
                        }
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        if !row.isComplete {
                            Text(L10n.cachedSongPartial)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                                .layoutPriority(1)
                        }
                    }
                    .font(CollectionsType.bodySmall)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let duration = song.durationText, !duration.isEmpty {
                    Text(duration)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .onTapGesture(perform: onPlay)
            .songContextMenu(song, isCached: true)
            .modifier(SongRowAccessibility(song: song, isCurrent: current, onTap: onPlay, onMore: showMenu,
                                           detail: row.isComplete ? summary : summary + ", " + L10n.cachedSongPartial))
            .accessibilityAction(named: Text(player.settings.swipeToPlayNext ? L10n.playNext : L10n.addToQueue)) {
                player.queueFromSwipe(song)
            }
            CacheDownloadButton(rows: [row], folder: false)
            MenuAnchorButton(showsPreviewCard: false, action: showMenu) {
                Image(systemName: AppSymbol.more)
                    .font(.system(size: 16, weight: .bold))
                    .rotationEffect(.degrees(90))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.more)
        }
        .padding(.leading, AppTheme.gutter)
        .modifier(SwipeToQueue(enabled: true, playNext: player.settings.swipeToPlayNext) {
            player.queueFromSwipe(song)
        })
    }

    private func showMenu() {
        Haptics.shared.play(.tap)
        model.router.present(.songActions(row.song, fromCache: true))
    }
}

/// The folder action and each track use the same queue, including Wi-Fi holds and retry.
private struct CacheDownloadButton: View {
    let rows: [CachedRow]
    let folder: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let active = model.downloads.active
        let busy = rows.allSatisfy { active[$0.id]?.isInFlight == true }
        let state = folder ? nil : rows.first.flatMap { active[$0.id] }
        let label: String = if busy { L10n.downloading }
            else if folder { L10n.downloadAll }
            else if state == nil { L10n.download }
            else { L10n.retry }
        Button {
            Haptics.shared.play(.tap)
            if busy {
                model.router.present(.downloadManager)
            } else {
                enqueue()
            }
        } label: {
            Group {
                if busy {
                    if case .running(let fraction) = state, fraction > 0 {
                        ProgressView(value: fraction).progressViewStyle(.circular)
                    } else {
                        Image(systemName: "arrow.down.circle.dotted")
                    }
                } else if case .failed = state {
                    Image(systemName: "arrow.clockwise")
                } else {
                    Image(systemName: "arrow.down.to.line")
                }
            }
            .font(.system(size: folder ? 18 : 15, weight: .heavy))
            .foregroundStyle(folder ? Color.primary : Color.secondary)
            .frame(width: folder ? 48 : 44, height: folder ? 48 : 44)
            .background {
                if folder {
                    Circle().fill(colorScheme == .dark ? Color(white: 0.08) : Color(white: 0.95))
                        .overlay { Circle().strokeBorder(.secondary, lineWidth: 0.75) }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(folder ? "cachedSongs.downloadAll" : "cachedSongs.download")
    }

    private func enqueue() {
        let online = model.network.status.isOnline
        let candidates = rows.filter {
            !model.downloadLibrary.isDownloaded($0.id) && model.downloads.active[$0.id]?.isInFlight != true
        }
        let tracks = candidates.filter { online || $0.isComplete }.map(\.song)
        let outcome = model.downloads.download(tracks, preferCache: true)
        if tracks.count < candidates.count {
            let message = outcome.queued > 0
                ? L10n.downloadingSongCount(outcome.queued) + " · " + L10n.cachedDownloadNeedsInternet
                : L10n.cachedDownloadNeedsInternet
            model.player.notice = QueueNotice(message: message, symbol: AppSymbol.offline)
        } else if let line = DownloadNotice.make(for: outcome, requested: tracks.count) {
            model.player.notice = QueueNotice(message: line.message, symbol: line.symbol)
        }
    }
}
