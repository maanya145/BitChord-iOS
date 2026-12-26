// Google Drive backup, sync schedule, and cross-device Replay management settings screen.
import BitChordCore
import SwiftUI

/// Where the songs' backup sits on Drive, as the listener would find it.
@MainActor private var downloadsDrivePath: String {
    L10n.driveDownloadsPath(DriveDownloadsBackup.rootFolderName, DriveDownloadsBackup.downloadsFolderName)
}

/// Opened from Settings → Your data → Google Drive Backup.
/// Manages Google Drive OAuth, automatic backup cadence, synced devices, and device restore.
struct DriveBackupScreen: View {
    @Environment(AppModel.self) private var app
    @State private var manager = DriveBackupManager.shared
    @State private var downloadsBackup = DriveDownloadsBackup.shared
    @State private var showingDevices = false
    @State private var refreshOnOpen = true
    @State private var deviceToDelete: RemoteDriveDevice?
    @State private var confirmRestoreDownloads = false
    @State private var confirmDeleteDownloads = false

    var body: some View {
        List {
            driveAccountSection

            if manager.isConnected {
                downloadedSongsSection
                scheduleSection
                if !manager.needsDevice { syncedDevicesSection }
            }
        }
        .settingsGroupList()
        .collectionsListBottomInset()
        .navigationTitle(L10n.driveBackupTitle)
        .navigationBarTitleDisplayMode(.large)
        .modifier(DriveBackupAlertsModifier(
            deviceToDelete: $deviceToDelete,
            confirmRestoreDownloads: $confirmRestoreDownloads,
            confirmDeleteDownloads: $confirmDeleteDownloads,
            manager: manager,
            downloadsBackup: downloadsBackup
        ))
        .sheet(isPresented: $showingDevices) {
            DriveDevicesSheet(manager: manager, refreshOnOpen: refreshOnOpen)
        }
        #if DEBUG
        .onAppear {
            if SettingsDebugLaunch.rawTarget == "driveDevices", manager.isConnected { showingDevices = true }
        }
        #endif
        .task(id: "\(manager.isConnected)|\(manager.hasDownloadsFileScope)") {
            await downloadsBackup.refreshRemoteSummary()
        }
    }

    @ViewBuilder
    private var driveAccountSection: some View {
        SettingsGroup(header: "Google Drive", topSpacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.driveAccountPrivacy)
                Text(L10n.driveSyncDownloadsDetail(downloadsDrivePath))
                Text(L10n.driveBackupPrivacy)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if manager.isConnected {
                LabeledContent(L10n.driveGoogleAccount, value: manager.accountEmail ?? "")
                if !manager.needsDevice, let lastSyncAt = manager.lastSyncAt {
                    LabeledContent(L10n.driveLastSynced, value: lastSyncAt.formatted(date: .abbreviated, time: .shortened))
                }
                if let status = manager.statusText ?? (downloadsBackup.isRunning ? downloadsBackup.statusText : nil) {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(status)
                            .foregroundStyle(.secondary)
                    }
                }
                if !manager.needsDevice {
                    Button {
                        Task { await manager.syncNow(stats: app.replayStats, downloadLibrary: app.downloadLibrary) }
                    } label: {
                        Label(L10n.driveSyncNow, systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(manager.isSyncing || downloadsBackup.isRunning)
                }
                SettingsRow(
                    symbol: "rectangle.on.rectangle",
                    title: manager.needsDevice ? L10n.driveChooseDevice : L10n.driveRestoreAsTitle,
                    subtitle: manager.needsDevice ? L10n.driveChooseDeviceSubtitle : L10n.driveRestoreAsSubtitle
                ) {
                    refreshOnOpen = true
                    showingDevices = true
                }
                .disabled(manager.isSyncing || downloadsBackup.isRunning)

                Button(L10n.driveDisconnect, role: .destructive) {
                    Task { await manager.disconnect(stats: app.replayStats) }
                }
                .disabled(manager.isSyncing || downloadsBackup.isRunning)
            } else {
                if let status = manager.statusText ?? (downloadsBackup.isRunning ? downloadsBackup.statusText : nil) {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(status)
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    Task {
                        await manager.connect(stats: app.replayStats)
                        if manager.needsDevice {
                            refreshOnOpen = false
                            showingDevices = true
                        }
                    }
                } label: {
                    Label(L10n.driveConnect, systemImage: "icloud.and.arrow.up")
                }
                .disabled(manager.isSyncing || !DriveAuthSession.isConfigured)

            }

            if !DriveAuthSession.isConfigured {
                Text(L10n.driveUnavailable)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let err = manager.lastError {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private var scheduleSection: some View {
        SettingsGroup(
            header: L10n.driveScheduleDevice,
            footer: L10n.driveScheduleDetail
        ) {
            Picker(L10n.driveAutoSync, selection: Binding(
                get: { manager.frequency },
                set: { manager.setFrequency($0) }
            )) {
                ForEach(BackupFrequency.allCases) { freq in
                    Text(freq.label).tag(freq)
                }
            }
            Toggle(L10n.driveCellular, isOn: Binding(
                get: { manager.overCellular },
                set: { manager.setOverCellular($0) }
            ))
            .tint(AppTheme.switchTint)
            TextField(L10n.driveDeviceName, text: Binding(
                get: { manager.deviceName },
                set: { manager.setDeviceName($0) }
            ))
        }
    }

    @ViewBuilder
    private var syncedDevicesSection: some View {
        SettingsGroup(
            header: L10n.driveSyncedDevicesCount(manager.devices.count),
            footer: L10n.driveHistoryDetail
        ) {
            if manager.devices.isEmpty {
                Text(L10n.driveNoDevices)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(manager.devices) { device in
                    syncedDeviceRow(device)
                }
            }
        }
    }

    private func syncedDeviceRow(_ device: RemoteDriveDevice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(device.name)
                    .font(.headline)
                if device.deviceId == manager.deviceId {
                    Text(L10n.driveThisDevice)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                }
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: device.sizeBytes, countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(L10n.driveDeviceUpdated(device.monthCount, device.updatedAt.formatted(date: .abbreviated, time: .shortened)))
                .font(.caption)
                .foregroundStyle(.secondary)
            if device.deviceId != manager.deviceId {
                Button(L10n.remove, role: .destructive) {
                    deviceToDelete = device
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .disabled(manager.isSyncing || downloadsBackup.isRunning)
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var downloadedSongsSection: some View {
        let pending = downloadsBackup.pendingSummary(library: app.downloadLibrary)
        SettingsGroup(
            header: L10n.driveDownloadsBackup,
            footer: L10n.driveDownloadsDetail(downloadsDrivePath)
        ) {
            LabeledContent(L10n.driveFolder, value: "BitChord Backups › Downloads")

            if !manager.hasDownloadsFileScope {
                Text(L10n.driveFolderAccessDetail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button {
                    Task {
                        if await manager.authorizeDownloadsFolderAccess() {
                            await downloadsBackup.refreshRemoteSummary()
                        }
                    }
                } label: {
                    Label(L10n.driveGrantDownloadsAccess, systemImage: "folder.badge.plus")
                }
                .disabled(manager.isSyncing || downloadsBackup.isRunning)
            } else {
                if let summary = downloadsBackup.remoteSummary {
                    let sizeText = ByteCountFormatter.string(fromByteCount: summary.totalBytes, countStyle: .file)
                    LabeledContent(
                        L10n.driveBackedUp,
                        value: L10n.driveSongCountSize(summary.trackCount, sizeText)
                    )
                }

                if pending.pendingTrackCount > 0 {
                    let pendingSize = ByteCountFormatter.string(fromByteCount: pending.pendingBytes, countStyle: .file)
                    LabeledContent(
                        L10n.driveReadyBackup,
                        value: L10n.driveSongCountSize(pending.pendingTrackCount, pendingSize)
                    )
                } else if pending.totalLocalTracks > 0 {
                    LabeledContent(
                        L10n.driveOnDevice,
                        value: L10n.driveSongsUpToDate(pending.totalLocalTracks)
                    )
                }

                if let lastBackup = downloadsBackup.lastBackupAt {
                    LabeledContent(L10n.driveLastSongsBackup, value: lastBackup.formatted(date: .abbreviated, time: .shortened))
                }

                Toggle(L10n.driveAutoBackupDownloads, isOn: Binding(
                    get: { downloadsBackup.autoBackupEnabled },
                    set: { downloadsBackup.setAutoBackup($0) }
                ))
                .tint(AppTheme.switchTint)
                .disabled(downloadsBackup.isRunning)

                if downloadsBackup.isRunning {
                    VStack(alignment: .leading, spacing: 8) {
                        if let fraction = downloadsBackup.progressFraction {
                            ProgressView(value: fraction)
                                .tint(Color.accentColor)
                        } else {
                            ProgressView()
                        }
                        HStack {
                            Text(downloadsBackup.statusText ?? L10n.driveTransferWorking)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Spacer()
                            Button(L10n.cancel, role: .cancel) {
                                downloadsBackup.cancelActiveOperation()
                            }
                            .font(.caption.weight(.semibold))
                            .disabled(downloadsBackup.isCancelling)
                        }
                    }
                    .padding(.vertical, 4)
                } else if let status = downloadsBackup.statusText {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                let missingCount = downloadsBackup.missingFromDeviceCount(library: app.downloadLibrary)

                if pending.pendingTrackCount > 0 {
                    Button {
                        Task { await downloadsBackup.backUpDownloads(library: app.downloadLibrary) }
                    } label: {
                        Label(L10n.driveBackUpPending(pending.pendingTrackCount), systemImage: "icloud.and.arrow.up")
                    }
                    .disabled(downloadsBackup.isRunning || manager.isSyncing)
                } else if pending.totalLocalTracks == 0 {
                    Text(L10n.driveNoDownloadedSongs)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if missingCount > 0 {
                    Button {
                        confirmRestoreDownloads = true
                    } label: {
                        Label(
                            L10n.driveRestoreMissing(missingCount),
                            systemImage: "icloud.and.arrow.down"
                        )
                    }
                    .disabled(downloadsBackup.isRunning || manager.isSyncing)
                }

                if (downloadsBackup.remoteSummary?.trackCount ?? 0) > 0 {
                    Button(L10n.driveDeleteDownloads, role: .destructive) {
                        confirmDeleteDownloads = true
                    }
                    .disabled(downloadsBackup.isRunning || manager.isSyncing)
                }
            }

            if let err = downloadsBackup.lastError {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }
}

private struct DriveDevicesSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let manager: DriveBackupManager
    let refreshOnOpen: Bool
    @State private var selected: RemoteDriveDevice?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                if manager.needsDevice {
                    SettingsGroup(footer: L10n.driveNewDeviceFooter, topSpacing: 12) {
                        SettingsRow(symbol: "icloud.and.arrow.up", title: L10n.driveNewDevice,
                                    subtitle: manager.deviceName,
                                    enabled: !loading && !manager.isSyncing && manager.deviceListError == nil) {
                            Task { await manager.chooseNewDevice(stats: app.replayStats) }
                            dismiss()
                        }
                        .listRowBackground(Color.primary.opacity(0.075))
                    }
                }
                SettingsGroup(header: L10n.driveRestoreAsHeader) {
                    if loading || manager.isSyncing {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(L10n.driveDevicesChecking).foregroundStyle(.secondary)
                        }
                    } else if let error = manager.deviceListError {
                        SettingsRow(symbol: "arrow.clockwise", title: L10n.retry,
                                    subtitle: L10n.driveDevicesFailed(error)) {
                            Task { await manager.refreshDevices(interactive: true) }
                        }
                        .listRowBackground(Color.primary.opacity(0.075))
                    } else {
                        let others = manager.devices.filter { $0.id != manager.deviceId }
                        if others.isEmpty {
                            Text(L10n.driveDevicesNoneOther).foregroundStyle(.secondary)
                        }
                        ForEach(others) { device in
                            Button {
                                selected = device
                            } label: {
                                HStack(spacing: 14) {
                                    SettingsIcon(symbol: "iphone")
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(device.name).font(.headline).foregroundStyle(.primary)
                                        Text(device.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                        Text(L10n.driveDeviceMonthsSize(SettingsBackup.countOfMonths(device.monthCount), ByteCountFormatter.string(fromByteCount: device.sizeBytes, countStyle: .file)))
                                    }
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    Image(systemName: "icloud.and.arrow.down").accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.primary.opacity(0.075))
                            .accessibilityHint(L10n.driveRestoreAction)
                        }
                    }
                }
            }
            .settingsGroupList()
            .scrollContentBackground(.hidden)
            .navigationTitle(L10n.driveDevicesTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.close, systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(26)
        .presentationBackground {
            if colorScheme == .dark {
                PlayerSheetGlassBackdrop()
            } else if reduceTransparency || app.settings.reduceDynamicBlur {
                Color(.systemBackground)
            } else {
                Rectangle().fill(.thinMaterial)
            }
        }
        .task {
            if refreshOnOpen { await manager.refreshDevices() }
            loading = false
        }
        .alert(L10n.driveRestoreConfirmTitle(selected?.name ?? ""), isPresented: Binding(
            get: { selected != nil },
            set: { if !$0 { selected = nil } }
        ), presenting: selected) { device in
            Button(L10n.cancel, role: .cancel) {}
            Button(L10n.driveRestoreAction, role: .destructive) {
                Task { await manager.restore(device: device, stats: app.replayStats) }
                dismiss()
            }
        } message: { device in
            Text(manager.keepsLocalListening ? L10n.driveRestoreFirst : L10n.driveRestoreConfirmBody(device.name))
        }
    }
}

private struct DriveBackupAlertsModifier: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var deviceToDelete: RemoteDriveDevice?
    @Binding var confirmRestoreDownloads: Bool
    @Binding var confirmDeleteDownloads: Bool
    let manager: DriveBackupManager
    let downloadsBackup: DriveDownloadsBackup

    func body(content: Content) -> some View {
        content
            .alert(L10n.driveRemoveDevicePrompt, isPresented: Binding(
                get: { deviceToDelete != nil },
                set: { if !$0 { deviceToDelete = nil } }
            )) {
                Button(L10n.cancel, role: .cancel) { deviceToDelete = nil }
                Button(L10n.remove, role: .destructive) {
                    if let dev = deviceToDelete {
                        Task { await manager.deleteRemoteDevice(dev) }
                    }
                    deviceToDelete = nil
                }
            } message: {
                let name = deviceToDelete?.name ?? L10n.driveDeviceFallback
                Text(L10n.driveRemoveDeviceDetail(name))
            }
            .alert(L10n.driveRestoreDownloadsPrompt, isPresented: $confirmRestoreDownloads) {
                Button(L10n.cancel, role: .cancel) {}
                Button(L10n.driveRestoreAction) {
                    Task { await downloadsBackup.restoreDownloads(library: app.downloadLibrary) }
                }
            } message: {
                Text(L10n.driveRestoreDownloadsDetail(downloadsDrivePath))
            }
            .alert(L10n.driveDeleteDownloadsPrompt, isPresented: $confirmDeleteDownloads) {
                Button(L10n.cancel, role: .cancel) {}
                Button(L10n.delete, role: .destructive) {
                    Task { await downloadsBackup.deleteRemoteDownloadsBackup() }
                }
            } message: {
                Text(L10n.driveDeleteDownloadsDetail(downloadsDrivePath))
            }
            .alert(L10n.driveError, isPresented: Binding(
                get: { manager.lastError != nil },
                set: { if !$0 { manager.lastError = nil } }
            )) {
                Button(L10n.ok, role: .cancel) { manager.lastError = nil }
            } message: {
                Text(manager.lastError ?? "")
            }
    }
}
