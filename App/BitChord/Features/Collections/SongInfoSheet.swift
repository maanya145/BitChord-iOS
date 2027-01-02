import BitChordCore
import InnerTube
import SwiftUI

/// The song menu's "Song info" (ports ui/components/SongInfoDialog.kt): album, release date, views,
/// likes, comments and credits, as far as YouTube states them. A field YouTube does not state is
/// left out rather than shown blank; a failed load says so and offers Retry.
struct SongInfoSheet: View {
    let song: Song

    var body: some View {
        ScrollView {
            SongInfoPanel(song: song)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.songInfo")
        .inAppLayoutDirection()
    }
}
