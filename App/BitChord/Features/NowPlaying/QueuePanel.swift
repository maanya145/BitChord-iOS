import BitChordCore
import PlaybackQueue
import SwiftUI

/// The live queue, in the player itself (ports ui/player/PlayerQueue.kt's InlineQueue).
///
/// Tap a track to jump, drag within a section to reorder, or swipe to move it to the manual
/// queue or remove it. The playing track stays in the header outside the editable rows.
/// A Listen Together guest with locked controls can only browse the queue.
/// Drawn in white over the player's backdrop, and scrolls back to the top on a track change.
struct QueuePanel: View {
    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @State private var hasScrolledOnce = false
    @State private var selecting = false
    @State private var selectedEntryIDs: Set<String> = []

    var body: some View {
        let sections = player.sections
        let showHistory = player.settings.showQueueHistory
        let locked = player.controlsLocked
        let allRows = selectableRows(in: sections)
        let selectedRows = allRows.filter { selectedEntryIDs.contains($0.id) }
        let undo = player.queue.undoRecord
        let bulkUndo = player.queueUndo
        VStack(alignment: .leading, spacing: 4) {
            if selecting {
                selectionHeader(allRows: allRows, selectedCount: selectedRows.count, locked: locked)
            } else {
                QueuePlaybackControls()
            }
            ScrollViewReader { proxy in
                List {
                    // Each heading is the first row of its section, never a Section header: a
                    // plain List pins its headers to the top while their rows scroll on under
                    // them, and Android's headings are ordinary LazyColumn items that scroll
                    // away with the list.
                    if !sections.history.isEmpty {
                        Section {
                            Text(L10n.previouslyPlayed)
                                .font(.headline)
                                .foregroundStyle(.white.opacity(0.75))
                                .accessibilityAddTraits(.isHeader)
                                .padding(.top, 12)
                                .padding(.bottom, 6)
                                .queueHeadingRow()
                            ForEach(sections.history) { row in
                                queueRowView(row, draggable: false, locked: locked)
                            }
                        }
                    }
                    // Start at upcoming tracks. History remains reachable by scrolling up.
                    Color.clear
                        .frame(height: 0)
                        .queueHeadingRow()
                        .id(QueueListAnchor.top)
                    upcomingSections(sections, canSelect: !locked && !allRows.isEmpty)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                // Rows size themselves (a track row is 56pt tall, a heading shorter), as
                // LazyColumn items do.
                .environment(\.defaultMinListRowHeight, 0)
                .listSectionSpacing(0)
                .mask(FadingEdges())
                .onAppear {
                    if !hasScrolledOnce {
                        proxy.scrollTo(QueueListAnchor.top, anchor: .top)
                        hasScrolledOnce = true
                    }
                }
                .onChange(of: sections.nowPlaying?.id) { _, _ in
                    guard !selecting else { return }
                    if hasScrolledOnce {
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(QueueListAnchor.top, anchor: .top) }
                    } else {
                        proxy.scrollTo(QueueListAnchor.top, anchor: .top)
                        hasScrolledOnce = true
                    }
                }
                .onChange(of: showHistory) { _, _ in
                    if hasScrolledOnce {
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(QueueListAnchor.top, anchor: .top) }
                    } else {
                        proxy.scrollTo(QueueListAnchor.top, anchor: .top)
                        hasScrolledOnce = true
                    }
                }
            }
            if selecting {
                QueueSelectionBar(
                    selectedCount: selectedRows.count,
                    onAddToPlaylist: { addSelectedToPlaylist(selectedRows) },
                    onRemove: { removeSelected(selectedRows) }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: selecting)
        .onChange(of: locked) { _, isLocked in
            if isLocked {
                selecting = false
                selectedEntryIDs.removeAll()
            }
        }
        .onChange(of: allRows.map(\.id)) { _, validIDs in
            let validSet = Set(validIDs)
            selectedEntryIDs.formIntersection(validSet)
            if validIDs.isEmpty { selecting = false }
        }
        .overlay(alignment: .bottom) {
            if let undo {
                UndoPill(message: undo.removedTitle.map(L10n.queueRemovedSong) ?? L10n.queueCleared) {
                    Haptics.shared.play(.tap)
                    withAnimation(.easeOut(duration: 0.2)) { _ = player.undoQueueRemoval() }
                }
                .task(id: undo) {
                    // Android's 4.5 seconds.
                    try? await Task.sleep(for: .milliseconds(4500))
                    if !Task.isCancelled { player.queue.dismissUndo() }
                }
                .transition(.opacity)
                .padding(.bottom, 8)
            } else if let bulkUndo {
                // Several rows removed at once. The player withdraws this one itself.
                UndoPill(message: bulkUndo.notice.message) {
                    Haptics.shared.play(.tap)
                    withAnimation(.easeOut(duration: 0.2)) { _ = player.undoQueueEdit() }
                }
                .transition(.opacity)
                .padding(.bottom, 8)
            }
        }
        .animation(.easeOut(duration: 0.2), value: undo != nil || bulkUndo != nil)
        // A container, so its id doesn't replace the ids of the controls inside it.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nowPlaying.queuePanel")
    }

    @ViewBuilder
    private func upcomingSections(_ sections: QueueSections, canSelect: Bool) -> some View {
        let manual = !sections.user.isEmpty
        let context = !sections.context.isEmpty
        let autoplay = player.isAutoplayEnabled
        if manual {
            Section {
                sourceHeading(primary: true, canSelect: canSelect, canClear: true) {
                    Text(queueSource(L10n.queue))
                }
                rows(sections.user, manual: true, locked: player.controlsLocked)
            }
        }
        if context {
            Section {
                sourceHeading(primary: !manual, canSelect: canSelect) {
                    Text(queueSource(sections.contextTitle ?? L10n.queue)).lineLimit(2)
                }
                rows(sections.context, locked: player.controlsLocked)
            }
        }
        if sections.showsAutoplaySection(autoplayEnabled: autoplay) {
            Section {
                let primary = !manual && !context
                sourceHeading(primary: primary, canSelect: canSelect) {
                    // Skipping a repeated song reaches AutoPlay only when no other tracks precede it.
                    let explainRepeat = autoplay && (primary || player.repeatMode == .all)
                    AutoplayHeading(hasTracks: !sections.autoplay.isEmpty,
                                    repeatMode: explainRepeat ? player.repeatMode : .off)
                }
                rows(sections.autoplay, locked: player.controlsLocked)
            }
        } else if !manual && !context {
            sourceHeading(primary: true, canSelect: canSelect) {
                Text(L10n.tr("queue_is_empty"))
            }
        }
    }

    /// Only the first upcoming group carries the title and queue-wide selection action.
    private func sourceHeading<Source: View>(primary: Bool, canSelect: Bool, canClear: Bool = false,
                                              @ViewBuilder source: () -> Source) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if primary {
                    Text(L10n.tr("queue_continue_playing"))
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                }
                source()
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if !selecting && canSelect {
                if canClear { ClearQueueButton(action: clear) }
                if primary {
                    QueueHeaderButton(title: L10n.select, locked: false) {
                        guard !player.controlsLocked else { return }
                        Haptics.shared.play(.tap)
                        selectedEntryIDs.removeAll()
                        selecting = true
                    }
                    .accessibilityIdentifier("queue.select")
                }
            }
        }
        .padding(.top, primary ? 6 : 14)
        .padding(.bottom, 6)
        .queueHeadingRow()
    }

    private func selectionHeader(allRows: [QueueRow], selectedCount: Int, locked: Bool) -> some View {
        HStack(spacing: 8) {
            Text(String(format: L10n.tr("queue_selected_count"), locale: LanguageBundle.locale, selectedCount))
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            let allSelected = !allRows.isEmpty && selectedCount == allRows.count
            QueueHeaderButton(title: allSelected ? L10n.deselectAll : L10n.selectAll, locked: locked) {
                Haptics.shared.play(.select)
                if allSelected {
                    selectedEntryIDs.removeAll()
                } else {
                    selectedEntryIDs = Set(allRows.map(\.id))
                }
            }
            .accessibilityIdentifier("queue.selectAll")
            QueueHeaderButton(title: L10n.done, locked: false, weight: .bold) {
                Haptics.shared.play(.tap)
                selecting = false
                selectedEntryIDs.removeAll()
            }
            .accessibilityIdentifier("queue.selectDone")
        }
    }

    private func rows(_ rows: [QueueRow], manual: Bool = false, locked: Bool) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            queueRowView(row, draggable: !locked, locked: locked,
                         canPlayNext: !manual || index != 0, canAppend: !manual || index != rows.count - 1)
                .prefetchingCovers(after: index, in: rows) { [$0.song.thumbnailUrl] }
        }
        .onMove { offsets, destination in
            move(in: rows, offsets: offsets, destination: destination)
        }
    }

    private func queueRowView(_ row: QueueRow, draggable: Bool, locked: Bool,
                              canPlayNext: Bool = true, canAppend: Bool = true) -> some View {
        let canSwipe = !locked && !selecting
        let nextFirst = player.settings.swipeToPlayNext
        return QueueRowView(row: row, locked: locked, draggable: draggable, selecting: selecting,
                            selected: selectedEntryIDs.contains(row.id)) {
            guard !player.controlsLocked, let live = liveRow(row) else { return }
            if selecting {
                toggleSelection(live)
            } else {
                jump(live)
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
        .moveDisabled(selecting || !draggable)
        .swipeActions(edge: .leading, allowsFullSwipe: nextFirst ? canPlayNext : canAppend) {
            if canSwipe {
                if nextFirst && canPlayNext { promoteButton(row, next: true) }
                if canAppend { promoteButton(row, next: false) }
                if !nextFirst && canPlayNext { promoteButton(row, next: true) }
            }
        }
        .swipeActions(edge: .trailing) {
            if canSwipe {
                Button(role: .destructive) {
                    guard !selecting, let live = liveRow(row) else { return }
                    remove(live)
                } label: {
                    Label(L10n.remove, systemImage: "trash.fill")
                }
                .accessibilityLabel(L10n.removeFromQueue)
                .accessibilityIdentifier("queue.remove")
            }
        }
    }

    private func promoteButton(_ row: QueueRow, next: Bool) -> some View {
        Button {
            guard !selecting, let live = liveRow(row) else { return }
            promote(live, next: next)
        } label: {
            Label(next ? L10n.playNext : L10n.addToQueue, systemImage: next ? AppSymbol.playNext : AppSymbol.addToQueue)
        }
        .tint(next ? .blue : .indigo)
        .accessibilityIdentifier(next ? "queue.playNext" : "queue.append")
    }

    /// AutoPlay and remote edits can shift indices while a swipe is open.
    private func liveRow(_ row: QueueRow) -> QueueRow? {
        guard !player.controlsLocked else { return nil }
        return selectableRows(in: player.sections).first {
            $0.id == row.id && $0.song.videoId == row.song.videoId
        }
    }

    // MARK: Actions

    private func selectableRows(in sections: QueueSections) -> [QueueRow] {
        sections.history + sections.user + sections.context + sections.autoplay
    }

    private func toggleSelection(_ row: QueueRow) {
        Haptics.shared.play(.select)
        if !selectedEntryIDs.insert(row.id).inserted {
            selectedEntryIDs.remove(row.id)
        }
    }

    private func addSelectedToPlaylist(_ selectedRows: [QueueRow]) {
        guard !player.controlsLocked else { return }
        let songs = liveSelection(selectedRows).map(\.song)
        guard !songs.isEmpty else { return }
        Haptics.shared.play(.tap)
        selecting = false
        selectedEntryIDs.removeAll()
        router.present(.playlistPicker(songs))
    }

    private func liveSelection(_ rows: [QueueRow]) -> [QueueRow] {
        let ids = Set(rows.map(\.id))
        return selectableRows(in: player.sections).filter { ids.contains($0.id) }
    }

    private func removeSelected(_ selectedRows: [QueueRow]) {
        guard !player.controlsLocked else { return }
        let indices = IndexSet(liveSelection(selectedRows).map(\.timelineIndex))
        guard !indices.isEmpty else { return }
        Haptics.shared.play(.tap)
        selecting = false
        selectedEntryIDs.removeAll()
        withAnimation(.easeOut(duration: 0.2)) { _ = player.remove(at: indices) }
    }

    private func jump(_ row: QueueRow) {
        Haptics.shared.play(.tap)
        player.jump(to: row.timelineIndex)
    }

    private func promote(_ row: QueueRow, next: Bool) {
        Haptics.shared.play(.select)
        withAnimation(.easeOut(duration: 0.2)) {
            _ = player.promoteFromSwipe(at: row.timelineIndex, next: next)
        }
    }

    private func remove(_ row: QueueRow) {
        Haptics.shared.play(.tap)
        withAnimation(.easeOut(duration: 0.2)) { _ = player.remove(at: row.timelineIndex) }
    }

    private func clear() {
        Haptics.shared.play(.toggleOff)
        withAnimation(.easeOut(duration: 0.2)) { _ = player.clearQueue() }
    }

    private func move(in rows: [QueueRow], offsets: IndexSet, destination: Int) {
        guard !selecting, !player.controlsLocked else { return }
        guard let (from, to) = QueuePanelMove.timelineMove(rows: rows.map(\.timelineIndex), offsets: offsets, destination: destination) else { return }
        Haptics.shared.play(.select)
        player.move(from: from, to: to)
    }
}

private enum QueueListAnchor: Hashable {
    case top
}

/// SwiftUI's `onMove` in a section's terms, as the one queue move PlaybackQueue takes.
enum QueuePanelMove {
    /// The timeline move for dragging the row at `offsets` (one row) of a section whose rows sit at
    /// `rows` in the timeline to `destination` ("insert before this position" in the section, as
    /// `onMove` reports it). Nil for a no-op.
    static func timelineMove(rows: [Int], offsets: IndexSet, destination: Int) -> (from: Int, to: Int)? {
        guard offsets.count == 1, let source = offsets.first, rows.indices.contains(source) else { return nil }
        // "Insert before `destination`" counts the moving row itself when it lies above.
        let target = destination > source ? destination - 1 : destination
        let clamped = min(max(target, 0), rows.count - 1)
        guard clamped != source else { return nil }
        return (rows[source], rows[clamped])
    }
}

// MARK: - Rows

private struct QueueRowView: View {
    let row: QueueRow
    let locked: Bool
    let draggable: Bool
    let selecting: Bool
    let selected: Bool
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if selecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? .white : .white.opacity(0.4))
                    .frame(width: 24)
                    .accessibilityHidden(true)
            }
            // Clipped to its 44pt square flush-left (aligned with section headers, matching Android).
            ArtworkImage(song: row.song, pixels: ArtworkSize.row, cornerRadius: 6)
                .trackThumbnailFrame(isVideo: row.song.isVideo, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: row.song, font: .body.weight(.semibold), color: .white.opacity(0.92))
                Text(row.song.artist)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if !selecting && !locked && draggable {
                Image(systemName: "line.3.horizontal")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.38))
                    .frame(width: 24, height: 32)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .background(selecting && selected ? Color.white.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selecting && selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onTap)
        .accessibilityHint(!selecting && draggable ? L10n.dragToReorder : "")
        .accessibilityIdentifier("queue.row")
        .disabled(locked)
    }
}

private func queueSource(_ source: String) -> String {
    String(format: L10n.tr("queue_from_source"), locale: LanguageBundle.locale, source)
}

struct AutoplayHeading: View {
    let hasTracks: Bool
    var repeatMode: RepeatMode = .off

    private var message: String {
        switch repeatMode {
        case .all: L10n.tr("queue_autoplay_repeat_all")
        case .one: L10n.tr("queue_autoplay_repeat_one")
        case .off: hasTracks ? queueSource(L10n.autoplay) : L10n.autoplayEmptyDescription
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: AppSymbol.infinity)
                .font(.caption.bold())
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(message)
        }
    }
}

private struct QueueHeaderButton: View {
    let title: String
    let locked: Bool
    var weight: Font.Weight = .semibold
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(weight))
                .foregroundStyle(.white.opacity(locked ? 0.25 : 0.85))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .modifier(QueueGlassCapsule(opacity: 0.10))
        }
        .buttonStyle(.plain)
        .disabled(locked)
    }
}

private struct QueueSelectionBar: View {
    let selectedCount: Int
    let onAddToPlaylist: () -> Void
    let onRemove: () -> Void

    private var hasSelection: Bool { selectedCount > 0 }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onAddToPlaylist) {
                Label(L10n.addToPlaylist, systemImage: AppSymbol.playlistAdd)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(hasSelection ? 1 : 0.35))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(.white.opacity(hasSelection ? 0.16 : 0.08), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!hasSelection)
            .accessibilityIdentifier("queue.selectionAddToPlaylist")

            Button(action: onRemove) {
                Label(L10n.remove, systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(hasSelection ? Color.red.opacity(0.95) : .white.opacity(0.35))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(.white.opacity(hasSelection ? 0.16 : 0.08), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!hasSelection)
            .accessibilityIdentifier("queue.selectionRemove")
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
    }
}

private struct QueueGlassCapsule: ViewModifier {
    var opacity: Double = 0.12

    func body(content: Content) -> some View {
        let shape = Capsule(style: .continuous)
        content
            .background {
                PlayerGlassFill(shape: shape, fill: Color.white.opacity(opacity * 0.5),
                                    tint: Color.black.opacity(0.24), fallback: Color.white.opacity(opacity))
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
            }
            .clipShape(shape)
    }
}

private struct ClearQueueButton: View {
    let action: () -> Void

    var body: some View {
        Button(L10n.clear, action: action)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Capsule())
            .buttonStyle(.plain)
            .accessibilityIdentifier("queue.clear")
    }
}

private extension View {
    /// A section heading as an ordinary list row: full width, no background, no separator,
    /// and not a place a dragged row can be dropped on.
    func queueHeadingRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .moveDisabled(true)
    }
}

/// Softens the list where it meets the header and the controls (Android's fadingEdges, 28dp).
private struct FadingEdges: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 8)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
        }
    }
}

/// "Removed <title>" with an Undo button, over the bottom of the queue.
private struct UndoPill: View {
    let message: String
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message)
                .font(.subheadline)
                .lineLimit(1)
            Button(L10n.queueUndoAction, action: onUndo)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("nowPlaying.queueUndo")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .accessibilityElement(children: .contain)
    }
}

/// Playback modes use the player's live state and the same AutoMix preference as Settings.
private struct QueuePlaybackControls: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shuffleTaps = PlayerTapThrottle(window: PlayerTapThrottle.shuffle)
    @State private var autoplayTaps = PlayerTapThrottle(window: PlayerTapThrottle.autoplay)

    var body: some View {
        let shuffle = player.shuffleEnabled
        let repeatMode = player.repeatMode
        let autoplay = player.isAutoplayEnabled
        let autoMix = player.settings.effectiveAutomix
        HStack(spacing: 8) {
            pill(.shuffle, active: shuffle, label: shuffle ? L10n.shuffleOn : L10n.shuffleOff) {
                guard shuffleTaps.allow() else { return }
                Haptics.shared.play(shuffle ? .toggleOff : .toggleOn)
                player.toggleShuffle()
            }
            .accessibilityIdentifier("nowPlaying.shuffle")
            pill(repeatMode == .one ? .repeatOne : .repeatAll, active: repeatMode != .off,
                 label: PlayerRepeatText.label(repeatMode)) {
                switch repeatMode {
                case .off: Haptics.shared.play(.toggleOn)
                case .all: Haptics.shared.play(.select)
                case .one: Haptics.shared.play(.toggleOff)
                }
                player.cycleRepeatMode()
            }
            .accessibilityIdentifier("nowPlaying.repeat")
            pill(.autoplay, active: autoplay, label: autoplay ? L10n.autoplayOn : L10n.autoplayOff) {
                guard autoplayTaps.allow() else { return }
                Haptics.shared.play(autoplay ? .toggleOff : .toggleOn)
                player.toggleAutoplay()
            }
            .accessibilityIdentifier("nowPlaying.autoplay")
            pill(.autoMix, active: autoMix, label: L10n.automix) {
                Haptics.shared.play(autoMix ? .toggleOff : .toggleOn)
                player.settings.smartFadeEnabled.toggle()
            }
            .disabled(player.settings.pureAudio)
            .opacity(player.settings.pureAudio ? 0.45 : 1)
            .accessibilityValue(autoMix ? L10n.enabled : L10n.off)
            .accessibilityIdentifier("nowPlaying.automix")
        }
        .disabled(player.controlsLocked)
        .opacity(player.controlsLocked ? 0.45 : 1)
    }

    private func pill(_ icon: QueueModeIcon, active: Bool, label: String,
                      action: @escaping () -> Void) -> some View {
        Button {
            guard !player.controlsLocked else { return }
            action()
        } label: {
            icon
                .frame(width: 24, height: 24)
                .foregroundStyle(active ? Color.black.opacity(0.9) : .white)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(Color.white.opacity(active ? 0.82 : 0), in: Capsule())
                .modifier(QueueGlassCapsule(opacity: 0.14))
                .frame(height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .animation(reduceMotion || player.settings.reduceAnimation ? nil : .easeInOut(duration: 0.18), value: active)
    }
}

/// The Android queue's 24-point artwork, shared by the pills and the compact player indicators.
enum QueueModeIcon: Shape, Hashable {
    case shuffle, repeatAll, repeatOne, autoplay, autoMix

    func path(in rect: CGRect) -> Path {
        var path = Path()
        func line(_ points: (CGFloat, CGFloat)...) {
            path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        }
        func stroke(_ width: CGFloat = 2) {
            path = path.strokedPath(StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
        switch self {
        case .shuffle:
            line((4, 8.4), (7.4, 8.4), (15.6, 15.6), (20, 15.6))
            line((17.9, 13.5), (20, 15.6), (17.9, 17.7))
            line((4, 15.6), (7.4, 15.6), (9.9, 13.4))
            line((13.1, 10.6), (15.6, 8.4), (20, 8.4))
            line((17.9, 6.3), (20, 8.4), (17.9, 10.5))
            stroke()
        case .repeatAll, .repeatOne:
            let tip: CGFloat = self == .repeatOne ? 15.6 : 19.5
            path.move(to: CGPoint(x: 4.5, y: 11.2))
            path.addCurve(to: CGPoint(x: 7.7, y: 8), control1: CGPoint(x: 4.5, y: 9.4), control2: CGPoint(x: 5.9, y: 8))
            path.addLine(to: CGPoint(x: tip, y: 8))
            line((tip - 2.2, 5.8), (tip, 8), (tip - 2.2, 10.2))
            path.move(to: CGPoint(x: 19.5, y: 12.8))
            path.addCurve(to: CGPoint(x: 16.3, y: 16), control1: CGPoint(x: 19.5, y: 14.6), control2: CGPoint(x: 18.1, y: 16))
            path.addLine(to: CGPoint(x: 4.5, y: 16))
            line((6.7, 13.8), (4.5, 16), (6.7, 18.2))
            stroke()
            if self == .repeatOne {
                var one = Path()
                one.addLines([CGPoint(x: 18.1, y: 6.6), CGPoint(x: 19.6, y: 5.6), CGPoint(x: 19.6, y: 10.4)])
                path.addPath(one.strokedPath(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)))
            }
        case .autoplay:
            path.move(to: CGPoint(x: 12, y: 12))
            path.addCurve(to: CGPoint(x: 7.1, y: 8), control1: CGPoint(x: 10.1, y: 9.1), control2: CGPoint(x: 8.7, y: 8))
            path.addArc(center: CGPoint(x: 7.1, y: 12), radius: 4, startAngle: .degrees(-90), endAngle: .degrees(-270), clockwise: true)
            path.addCurve(to: CGPoint(x: 12, y: 12), control1: CGPoint(x: 8.7, y: 16), control2: CGPoint(x: 10.1, y: 14.9))
            path.addCurve(to: CGPoint(x: 16.9, y: 8), control1: CGPoint(x: 13.9, y: 9.1), control2: CGPoint(x: 15.3, y: 8))
            path.addArc(center: CGPoint(x: 16.9, y: 12), radius: 4, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            path.addCurve(to: CGPoint(x: 12, y: 12), control1: CGPoint(x: 15.3, y: 16), control2: CGPoint(x: 13.9, y: 14.9))
            stroke(2.2)
        case .autoMix:
            path.addArc(center: CGPoint(x: 8.28, y: 12), radius: 5.65, startAngle: .degrees(53), endAngle: .degrees(307), clockwise: false)
            stroke()
            let disc = Path(ellipseIn: CGRect(x: 11.6, y: 8.4, width: 7.2, height: 7.2))
            path.addPath(disc.strokedPath(StrokeStyle(lineWidth: 4.4)))
        }
        return path.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / 24, y: rect.height / 24))
    }
}
