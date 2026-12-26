// DownloadedQualitySheet.swift — Summarizes downloaded and local audio tracks with inspected resolution, codec, bitrate, size, and tier filters.
import BitChordCore
import OSLog
import SwiftUI

private let qualitySheetLog = Logger(subsystem: "com.music.bitchord", category: "DownloadQualitySheet")

/// Inspects and displays audio quality details across all tracks in Downloads or Local Music.
struct DownloadedQualitySheet: View {
    let title: String
    let songs: [Song]
    let onPlay: (Song) -> Void
    let onOpenActions: (Song) -> Void

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    @State private var specsById: [String: DownloadedAudioSpecs] = [:]
    @State private var isScanning = true
    @State private var selectedTier: DownloadedQualityTier?
    @State private var expandedSongId: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            tierFilterStrip
            Divider()
            contentList
        }
        .padding(.top, 20)
        .presentationDragIndicator(.visible)
        .presentationBackground { sheetBackdrop }
        .environment(\.layoutDirection, LanguageBundle.layoutDirection)
        .accessibilityIdentifier("sheet.downloadedQuality")
        .task(id: songs.map(\.videoId)) {
            await scanSongs()
        }
    }

    @ViewBuilder
    private var sheetBackdrop: some View {
        if colorScheme == .dark {
            PlayerSheetGlassBackdrop(tintWash: nil)
        } else {
            Rectangle().fill(.regularMaterial)
        }
    }

    // MARK: - Header & Filters

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(L10n.audioQuality)
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    if isScanning {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                Text(summarySubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                Haptics.shared.play(.tap)
                dismiss()
            } label: {
                Text(L10n.done)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .liquidGlassSurface(in: Capsule(style: .continuous), interactive: true, reduceBlur: settings?.reduceDynamicBlur)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("downloadedQuality.done")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private var tierFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(label: L10n.downloadQualityAllCount(songs.count), active: selectedTier == nil) {
                    selectedTier = nil
                }
                ForEach(availableTiers) { tier in
                    let count = count(for: tier)
                    filterChip(label: L10n.downloadQualityTierCount(tier.shortLabel, count), active: selectedTier == tier) {
                        selectedTier = selectedTier == tier ? nil : tier
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
    }

    private func filterChip(label: String, active: Bool, action: @escaping () -> Void) -> some View {
        let shape = Capsule(style: .continuous)
        return Button {
            Haptics.shared.play(.select)
            withAnimation(.snappy(duration: 0.2)) { action() }
        } label: {
            if active {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.onAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.accentColor, in: shape)
            } else {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .liquidGlassSurface(in: shape, interactive: true, reduceBlur: settings?.reduceDynamicBlur)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Content

    @ViewBuilder
    private var contentList: some View {
        if songs.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(.system(size: 32))
                    .foregroundStyle(.secondary)
                Text(L10n.downloadQualityNoTracks)
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(filteredRows.enumerated()), id: \.element.song.videoId) { index, row in
                        rowView(song: row.song, specs: row.specs)
                        if index < filteredRows.count - 1 {
                            Divider()
                                .padding(.leading, 78)
                        }
                    }
                }
                .padding(.bottom, 28)
            }
        }
    }

    private func rowView(song: Song, specs: DownloadedAudioSpecs) -> some View {
        let isExpanded = expandedSongId == song.videoId
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                Haptics.shared.play(.tap)
                withAnimation(.snappy(duration: 0.22)) {
                    expandedSongId = isExpanded ? nil : song.videoId
                }
            } label: {
                HStack(spacing: 12) {
                    LocalArtwork(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                        .frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(song.artist.isEmpty ? L10n.unknownArtist : song.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(specs.summaryLine)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    QualityTierBadge(tier: specs.tier, label: specs.shortBadge ?? specs.tier.shortLabel)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                expandedDetails(for: song, specs: specs)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func expandedDetails(for song: Song, specs: DownloadedAudioSpecs) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            AudioSpecsDetailRows(specs: specs)
            HStack(spacing: 10) {
                Button {
                    Haptics.shared.play(.tap)
                    dismiss()
                    onPlay(song)
                } label: {
                    Label(L10n.play, systemImage: AppSymbol.play)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.accentColor, in: Capsule())
                        .foregroundStyle(AppTheme.onAccent)
                }
                .buttonStyle(.plain)

                Button {
                    Haptics.shared.play(.tap)
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        onOpenActions(song)
                    }
                } label: {
                    Label(L10n.songMenu, systemImage: AppSymbol.more)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Derived Data & Inspection

    private var rowsWithSpecs: [(song: Song, specs: DownloadedAudioSpecs)] {
        songs.map { song in
            return (song, specsById[song.videoId] ?? DownloadedAudioSpecs.fallback(for: song))
        }
        .sorted {
            if $0.specs.tier.sortOrder != $1.specs.tier.sortOrder {
                return $0.specs.tier.sortOrder < $1.specs.tier.sortOrder
            }
            return $0.song.title.localizedCaseInsensitiveCompare($1.song.title) == .orderedAscending
        }
    }

    private var filteredRows: [(song: Song, specs: DownloadedAudioSpecs)] {
        guard let selectedTier else { return rowsWithSpecs }
        return rowsWithSpecs.filter { $0.specs.tier == selectedTier }
    }

    private var availableTiers: [DownloadedQualityTier] {
        let present = Set(rowsWithSpecs.map(\.specs.tier))
        return DownloadedQualityTier.allCases.filter { present.contains($0) }
    }

    private func count(for tier: DownloadedQualityTier) -> Int {
        rowsWithSpecs.filter { $0.specs.tier == tier }.count
    }

    private var summarySubtitle: String {
        if isScanning && specsById.isEmpty {
            return L10n.downloadQualityInspecting(songs.count, title)
        }
        let rows = filteredRows
        let totalBytes = rows.reduce(Int64(0)) { $0 + ($1.specs.fileSizeBytes ?? 0) }
        var parts = [L10n.trackCountPlural(rows.count)]
        if totalBytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
        }
        let hiResCount = rows.filter { $0.specs.tier == .hiResLossless }.count
        let losslessCount = rows.filter { $0.specs.tier == .lossless }.count
        if selectedTier == nil {
            if hiResCount > 0 { parts.append(L10n.downloadQualityHiResCount(hiResCount)) }
            if losslessCount > 0 { parts.append(L10n.downloadQualityLosslessCount(losslessCount)) }
        }
        return parts.joined(separator: " · ")
    }

    @MainActor
    private func scanSongs() async {
        isScanning = true
        defer { isScanning = false }
        do {
            try Task.checkCancellation()
            let library = model.downloadLibrary
            let inputs = songs.map { song -> (song: Song, fileURL: URL?) in
                (song, PlaybackSourceFactory.inspectableAudioURL(for: song, savedURL: library.savedFileURL(for: song.videoId)))
            }
            let inspected = await DownloadedAudioInspector.shared.inspectAll(inputs)
            guard !Task.isCancelled else { return }
            specsById = inspected
        } catch is CancellationError {
            return
        } catch {
            qualitySheetLog.error("Failed scanning downloaded song quality: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Shared key-value breakdown of audio technical specs used in Downloads and the song menu.
struct AudioSpecsDetailRows: View {
    let specs: DownloadedAudioSpecs
    var sourceLabel: String? = nil
    var labelColor: Color = .secondary
    var valueColor: Color = .primary

    var body: some View {
        VStack(spacing: 6) {
            row(L10n.downloadSpecsQualityTier, specs.tier.displayLabel)
            if let sourceLabel {
                row(L10n.pipelineSource, sourceLabel)
            }
            if let codec = specs.codecDisplay {
                row(L10n.downloadSpecsCodec, codec)
            }
            if let depth = specs.formattedBitDepth {
                row(L10n.pipelineBitDepth, depth)
            }
            if let rate = specs.formattedSampleRate {
                row(L10n.pipelineSampleRate, rate)
            }
            if let bitrate = specs.formattedBitrate {
                row(L10n.pipelineBitrate, bitrate)
            }
            if let channels = specs.formattedChannels {
                row(L10n.pipelineChannels, channels)
            }
            if let container = specs.container {
                row(L10n.downloadSpecsContainer, ".\(container)")
            }
            if let size = specs.formattedFileSize {
                row(L10n.downloadSpecsFileSize, size)
            }
            if let badge = specs.recordedBadge, !badge.isEmpty {
                row(L10n.downloadSpecsDownloadFormat, badge)
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(labelColor)
            Spacer()
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(valueColor)
        }
    }
}

/// Inline sub-panel in the song actions menu showing detailed audio specs for a track.
struct AudioQualityPanel: View {
    let specs: DownloadedAudioSpecs
    var sourceLabel: String?
    var labelColor: Color = .secondary
    var valueColor: Color = .primary
    var dividerColor: Color = Color(.separator)
    let onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetPanelHeader(title: L10n.audioQuality, subtitle: specs.tier.displayLabel, onBack: onBack)
            SheetDivider(color: dividerColor)
            VStack(alignment: .leading, spacing: 12) {
                QualityTierBadge(tier: specs.tier, label: specs.shortBadge ?? specs.tier.shortLabel)
                AudioSpecsDetailRows(
                    specs: specs,
                    sourceLabel: sourceLabel,
                    labelColor: labelColor,
                    valueColor: valueColor
                )
            }
            .padding(.horizontal, AppTheme.gutter)
            .padding(.vertical, 14)
        }
    }
}

/// Compact pill badge used both in the Audio Quality breakdown sheet and LocalSongRow.
struct QualityTierBadge: View {
    let tier: DownloadedQualityTier
    let label: String

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .foregroundStyle(foregroundColor)
            .background(backgroundColor, in: Capsule())
            .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.5))
    }

    private var foregroundColor: Color {
        switch tier {
        case .hiResLossless:
            return Color(red: 0.96, green: 0.76, blue: 0.26)
        case .lossless:
            return Color.primary
        case .dolbyAtmos:
            return Color(red: 0.38, green: 0.76, blue: 0.98)
        case .high:
            return .primary.opacity(0.85)
        case .standard, .unknown:
            return .secondary
        }
    }

    private var backgroundColor: Color {
        switch tier {
        case .hiResLossless:
            return Color(red: 0.96, green: 0.76, blue: 0.26).opacity(0.15)
        case .lossless:
            return Color.primary.opacity(0.12)
        case .dolbyAtmos:
            return Color(red: 0.38, green: 0.76, blue: 0.98).opacity(0.15)
        case .high, .standard, .unknown:
            return Color(.tertiarySystemFill)
        }
    }

    private var borderColor: Color {
        switch tier {
        case .hiResLossless:
            return Color(red: 0.96, green: 0.76, blue: 0.26).opacity(0.35)
        case .lossless:
            return Color.primary.opacity(0.18)
        case .dolbyAtmos:
            return Color(red: 0.38, green: 0.76, blue: 0.98).opacity(0.32)
        case .high, .standard, .unknown:
            return Color.primary.opacity(0.08)
        }
    }
}
