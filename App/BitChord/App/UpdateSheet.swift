import BitChordCore
import SwiftUI

/// A newer release: what it is, what changed, and where to get it. As tall as its content, up to
/// the full height once the notes are open.
struct UpdateSheet: View {
    let update: AppUpdate
    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsNotes = false
    @State private var contentHeight: CGFloat = 200
    @State private var actionsHeight: CGFloat = 120
    @State private var leadHeight: CGFloat = 0
    @State private var leadPreviewHeight: CGFloat = 0

    private static let leadPreviewLines = 4
    /// The accent is only 3.76:1 against white; this darker red is 4.97:1.
    private static let deepRed = Color(red: 0xDB / 255, green: 0x17 / 255, blue: 0x47 / 255)

    /// At the accessibility text sizes pinned buttons would leave the notes little room, so there
    /// they scroll, above the text so that it never comes between.
    private var pinsActions: Bool { !typeSize.isAccessibilitySize }

    var body: some View {
        let notes = ReleaseNotes(update.localizedDescription)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if !pinsActions { actions }
                    if let text = notes.lead { lead(text) }
                    if !notes.blocks.isEmpty || leadHeight > leadPreviewHeight + 1 {
                        whatsNew
                        if showsNotes, !notes.blocks.isEmpty { ReleaseNotesView(blocks: notes.blocks) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], 24)
                .padding(.bottom, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            if pinsActions {
                actions
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .overlay(alignment: .top) { if showsNotes { Divider() } }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actionsHeight = $0 }
            }
        }
        .presentationDetents([.height(contentHeight + (pinsActions ? actionsHeight : 0))])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(.systemBackground))
        // On a phone on its side a sheet turns into a full-screen cover, which can't be swiped away.
        .presentationCompactAdaptation(horizontal: .automatic, vertical: .sheet)
        .fittedFormOnPad()
    }

    private var header: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            Image(decorative: AppIconChoice(alternateName: UIApplication.shared.alternateIconName).preview)
                .resizable()
                .scaledToFit()
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "BitChord \(update.version)")
                    .font(.title2.bold())
                Text(L10n.softwareUpdate)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// The opening paragraph, cut short until the notes are open: some releases are one long one.
    private func lead(_ text: String) -> some View {
        Text(text)
            .lineLimit(showsNotes ? nil : Self.leadPreviewLines)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Both heights are measured whether the notes are open or not, so opening them can't
            // take away the control that closes them.
            .background {
                ZStack {
                    Text(text)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { leadHeight = $0 }
                    Text(text)
                        .lineLimit(Self.leadPreviewLines)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { leadPreviewHeight = $0 }
                }
                .hidden()
            }
    }

    private var whatsNew: some View {
        Button {
            withAnimation(reduceMotion ? nil : .default) { showsNotes.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(L10n.whatsNew)
                Image(systemName: "chevron.down")
                    .imageScale(.small)
                    .rotationEffect(.degrees(showsNotes ? 180 : 0))
            }
            .font(.headline)
            .foregroundStyle(colorScheme == .dark ? Color.accentColor : Self.deepRed)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // VoiceOver gets the system's disclosure control, which says whether it is open.
        .accessibilityRepresentation {
            DisclosureGroup(L10n.whatsNew, isExpanded: $showsNotes) {}
        }
    }

    /// Side by side on a phone on its side, where two rows would take half the height.
    private var actions: some View {
        let layout = pinsActions && verticalSizeClass == .compact
            ? AnyLayout(HStackLayout(spacing: 12))
            : AnyLayout(VStackLayout(spacing: 4))
        return layout {
            Button {
                AppUpdateNotice.download(in: router)
            } label: {
                HStack(spacing: 8) {
                    Text(L10n.downloadNow)
                    // The "forward" arrow mirrors itself in Hebrew.
                    Image(systemName: "arrow.up.forward").accessibilityHidden(true)
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(Self.deepRed)
            .accessibilityIdentifier("update.download")
            Button {
                router.dismissSheet()
            } label: {
                Text(L10n.remindMeLater)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("update.later")
        }
    }
}

private extension View {
    /// iPad's form sheet has one fixed height before iOS 18; from there it can fit its content.
    /// A phone's sheet is sized by its detent alone.
    @ViewBuilder
    func fittedFormOnPad() -> some View {
        if #available(iOS 18, *), UIDevice.current.userInterfaceIdiom == .pad {
            presentationSizing(.form.fitted(horizontal: false, vertical: true))
        } else {
            self
        }
    }
}
