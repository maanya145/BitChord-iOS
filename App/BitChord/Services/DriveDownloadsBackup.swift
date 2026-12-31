// DriveDownloadsBackup.swift — Streams BitChord downloaded audio, artwork, and collection manifests to/from My Drive BitChord Backups.
import BitChordCore
import CryptoKit
import Downloads
import Foundation
import Observation
import OSLog

private let downloadsDriveLog = Logger(subsystem: "com.music.bitchord", category: "DriveDownloadsBackup")

/// Codable manifest saved as `downloads-manifest.json` inside `My Drive / BitChord Backups / Downloads`.
struct DriveDownloadsManifest: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var record: SavedTrackRecord
        var aliasVideoIds: [String]
        var driveFileId: String
        var driveFileName: String
        var sha256: String
        var fileSizeBytes: Int64
        var artworkDriveFileId: String?
        var updatedAtSeconds: Int64
    }

    var schema: Int = 1
    var updatedAtSeconds: Int64
    var entries: [Entry]
    var collections: [SavedCollection]
    /// The tracks backed up as individually downloaded rather than only as part of a release, so
    /// a restore keeps them when their collection is deleted on the restoring device. Absent
    /// from older manifests, which said nothing about individual ownership.
    var individualVideoIds: [String]? = nil
}

struct DriveDownloadsRemoteSummary: Equatable, Sendable {
    struct RemoteEntry: Equatable, Sendable {
        var videoId: String
        var aliasVideoIds: [String]
        var path: String
    }

    var trackCount: Int
    var totalBytes: Int64
    var updatedAt: Date?
    var entries: [RemoteEntry] = []
}

struct DriveDownloadsPendingSummary: Equatable, Sendable {
    var totalLocalTracks: Int
    var pendingTrackCount: Int
    var pendingBytes: Int64
}

/// Manages incremental backup, restore, deduplication, and deletion of downloaded songs in My Drive.
@Observable
@MainActor
final class DriveDownloadsBackup {
    static let shared = DriveDownloadsBackup()

    var autoBackupEnabled: Bool
    var lastBackupAt: Date?
    // An empty library completes a scheduled check without claiming a backup exists.
    private var lastEmptyCheck: Date?
    var lastCheckAt: Date? {
        [lastBackupAt, lastEmptyCheck].compactMap { $0 }.max()
    }
    var isRunning: Bool = false
    var isCancelling: Bool = false
    var statusText: String?
    var lastError: String?
    var completedCount: Int = 0
    var totalCount: Int = 0
    var remoteSummary: DriveDownloadsRemoteSummary?
    private var backedUpSignatures: [String: String]

    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private let defaults = UserDefaults.standard

    static let rootFolderName = "BitChord Backups"
    static let downloadsFolderName = "Downloads"
    private static let artworkFolderName = "Artwork"
    private static let manifestFileName = "downloads-manifest.json"
    private static let checkpointInterval = 5

    private enum Keys {
        static let emptyCheck = "drive_downloads_empty_check"
        static let autoBackup = "drive_downloads_auto_backup"
        static let lastBackup = "drive_downloads_last_backup"
        static let backedUpPaths = "drive_downloads_backed_up_sigs"
    }

    private init() {
        autoBackupEnabled = defaults.bool(forKey: Keys.autoBackup)
        lastEmptyCheck = defaults.object(forKey: Keys.emptyCheck) as? Date
        let ts = defaults.double(forKey: Keys.lastBackup)
        lastBackupAt = ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        backedUpSignatures = defaults.dictionary(forKey: Keys.backedUpPaths) as? [String: String] ?? [:]
    }

    var progressFraction: Double? {
        guard isRunning, totalCount > 0 else { return nil }
        return min(1.0, Double(completedCount) / Double(totalCount))
    }

    func setAutoBackup(_ enabled: Bool) {
        autoBackupEnabled = enabled
        defaults.set(enabled, forKey: Keys.autoBackup)
    }

    func resetOnDisconnect() {
        activeTask?.cancel()
        activeTask = nil
        isRunning = false
        isCancelling = false
        statusText = nil
        lastError = nil
        completedCount = 0
        totalCount = 0
        remoteSummary = nil
        lastBackupAt = nil
        lastEmptyCheck = nil
        defaults.removeObject(forKey: Keys.emptyCheck)
        backedUpSignatures = [:]
        defaults.removeObject(forKey: Keys.lastBackup)
        defaults.removeObject(forKey: Keys.backedUpPaths)
    }

    func cancelActiveOperation() {
        guard isRunning else { return }
        isCancelling = true
        statusText = L10n.driveStopping
        activeTask?.cancel()
    }

    /// Computes how many downloaded tracks are new or changed since the last completed upload.
    func pendingSummary(library: DownloadLibrary) -> DriveDownloadsPendingSummary {
        let localTracks = uniqueLocalDownloads(from: library)
        var pendingCount = 0
        var pendingBytes: Int64 = 0
        for item in localTracks {
            let size = library.store.size(relativePath: item.primary.path)
            let sig = quickSignature(size: size, modMillis: DownloadStore.modificationMillisForBackup(item.fileURL), path: item.primary.path)
            if backedUpSignatures[item.primary.videoId] != sig {
                pendingCount += 1
                pendingBytes += size
            }
        }
        return DriveDownloadsPendingSummary(
            totalLocalTracks: localTracks.count,
            pendingTrackCount: pendingCount,
            pendingBytes: pendingBytes
        )
    }

    /// Number of backed-up Google Drive songs not currently present on this device.
    func missingFromDeviceCount(library: DownloadLibrary) -> Int {
        guard let summary = remoteSummary else { return 0 }
        return summary.entries.filter { entry in
            let knownLocally = ([entry.videoId] + entry.aliasVideoIds).contains { library.isDownloaded($0) }
            return !knownLocally && !library.store.exists(relativePath: entry.path)
        }.count
    }

    /// Fetches backed-up song counts and storage size from `My Drive / BitChord Backups / Downloads`.
    func refreshRemoteSummary() async {
        guard DriveBackupManager.shared.isConnected, DriveBackupManager.shared.hasDownloadsFileScope else {
            return
        }
        do {
            let token = try await DriveBackupManager.shared.accessToken(requiringFileScope: false)
            let folders = try await resolveFolders(token: token, createIfMissing: false)
            guard let downloadsFolderId = folders?.downloadsId else {
                remoteSummary = DriveDownloadsRemoteSummary(trackCount: 0, totalBytes: 0, updatedAt: nil)
                reconcileBackedUpSignatures(validIds: [])
                return
            }
            let files = try await listChildren(token: token, parentId: downloadsFolderId)
            let audioFiles = files.filter { $0.properties["kind"] == "download_track" }
            var totalBytes = audioFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }
            if let artworkId = folders?.artworkId {
                let artworkFiles = try await listChildren(token: token, parentId: artworkId)
                totalBytes += artworkFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }
            }
            if let manifestFile = files.first(where: { $0.name == Self.manifestFileName }) {
                let data = try await DriveApi.download(token: token, fileId: manifestFile.id)
                let manifest = try JSONDecoder().decode(DriveDownloadsManifest.self, from: data)
                let remoteIds = Set(
                    manifest.entries.flatMap { [$0.record.videoId] + $0.aliasVideoIds }
                        + audioFiles.compactMap { $0.properties["videoId"] }
                )
                reconcileBackedUpSignatures(validIds: remoteIds)
                remoteSummary = DriveDownloadsRemoteSummary(
                    trackCount: max(manifest.entries.count, audioFiles.count),
                    totalBytes: totalBytes + manifestFile.sizeBytes,
                    updatedAt: Date(timeIntervalSince1970: TimeInterval(manifest.updatedAtSeconds)),
                    entries: manifest.entries.map {
                        .init(videoId: $0.record.videoId, aliasVideoIds: $0.aliasVideoIds, path: $0.record.path)
                    }
                )
            } else {
                let remoteIds = Set(audioFiles.compactMap { $0.properties["videoId"] })
                reconcileBackedUpSignatures(validIds: remoteIds)
                let fallbackEntries = audioFiles.compactMap { file -> DriveDownloadsRemoteSummary.RemoteEntry? in
                    guard let vid = file.properties["videoId"], !vid.isEmpty else { return nil }
                    return .init(videoId: vid, aliasVideoIds: [vid], path: "Tracks/\(file.name)")
                }
                remoteSummary = DriveDownloadsRemoteSummary(
                    trackCount: audioFiles.count,
                    totalBytes: totalBytes,
                    updatedAt: nil,
                    entries: fallbackEntries
                )
            }
        } catch is CancellationError {
            return
        } catch let err as URLError where err.code == .cancelled {
            return
        } catch {
            downloadsDriveLog.error("Failed refreshing remote downloads summary: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func reconcileBackedUpSignatures(validIds: Set<String>) {
        let filtered = backedUpSignatures.filter { validIds.contains($0.key) }
        guard filtered != backedUpSignatures else { return }
        backedUpSignatures = filtered
        defaults.set(filtered, forKey: Keys.backedUpPaths)
    }

    func backUpDownloads(library: DownloadLibrary, interactive: Bool = true) async {
        await runTransfer(status: L10n.driveCheckingFolder) {
            await self.performBackup(library: library, interactive: interactive)
        }
    }

    func restoreDownloads(library: DownloadLibrary) async {
        await runTransfer(status: L10n.driveCheckingBackups) {
            await self.performRestore(library: library)
        }
    }

    // Reserve the transfer on the main actor before yielding. Keep its handle
    // and busy state together so a finishing task can't clear a newer one.
    private func runTransfer(status: String, operation: @escaping @MainActor () async -> Void) async {
        guard !isRunning, !Task.isCancelled else { return }
        isRunning = true
        isCancelling = false
        completedCount = 0
        totalCount = 0
        statusText = status
        lastError = nil
        let task = Task { @MainActor in await operation() }
        activeTask = task
        defer {
            if activeTask == task {
                activeTask = nil
                isCancelling = false
                isRunning = false
            }
        }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func deleteRemoteDownloadsBackup() async {
        guard !isRunning else { return }
        isRunning = true
        lastError = nil
        statusText = L10n.driveRemovingSongs
        defer {
            isRunning = false
            isCancelling = false
            statusText = nil
        }
        do {
            let token = try await DriveBackupManager.shared.accessToken(requiringFileScope: true, interactive: true)
            if let folders = try await resolveFolders(token: token, createIfMissing: false),
               let downloadsFolderId = folders.downloadsId {
                try await DriveApi.delete(token: token, fileId: downloadsFolderId)
            }
            remoteSummary = DriveDownloadsRemoteSummary(trackCount: 0, totalBytes: 0, updatedAt: nil)
            lastBackupAt = nil
            lastEmptyCheck = nil
            defaults.removeObject(forKey: Keys.emptyCheck)
            backedUpSignatures = [:]
            defaults.removeObject(forKey: Keys.lastBackup)
            defaults.removeObject(forKey: Keys.backedUpPaths)
        } catch is CancellationError {
            statusText = L10n.driveTransferCancelled
        } catch {
            downloadsDriveLog.error("Failed deleting Google Drive downloads backup: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
    }

    // MARK: - Backup Implementation

    private func performBackup(library: DownloadLibrary, interactive: Bool) async {
        var flushedFolderId: String?
        var flushedToken: String?
        var flushedManifestId: String?
        var flushedEntries: [DriveDownloadsManifest.Entry] = []
        var flushedCollections: [SavedCollection] = []
        var flushedIndividualIds: [String]? = nil
        var flushedDirty = false

        do {
            try Task.checkCancellation()
            let localTracks = uniqueLocalDownloads(from: library)
            if !interactive && localTracks.isEmpty {
                lastEmptyCheck = Date()
                defaults.set(lastEmptyCheck, forKey: Keys.emptyCheck)
                statusText = nil
                return
            }
            let token = try await DriveBackupManager.shared.accessToken(requiringFileScope: true, interactive: interactive)
            flushedToken = token
            guard let folders = try await resolveFolders(token: token, createIfMissing: true),
                  let downloadsFolderId = folders.downloadsId,
                  let artworkFolderId = folders.artworkId else {
                throw NSError(
                    domain: "DriveDownloadsBackup",
                    code: 500,
                    userInfo: [NSLocalizedDescriptionKey: L10n.driveBackupFolderInaccessible]
                )
            }
            flushedFolderId = downloadsFolderId

            let children = try await listChildren(token: token, parentId: downloadsFolderId)
            let artworkChildren = try await listChildren(token: token, parentId: artworkFolderId)
            var remoteAudioByVideoId: [String: DriveFileInfo] = [:]
            var usedRemoteNames = Set<String>()
            for file in children where file.properties["kind"] == "download_track" {
                usedRemoteNames.insert(file.name)
                if let vid = file.properties["videoId"], !vid.isEmpty {
                    remoteAudioByVideoId[vid] = file
                }
            }
            var remoteArtworkByRelPath: [String: DriveFileInfo] = [:]
            for file in artworkChildren {
                if let rel = file.properties["relPath"], !rel.isEmpty {
                    remoteArtworkByRelPath[rel] = file
                }
            }

            let existingManifestFile = children.first(where: { $0.name == Self.manifestFileName })
            var mergedEntriesByVideoId: [String: DriveDownloadsManifest.Entry] = [:]
            var mergedCollectionsById: [String: SavedCollection] = [:]
            if let existingManifestFile {
                // Never replace the remote index with a partial one after a failed read.
                let data = try await DriveApi.download(token: token, fileId: existingManifestFile.id)
                let previous = try JSONDecoder().decode(DriveDownloadsManifest.self, from: data)
                for entry in previous.entries {
                    mergedEntriesByVideoId[entry.record.videoId] = entry
                }
                for col in previous.collections {
                    mergedCollectionsById[col.id] = col
                }
            }

            // Merge collection metadata whose tracks include local downloads.
            let downloadIds = Set(localTracks.flatMap(\.aliases))
            for col in library.collections.values where !col.videoIds.filter({ downloadIds.contains($0) }).isEmpty {
                mergedCollectionsById[col.id] = col
            }
            // Individual claims travel with the tracks they belong to: a claim for a track that
            // isn't being backed up could not be restored anyway.
            let individualVideoIds = library.individualDownloads.intersection(downloadIds).sorted()
            flushedIndividualIds = individualVideoIds

            guard !localTracks.isEmpty else {
                if mergedEntriesByVideoId.isEmpty {
                    statusText = L10n.driveNoDownloadedSongs
                } else {
                    statusText = L10n.driveBackupUpToDate(mergedEntriesByVideoId.count)
                }
                await refreshRemoteSummary()
                return
            }

            totalCount = localTracks.count
            var knownSignatures = defaults.dictionary(forKey: Keys.backedUpPaths) as? [String: String] ?? [:]
            var manifestDirty = false
            var currentManifestFileId = existingManifestFile?.id
            flushedManifestId = currentManifestFileId
            var uploadedCount = 0

            for (index, item) in localTracks.enumerated() {
                try Task.checkCancellation()
                let record = item.primary
                completedCount = index

                let fileURL = item.fileURL
                let fileSize = library.store.size(relativePath: record.path)
                let sha = try await Self.computeSHA256(at: fileURL)

                // Match any existing Drive file for the primary ID or alias IDs.
                let matchingRemote = ([record.videoId] + item.aliases).lazy.compactMap { remoteAudioByVideoId[$0] }.first

                // Upload cover artwork if present locally and not already backed up.
                var artworkDriveId = mergedEntriesByVideoId[record.videoId]?.artworkDriveFileId
                if let artRelPath = record.artworkPath,
                   library.store.exists(relativePath: artRelPath),
                   artworkDriveId == nil || remoteArtworkByRelPath[artRelPath] == nil {
                    let artURL = library.store.url(forRelativePath: artRelPath)
                    let artName = URL(fileURLWithPath: artRelPath).lastPathComponent
                    let artMime = Self.mimeType(forExtension: artURL.pathExtension)
                    let uploadedArt = try await DriveApi.uploadResumableFile(
                        token: token,
                        fileURL: artURL,
                        name: artName,
                        mimeType: artMime,
                        parentId: artworkFolderId,
                        existingId: remoteArtworkByRelPath[artRelPath]?.id,
                        properties: [
                            "kind": "download_artwork",
                            "relPath": artRelPath,
                        ]
                    )
                    remoteArtworkByRelPath[artRelPath] = uploadedArt
                    artworkDriveId = uploadedArt.id
                    manifestDirty = true
                } else if let artRelPath = record.artworkPath, let existingArt = remoteArtworkByRelPath[artRelPath] {
                    artworkDriveId = existingArt.id
                }

                let existingEntry = mergedEntriesByVideoId[record.videoId]
                let alreadyBackedUp = matchingRemote != nil && matchingRemote?.properties["sha256"] == sha

                if alreadyBackedUp, let existingRemote = matchingRemote {
                    if existingEntry?.driveFileId != existingRemote.id || existingEntry?.sha256 != sha {
                        manifestDirty = true
                    }
                    let updatedEntry = DriveDownloadsManifest.Entry(
                        record: record,
                        aliasVideoIds: item.aliases,
                        driveFileId: existingRemote.id,
                        driveFileName: existingRemote.name,
                        sha256: sha,
                        fileSizeBytes: fileSize,
                        artworkDriveFileId: artworkDriveId,
                        updatedAtSeconds: Int64(Date().timeIntervalSince1970)
                    )
                    mergedEntriesByVideoId[record.videoId] = updatedEntry
                } else {
                    statusText = L10n.driveBackingUpProgress(index + 1, localTracks.count, record.title)
                    let ext = fileURL.pathExtension.isEmpty ? "m4a" : fileURL.pathExtension.lowercased()
                    let driveName = Self.uniqueDriveFileName(
                        for: record,
                        extension: ext,
                        reusing: matchingRemote?.name,
                        taken: &usedRemoteNames
                    )
                    let reuseSameFile = matchingRemote?.name == driveName ? matchingRemote?.id : nil
                    let uploaded = try await DriveApi.uploadResumableFile(
                        token: token,
                        fileURL: fileURL,
                        name: driveName,
                        mimeType: Self.mimeType(forExtension: ext),
                        parentId: downloadsFolderId,
                        existingId: reuseSameFile,
                        properties: [
                            "kind": "download_track",
                            "videoId": record.videoId,
                            "sha256": sha,
                        ]
                    )

                    // Quality upgrade or extension change (.m4a -> .flac): remove superseded file from Drive.
                    if let old = matchingRemote, old.id != uploaded.id {
                        do {
                            try await DriveApi.delete(token: token, fileId: old.id)
                            usedRemoteNames.remove(old.name)
                        } catch {
                            downloadsDriveLog.error("Could not delete superseded remote file \(old.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        }
                    }

                    remoteAudioByVideoId[record.videoId] = uploaded
                    mergedEntriesByVideoId[record.videoId] = DriveDownloadsManifest.Entry(
                        record: record,
                        aliasVideoIds: item.aliases,
                        driveFileId: uploaded.id,
                        driveFileName: uploaded.name,
                        sha256: sha,
                        fileSizeBytes: fileSize,
                        artworkDriveFileId: artworkDriveId,
                        updatedAtSeconds: Int64(Date().timeIntervalSince1970)
                    )
                    uploadedCount += 1
                    manifestDirty = true
                }

                flushedDirty = manifestDirty
                flushedEntries = Array(mergedEntriesByVideoId.values)
                flushedCollections = Array(mergedCollectionsById.values)

                let sig = quickSignature(size: fileSize, modMillis: DownloadStore.modificationMillisForBackup(fileURL), path: record.path)
                knownSignatures[record.videoId] = sig
                backedUpSignatures[record.videoId] = sig
                defaults.set(knownSignatures, forKey: Keys.backedUpPaths)
                completedCount = index + 1

                if manifestDirty && (index + 1) % Self.checkpointInterval == 0 {
                    currentManifestFileId = try await uploadManifest(
                        token: token,
                        downloadsFolderId: downloadsFolderId,
                        existingId: currentManifestFileId,
                        entries: flushedEntries,
                        collections: flushedCollections,
                        individualVideoIds: individualVideoIds
                    )
                    flushedManifestId = currentManifestFileId
                    manifestDirty = false
                    flushedDirty = false
                }
            }

            if manifestDirty || currentManifestFileId == nil {
                statusText = L10n.driveSavingManifest
                currentManifestFileId = try await uploadManifest(
                    token: token,
                    downloadsFolderId: downloadsFolderId,
                    existingId: currentManifestFileId,
                    entries: Array(mergedEntriesByVideoId.values),
                    collections: Array(mergedCollectionsById.values),
                    individualVideoIds: individualVideoIds
                )
            }

            try Task.checkCancellation()
            recordCompletedBackup()
            await refreshRemoteSummary()
            if uploadedCount == 0 {
                statusText = L10n.driveDownloadsAlreadyBackedUp(localTracks.count)
            } else {
                statusText = L10n.driveSongsBackedUp(uploadedCount)
            }
        } catch is CancellationError {
            guard interactive else {
                statusText = nil
                return
            }
            if flushedDirty, let folderId = flushedFolderId, let token = flushedToken, !flushedEntries.isEmpty {
                let entries = flushedEntries
                let cols = flushedCollections
                let individualIds = flushedIndividualIds
                let manifestId = flushedManifestId
                await Task {
                    do {
                        _ = try await self.uploadManifest(
                            token: token,
                            downloadsFolderId: folderId,
                            existingId: manifestId,
                            entries: entries,
                            collections: cols,
                            individualVideoIds: individualIds
                        )
                    } catch {
                        downloadsDriveLog.error("Failed flushing partial downloads manifest on cancel: \(error.localizedDescription, privacy: .public)")
                    }
                }.value
            }
            statusText = L10n.driveBackupCancelled
            await Task { await self.refreshRemoteSummary() }.value
        } catch {
            downloadsDriveLog.error("Google Drive downloads backup failed: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
            statusText = nil
        }
    }

    private func recordCompletedBackup() {
        let now = Date()
        lastBackupAt = now
        defaults.set(now.timeIntervalSince1970, forKey: Keys.lastBackup)
    }

    // MARK: - Restore Implementation

    private func performRestore(library: DownloadLibrary) async {
        do {
            try Task.checkCancellation()
            try library.store.prepare()
            let token = try await DriveBackupManager.shared.accessToken(requiringFileScope: true, interactive: true)
            try Task.checkCancellation()
            guard let folders = try await resolveFolders(token: token, createIfMissing: false),
                  let downloadsFolderId = folders.downloadsId else {
                statusText = L10n.driveNoDownloadsBackup
                return
            }

            let children = try await listChildren(token: token, parentId: downloadsFolderId)
            guard let manifestFile = children.first(where: { $0.name == Self.manifestFileName }) else {
                statusText = L10n.driveNoDownloadsManifest
                return
            }

            let manifestData = try await DriveApi.download(token: token, fileId: manifestFile.id)
            try Task.checkCancellation()
            let manifest = try JSONDecoder().decode(DriveDownloadsManifest.self, from: manifestData)

            // Which restored tracks were downloaded on their own, so deleting a collection that
            // also holds them keeps their files. An older manifest predates the field; for it, a
            // backed-up track no collection contains was asked for on its own.
            let collectionIds = Set(manifest.collections.flatMap(\.videoIds))
            let individualIds = Set(
                manifest.individualVideoIds
                    ?? manifest.entries.flatMap { [$0.record.videoId] + $0.aliasVideoIds }
                        .filter { !collectionIds.contains($0) }
            )

            let missingEntries = manifest.entries.filter { entry in
                library.savedFileURL(for: entry.record.videoId) == nil
                    && !library.store.exists(relativePath: entry.record.path)
            }

            guard !missingEntries.isEmpty else {
                totalCount = manifest.entries.count
                completedCount = manifest.entries.count
                statusText = L10n.driveBackedUpSongsAlreadyPresent(manifest.entries.count)
                return
            }

            totalCount = missingEntries.count
            var restoredCount = 0

            for (index, entry) in missingEntries.enumerated() {
                try Task.checkCancellation()
                completedCount = index
                statusText = L10n.driveRestoringProgress(index + 1, missingEntries.count, entry.record.title)

                let record = entry.record
                let targetAudioURL = library.store.url(forRelativePath: record.path)
                try await DriveApi.downloadToFile(token: token, fileId: entry.driveFileId, to: targetAudioURL)

                if !Task.isCancelled, let artId = entry.artworkDriveFileId, let artRelPath = record.artworkPath, !artRelPath.isEmpty {
                    let targetArtURL = library.store.url(forRelativePath: artRelPath)
                    if !library.store.exists(relativePath: artRelPath) {
                        do {
                            try await DriveApi.downloadToFile(token: token, fileId: artId, to: targetArtURL)
                        } catch where Task.isCancelled {
                            // The audio is already on disk. Register it before stopping.
                        } catch {
                            downloadsDriveLog.error("Artwork restore skipped for \(record.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        }
                    }
                }

                // Register primary id and all alias IDs pointing to the restored file.
                _ = library.restoreDownloadedTrack(record, collections: manifest.collections)
                var restoredIds = [record.videoId]
                for aliasId in entry.aliasVideoIds where aliasId != record.videoId {
                    var aliasRecord = record
                    aliasRecord.videoId = aliasId
                    _ = library.restoreDownloadedTrack(aliasRecord, collections: manifest.collections)
                    restoredIds.append(aliasId)
                }
                library.rememberIndividuals(individualIds.intersection(restoredIds))

                restoredCount += 1
                completedCount = index + 1
                try Task.checkCancellation()
            }

            await refreshRemoteSummary()
            try Task.checkCancellation()
            statusText = L10n.driveDownloadsRestored(restoredCount)
        } catch where Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
            statusText = L10n.driveRestoreCancelled(completedCount)
        } catch {
            downloadsDriveLog.error("Google Drive downloads restore failed: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
            statusText = nil
        }
    }

    // MARK: - Helpers

    private struct ResolvedFolders {
        var rootId: String
        var downloadsId: String?
        var artworkId: String?
    }

    private func resolveFolders(token: String, createIfMissing: Bool) async throws -> ResolvedFolders? {
        if createIfMissing {
            let rootId = try await DriveApi.findOrCreateFolder(token: token, name: Self.rootFolderName, parentId: nil)
            let downloadsId = try await DriveApi.findOrCreateFolder(token: token, name: Self.downloadsFolderName, parentId: rootId)
            let artworkId = try await DriveApi.findOrCreateFolder(token: token, name: Self.artworkFolderName, parentId: downloadsId)
            return ResolvedFolders(rootId: rootId, downloadsId: downloadsId, artworkId: artworkId)
        }
        guard let rootId = try await DriveApi.findFolder(token: token, name: Self.rootFolderName, parentId: nil) else {
            return nil
        }
        guard let downloadsId = try await DriveApi.findFolder(token: token, name: Self.downloadsFolderName, parentId: rootId) else {
            return ResolvedFolders(rootId: rootId, downloadsId: nil, artworkId: nil)
        }
        let artworkId = try await DriveApi.findFolder(token: token, name: Self.artworkFolderName, parentId: downloadsId)
        return ResolvedFolders(rootId: rootId, downloadsId: downloadsId, artworkId: artworkId)
    }

    private func listChildren(token: String, parentId: String) async throws -> [DriveFileInfo] {
        let query = "'\(parentId)' in parents and trashed = false"
        return try await DriveApi.listFiles(token: token, spaces: "drive", query: query)
    }

    private func uploadManifest(
        token: String,
        downloadsFolderId: String,
        existingId: String?,
        entries: [DriveDownloadsManifest.Entry],
        collections: [SavedCollection],
        individualVideoIds: [String]? = nil
    ) async throws -> String {
        let manifest = DriveDownloadsManifest(
            schema: 1,
            updatedAtSeconds: Int64(Date().timeIntervalSince1970),
            entries: entries.sorted { $0.record.title.localizedCaseInsensitiveCompare($1.record.title) == .orderedAscending },
            collections: collections,
            individualVideoIds: individualVideoIds
        )
        let data = try JSONEncoder().encode(manifest)
        let uploaded = try await DriveApi.uploadMultipart(
            token: token,
            name: Self.manifestFileName,
            mimeType: "application/json",
            parentId: downloadsFolderId,
            existingId: existingId,
            data: data,
            properties: ["kind": "download_manifest"]
        )
        return uploaded.id
    }

    private struct LocalDownloadGroup {
        var primary: SavedTrackRecord
        var aliases: [String]
        var fileURL: URL
    }

    /// Groups aliased videoIds pointing to the same downloaded file (`origin == .download`, skipping imported local files).
    private func uniqueLocalDownloads(from library: DownloadLibrary) -> [LocalDownloadGroup] {
        var groupedByPath: [String: (records: [SavedTrackRecord], url: URL)] = [:]
        for record in library.records.values where record.origin == .download {
            guard library.store.exists(relativePath: record.path) else { continue }
            let url = library.store.url(forRelativePath: record.path)
            var current = groupedByPath[record.path] ?? (records: [], url: url)
            current.records.append(record)
            groupedByPath[record.path] = current
        }
        return groupedByPath.values.compactMap { group in
            let sorted = group.records.sorted { $0.videoId < $1.videoId }
            guard let primary = sorted.first else { return nil }
            return LocalDownloadGroup(primary: primary, aliases: sorted.map(\.videoId), fileURL: group.url)
        }
        .sorted { $0.primary.title.localizedCaseInsensitiveCompare($1.primary.title) == .orderedAscending }
    }

    private func quickSignature(size: Int64, modMillis: Int64?, path: String) -> String {
        "\(path)|\(size)|\(modMillis ?? 0)"
    }

    private static func uniqueDriveFileName(
        for record: SavedTrackRecord,
        extension ext: String,
        reusing currentName: String?,
        taken: inout Set<String>
    ) -> String {
        if let currentName, currentName.lowercased().hasSuffix(".\(ext.lowercased())") {
            return currentName
        }
        let song = Song(
            videoId: record.videoId,
            title: record.title,
            artist: record.artist,
            albumName: record.albumName
        )
        let preferred = DownloadStore.fileName(for: song, extension: ext)
        if taken.insert(preferred).inserted {
            return preferred
        }
        let stem = URL(fileURLWithPath: preferred).deletingPathExtension().lastPathComponent
        let disambiguated = "\(stem) [\(record.videoId)].\(ext)"
        taken.insert(disambiguated)
        return disambiguated
    }

    private static func computeSHA256(at url: URL) async throws -> String {
        let hash = Task.detached(priority: .utility) {
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                var hasher = SHA256()
                let chunkSize = 1_048_576
                while true {
                    try Task.checkCancellation()
                    guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
                    hasher.update(data: chunk)
                }
                return hasher.finalize().map { String(format: "%02x", $0) }.joined()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                downloadsDriveLog.error("SHA-256 read failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
                throw error
            }
        }
        return try await withTaskCancellationHandler {
            try await hash.value
        } onCancel: {
            hash.cancel()
        }
    }

    private static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "flac": return "audio/flac"
        case "m4a", "mp4": return "audio/mp4"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "opus", "ogg": return "audio/ogg"
        case "aiff", "aif": return "audio/aiff"
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "jpg", "jpeg": return "image/jpeg"
        default: return "application/octet-stream"
        }
    }
}

private extension DownloadStore {
    static func modificationMillisForBackup(_ url: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        guard let date = attributes?[.modificationDate] as? Date else { return nil }
        let millis = Int64(date.timeIntervalSince1970 * 1_000)
        return millis > 0 ? millis : nil
    }
}
