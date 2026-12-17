import BitChordCore
import SwiftUI

/// A release's notes after its opening paragraph.
struct ReleaseNotesView: View {
    let blocks: [ReleaseNotes.Block]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                switch block {
                case .heading(let title):
                    Text(title)
                        .font(.title3.bold())
                        .padding(.top, index == 0 ? 0 : 12)
                        .accessibilityAddTraits(.isHeader)
                case .bullet(let item):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "•")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(item)
                    }
                case .text(let text):
                    Text(text)
                        .padding(.top, index == 0 ? 0 : 12)
                }
            }
        }
    }
}
