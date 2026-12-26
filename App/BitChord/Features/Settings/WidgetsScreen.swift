// Widgets settings screen: live visual previews of Artwork, Glass, Vinyl, Minimal, and Lock Screen widgets with App Group diagnostics.

import BitChordCore
import os
import PhotosUI
import SwiftUI
import UIKit
import WidgetKit

/// Opened from Settings → Widgets.
/// Shows live visual previews of every widget size/style, App Group status, and a manual reload trigger.
struct WidgetsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player

    @State private var selectedStyle: WidgetStyle = WidgetStyle.loadPreferred()
    @State private var selectedLockStyle: LockWidgetStyle = LockWidgetStyle.loadPreferred()
    @State private var liveSnapshot: NowPlayingSnapshot?
    @State private var liveArt: WidgetArt?
    @State private var playerSnapshot: NowPlayingSnapshot?
    @State private var playerArt: WidgetArt?
    @State private var refreshNotice: String?
    @State private var wallpaperConfig: WidgetWallpaperConfig = WidgetWallpaperConfig.load()
    @State private var editingWallpaper = false
    @State private var hasWallpaper: Bool = WidgetWallpaperStore.hasWallpaper
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var idlePreviewSmall: UIImage?
    @State private var idlePreviewMedium: UIImage?

    private static let logger = Logger(subsystem: "com.music.bitchord", category: "WidgetsScreen")

    private var activePreviewSnapshot: NowPlayingSnapshot? {
        liveSnapshot ?? WidgetSnapshotObserver.snapshot(of: player) ?? playerSnapshot
    }

    private var previewSnapshot: NowPlayingSnapshot {
        activePreviewSnapshot ?? WidgetFace.previewSnapshot
    }

    private var previewArt: WidgetArt? {
        guard activePreviewSnapshot != nil else { return nil }
        if liveSnapshot != nil {
            // The saved file can still be the last song's while the new cover is fetched.
            return playerArt ?? liveArt
        }
        return playerArt
    }

    private var previewHeaderTitle: String {
        if liveSnapshot != nil { return L10n.widgetPreviewLive }
        if playerSnapshot != nil { return L10n.widgetPreviewLoaded }
        return L10n.widgetPreviewSample
    }

    private var previewHeaderDetail: String {
        if liveSnapshot != nil { return previewSnapshot.title }
        if playerSnapshot != nil { return L10n.widgetPreviewPlayToSync(previewSnapshot.title) }
        return L10n.widgetPreviewPlayTrack
    }

    var body: some View {
        List {
            // MARK: - Connection status / eSign warning
            if !SharedConstants.isAppGroupAvailable {
                esignWarningSection
            }

            // MARK: - Transparent Idle Background
            transparentIdleSection

            // MARK: - Live Visual Gallery
            Section {
                Picker(L10n.widgetStyle, selection: $selectedStyle) {
                    ForEach(WidgetStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.vertical, 4)

                VStack(spacing: 18) {
                    previewLabel(
                        title: previewHeaderTitle,
                        detail: previewHeaderDetail
                    )

                    HStack(spacing: 12) {
                        widgetPreviewCard(L10n.widgetPreviewSmall) {
                            CompactWidgetView(snapshot: previewSnapshot, art: previewArt, style: selectedStyle, canvas: .inline)
                                .frame(width: 142, height: 142)
                        }
                        widgetPreviewCard(L10n.widgetPreviewIdle) {
                            CompactWidgetView(
                                snapshot: nil,
                                art: nil,
                                style: selectedStyle,
                                canvas: .inline,
                                idleWallpaper: idlePreviewSmall,
                                idleDimOpacity: wallpaperConfig.dimOpacity
                            )
                            .frame(width: 142, height: 142)
                        }
                    }
                    .allowsHitTesting(false)

                    widgetPreviewCard("StandBy") {
                        HStack(spacing: 12) {
                            StandByWidgetContent(face: WidgetFace(previewSnapshot), art: previewArt, style: selectedStyle)
                                .padding(8)
                                .frame(width: 142, height: 142)
                            StandByWidgetContent(face: WidgetFace(nil), art: nil, style: selectedStyle)
                                .padding(8)
                                .frame(width: 142, height: 142)
                        }
                        .background(.black, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                    .allowsHitTesting(false)

                    widgetPreviewCard(L10n.widgetPreviewWide) {
                        WideWidgetView(snapshot: previewSnapshot, art: previewArt, style: selectedStyle, canvas: .inline)
                            .frame(width: 296, height: 140)
                    }
                    .allowsHitTesting(false)

                    LivePillMusicBarPreview(
                        style: selectedStyle,
                        fallbackSnapshot: previewSnapshot,
                        fallbackArt: previewArt,
                        onOpenOutput: { router.present(.audioOutput) }
                    )

                    widgetPreviewCard(L10n.widgetPreviewLarge) {
                        LargeWidgetView(snapshot: previewSnapshot, art: previewArt, style: selectedStyle, canvas: .inline)
                            .frame(width: 296, height: 296)
                    }
                    .allowsHitTesting(false)
                }
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.08, green: 0.11, blue: 0.19),
                            Color(red: 0.15, green: 0.09, blue: 0.16),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            } header: {
                Label(L10n.widgetHomePreviews, systemImage: "iphone")
                    .textCase(nil)
                    .font(.subheadline.weight(.semibold))
            } footer: {
                Text(L10n.widgetHomeStyleHelp)
                    .font(.footnote)
            }

            // MARK: - Lock Screen Previews
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(LockWidgetStyle.allCases, id: \.self) { lockStyle in
                            let selected = selectedLockStyle == lockStyle
                            Button {
                                Haptics.shared.play(.select)
                                selectedLockStyle = lockStyle
                            } label: {
                                Text(lockStyle.displayName)
                                    .font(.subheadline.weight(selected ? .semibold : .medium))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        selected ? Color.accentColor : Color.secondary.opacity(0.14),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(selected ? AppTheme.onAccent : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                VStack(spacing: 14) {
                    VStack(spacing: 5) {
                        LockInlineWidgetView(snapshot: previewSnapshot, lockStyle: selectedLockStyle, canvas: .inline)
                        Text(L10n.widgetPreviewInline)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }

                    HStack(spacing: 18) {
                        VStack(spacing: 6) {
                            LockCircularWidgetView(snapshot: previewSnapshot, art: previewArt, lockStyle: selectedLockStyle, canvas: .inline)
                                .frame(width: 58, height: 58)
                            Text(L10n.widgetPreviewCircular)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        VStack(spacing: 6) {
                            LockRectangularWidgetView(snapshot: previewSnapshot, art: previewArt, lockStyle: selectedLockStyle, canvas: .inline)
                                .frame(width: 214, height: 64)
                            Text(L10n.widgetPreviewBar)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                }
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.10, green: 0.12, blue: 0.18), Color(red: 0.05, green: 0.06, blue: 0.09)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                .allowsHitTesting(false)
            } header: {
                Label(L10n.widgetLockPreviews, systemImage: "lock.iphone")
                    .textCase(nil)
                    .font(.subheadline.weight(.semibold))
            } footer: {
                Text(LocalizedStringKey(L10n.widgetLockStyleHelp))
                    .font(.footnote)
            }

            // MARK: - Reload & Diagnostics
            Section {
                Button {
                    syncAndReloadWidgets(reason: L10n.widgetRefreshedAll(selectedStyle.displayName))
                } label: {
                    HStack {
                        Label(L10n.widgetRefreshAll, systemImage: "arrow.clockwise")
                        Spacer()
                        if refreshNotice != nil {
                            Text(L10n.widgetRefreshSent)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }
                }
            } footer: {
                Text(refreshNotice ?? L10n.widgetRefreshHelp)
                    .font(.footnote)
            }
        }
        .collectionsListBottomInset()
        .navigationTitle(L10n.widgets)
        .navigationBarTitleDisplayMode(.large)
        .onAppear {
            selectedStyle = WidgetStyle.loadPreferred()
            selectedLockStyle = LockWidgetStyle.loadPreferred()
            wallpaperConfig = WidgetWallpaperConfig.load()
            hasWallpaper = WidgetWallpaperStore.hasWallpaper
            loadLiveSnapshot()
            refreshWallpaperPreviews()
        }
        .onChange(of: selectedStyle) { _, next in
            next.savePreferred()
            syncAndReloadWidgets(reason: L10n.widgetHomeStyleSynced(next.displayName))
        }
        .onChange(of: selectedLockStyle) { _, next in
            next.savePreferred()
            syncAndReloadWidgets(reason: L10n.widgetLockStyleSynced(next.displayName))
        }
        .onChange(of: editingWallpaper ? nil : wallpaperConfig) { _, next in
            guard let next else { return }
            next.save()
            refreshWallpaperPreviews()
            syncAndReloadWidgets(reason: L10n.widgetIdleUpdated)
        }
        .onChange(of: player.isPlaying) { _, _ in
            loadLiveSnapshot()
        }
        .onChange(of: player.shuffleEnabled) { _, _ in
            loadLiveSnapshot()
        }
        .task(id: selectedPhotoItem) {
            guard let item = selectedPhotoItem else { return }
            await importWallpaperScreenshot(from: item)
        }
        .task(id: player.currentSong?.videoId) {
            loadLiveSnapshot()
            await refreshPlayerPreviewArt()
        }
    }

    // MARK: - Sections

    private var transparentIdleSection: some View {
        Section {
            if hasWallpaper {
                Toggle(L10n.widgetIdleEnable, isOn: $wallpaperConfig.isEnabled)
                    .tint(AppTheme.switchTint)

                if wallpaperConfig.isEnabled {
                    VStack(spacing: 12) {
                        widgetPreviewCard(L10n.widgetIdleSlotPreview(wallpaperConfig.defaultRow.displayName)) {
                            WideWidgetView(
                                snapshot: nil,
                                art: nil,
                                style: selectedStyle,
                                canvas: .inline,
                                idleWallpaper: idlePreviewMedium,
                                idleDimOpacity: wallpaperConfig.dimOpacity
                            )
                            .frame(width: 296, height: 140)
                        }
                        .allowsHitTesting(false)
                    }
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                }

                HStack {
                    Text(L10n.widgetIdleDefaultRow)
                    Spacer()
                    Picker(L10n.widgetIdleDefaultRow, selection: $wallpaperConfig.defaultRow) {
                        ForEach(WidgetWallpaperRow.allCases, id: \.self) { row in
                            Text(row.displayName).tag(row)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 210)
                }

                HStack {
                    Text(L10n.widgetIdleColumn)
                    Spacer()
                    Picker(L10n.widgetIdleColumn, selection: $wallpaperConfig.defaultColumn) {
                        ForEach(WidgetWallpaperColumn.allCases, id: \.self) { col in
                            Text(col.displayName).tag(col)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 150)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.widgetIdleDarkness)
                        Spacer()
                        Text("\(Int((wallpaperConfig.dimOpacity * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $wallpaperConfig.dimOpacity, in: 0...0.45, step: 0.02,
                           onEditingChanged: { editingWallpaper = $0 })
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.widgetIdleBlur)
                        Spacer()
                        Text(wallpaperConfig.blurRadius < 0.5 ? L10n.off : "\(Int(wallpaperConfig.blurRadius.rounded())) pt")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $wallpaperConfig.blurRadius, in: 0...16, step: 1,
                           onEditingChanged: { editingWallpaper = $0 })
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.widgetIdleVerticalNudge)
                        Spacer()
                        Text(String(format: "%+.1f%%", wallpaperConfig.verticalOffsetFraction * 100))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $wallpaperConfig.verticalOffsetFraction, in: -0.05...0.05, step: 0.005,
                           onEditingChanged: { editingWallpaper = $0 })
                }
            }

            PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                Label(
                    hasWallpaper ? L10n.widgetIdleReplaceScreenshot : L10n.widgetIdleUploadScreenshot,
                    systemImage: "photo.on.rectangle.angled"
                )
            }

            if hasWallpaper {
                Button(role: .destructive) {
                    WidgetWallpaperStore.clearWallpaper()
                    hasWallpaper = false
                    idlePreviewSmall = nil
                    idlePreviewMedium = nil
                    syncAndReloadWidgets(reason: L10n.widgetIdleWallpaperCleared)
                } label: {
                    Label(L10n.widgetIdleRemoveScreenshot, systemImage: "trash")
                }
            }
        } header: {
            Label(L10n.widgetIdleTitle, systemImage: "rectangle.dashed")
                .textCase(nil)
                .font(.subheadline.weight(.semibold))
        } footer: {
            Text(L10n.widgetIdleHelp)
                .font(.footnote)
        }
    }

    private func refreshWallpaperPreviews() {
        idlePreviewSmall = WidgetWallpaperStore.loadCroppedWallpaper(size: .small, config: wallpaperConfig)
        idlePreviewMedium = WidgetWallpaperStore.loadCroppedWallpaper(size: .medium, config: wallpaperConfig)
    }

    private func importWallpaperScreenshot(from item: PhotosPickerItem) async {
        defer {
            if selectedPhotoItem == item { selectedPhotoItem = nil }
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  !Task.isCancelled, selectedPhotoItem == item, let image = UIImage(data: data) else {
                return
            }
            let saved = WidgetWallpaperStore.saveWallpaper(image)
            await MainActor.run {
                hasWallpaper = saved
                refreshWallpaperPreviews()
                if saved {
                    syncAndReloadWidgets(reason: L10n.widgetWallpaperApplied)
                }
            }
        } catch {
            Self.logger.error("Failed importing transparent idle wallpaper screenshot: \(error.localizedDescription)")
        }
    }

    private var esignWarningSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.orange)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.widgetAppGroupUnavailable)
                        .font(.subheadline.weight(.semibold))
                    Text(LocalizedStringKey(L10n.widgetAppGroupEntitlementMissing(SharedConstants.appGroup)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(LocalizedStringKey(L10n.widgetSideloadHelp))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Link(destination: URL(string: "https://github.com/opa334/TrollStore")!) {
                            Label("TrollStore", systemImage: "arrow.up.right")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.orange)
                        }
                        Text("·").foregroundStyle(.tertiary)
                        Link(destination: URL(string: "https://altstore.io")!) {
                            Label("AltStore", systemImage: "arrow.up.right")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.blue)
                        }
                        Text("·").foregroundStyle(.tertiary)
                        Link(destination: URL(string: "https://sidestore.io")!) {
                            Label("SideStore", systemImage: "arrow.up.right")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.purple)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.vertical, 6)
        }
    }

    // MARK: - Helpers

    private func previewLabel(title: String, detail: String) -> some View {
        VStack(spacing: 2) {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white.opacity(0.72))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
        }
    }

    private func widgetPreviewCard<Content: View>(_ caption: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 6) {
            content()
                .shadow(color: .black.opacity(0.32), radius: 12, y: 6)
            Text(caption)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.8))
        }
    }

    private func loadLiveSnapshot() {
        let snapshot = NowPlayingSnapshot.load()
        liveSnapshot = snapshot
        liveArt = WidgetArt.load(for: snapshot)
        playerSnapshot = WidgetSnapshotObserver.snapshot(of: player)
    }

    private func refreshPlayerPreviewArt() async {
        guard let song = player.currentSong else {
            playerArt = nil
            return
        }
        if let urlString = song.artworkAt(ArtworkSize.player),
           let url = URL(string: urlString),
           let fetched = await ArtworkImageCache.shared.image(for: url),
           !Task.isCancelled,
           let baked = WidgetArt.make(from: fetched) {
            playerArt = baked
            return
        }
        if !Task.isCancelled {
            playerArt = WidgetArt.load(for: NowPlayingSnapshot.load())
        }
    }

    private func syncAndReloadWidgets(reason: String) {
        selectedStyle.savePreferred()
        selectedLockStyle.savePreferred()
        app.refreshWidgets()
        loadLiveSnapshot()
        refreshNotice = reason
    }
}

/// Interactive 4×1 Music Bar driven live by PlayerController with Dynamic Artwork crossfades, drag-to-seek, and Media output.
private struct LivePillMusicBarPreview: View {
    let style: WidgetStyle
    let fallbackSnapshot: NowPlayingSnapshot
    let fallbackArt: WidgetArt?
    let onOpenOutput: () -> Void

    @Environment(PlayerController.self) private var player
    @State private var cachedArt: WidgetArt?

    var body: some View {
        let liveSnap = WidgetSnapshotObserver.snapshot(of: player) ?? fallbackSnapshot
        let activeArt = (player.currentSong != nil ? (cachedArt ?? WidgetArt.load(for: NowPlayingSnapshot.load())) : nil) ?? fallbackArt
        let hasRealSong = player.currentSong != nil
        let interaction: PillWidgetInteraction? = hasRealSong ? PillWidgetInteraction(
            onTogglePlayPause: { Haptics.shared.play(.select); player.togglePlayPause() },
            onPrevious: { Haptics.shared.play(.select); _ = player.previous() },
            onNext: { Haptics.shared.play(.select); _ = player.next() },
            onToggleLike: {
                Haptics.shared.play(.select)
                _ = player.toggleLike()
            },
            onToggleShuffle: { Haptics.shared.play(.select); player.toggleShuffle() },
            onSeek: { fraction in
                let total = max(player.duration, 0)
                guard total > 0 else { return }
                Haptics.shared.play(.select)
                player.seek(to: fraction * total)
            },
            onOpenOutput: {
                Haptics.shared.play(.select)
                onOpenOutput()
            }
        ) : nil

        VStack(spacing: 6) {
            PillWidgetView(
                snapshot: liveSnap,
                art: activeArt,
                style: style,
                canvas: .inline,
                entryDate: .now,
                interaction: interaction,
                animateTransitions: true
            )
            .frame(width: 296, height: 144)
            .shadow(color: .black.opacity(0.32), radius: 12, y: 6)

            Text(hasRealSong ? L10n.widgetPreviewInteractivePill : L10n.widgetPreviewIdlePill)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.8))
        }
        .task(id: player.currentSong?.videoId) {
            guard let song = player.currentSong else {
                cachedArt = nil
                return
            }
            if let urlString = song.artworkAt(ArtworkSize.player), let url = URL(string: urlString),
               let fetched = await ArtworkImageCache.shared.image(for: url),
               !Task.isCancelled,
               let baked = WidgetArt.make(from: fetched) {
                cachedArt = baked
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled {
                cachedArt = WidgetArt.load(for: NowPlayingSnapshot.load())
            }
        }
    }
}
