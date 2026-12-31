// Coordinates scheduled and foreground downloads for Liked Music and selected playlists.

import AudioCache
import BackgroundTasks
import BitChordCore
import Downloads
import Foundation
import InnerTube
import Observation
import UIKit
import os

private let syncLog = Logger(subsystem: "com.music.bitchord", category: "OfflineSync")

@MainActor
@Observable
final class OfflineSyncController {
    private static let taskID = "com.music.bitchord.playlist-sync"
    private static let lastCheckKey = "offlineSync.lastCompleteCheck"
    private static let deferredKey = "offlineSync.deferredUntil"
    private static let interval: TimeInterval = 12 * 60 * 60
    private static let catchUpInterval: TimeInterval = 6 * 60 * 60
    private static let confirmationThreshold = 50

    private(set) var isSyncing = false
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var trackers: [ChangeTracker] = []
    @ObservationIgnored private var networkTask: Task<Void, Never>?
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored private var wasDownloadsAllowed = false

    /// Register before the first scene, including when iOS launches us with no window.
    static func registerBackgroundSync() {
        guard !RootView.isUnitTestHost else { return }
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: .main) { task in
            let work = Task { @MainActor in
                var success = false
                defer { task.setTaskCompleted(success: success) }
                guard let app = SystemAppAccess.model() else { return }
                app.start()
                await app.accountStartup?.value
                let sync = app.offlineSync
                sync.updateSchedule(renew: true)
                guard !Task.isCancelled else { return }
                guard sync.rules.enabled else { success = true; return }
                guard !sync.isSyncing else { success = true; return }
                // The first path update can lag behind account restoration on a cold wake.
                do {
                    for _ in 0..<10 {
                        if app.network.status.isOnline { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                } catch {
                    syncLog.debug("Playlist sync interrupted before network startup")
                    return
                }
                success = await sync.performSync(manual: false)
                if !Task.isCancelled && UIApplication.shared.applicationState == .background {
                    app.downloads.appDidEnterBackground()
                }
            }
            task.expirationHandler = { work.cancel() }
        }
        if !registered { syncLog.error("Could not register the playlist sync task") }
    }

    private struct Rules: Equatable {
        let listener: String?
        let liked: Bool
        let playlists: [String]
        var enabled: Bool { listener != nil && (liked || !playlists.isEmpty) }
    }

    private var rules: Rules {
        guard let app, app.accounts.isSignedIn else { return Rules(listener: nil, liked: false, playlists: []) }
        return Rules(listener: app.accounts.listenerKey ?? app.accounts.activeAccountId,
                     liked: app.settings.keepLikedDownloaded,
                     playlists: app.settings.autoSyncPlaylists ? app.settings.syncedPlaylistIds : [])
    }

    /// Reopening the app must not push an already scheduled wake another twelve hours away.
    private func updateSchedule(renew: Bool = false) {
        guard rules.enabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskID)
            return
        }
        if renew {
            submitNextCheck()
            return
        }
        BGTaskScheduler.shared.getPendingTaskRequests { [weak self] requests in
            let identifiers = requests.map(\.identifier)
            Task { @MainActor in
                guard let self, self.rules.enabled, !identifiers.contains(Self.taskID) else { return }
                self.submitNextCheck()
            }
        }
    }

    private func submitNextCheck() {
        let request = BGProcessingTaskRequest(identifier: Self.taskID)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: Self.interval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            syncLog.warning("Background sync unavailable: \(error.localizedDescription, privacy: .private)")
        }
    }

    func start(in app: AppModel) {
        stop()
        self.app = app
        wasDownloadsAllowed = networkAllowed
        updateSchedule()
        trackers.append(ChangeTracker.track({ [weak self] in self?.rules }, initial: false) { [weak self] _ in
            guard let self else { return }
            self.approvals.removeAll()
            self.deferred.removeAll()
            UserDefaults.standard.removeObject(forKey: Self.lastCheckKey)
            self.updateSchedule()
            self.scheduleSync()
        })
        trackers.append(ChangeTracker.track({ [settings = app.settings] in settings.wifiOnlyDownloads },
                                            initial: false) { [weak self] _ in
            self?.networkChanged()
        })
        let network = app.network
        networkTask = Task { [weak self] in
            for await _ in network.statusUpdates() {
                guard let self, !Task.isCancelled else { break }
                self.networkChanged()
            }
        }
    }

    private var networkAllowed: Bool {
        guard let app else { return false }
        let status = app.network.status
        return status.isOnline && app.settings.downloadsAllowed(on: status)
    }

    private var powerAllowed: Bool {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        let device = UIDevice.current
        let monitoring = device.isBatteryMonitoringEnabled
        if !monitoring { device.isBatteryMonitoringEnabled = true }
        defer { if !monitoring { device.isBatteryMonitoringEnabled = false } }
        return device.batteryState != .unplugged || device.batteryLevel < 0 || device.batteryLevel >= 0.15
    }

    private func networkChanged() {
        let allowed = networkAllowed
        defer { wasDownloadsAllowed = allowed }
        if allowed && !wasDownloadsAllowed && UIApplication.shared.applicationState != .background {
            scheduleSync()
        }
    }

    func catchUpIfDue() {
        guard rules.enabled, !isSyncing else { return }
        if let date = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date,
           (0..<Self.catchUpInterval).contains(Date().timeIntervalSince(date)) { return }
        scheduleSync()
    }

    func stop() {
        trackers.forEach { $0.cancel() }
        trackers.removeAll()
        networkTask?.cancel()
        networkTask = nil
        activeTask?.cancel()
        activeTask = nil
        needsRefresh = false
    }

    /// Coalesce changes that arrive mid-page instead of cancelling a partly completed sync.
    private func scheduleSync() {
        guard rules.enabled, networkAllowed else { return }
        if isSyncing { needsRefresh = true; return }
        guard activeTask == nil else { return }
        activeTask = Task { [weak self] in
            guard let self else { return }
            self.activeTask = nil
            _ = await self.performSync(manual: false)
        }
    }

    func syncNow() async {
        deferred.removeAll()
        _ = await performSync(manual: true)
    }

    func handleSongLiked(_ song: Song) {
        guard let app, app.settings.keepLikedDownloaded else { return }
        guard !app.downloadLibrary.satisfiesQuality(song.videoId, target: app.settings.downloadQuality) else { return }
        _ = app.downloads.download([song], as: nil)
    }

    /// Liked Music can also arrive in slices during an ordinary Library refresh.
    func enqueueLikedSongsIfEnabled(_ songs: [Song], hasMore: Bool) {
        guard let app, rules.liked, networkAllowed, !songs.isEmpty else { return }
        if hasMore {
            // Count the whole batch before starting any part of a paginated library.
            let key = YTMusicRepository.likedMusicBrowseId
            guard !isSyncing, !approvals.contains(where: { $0.key == key }),
                  deferred[key].map({ $0 > Date() }) != true, missingCount(songs, in: app) > 0 else { return }
            scheduleSync()
            return
        }
        _ = enqueue(songs, target: nil, in: app, manual: false)
    }

    func enqueuePlaylistSongsIfEnabled(
        browseId: String, title: String, subtitle: String = "", artwork: String? = nil, songs: [Song]
    ) {
        let id = AppSettings.normalizedSyncedPlaylistId(browseId)
        guard let app, rules.playlists.contains(id), networkAllowed, !songs.isEmpty else { return }
        let target = DownloadTarget(id: id, title: title.isEmpty ? L10n.playlist : title,
                                    subtitle: subtitle, thumbnailUrl: artwork, playlist: true)
        _ = enqueue(songs.withArtwork(artwork), target: target, in: app, manual: false)
    }

    func syncPlaylistIfEnabled(browseId: String, knownTitle: String? = nil, knownArtwork: String? = nil) async {
        let id = AppSettings.normalizedSyncedPlaylistId(browseId)
        guard rules.playlists.contains(id) else { return }
        if isSyncing { needsRefresh = true; return }
        _ = await performSync(manual: false, only: id, knownTitle: knownTitle, knownArtwork: knownArtwork)
    }

    /// Check a complete listing before committing any part of it. A failed or expired check
    /// leaves the last successful date unchanged, so the next foreground can catch up.
    @discardableResult
    private func performSync(manual: Bool, only: String? = nil, knownTitle: String? = nil,
                             knownArtwork: String? = nil) async -> Bool {
        let snapshot = rules
        guard let app, snapshot.enabled, !isSyncing, !Task.isCancelled else { return false }
        func allowed() -> Bool {
            !Task.isCancelled && rules == snapshot && (manual || (networkAllowed && powerAllowed))
        }
        guard allowed() else { return false }
        isSyncing = true
        defer {
            isSyncing = false
            if needsRefresh {
                needsRefresh = false
                if !Task.isCancelled { scheduleSync() }
            }
        }

        var aggregate = DownloadRequestOutcome()
        var complete = true
        let likedID = YTMusicRepository.likedMusicBrowseId
        var ids = only.map { [$0] } ?? snapshot.playlists
        if only == nil && snapshot.liked && !ids.contains(likedID) { ids.insert(likedID, at: 0) }
        for id in ids {
            guard allowed() else { return false }
            do {
                let listing = try await app.repository.completeListing(browseId: id)
                try Task.checkCancellation()
                guard allowed() else { return false }
                let target: DownloadTarget?
                if id == likedID && !snapshot.playlists.contains(id) {
                    target = nil
                } else {
                    let meta = CollectionsStore.shared(for: app).playlists.first {
                        AppSettings.normalizedSyncedPlaylistId($0.browseId) == id
                    }
                    target = DownloadTarget(id: id,
                                            title: listing.header?.title ?? meta?.title ?? knownTitle ?? L10n.playlist,
                                            subtitle: listing.header?.subtitle ?? meta?.subtitle ?? "",
                                            thumbnailUrl: listing.header?.thumbnailUrl ?? meta?.thumbnailUrl ?? knownArtwork,
                                            playlist: true)
                }
                let songs = target.map { listing.songs.withArtwork($0.thumbnailUrl) } ?? listing.songs
                guard let outcome = enqueue(songs, target: target, in: app, manual: manual) else {
                    complete = false
                    continue
                }
                aggregate.queued += outcome.queued
                aggregate.alreadyQueued += outcome.alreadyQueued
                aggregate.alreadyDownloaded += outcome.alreadyDownloaded
                aggregate.waitingForWiFi = aggregate.waitingForWiFi || outcome.waitingForWiFi
            } catch is CancellationError {
                return false
            } catch {
                complete = false
                syncLog.error("Could not refresh offline tracks: \(error.localizedDescription, privacy: .private)")
            }
        }

        guard allowed() else { return false }
        if only == nil && complete && approvals.isEmpty {
            UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
        }
        if manual || only != nil {
            if !complete {
                app.player.notice = QueueNotice(message: L10n.couldntLoadTracks, symbol: AppSymbol.error)
            } else if approvals.isEmpty && (manual || aggregate.queued > 0) {
                notify(aggregate, in: app)
            }
        }
        return complete
    }

    struct Approval: Identifiable {
        let id = UUID()
        let listener: String
        let target: DownloadTarget?
        let songs: [Song]
        let count: Int
        var title: String { target?.title ?? L10n.likedMusic }
        var key: String { target?.id ?? YTMusicRepository.likedMusicBrowseId }
    }

    private(set) var approvals: [Approval] = []
    @ObservationIgnored private var deferred: [String: Date] = {
        let dates = UserDefaults.standard.dictionary(forKey: OfflineSyncController.deferredKey) as? [String: Date]
        return dates?.filter { $0.value > Date() } ?? [:]
    }() {
        didSet { UserDefaults.standard.set(deferred, forKey: Self.deferredKey) }
    }

    private func missingCount(_ songs: [Song], in app: AppModel) -> Int {
        var seen = Set<String>()
        let quality = app.settings.downloadQuality
        return songs.reduce(into: 0) { count, song in
            if seen.insert(song.videoId).inserted, app.downloads.active[song.videoId]?.isInFlight != true,
               !app.downloadLibrary.satisfiesQuality(song.videoId, target: quality) { count += 1 }
        }
    }

    /// All automatic entry points share this gate, including opening a playlist while it syncs.
    private func enqueue(_ songs: [Song], target: DownloadTarget?, in app: AppModel,
                         manual: Bool, approved: Int = 0) -> DownloadRequestOutcome? {
        guard let listener = rules.listener else { return nil }
        let key = target?.id ?? YTMusicRepository.likedMusicBrowseId
        if !manual, let until = deferred[key], until > Date() { return DownloadRequestOutcome() }
        let count = missingCount(songs, in: app)
        if let index = approvals.firstIndex(where: { $0.key == key }) {
            let pending = approvals[index]
            if pending.count == count && pending.songs == songs && pending.target == target {
                return DownloadRequestOutcome()
            }
            approvals.remove(at: index)
        }
        guard !songs.isEmpty else { return DownloadRequestOutcome() }
        if count > Self.confirmationThreshold && count > approved {
            approvals.append(Approval(listener: listener, target: target, songs: songs, count: count))
            // If iOS reclaims the process, rebuild the prompt from a fresh listing next time.
            UserDefaults.standard.removeObject(forKey: Self.lastCheckKey)
            return DownloadRequestOutcome()
        }
        if !manual && count > 0 {
            guard networkAllowed, powerAllowed else { return nil }
            // Reserve room for work already queued using the same estimates as Download quality.
            let queued = app.downloads.active.values.filter(\.isInFlight).count
            let megabytes: Int64 = switch app.settings.downloadQuality {
            case .standard: 4
            case .high: 8
            case .lossless: 35
            }
            if let free = AudioStreamCache.availableCapacity(at: URL.applicationSupportDirectory),
               free < (256 + Int64(queued + count) * megabytes) * 1_000_000 {
                syncLog.info("Deferring automatic downloads because storage is low")
                return nil
            }
        }
        return app.downloads.download(songs, as: target)
    }

    func respond(to approval: Approval, download: Bool) {
        guard let index = approvals.firstIndex(where: { $0.id == approval.id }) else { return }
        approvals.remove(at: index)
        guard let app, rules.listener == approval.listener else { return }
        if let target = approval.target {
            guard rules.playlists.contains(target.id) else { return }
        } else if !rules.liked { return }
        guard download else {
            deferred[approval.key] = Date(timeIntervalSinceNow: Self.catchUpInterval)
            return
        }
        if let outcome = enqueue(approval.songs, target: approval.target, in: app, manual: true, approved: approval.count) {
            notify(outcome, in: app)
        }
    }

    private func notify(_ outcome: DownloadRequestOutcome, in app: AppModel) {
        let requested = outcome.queued + outcome.alreadyQueued
        if let line = DownloadNotice.make(for: outcome, requested: requested, queueHoldingForWiFi: app.downloads.isWaitingForWiFi) {
            app.player.notice = QueueNotice(message: line.message, symbol: line.symbol)
        }
    }
}
