import BitChordCore
import Downloads
import PlaybackQueue
import SwiftUI

/// Full-screen pushed Download Manager matching Android's queue view: top bar back + profile
/// circles, summary strip + edge-to-edge progress, pure systemBackground track list, and mini-player clearance.
struct DownloadManagerScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let context = DownloadsContext.shared(for: model)
        let session = context.service.session
        DownloadManagerList(
            session: session,
            waitingForWiFi: context.service.isWaitingForWiFi,
            onCancel: { context.service.cancelDownload($0) },
            onRetry: { context.service.retryDownload($0) },
            onRetryAll: { context.service.retryAllFailedDownloads() },
            onClear: { context.service.clearDownloadSession() },
            onClose: { dismiss() },
            showsTitleHeader: false,
            specsForSong: { context.service.downloadSpecs(for: $0) },
            onPlay: { song in
                Haptics.shared.play(.tap)
                _ = player.play([song])
            }
        )
        .background(Color(.systemBackground))
        .collectionsListBottomInset()
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { session.markSeen() }
        .accessibilityIdentifier("screen.downloadManager")
    }
}

/// Modal sheet wrapper kept for callers/tests referencing `.downloadManager`.
struct DownloadManagerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let context = DownloadsContext.shared(for: model)
        let session = context.service.session
        DownloadManagerList(
            session: session,
            waitingForWiFi: context.service.isWaitingForWiFi,
            onCancel: { context.service.cancelDownload($0) },
            onRetry: { context.service.retryDownload($0) },
            onRetryAll: { context.service.retryAllFailedDownloads() },
            onClear: { context.service.clearDownloadSession() },
            onClose: { dismiss() },
            showsTitleHeader: true,
            specsForSong: { context.service.downloadSpecs(for: $0) },
            onPlay: { song in
                Haptics.shared.play(.tap)
                _ = player.play([song])
            }
        )
        .background(Color(.systemBackground))
        .presentationBackground(Color(.systemBackground))
        .presentationDetents(detents(for: session.state))
        .onDisappear { session.markSeen() }
    }

    private func detents(for state: DownloadSession.State) -> Set<PresentationDetent> {
        let count = state.items.count
        guard count > 0, count <= 3 else { return [.medium, .large] }
        let base = 136 + count * 92
        return [.height(CGFloat(min(420, base))), .large]
    }
}

/// The queue's body, over a session and the row actions (shared by screen, sheet, and tests).
struct DownloadManagerList: View {
    let session: DownloadSession
    var waitingForWiFi = false
    let onCancel: (String) -> Void
    let onRetry: (String) -> Void
    var onRetryAll: (() -> Void)? = nil
    var onClear: (() -> Void)? = nil
    let onClose: () -> Void
    var showsTitleHeader: Bool = true
    var specsForSong: ((Song) -> DownloadedAudioSpecs?)? = nil
    var onPlay: ((Song) -> Void)? = nil

    var body: some View {
        let state = session.state
        // Newest ask last, the order the queue will actually reach them in.
        let items = state.items.sorted { $0.sequence < $1.sequence }
        VStack(spacing: 0) {
            header(state, items: items)
            if state.busy {
                ProgressView(value: state.fraction)
                    .tint(.primary)
                    .padding(.horizontal, AppTheme.gutter)
                    .padding(.bottom, 10)
                    .accessibilityLabel(L10n.downloadsProgress(Int(state.fraction * 100)))
                    .accessibilityIdentifier("downloadManager.progress")
            }
            Divider()
            if items.isEmpty {
                MessageState(message: L10n.nothingDownloading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            DownloadManagerRow(
                                item: item,
                                waitingForWiFi: waitingForWiFi,
                                onCancel: { onCancel(item.videoId) },
                                onRetry: { onRetry(item.videoId) },
                                specs: specsForSong?(item.song),
                                onPlay: item.progress == .done ? onPlay.map { fn in { fn(item.song) } } : nil
                            )
                            if item.id != items.last?.id {
                                Divider()
                                    .padding(.leading, AppTheme.gutter + 60)
                            }
                        }
                    }
                    .padding(.top, 4)
                    .padding(.bottom, showsTitleHeader ? 20 : 12)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(.top, showsTitleHeader ? 18 : 8)
        .presentationDragIndicator(.visible)
        .environment(\.layoutDirection, LanguageBundle.layoutDirection)
        .accessibilityIdentifier("sheet.downloadManager")
    }

    private func header(_ state: DownloadSession.State, items: [DownloadSession.Item]) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if showsTitleHeader {
                    Text(L10n.downloads)
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                }
                Text(DownloadManagerSummary.text(for: state))
                    .font(.subheadline.weight(showsTitleHeader ? .regular : .medium))
                    .foregroundStyle(state.failed > 0 && !state.busy ? Color.red : .secondary)
                    .accessibilityIdentifier("downloadManager.summary")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if state.busy {
                headerAction(L10n.cancelAll, identifier: "downloadManager.cancelAll") {
                    items.filter { !$0.progress.settled }.forEach { onCancel($0.videoId) }
                }
            } else if !items.isEmpty {
                HStack(spacing: 14) {
                    if state.failed > 0 {
                        headerAction(L10n.retry, tint: .red, identifier: "downloadManager.retryAll") {
                            if let onRetryAll {
                                onRetryAll()
                            } else {
                                items
                                    .filter { if case .failed = $0.progress { return true }; return false }
                                    .forEach { onRetry($0.videoId) }
                            }
                        }
                    }
                    headerAction(L10n.clear, identifier: "downloadManager.clear") {
                        if let onClear {
                            onClear()
                        } else {
                            session.clear()
                        }
                        onClose()
                    }
                }
            }
        }
        .padding(.horizontal, AppTheme.gutter)
        .padding(.bottom, 10)
    }

    private func headerAction(
        _ title: String,
        tint: Color = .primary,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

/// The one line under the heading — what state the batch as a whole is in.
enum DownloadManagerSummary {
    static func text(for state: DownloadSession.State) -> String {
        var parts: [String] = []
        if state.waiting > 0 { parts.append(L10n.downloadWaitingCount(state.waiting)) }
        if state.finished > 0 { parts.append(L10n.downloadDoneCount(state.finished)) }
        if state.failed > 0 { parts.append(L10n.downloadFailedCount(state.failed)) }
        if parts.isEmpty { return L10n.nothingDownloading }
        if state.busy || state.failed > 0 { return parts.joined(separator: " · ") }
        return L10n.allSongsDownloaded(state.finished)
    }

    /// The row's status line.
    static func status(of progress: DownloadProgress, waitingForWiFi: Bool = false) -> String {
        switch progress {
        case .queued: return DownloadNotice.queuedRowLabel(waitingForWiFi: waitingForWiFi)
        case .running(let fraction):
            return fraction > 0 ? L10n.downloadingProgress(Int(fraction * 100)) : L10n.starting
        case .done: return L10n.savedToDownloads
        case .failed(let reason): return reason
        }
    }
}

/// One track: its cover, what it is, where it has got to, and right-aligned status/controls.
struct DownloadManagerRow: View {
    let item: DownloadSession.Item
    var waitingForWiFi = false
    let onCancel: () -> Void
    let onRetry: () -> Void
    var specs: DownloadedAudioSpecs? = nil
    var onPlay: (() -> Void)? = nil

    private var failed: Bool {
        if case .failed = item.progress { return true }
        return false
    }

    private var isDone: Bool { item.progress == .done }

    var body: some View {
        HStack(alignment: failed ? .top : .center, spacing: 12) {
            ZStack {
                ArtworkImage(song: item.song, pixels: ArtworkSize.row)
                if item.progress.settled {
                    RoundedRectangle(cornerRadius: AppTheme.artCorner, style: .continuous)
                        .fill(.black.opacity(0.45))
                    Image(systemName: failed ? "exclamationmark.circle" : "checkmark")
                        .font(.system(size: failed ? 18 : 16, weight: .bold))
                        .foregroundStyle(failed ? Color.red : .white)
                }
            }
            .trackThumbnailFrame(isVideo: item.song.isVideo, height: 48)
            .padding(.top, failed ? 2 : 0)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: item.song, font: .callout.weight(.semibold))
                Text(credit)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                progress
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing
        }
        .padding(.horizontal, AppTheme.gutter)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture {
            if isDone { onPlay?() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("downloadManager.row")
    }

    private var credit: String {
        let parts = [item.song.artist.isEmpty ? nil : item.song.artist,
                     item.from.flatMap { $0.isEmpty || $0 == item.song.artist ? nil : $0 }].compactMap { $0 }
        return parts.isEmpty ? L10n.unknownArtist : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var progress: some View {
        let status = Text(DownloadManagerSummary.status(of: item.progress, waitingForWiFi: waitingForWiFi))
            .font(.caption.weight(.medium))
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        switch item.progress {
        case .running(let fraction):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: fraction)
                    .tint(.primary)
                status.foregroundStyle(.secondary)
            }
        case .failed:
            status.foregroundStyle(.red)
        case .queued, .done:
            status.foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if failed {
            rowButton(symbol: "arrow.clockwise", label: L10n.retry, identifier: "downloadManager.retry", perform: onRetry)
                .padding(.top, 2)
        } else if !item.progress.settled {
            rowButton(symbol: AppSymbol.close, label: L10n.cancel, identifier: "downloadManager.cancel", perform: onCancel)
        } else {
            completedTrailing
        }
    }

    @ViewBuilder
    private var completedTrailing: some View {
        let resolvedSpecs = specs ?? DownloadedAudioSpecs.fallback(for: item.song, fileURL: nil)
        let badge = resolvedSpecs.shortBadge
        let duration = item.song.durationText
        if badge != nil || (duration != nil && duration?.isEmpty == false) {
            HStack(spacing: 8) {
                if let badge {
                    QualityTierBadge(tier: resolvedSpecs.tier, label: badge)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if let duration, !duration.isEmpty {
                    Text(duration)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            Image(systemName: "play.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(.fill.tertiary, in: Circle())
        }
    }

    private func rowButton(symbol: String, label: String, identifier: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .background(.fill.tertiary, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
