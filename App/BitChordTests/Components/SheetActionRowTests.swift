import SwiftUI
import XCTest
@testable import BitChord

/// Every sheet row is as tall as its text, whatever its icon. The Share symbol is the tallest the
/// sheets use, and it once made its row taller and hung below its label.
@MainActor
final class SheetActionRowTests: XCTestCase {
    /// The icons the album and song sheets show.
    private let symbols = [
        AppSymbol.play, AppSymbol.shuffle, AppSymbol.playNext, AppSymbol.addToQueue, AppSymbol.download,
        AppSymbol.downloaded, AppSymbol.clock, AppSymbol.check, AppSymbol.chevronRight, AppSymbol.share,
        AppSymbol.pin, "pin.slash", "pencil", "trash", "trash.fill", AppSymbol.heart, AppSymbol.heartFilled,
        AppSymbol.dislike, AppSymbol.dislikeFilled, AppSymbol.playlistAdd, "text.badge.minus", AppSymbol.radio,
        AppSymbol.album, "person", "info.circle", AppSymbol.sleepTimer, "slider.horizontal.3", "ladybug",
        "arrow.uturn.backward", "sparkles", AppSymbol.musicNote, "video",
    ]

    func testEveryRowIsTheSameHeightWhateverItsIcon() {
        for size in [DynamicTypeSize.large, .accessibility5] {
            let heights = symbols.map { symbol in
                UIHostingController(
                    rootView: SheetActionRowLabel(symbol: symbol, label: "Share").environment(\.dynamicTypeSize, size)
                ).sizeThatFits(in: CGSize(width: 600, height: 1000)).height
            }
            let tallest = heights.max()!, shortest = heights.min()!
            XCTAssertEqual(tallest, shortest, accuracy: 0.5,
                           "\(size): \(symbols[heights.firstIndex(of: tallest)!]) row is \(tallest) pt, others \(shortest) pt")
        }
    }
}
