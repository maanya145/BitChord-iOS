// Syncs a user-linked Files folder bookmark into DownloadLibrary incrementally on launch and demand.
import BitChordCore
import Foundation

/// Outcome of syncing a user-linked local folder into ``DownloadLibrary``.
public struct LocalFolderSyncResult: Sendable {
    public var importedCount: Int = 0
    public var refreshedBookmark: Data?
    public var bookmarkUnreadable: Bool = false

    public init(importedCount: Int = 0, refreshedBookmark: Data? = nil, bookmarkUnreadable: Bool = false) {
        self.importedCount = importedCount
        self.refreshedBookmark = refreshedBookmark
        self.bookmarkUnreadable = bookmarkUnreadable
    }
}

/// Manages a security-scoped bookmark for a user-chosen Files folder and incrementally imports new tracks.
@MainActor
public final class LocalFolderSync {
    private let library: DownloadLibrary
    private static let indexFileName = "linked_folder_index.json"

    private struct ScannedFile: Codable, Sendable {
        var size: Int64
        var modifiedMillis: Int64
        var videoId: String
    }

    private struct DiscoveredFile: Sendable {
        var url: URL
        var relativeKey: String
        var size: Int64
        var modifiedMillis: Int64
    }

    public init(library: DownloadLibrary) {
        self.library = library
    }

    /// Keep the previous folder's index until the new bookmark resolves and can be read.
    public func createBookmark(for folderURL: URL) throws -> Data {
        let scoped = folderURL.startAccessingSecurityScopedResource()
        defer { if scoped { folderURL.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        let options: URL.BookmarkCreationOptions = .withSecurityScope
        #else
        let options: URL.BookmarkCreationOptions = .minimalBookmark
        #endif
        return try folderURL.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Drops cached per-file scan timestamps (for example when unlinking or relinking a folder).
    public func clearIndex() {
        let url = library.store.records.url(for: Self.indexFileName)
        do {
            if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            DebugLog.w("Downloads", "could not remove linked folder scan index", error: error)
        }
    }

    /// Resolves `bookmarkData`, scans eligible audio files, and imports any new or modified tracks.
    public func sync(
        bookmarkData: Data, replacingFolder: Bool = false,
        filterNonMusicAudio: @escaping @MainActor () -> Bool = { true }
    ) async -> LocalFolderSyncResult {
        var stale = false
        let folderURL: URL
        do {
            #if os(macOS)
            let resolveOptions: URL.BookmarkResolutionOptions = .withSecurityScope
            #else
            let resolveOptions: URL.BookmarkResolutionOptions = []
            #endif
            folderURL = try URL(
                resolvingBookmarkData: bookmarkData,
                options: resolveOptions,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
        } catch {
            DebugLog.e("Downloads", "could not resolve linked local folder bookmark", error: error)
            return LocalFolderSyncResult(bookmarkUnreadable: true)
        }

        let scoped = folderURL.startAccessingSecurityScopedResource()
        defer { if scoped { folderURL.stopAccessingSecurityScopedResource() } }

        var result = LocalFolderSyncResult()
        if stale {
            do {
                #if os(macOS)
                let createOptions: URL.BookmarkCreationOptions = .withSecurityScope
                #else
                let createOptions: URL.BookmarkCreationOptions = .minimalBookmark
                #endif
                result.refreshedBookmark = try folderURL.bookmarkData(
                    options: createOptions,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            } catch {
                DebugLog.w("Downloads", "could not refresh stale folder bookmark", error: error)
            }
        }

        let discovered: [DiscoveredFile]
        do {
            discovered = try await Task.detached(priority: .utility) {
                try Self.discoverFiles(in: folderURL)
            }.value
        } catch {
            DebugLog.w("Downloads", "Could not read the linked music directory", error: error)
            return LocalFolderSyncResult(bookmarkUnreadable: true)
        }

        var index = replacingFolder ? [:] : loadIndex()
        var indexDirty = replacingFolder
        let importer = LocalMusicImporter(library: library, filterNonMusicAudio: filterNonMusicAudio)
        var importOutcome = LocalImportResult()
        var linkedFolders: [String: String] = [:]

        for file in discovered {
            let id: String
            if let known = index[file.relativeKey],
               known.size == file.size,
               known.modifiedMillis == file.modifiedMillis,
               let path = library.saved[known.videoId],
               library.store.exists(relativePath: path) {
                id = known.videoId
            } else {
                guard let importedId = await importer.importFile(file.url, root: folderURL, into: &importOutcome) else { continue }
                id = importedId
                index[file.relativeKey] = ScannedFile(
                    size: file.size,
                    modifiedMillis: file.modifiedMillis,
                    videoId: importedId
                )
                indexDirty = true
            }
            // Imports deduplicate by content. Keep the first path in the sorted scan for identical copies.
            if linkedFolders[id] == nil {
                linkedFolders[id] = LocalMusicImporter.sourceFolder(of: file.url, root: folderURL)
            }
        }

        library.updateImportFolders(linkedFolders)
        if indexDirty {
            saveIndex(index)
        }
        result.importedCount = importOutcome.imported.count
        return result
    }

    private nonisolated static func discoverFiles(in folderURL: URL) throws -> [DiscoveredFile] {
        // A provider can resolve a bookmark yet deny directory access. Empty folders are valid.
        _ = try FileManager.default.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil)
        let rootPath = folderURL.path(percentEncoded: false)
        let normalizedRoot = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return LocalMusicImporter.audioFiles(in: folderURL).compactMap { fileURL in
            let fullPath = fileURL.path(percentEncoded: false)
            let relative = fullPath.hasPrefix(normalizedRoot)
                ? String(fullPath.dropFirst(normalizedRoot.count))
                : fileURL.lastPathComponent
            let size = DownloadStore.fileSize(fileURL)
            guard size > 0 else { return nil }
            let mtime = DownloadStore.modificationMillis(fileURL) ?? 0
            return DiscoveredFile(url: fileURL, relativeKey: relative, size: size, modifiedMillis: mtime)
        }
    }

    private func loadIndex() -> [String: ScannedFile] {
        do {
            return try library.store.records.load([String: ScannedFile].self, from: Self.indexFileName) ?? [:]
        } catch {
            DebugLog.w("Downloads", "linked folder index unreadable; rebuilding", error: error)
            return [:]
        }
    }

    private func saveIndex(_ index: [String: ScannedFile]) {
        do {
            try library.store.records.save(index, to: Self.indexFileName)
        } catch {
            DebugLog.e("Downloads", "could not save linked folder index", error: error)
        }
    }
}
