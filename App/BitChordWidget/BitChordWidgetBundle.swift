import SwiftUI
import WidgetKit

// Ports widget/MediaWidget.kt (MediaWidgetSquare, MediaWidgetWide) and widget/MediaWidgetPill.kt:
// the three entries Android's widget picker offers, in its order.

@main
struct BitChordWidgetBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingSquareWidget()
        NowPlayingWideWidget()
        NowPlayingPillWidget()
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
        // contentMarginsDisabled() is iOS 17+, and the builder attribute that made a conditional
        // shim possible no longer exists in this SDK, so it is not applied; the views' own padding
        // keeps the layout correct.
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
    }
}
