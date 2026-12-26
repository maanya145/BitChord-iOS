import BitChordCore
import Downloads
import SwiftUI
import Theming
import UIKit

/// Pick account playlists for streamed songs and device playlists for local files (ports
/// ui/components/PlaylistPickerSheet.kt, with the callbacks MainActivity.kt wires into it).
///
/// Two panels in one sheet: creating a playlist here is nearly always in service of adding the track
/// that opened it, so the form comes back to the same place and the create request carries the
/// track. Opened with no tracks — the Library's New playlist tile — it goes straight to the form.
///
/// Playlists are ticked rather than picked: one track often belongs in more than one list, and a
/// sheet that closed on the first tap meant opening it again for each. The top-right checkmark
/// confirms every ticked playlist at once.
struct PlaylistPickerSheet: View {
    // A mixed queue selection must never send device IDs to the account playlist API.
    private let deviceSongs: [Song]
    private let accountSongs: [Song]
    @State private var deviceOnly: Bool
    @State private var availableDeviceIDs: Set<String>?
    private var songs: [Song] { deviceOnly ? deviceSongs : accountSongs }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var creating: Bool
    @State private var selection = PlaylistPickerSelection()
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var saveFailed = false

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var sheetBackground: Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .black : .white })
    }

    init(songs: [Song]) {
        deviceSongs = songs.filter(LocalPlaylistStore.isDeviceSong)
        accountSongs = songs.filter { !LocalPlaylistStore.isDeviceSong($0) }
        _deviceOnly = State(initialValue: !deviceSongs.isEmpty)
        _creating = State(initialValue: songs.isEmpty)
    }

    var body: some View {
        Group {
            if creating {
                NewPlaylistForm(
                    onBack: songs.isEmpty ? nil : { creating = false },
                    onClose: close,
                    deviceOnly: deviceOnly
                ) { title, privacy in
                    if deviceOnly {
                        let playlist = LocalPlaylistStore.DevicePlaylist(title: title, songIDs: songs.map(\.videoId))
                        guard model.localPlaylists.saveDevicePlaylist(playlist) else { saveFailed = true; return }
                        close()
                        model.player.notice = QueueNotice(message: L10n.songAddedToPlaylist, symbol: AppSymbol.playlistAdd)
                        return
                    }
                    let activeStore = store
                    let seeds = songs
                    close()
                    Task { await activeStore.createPlaylist(title: title, privacy: privacy, songs: seeds) }
                }
            } else {
                picker
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(sheetBackground.ignoresSafeArea())
        .presentationDragIndicator(.hidden)
        .task(id: deviceOnly) {
            if deviceOnly {
                let library = await DownloadsContext.shared(for: model).service.songs(in: .localMusic)
                guard !Task.isCancelled else { return }
                availableDeviceIDs = Set(library.map(\.videoId))
            } else {
                await store.loadPlaylists()
            }
        }
        .alert(L10n.tr("playlist_save_failed"), isPresented: $saveFailed) {
            Button(L10n.done, role: .cancel) {}
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.playlistPicker")
        .inAppLayoutDirection()
    }

    private var picker: some View {
        let available = visiblePlaylists

        return VStack(spacing: 0) {
            SheetTopBar(
                leadingSymbol: "xmark",
                leadingLabel: L10n.close,
                leadingIdentifier: "picker.close",
                onLeading: close,
                confirmLabel: selection.buttonTitle,
                confirmEnabled: !selection.isEmpty && !songs.isEmpty,
                confirmIdentifier: "picker.add",
                onConfirm: addTicked
            ) {
                Spacer(minLength: 0)
            }

            if !deviceSongs.isEmpty && !accountSongs.isEmpty {
                PillSegmentedControl(options: [
                    PillSegmentedOption(value: true, title: L10n.localMusic),
                    PillSegmentedOption(value: false, title: L10n.youtubeMusicAccount)
                ], selection: deviceOnly) { local in
                    guard deviceOnly != local else { return }
                    selection = PlaylistPickerSelection()
                    query = ""
                    deviceOnly = local
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 8)
            }

            if songs.count > 1, let first = songs.first {
                SheetBatchHeader(
                    artwork: first.thumbnailUrl,
                    title: first.playbackSource ?? first.albumName ?? first.title,
                    subtitle: L10n.songCountPlural(songs.count)
                )
                SheetDivider(color: Color.primary.opacity(0.12))
            } else if let song = songs.first {
                SheetTrackHeader(song: song)
                SheetDivider(color: Color.primary.opacity(0.12))
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    SheetHeading(
                        text: (deviceOnly ? L10n.localMusic : (songs.isEmpty ? L10n.yourPlaylists : L10n.addToPlaylist))
                            .uppercased(with: LanguageBundle.locale)
                    )
                    SheetActionRow(symbol: AppSymbol.plus, label: L10n.newPlaylist, identifier: "picker.newPlaylist") {
                        creating = true
                    }
                    if !deviceOnly && store.playlistsLoading && available.isEmpty {
                        // Only while there is nothing to show: a refetch under a list already up
                        // would swap it for a spinner for no gain.
                        ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                    } else if available.isEmpty {
                        Text(L10n.noPlaylistsYet)
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 18)
                    } else {
                        SheetDivider(vertical: 6)
                        // Find a playlist (PlaylistPickerSheet.kt's PlaylistSearchField). Ticks on rows the
                        // search hides stay, since `selection` is keyed by id and the button reads it whole.
                        SearchField(text: $query, prompt: L10n.findAPlaylist, focus: $searchFocused)
                            .padding(.horizontal, 22)
                            .padding(.bottom, 8)
                        let shown = PlaylistFilter.filter(available, query: query)
                        if shown.isEmpty {
                            Text(L10n.noPlaylistsMatch(query.trimmingCharacters(in: .whitespaces)))
                                .font(CollectionsType.bodySmall)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 18)
                        } else {
                            ForEach(shown) { playlist in
                                PlaylistRow(playlist: playlist, selected: selection.isTicked(playlist.playlistId),
                                            isLikedMusic: deviceOnly && playlist.playlistId == LocalPlaylistStore.DevicePlaylist.likedID) {
                                    selection.toggle(playlist.playlistId)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var visiblePlaylists: [UserPlaylist] {
        if deviceOnly {
            return model.localPlaylists.devicePlaylists.map { playlist in
                let subtitle = availableDeviceIDs.map { available in
                    L10n.songCountPlural(playlist.songIDs.lazy.filter(available.contains).count)
                }
                return UserPlaylist(playlistId: playlist.id, title: playlist.displayTitle, subtitle: subtitle ?? "", thumbnailUrl: nil)
            }
        }
        return store.playlists.filter { store.playlistOwned[$0.browseId] != false }
    }

    /// One line for the whole batch, saying the outcome that matters most (MainActivity's `onAdd`).
    private func addTicked() {
        let picked = selection.picked(from: visiblePlaylists)
        if deviceOnly {
            guard !picked.isEmpty else { return }
            guard let added = model.localPlaylists.addDeviceSongs(songs, to: Set(picked.map(\.playlistId))) else {
                saveFailed = true
                return
            }
            close()
            let message = PlaylistBatchNotice.text(added: added, alreadyThere: picked.count - added, failed: 0)
            model.player.notice = QueueNotice(message: message, symbol: AppSymbol.playlistAdd)
            return
        }
        let activeStore = store
        let adding = songs
        close()
        guard !adding.isEmpty else { return }
        Task {
            guard let result = await activeStore.addToPlaylists(picked, songs: adding) else { return }
            activeStore.notify(
                PlaylistBatchNotice.text(added: result.added, alreadyThere: result.alreadyThere, failed: result.failed),
                result.failed > 0 && result.added == 0 ? AppSymbol.error : AppSymbol.playlistAdd
            )
        }
    }

    private func close() {
        model.router.dismissSheet()
        dismiss()
    }
}

/// Find a playlist (PlaylistFilter.kt): the playlists whose title holds every word of the query, in
/// any order, ignoring case and accents. All of them for a blank query, in the library's order.
enum PlaylistFilter {
    static func filter(_ playlists: [UserPlaylist], query: String) -> [UserPlaylist] {
        let words = fold(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return playlists }
        return playlists.filter { playlist in
            let title = fold(playlist.title)
            return words.allSatisfy { title.contains($0) }
        }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }
}

/// The sheet's ticked rows, kept by playlist id so a refreshed list keeps its ticks
/// (PlaylistPickerSheet.kt's `selected`).
struct PlaylistPickerSelection: Equatable {
    private(set) var ticked: Set<String> = []

    init() {}

    var isEmpty: Bool { ticked.isEmpty }

    func isTicked(_ playlistId: String) -> Bool { ticked.contains(playlistId) }

    mutating func toggle(_ playlistId: String) {
        if ticked.contains(playlistId) {
            ticked.remove(playlistId)
        } else {
            ticked.insert(playlistId)
        }
    }

    /// "Add to playlist" until something is ticked, then the count.
    var buttonTitle: String {
        isEmpty ? L10n.addToPlaylist : L10n.addToPlaylistsCount(ticked.count)
    }

    /// The ticked playlists in the list's order — the order they are added in.
    func picked(from playlists: [UserPlaylist]) -> [UserPlaylist] {
        playlists.filter { isTicked($0.playlistId) }
    }
}

/// Leading back/close action on the left, checkmark confirmation on the right (PlaylistPickerSheet.kt's SheetTopBar).
struct SheetTopBar<Title: View>: View {
    let leadingSymbol: String
    let leadingLabel: String
    let leadingIdentifier: String
    let onLeading: () -> Void
    let confirmLabel: String
    let confirmEnabled: Bool
    let confirmIdentifier: String
    let onConfirm: () -> Void
    @ViewBuilder let title: () -> Title

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onLeading) {
                Image(systemName: leadingSymbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(leadingLabel)
            .accessibilityIdentifier(leadingIdentifier)

            title()
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onConfirm) {
                Image(systemName: "checkmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(confirmEnabled ? Color.primary : Color.primary.opacity(0.28))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!confirmEnabled)
            .accessibilityLabel(confirmLabel)
            .accessibilityIdentifier(confirmIdentifier)
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }
}

private struct SheetBatchHeader: View {
    let artwork: String?
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 14) {
            ArtworkImage(artwork, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                .artworkFrame(52, cornerRadius: AppTheme.artCorner)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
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
}

private struct PlaylistSearchField: View {
    @Binding var text: String
    var placeholder = L10n.findAPlaylist

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: AppSymbol.search)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .font(CollectionsType.body)
                .submitLabel(.search)
                .accessibilityIdentifier("picker.searchField")
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.clearSearch)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .padding(.horizontal, 22)
        .padding(.vertical, 8)
    }
}

private struct PlaylistRow: View {
    let playlist: UserPlaylist
    let selected: Bool
    let isLikedMusic: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                if isLikedMusic {
                    Image(systemName: AppSymbol.heartFilled)
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 7))
                        .accessibilityHidden(true)
                } else {
                    ArtworkImage(playlist.thumbnailUrl, pixels: ArtworkSize.row, cornerRadius: 7)
                        .artworkFrame(44, cornerRadius: 7)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.title)
                        .font(CollectionsType.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !playlist.subtitle.isEmpty {
                        Text(playlist.subtitle)
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("picker.playlist")
    }
}

/// Name and visibility, and nothing else (PlaylistPickerSheet.kt's NewPlaylistForm): YouTube also
/// takes a description, which nobody fills in from a phone at the moment of saving a song.
struct NewPlaylistForm: View {
    /// Nil when the sheet opened straight onto the form: its own close button dismisses it.
    let onBack: (() -> Void)?
    var onClose: (() -> Void)? = nil
    var deviceOnly = false
    let onCreate: (String, PlaylistPrivacy) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var privacy: PlaylistPrivacy = .private
    @FocusState private var focused: Bool

    private var canCreate: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetTopBar(
                leadingSymbol: onBack != nil ? "chevron.backward" : "xmark",
                leadingLabel: onBack != nil ? L10n.back : L10n.close,
                leadingIdentifier: onBack != nil ? "playlist.back" : "playlist.close",
                onLeading: {
                    focused = false
                    (onBack ?? onClose ?? { dismiss() })()
                },
                confirmLabel: L10n.createPlaylist,
                confirmEnabled: canCreate,
                confirmIdentifier: "playlist.create",
                onConfirm: submit
            ) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.newPlaylist)
                        .font(CollectionsType.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(deviceOnly ? L10n.savedToDevice : L10n.savedToYoutubeMusicAccount)
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            SheetDivider(color: Color.primary.opacity(0.12))

            ScrollView {
                VStack(spacing: 0) {
                    PillNameField(placeholder: L10n.playlistName, text: $name, focused: $focused, onSubmit: submit)
                    if !deviceOnly {
                        SheetHeading(text: L10n.whoCanSeeIt.uppercased(with: LanguageBundle.locale))
                        PlaylistPrivacyOptions(selection: privacy) { privacy = $0 }
                    }
                }
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
        }
        // Opened to be typed into: the keyboard comes up with it.
        .onAppear { focused = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.newPlaylist")
    }

    private func submit() {
        guard canCreate else { return }
        focused = false
        onCreate(name, privacy)
    }
}

/// The editor starts from the live playlist header, never a possibly stale Library card.
struct EditPlaylistSheet: View {
    let playlist: UserPlaylist
    let listener: String

    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var original: PlaylistMetadata?
    @State private var draft = PlaylistMetadata(title: "", description: "", privacy: nil)
    @State private var loadFailed = false
    @State private var loadAttempt = 0
    @State private var saving = false
    @State private var saveFailed = false
    @FocusState private var nameFocused: Bool

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    private var changes: PlaylistMetadata? {
        guard let original, !saving else { return nil }
        var edited = draft
        if draft.title != original.title {
            edited.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return edited.title.isEmpty || edited == original ? nil : edited
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetTopBar(
                leadingSymbol: "xmark", leadingLabel: L10n.cancel, leadingIdentifier: "playlist.cancelEdit",
                onLeading: { dismiss() },
                confirmLabel: L10n.save, confirmEnabled: changes != nil, confirmIdentifier: "playlist.saveEdit",
                onConfirm: save
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("edit_playlist")).font(CollectionsType.title)
                    if !store.service.accountName.isEmpty {
                        Text(store.service.accountName).font(CollectionsType.bodySmall).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            SheetDivider()
            if saving { ProgressView().padding(.top, 8) }
            if saveFailed {
                Label(L10n.tr("playlist_save_failed"), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
            }
            if original != nil {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        SheetHeading(text: L10n.playlistName)
                        PillNameField(placeholder: L10n.playlistName, text: $draft.title,
                                      focused: $nameFocused, verticalPadding: 8) {
                            nameFocused = false
                        }
                        SheetHeading(text: L10n.tr("playlist_description"))
                        TextField(L10n.tr("playlist_description"), text: $draft.description, axis: .vertical)
                            .font(CollectionsType.body)
                            .lineLimit(3...8)
                            .padding(12)
                            .background { PlaylistControlBackground(shape: RoundedRectangle(cornerRadius: 11)) }
                            .padding(.horizontal, 22)
                            .padding(.vertical, 8)
                            .accessibilityIdentifier("playlist.description")
                        SheetHeading(text: L10n.whoCanSeeIt)
                        PlaylistPrivacyOptions(selection: draft.privacy) { draft.privacy = $0 }
                        if draft.privacy == nil {
                            Text(L10n.tr("playlist_visibility_unknown"))
                                .font(CollectionsType.bodySmall)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 22)
                        }
                    }
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.basedOnSize)
            } else if loadFailed {
                MessageState(message: L10n.tr("playlist_load_failed"), actionLabel: L10n.retry) {
                    loadAttempt += 1
                }
                Spacer()
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .disabled(saving)
        .environment(\.playlistEditorGlass, true)
        .presentationCornerRadius(26)
        .presentationBackground {
            if colorScheme == .dark {
                ArtworkPaletteReader(artwork: playlist.thumbnailUrl) { palette in
                    PlayerSheetGlassBackdrop(tintWash: palette.wash.color)
                }
            } else if reduceTransparency || settings.reduceDynamicBlur {
                Color(.systemBackground)
            } else {
                Rectangle().fill(.thinMaterial)
            }
        }
        .interactiveDismissDisabled(saving)
        .task(id: loadAttempt) {
            loadFailed = false
            let details = await store.playlistMetadata(playlist, listener: listener)
            guard !Task.isCancelled else { return }
            guard let details else {
                loadFailed = true
                return
            }
            draft = details
            original = details
        }
        .onChange(of: store.service.listenerKey) { _, current in
            if current != listener { dismiss() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.editPlaylist")
        .inAppLayoutDirection()
    }

    private func save() {
        guard let original, let changes else { return }
        nameFocused = false
        saving = true
        saveFailed = false
        Task {
            let saved = await store.updatePlaylist(playlist, listener: listener, from: original, to: changes)
            saving = false
            if saved {
                dismiss()
            } else {
                saveFailed = true
            }
        }
    }
}

private struct PlaylistPrivacyOptions: View {
    let selection: PlaylistPrivacy?
    let onSelect: (PlaylistPrivacy) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { options }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 10) { options }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22)
        .padding(.vertical, 8)
    }

    private var options: some View {
        ForEach(PlaylistPrivacy.allCases, id: \.self) { option in
            PrivacyPill(option: option, selected: option == selection) { onSelect(option) }
        }
    }
}

/// A visibility choice with the glyph that says what it means — a padlock, a shared link, a globe.
private struct PrivacyPill: View {
    let option: PlaylistPrivacy
    let selected: Bool
    let action: () -> Void

    private var symbol: String {
        switch option {
        case .private: return "lock.fill"
        case .unlisted: return "link"
        case .public: return "globe"
        }
    }

    var body: some View {
        Button {
            Haptics.shared.play(.select)
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                Text(L10n.tr("playlist_privacy_\(option.rawValue.lowercased())")).font(CollectionsType.title)
            }
            .foregroundStyle(selected ? AppTheme.onAccent : Color.secondary)
            .padding(.leading, 11)
            .padding(.trailing, 14)
            .padding(.vertical, 7)
            .background { PlaylistControlBackground(shape: Capsule(), selected: selected) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("privacy.\(option.rawValue)")
    }
}

/// Device playlists edit a draft. Unticking a track never deletes the file from Local Music.
struct DevicePlaylistEditor: View {
    @State var draft: LocalPlaylistStore.DevicePlaylist
    let songs: [Song]
    let onDelete: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @State private var query = ""
    @State private var confirmingDelete = false
    @State private var saveFailed = false

    private var original: LocalPlaylistStore.DevicePlaylist? {
        model.localPlaylists.devicePlaylists.first { $0.id == draft.id }
    }

    var body: some View {
        let creating = original == nil
        let selected = Set(draft.songIDs).intersection(songs.lazy.map(\.videoId))
        let visible = LocalLibraryListing.songs(songs, matching: query.trimmingCharacters(in: .whitespacesAndNewlines))
        VStack(spacing: 0) {
            SheetTopBar(leadingSymbol: "xmark", leadingLabel: L10n.cancel,
                        leadingIdentifier: "devicePlaylist.cancel", onLeading: { dismiss() },
                        confirmLabel: creating ? L10n.createPlaylist : L10n.save,
                        confirmEnabled: !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft != original,
                        confirmIdentifier: "devicePlaylist.save", onConfirm: save) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(creating ? L10n.newPlaylist : L10n.tr("edit_playlist")).font(CollectionsType.title)
                    Text(L10n.savedToDevice).font(CollectionsType.bodySmall).foregroundStyle(.secondary)
                }
            }
            SheetDivider(color: Color.primary.opacity(0.12))
            ScrollView {
                LazyVStack(spacing: 0) {
                    PillNameField(placeholder: L10n.playlistName, text: $draft.title, focused: $nameFocused) {
                        nameFocused = false
                    }
                    HStack {
                        Text(L10n.songCountPlural(selected.count)).font(.subheadline.weight(.semibold))
                        Spacer()
                        if !creating {
                            Button(role: .destructive) { confirmingDelete = true } label: {
                                Image(systemName: "trash").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel(L10n.deletePlaylist)
                            .accessibilityIdentifier("devicePlaylist.delete")
                            .confirmationDialog(original?.title ?? "", isPresented: $confirmingDelete, titleVisibility: .visible) {
                                Button(L10n.deletePlaylist, role: .destructive) {
                                    guard model.localPlaylists.deleteDevicePlaylist(draft.id) else { saveFailed = true; return }
                                    onDelete()
                                    dismiss()
                                }
                                Button(L10n.cancel, role: .cancel) {}
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    if songs.isEmpty {
                        LocalMessageState(message: L10n.noLocalAudioFound)
                    } else {
                        PlaylistSearchField(text: $query, placeholder: L10n.searchThisList)
                        if visible.isEmpty { LocalMessageState(message: L10n.nothingMatches(query)) }
                        ForEach(visible, id: \.videoId) { song in
                            trackRow(song, selected: selected.contains(song.videoId))
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .environment(\.playlistEditorGlass, true)
        .presentationBackground(.thinMaterial)
        .presentationCornerRadius(26)
        .inAppLayoutDirection()
        .onAppear { nameFocused = creating }
        .alert(L10n.tr("playlist_save_failed"), isPresented: $saveFailed) {
            Button(L10n.done, role: .cancel) {}
        }
    }

    private func trackRow(_ song: Song, selected: Bool) -> some View {
        Button {
            if selected {
                draft.songIDs.removeAll { $0 == song.videoId }
            } else {
                draft.songIDs.append(song.videoId)
            }
        } label: {
            HStack(spacing: 12) {
                LocalArtwork(song: song, pixels: ArtworkSize.row, cornerRadius: 7)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).font(CollectionsType.body)
                    Text(song.artist).font(CollectionsType.bodySmall).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("devicePlaylist.song")
    }

    private func save() {
        guard model.localPlaylists.saveDevicePlaylist(draft) else { saveFailed = true; return }
        dismiss()
    }
}
