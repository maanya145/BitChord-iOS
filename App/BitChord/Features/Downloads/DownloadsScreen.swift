import BitChordCore
import Downloads
import NetworkLibrary
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The Downloads folder (and the Local Music folder): ports ui/screens/LocalMusicScreen.kt as
/// MainActivity.kt placed it for `local:downloads` and `local:all`.
///
/// The page is a snapshot of the folder, taken again whenever the record of what's on disk changes
/// — a track saved or deleted while it is open changes counts and rows in three tabs at once.
struct DownloadsScreen: View {
    /// Which folder. The shell routes `.downloads` here with the Downloads folder and `.localMusic`
    /// with Local Music (see `AppRoute.downloads` / `.localMusic`).
    var folder: LocalFolder = .downloads

    init(folder: LocalFolder = .downloads) {
        self.folder = folder
    }

    @Environment(AppModel.self) private var model
    @State private var songs: [Song] = []
    @State private var collections: [DownloadedCollection] = []
    @State private var loaded = false
    @State private var picker: LocalMusicPickerMode?
    @State private var mediaPermissionDenied = false

    var body: some View {
        let context = DownloadsContext.shared(for: model)
        let service = context.service
        let isDownloads = folder == .downloads
        LocalMusicView(
            title: folder.title,
            subtitle: isDownloads ? L10n.downloadedSongs : L10n.audioFilesOnDevice,
            browseId: folder.browseId,
            songs: songs,
            collections: collections,
            isDownloads: isDownloads,
            emptyMessage: folder.emptyMessage,
            isLoading: !loaded,
            onDelete: isDownloads ? { chosen in service.delete(chosen.map(\.videoId)) } : nil,
            onUpload: isDownloads && service.canUploadToWebDAV ? { chosen in Task { await context.upload(chosen) } } : nil,
            onImport: isDownloads ? nil : { picker = .importAudio },
            onLinkFolder: isDownloads ? nil : { picker = .linkFolder },
            onSyncLinkedFolder: isDownloads ? nil : {
                Task { await context.syncLocalMusic(force: true, notifyWhenEmpty: true) }
            },
            onUnlinkFolder: isDownloads ? nil : { context.unlinkLocalFolder() },
            onToggleMediaLibrary: isDownloads ? nil : {
                Task {
                    let next = !model.settings.localMusicMediaLibraryEnabled
                    let status = await context.setMediaLibrarySync(enabled: next)
                    if next, status == .denied {
                        mediaPermissionDenied = true
                    }
                }
            },
            isDownloaded: { _ in false }
        )
        .navigationBarTitleDisplayMode(.inline)
        .task(id: folder) {
            guard folder == .localMusic else { return }
            await context.syncLocalMusic(force: false, notifyWhenEmpty: false)
        }
        .task(id: service.libraryVersion) {
            let listed = await service.songs(in: folder)
            // A newer change has started its own listing; this one's rows are already stale.
            guard !Task.isCancelled else { return }
            songs = listed
            // Only the Downloads folder has releases behind it: Local Music is files this app never
            // asked for, so there is nothing on record about how they were grouped.
            collections = isDownloads ? service.collections(among: listed) : []
            loaded = true
            #if DEBUG
            openDebugTargets()
            #endif
            // Show the list immediately. Publish measured lengths together if this listing is still current.
            if isDownloads, let resolved = await DownloadedAudioInspector.shared.resolvingDurations(in: listed),
               !Task.isCancelled {
                songs = resolved
            }
        }
        .sheet(item: $picker) { mode in
            LocalMusicPicker(mode: mode, downloads: context)
        }
        .mediaLibraryPermissionAlert(isPresented: $mediaPermissionDenied)
        .webDavConflictPrompt(context)
        // A container: without this the screen identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.downloads.\(folder.rawValue)")
    }

    #if DEBUG
    /// `-downloadsOpen` targets that act on the page (see ``DownloadsDemoService``).
    private func openDebugTargets() {
        guard folder == .downloads else { return }
        let router = model.router
        if DownloadsDemoService.take("manager") { router.open(.downloadQueue) }
        if DownloadsDemoService.take("smb") { router.open(.networkLibrary(.smb)) }
        if DownloadsDemoService.take("webdav") { router.open(.networkLibrary(.webDAV)) }
        if DownloadsDemoService.take("local") { router.open(AppRoute.browse(LocalBrowseID.all)) }
    }
    #endif
}

extension View {
    /// Prompts the user to grant Media & Apple Music access in iOS Settings when previously denied.
    func mediaLibraryPermissionAlert(isPresented: Binding<Bool>) -> some View {
        alert(DownloadsText.appleMusicLibrary, isPresented: isPresented) {
            Button(DownloadsText.openIosSettings) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button(L10n.cancel, role: .cancel) {}
        } message: {
            Text(DownloadsText.mediaLibraryDenied)
        }
    }

    /// Asks what to do when a WebDAV upload finds the name already taken (WebDavConflictAlert).
    func webDavConflictPrompt(_ context: DownloadsContext) -> some View {
        modifier(WebDavConflictPromptModifier(context: context))
    }
}

extension DownloadStore {
    /// Resolve only finished tracks inside Downloads, never a cache fragment or a linked file.
    func exportAudio(_ record: SavedTrackRecord) throws -> (url: URL, type: UTType) {
        let url = url(forRelativePath: record.path)
        guard record.origin == .download,
              url.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL
                == tracksDirectory.resolvingSymlinksInPath().standardizedFileURL else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0,
              let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .audio) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (url, type)
    }
}

struct DownloadExportBatch: Identifiable, Sendable {
    let id = UUID()
    let urls: [URL]

    /// Check the whole selection off the main actor before presenting Files.
    nonisolated init(records: [SavedTrackRecord], store: DownloadStore) throws {
        var seen = Set<String>()
        urls = try records.compactMap { record in
            try Task.checkCancellation()
            guard seen.insert(record.path).inserted else { return nil }
            return try store.exportAudio(record).url
        }
    }
}

/// Files copies the originals directly, including mixed formats, without staging a second library.
struct DownloadExportPicker: UIViewControllerRepresentable {
    let urls: [URL]
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss

    init(urls: [URL], onSaved: @escaping () -> Void) {
        self.urls = urls
        self.onSaved = onSaved
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: DownloadExportPicker

        init(parent: DownloadExportPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if !urls.isEmpty { parent.onSaved() }
            parent.dismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.dismiss()
        }
    }
}

enum LocalMusicPickerMode: Identifiable {
    case importAudio, linkFolder
    var id: Self { self }
}

/// Files can start on Recents, where Open stays disabled until the user browses to a directory.
struct LocalMusicPicker: View {
    let mode: LocalMusicPickerMode
    let downloads: DownloadsContext

    var body: some View {
        LocalMusicDocumentPicker(mode: mode, downloads: downloads)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if mode == .linkFolder {
                    Text(DownloadsText.folderPickerHint)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(.bar)
                }
            }
    }
}

/// A single presenter keeps the selected Files action stable through menu dismissal and cancellation.
private struct LocalMusicDocumentPicker: UIViewControllerRepresentable {
    let mode: LocalMusicPickerMode
    let downloads: DownloadsContext
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Open in place so a folder bookmark points to the original provider, never an Inbox copy.
        let types: [UTType] = mode == .linkFolder ? [.folder] : [.audio, .folder]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = mode == .importAudio
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: LocalMusicDocumentPicker

        init(parent: LocalMusicDocumentPicker) { self.parent = parent }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.dismiss()
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.dismiss()
            let context = parent.downloads
            guard let firstURL = urls.first else {
                context.notify(L10n.noLocalAudioFound, AppSymbol.error)
                return
            }
            let mode = parent.mode
            Task {
                if mode == .linkFolder {
                    await context.linkLocalFolder(at: firstURL)
                    return
                }
                let outcome = await context.service.importFiles(at: urls)
                if !outcome.imported.isEmpty {
                    context.notify(DownloadsText.localSyncAdded(outcome.imported.count), "music.note.list")
                } else if let first = outcome.skipped.first {
                    context.notify("\(first.name): \(first.reason)", AppSymbol.error)
                } else {
                    context.notify(L10n.noLocalAudioFound, AppSymbol.error)
                }
            }
        }
    }
}

private struct WebDavConflictPromptModifier: ViewModifier {
    @Bindable var context: DownloadsContext

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: { context.conflict != nil },
            // Dismissing without an answer is a skip, as the Android dialog's dismiss was.
            set: { if !$0, context.conflict != nil { context.resolveConflict(.skip) } }
        )) {
            if let conflict = context.conflict {
                WebDavConflictPrompt(fileName: conflict.fileName,
                                     showApplyToAll: conflict.remaining > 0,
                                     applyToAll: $context.applyToAll,
                                     onChoose: { context.resolveConflict($0) })
                    .presentationDetents([.height(conflict.remaining > 0 ? 330 : 280)])
                    .presentationDragIndicator(.visible)
            }
        }
    }
}

/// AccountAlerts.kt's WebDavConflictAlert. A system alert can't carry the "Apply to all" box, so
/// the same title, message, three answers and box sit in a short sheet.
struct WebDavConflictPrompt: View {
    let fileName: String
    let showApplyToAll: Bool
    @Binding var applyToAll: Bool
    let onChoose: (WebDavUploads.Choice) -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                Text(L10n.webdavConflictTitle(fileName))
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.webdavConflictMessage)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 14)
            Divider()
            choice(L10n.webdavKeepBoth, emphasised: true, identifier: "webdav.keepBoth") { onChoose(.keepBoth) }
            Divider()
            choice(L10n.webdavOverwrite, identifier: "webdav.overwrite") { onChoose(.overwrite) }
            Divider()
            choice(L10n.webdavSkip, identifier: "webdav.skip") { onChoose(.skip) }
            if showApplyToAll {
                Divider()
                Toggle(L10n.webdavApplyToAll, isOn: $applyToAll)
                    .tint(AppTheme.switchTint)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .accessibilityIdentifier("webdav.applyToAll")
            }
            Spacer(minLength: 0)
        }
        .environment(\.layoutDirection, LanguageBundle.layoutDirection)
    }

    private func choice(_ label: String, emphasised: Bool = false, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(emphasised ? .body.weight(.semibold) : .body)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .accessibilityIdentifier(identifier)
    }
}
