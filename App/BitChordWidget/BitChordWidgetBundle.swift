import SwiftUI
import WidgetKit

// Ports widget/MediaWidget.kt (MediaWidgetSquare, MediaWidgetWide) and widget/MediaWidgetPill.kt:
// the three entries Android's widget picker offers, in its order, then the sizes iOS adds: the
// large Home Screen widget and the Lock Screen ones (Android has no counterpart).

@main
struct BitChordWidgetBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingSquareWidget()
        NowPlayingWideWidget()
        NowPlayingPillWidget()
        NowPlayingLargeWidget()
        NowPlayingLockScreenWidget()
    }
}

/// "Now playing 2×2".
struct NowPlayingSquareWidget: Widget {
    static let kind = "com.music.bitchord.widget.square"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: NowPlayingProvider()) { entry in
            CompactWidgetView(snapshot: entry.snapshot, art: entry.art)
        }
        .configurationDisplayName(SharedStrings.widgetSquareLabel)
        .description(SharedStrings.widgetSquareDescription)
        .supportedFamilies([.systemSmall])
        // The band runs edge to edge over the cover, as on Android; the views pad themselves.
        .contentMarginsDisabled()
    }
}

/// "Now playing 4×2".
struct NowPlayingWideWidget: Widget {
    static let kind = "com.music.bitchord.widget.wide"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: NowPlayingProvider()) { entry in
            WideWidgetView(snapshot: entry.snapshot, art: entry.art)
        }
        .configurationDisplayName(SharedStrings.widgetWideLabel)
        .description(SharedStrings.widgetWideDescription)
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}

/// "Now playing 4×1". iOS has no one-row Home Screen size; the medium slot is the closest.
struct NowPlayingPillWidget: Widget {
    static let kind = "com.music.bitchord.widget.pill"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: NowPlayingProvider()) { entry in
            PillWidgetView(snapshot: entry.snapshot, art: entry.art)
        }
        .configurationDisplayName(SharedStrings.widgetPillLabel)
        .description(SharedStrings.widgetPillDescription)
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}

/// "Now playing 4×4".
struct NowPlayingLargeWidget: Widget {
    static let kind = "com.music.bitchord.widget.large"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: NowPlayingProvider()) { entry in
            LargeWidgetView(snapshot: entry.snapshot, art: entry.art)
        }
        .configurationDisplayName(SharedStrings.widgetLargeLabel)
        .description(SharedStrings.widgetLargeDescription)
        .supportedFamilies([.systemLarge])
        .contentMarginsDisabled()
    }
}

/// "Now playing" on the Lock Screen: inline, circular and rectangular.
struct NowPlayingLockScreenWidget: Widget {
    static let kind = "com.music.bitchord.widget.lockscreen"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: NowPlayingProvider()) { entry in
            LockScreenEntryView(entry: entry)
        }
        .configurationDisplayName(SharedStrings.widgetNowPlayingLabel)
        .description(SharedStrings.widgetLockScreenDescription)
        .supportedFamilies([.accessoryInline, .accessoryCircular, .accessoryRectangular])
    }
}

private struct LockScreenEntryView: View {
    @Environment(\.widgetFamily) private var family
    var entry: NowPlayingEntry

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                LockInlineWidgetView(snapshot: entry.snapshot)
            case .accessoryCircular:
                LockCircularWidgetView(snapshot: entry.snapshot, art: entry.art)
            default:
                LockRectangularWidgetView(snapshot: entry.snapshot, art: entry.art)
            }
        }
        .containerBackground(for: .widget) {
            if family == .accessoryRectangular { AccessoryWidgetBackground() }
        }
    }
}

private extension NowPlayingEntry {
    /// A track a minute into a song, for the previews.
    static var playing: NowPlayingEntry {
        var snapshot = WidgetFace.previewSnapshot
        snapshot.isPlaying = true
        snapshot.durationMs = 200_000
        snapshot.positionMs = 60_000
        snapshot.updatedAt = .now
        return NowPlayingEntry(date: .now, snapshot: snapshot, art: nil)
    }
}

#Preview("Large", as: .systemLarge) { NowPlayingLargeWidget() } timeline: { NowPlayingEntry.playing }
#Preview("Lock inline", as: .accessoryInline) { NowPlayingLockScreenWidget() } timeline: { NowPlayingEntry.playing }
#Preview("Lock circular", as: .accessoryCircular) { NowPlayingLockScreenWidget() } timeline: { NowPlayingEntry.playing }
#Preview("Lock rectangular", as: .accessoryRectangular) { NowPlayingLockScreenWidget() } timeline: { NowPlayingEntry.playing }
