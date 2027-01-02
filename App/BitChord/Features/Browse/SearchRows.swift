import BitChordCore
import SwiftUI

// The rows of ui/screens/SearchScreen.kt: SearchFilterTabs, SuggestionRow, TypeaheadSongRow,
// BrowseRow, RecentSearchEntityRow and TopResultCard. (Song hits use the shared SongRow.)

/// `SearchFilterTabs`: squarish pills scrolling sideways, the selected one inverted.
struct SearchFilterPills: View {
    let filter: SearchFilter
    let onChange: (SearchFilter) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchFilter.allCases) { entry in
                    let selected = entry == filter
                    Button {
                        // Re-tapping the current filter changes nothing, so it doesn't buzz.
                        if !selected { Haptics.shared.play(.select) }
                        onChange(entry)
                    } label: {
                        Text(BrowseStrings.filterLabel(entry))
                            .font(BrowseFont.label)
                            .lineLimit(1)
                            .foregroundStyle(selected ? Color(.systemBackground) : Color.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                selected ? Color.primary : Color(.secondarySystemFill),
                                // Rounded, but well short of a capsule.
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .accessibilityIdentifier("search.filter.\(entry.rawValue)")
                }
            }
            .padding(.horizontal, BrowseMetrics.gutter)
            .padding(.vertical, 6)
        }
    }
}

/// `SuggestionRow`: tap the text to search it, or the arrow to put it in the field and keep typing.
struct SuggestionRow: View {
    let term: String
    let onSearch: () -> Void
    let onFill: () -> Void

    var body: some View {
        // A button so the row highlights under the finger; the arrow sits over it, a button of its own.
        Button(action: onSearch) {
            HStack(spacing: 16) {
                Image(systemName: AppSymbol.search)
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                Text(term)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                fillButton.hidden().accessibilityHidden(true)
            }
            .padding(.leading, BrowseMetrics.gutter)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .overlay(alignment: .trailing) { fillButton.padding(.trailing, 8) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text(L10n.search), onSearch)
        .accessibilityIdentifier("search.suggestion")
    }

    private var fillButton: some View {
        Button(action: onFill) {
            // The arrow points up and back toward the field, mirrored in right-to-left.
            Image(systemName: "arrow.up.left")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .flipsForRightToLeftLayoutDirection(true)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.recentSearchEdit(term))
    }
}

/// `TypeaheadSongRow`: a live hit under the completions. Tap plays; holding opens the song's system
/// context menu; the More accessibility action opens the song sheet.
struct TypeaheadSongRow: View {
    let song: Song
    var isCurrent = false
    let onTap: () -> Void
    let onMenu: () -> Void

    @Environment(AppSettings.self) private var settings

    var body: some View {
        Button(action: onTap) { row.contentShape(Rectangle()) }
            .buttonStyle(SheetRowButtonStyle())
            .songContextMenu(song)
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: Text(L10n.more), onMenu)
            .accessibilityIdentifier("songRow")
    }

    private var row: some View {
        HStack(spacing: 12) {
            CroppedArtwork(raw: song.thumbnailUrl, pixels: ArtworkSize.row,
                           width: 48 * settings.thumbnailAspect(isVideo: song.isVideo), height: 48)
                .playingOverlay(isCurrent)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: BrowseFont.title)
                Text(song.artist)
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.vertical, 6)
    }
}

/// `BrowseRow`: an album, playlist or artist (artists round). With `onMenu`, holding opens the
/// release's system context menu and the More accessibility action runs `onMenu` (the sheet); an
/// artist row has neither.
struct BrowseResultRow: View {
    let item: BrowseItem
    let onTap: () -> Void
    let onMenu: (() -> Void)?

    var body: some View {
        if let onMenu {
            button
                .browseContextMenu(item)
                .accessibilityElement(children: .combine)
                .accessibilityAction(named: Text(L10n.more), onMenu)
                .accessibilityIdentifier("browseRow")
        } else {
            button
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("browseRow")
        }
    }

    /// A button so the row highlights under the finger.
    private var button: some View {
        Button(action: onTap) { row.contentShape(Rectangle()) }
            .buttonStyle(SheetRowButtonStyle())
    }

    private var row: some View {
        let isArtist = item.type == .artist
        return HStack(spacing: 12) {
            CroppedArtwork(raw: item.thumbnailUrl, pixels: ArtworkSize.row, width: 48, cornerRadius: isArtist ? 24 : AppTheme.artCorner,
                           placeholderSymbol: isArtist ? AppSymbol.artist : AppSymbol.album)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(item.subtitle.trimmingCharacters(in: .whitespaces).isEmpty ? Self.typeLabel(item.type) : item.subtitle)
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.vertical, 8)
    }

    /// The type as a word, for a row YouTube sent without a subtitle.
    static func typeLabel(_ type: BrowseType) -> String {
        switch type {
        case .album: return L10n.album
        case .artist: return L10n.artist
        case .playlist: return L10n.playlist
        case .other: return BrowseStrings.sectionMore
        }
    }
}

/// `RecentSearchEntityRow`: what was tapped before, with a button to forget it. A track also gets
/// what a song result has: holding opens its menu, a swipe queues it, and the playing one is marked.
struct RecentSearchRow: View {
    let entity: SearchHistoryEntity
    let onTap: () -> Void
    let onRemove: () -> Void

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @State private var swiping = false

    var body: some View {
        if let song = entity.song {
            rowButton(isCurrent: player.currentSong?.isSameTrackAs(song) == true)
                .songContextMenu(song)
                .modifier(SwipeToQueue(enabled: true, playNext: player.settings.swipeToPlayNext, swiping: $swiping) {
                    player.queueFromSwipe(song)
                })
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("search.recent")
                .accessibilityAction(named: Text(L10n.more)) { router.present(.songActions(song)) }
                .accessibilityAction(named: Text(player.settings.swipeToPlayNext ? L10n.playNext : L10n.addToQueue)) {
                    player.queueFromSwipe(song)
                }
        } else {
            // Holding an album, artist or playlist does nothing here, as on Android.
            rowButton(isCurrent: false)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("search.recent")
        }
    }

    /// A button so the row highlights under the finger; the remove button sits over it, a button of
    /// its own.
    private func rowButton(isCurrent: Bool) -> some View {
        Button {
            // A swipe's release reaches the button too; it isn't a tap.
            if swiping { swiping = false } else { onTap() }
        } label: {
            row(isCurrent: isCurrent).contentShape(Rectangle())
        }
        .buttonStyle(SwipeableRowButtonStyle(swiping: swiping))
        .overlay(alignment: .trailing) { removeButton.padding(.trailing, 8) }
    }

    private func row(isCurrent: Bool) -> some View {
        HStack(spacing: 12) {
            CroppedArtwork(raw: entity.artworkUrl, pixels: ArtworkSize.row,
                           width: 48 * settings.thumbnailAspect(isVideo: entity.isVideo), height: 48,
                           cornerRadius: entity.entityType == .artist ? 24 : AppTheme.artCorner,
                           placeholderSymbol: entity.entityType == .artist ? AppSymbol.artist : AppSymbol.musicNote)
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: AppTheme.artCorner, style: .continuous).fill(.black.opacity(0.35))
                        Image(systemName: "waveform")
                            .foregroundStyle(.white)
                            .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(entity.title)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(entity.subtitle.trimmingCharacters(in: .whitespaces).isEmpty ? Self.typeLabel(entity.entityType) : entity.subtitle)
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            removeButton.hidden().accessibilityHidden(true)
        }
        .padding(.leading, BrowseMetrics.gutter)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
    }

    private var removeButton: some View {
        Button(action: onRemove) {
            Image(systemName: AppSymbol.close)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.recentSearchRemove(entity.title))
        .accessibilityIdentifier("search.recent.remove")
    }

    static func typeLabel(_ type: SearchHistoryEntity.EntityType) -> String {
        switch type {
        case .track: return L10n.shelfSongItem
        case .album: return L10n.album
        case .artist: return L10n.artist
        case .playlist: return L10n.playlist
        }
    }
}

extension SearchHistoryEntity {
    /// The track this entry plays (SearchHistoryEntity.kt's `toSong`), or nil for an album, artist
    /// or playlist. Android saved raw search terms as tracks with the id "q:<term>"; one restored
    /// from a backup has no video behind it.
    var song: Song? {
        guard entityType == .track, !id.hasPrefix("q:") else { return nil }
        return Song(videoId: id, title: title, artist: subtitle, thumbnailUrl: artworkUrl, isVideo: isVideo)
    }
}

/// Recent Addons query row: tap to re-run the search, or remove it from history.
struct RecentAddonQueryRow: View {
    let term: String
    let onTap: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Button(action: onTap) {
                HStack(spacing: 16) {
                    Image(systemName: AppSymbol.history)
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    Text(term)
                        .font(BrowseFont.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: onRemove) {
                Image(systemName: AppSymbol.close)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.recentSearchRemove(term))
            .accessibilityIdentifier("search.addonRecent.remove")
        }
        .padding(.leading, BrowseMetrics.gutter)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("search.addonRecent")
    }
}

/// `TopResultCard`: the unfiltered search's promoted hit, with Play and Playlist. Holding it opens
/// the song's system context menu; its More button opens the song sheet.
struct TopResultCard: View {
    let song: Song
    var isCurrent = false
    let onPlay: () -> Void
    let onPlaylist: () -> Void
    let onMenu: () -> Void

    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(BrowseStrings.topResult)
                .font(BrowseFont.label)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
                .allowsHitTesting(false)
            HStack(spacing: 14) {
                CroppedArtwork(raw: song.thumbnailUrl, pixels: ArtworkSize.row, width: 72 * settings.thumbnailAspect(isVideo: song.isVideo), height: 72, cornerRadius: 10)
                    .playingOverlay(isCurrent)
                    .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 4) {
                    Text(song.title)
                        .font(BrowseFont.titleLarge)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(song.artist)
                        .font(BrowseFont.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .allowsHitTesting(false)
                MenuAnchorButton(showsPreviewCard: false, action: onMenu) {
                    Image(systemName: AppSymbol.more)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.more)
            }
            .padding(.top, 10)
            HStack(spacing: 10) {
                Button(action: onPlay) {
                    Label(L10n.play, systemImage: AppSymbol.play)
                }
                .accessibilityIdentifier("search.topResult.play")
                Button(action: onPlaylist) {
                    Label(L10n.playlistAction, systemImage: AppSymbol.playlistAdd)
                }
                .accessibilityIdentifier("search.topResult.playlist")
            }
            .buttonStyle(OutlinedButtonStyle())
            .padding(.top, 12)
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.top, 18)
        .padding(.bottom, 8)
        // The card's tap is a button behind it, so the card highlights under the finger while
        // Play, Playlist and More stay buttons of their own; the text and artwork let touches
        // through to it. VoiceOver plays from the Play button, as before.
        .background {
            Button(action: onPlay) {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(SheetRowButtonStyle())
            .accessibilityHidden(true)
        }
        .songContextMenu(song)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("search.topResult")
    }
}

/// Material's `OutlinedButton`: a capsule outline around icon and label. iOS has no outlined
/// button style of its own; this is the nearest drawing of it.
private struct OutlinedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(BrowseFont.label)
            .foregroundStyle(.primary)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
