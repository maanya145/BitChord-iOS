import BitChordCore
import PlaybackPolicy
import SwiftUI
import Theming

/// The mix view over the player: the blend being heard, or the next one as planned. A system sheet,
/// so a swipe down, a tap outside and VoiceOver's escape close it.
struct MixView: View {
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var mix: MixViewModel?
    @State private var colours: [URL: MixWaveColours] = [:]
    @State private var contentHeight: CGFloat = 470

    var body: some View {
        let outgoing = PlayerArtworkLoader.url(for: mix?.transition?.outgoing.song)
        let incoming = PlayerArtworkLoader.url(for: mix?.transition?.incoming.song)
        ScrollView {
            card(outgoing: outgoing, incoming: incoming)
                .padding(.top, 24)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        // Dark whatever the app's theme, as the player under it.
        .environment(\.colorScheme, .dark)
        .presentationDragIndicator(.visible)
        .presentationDetents([.height(contentHeight)])
        .presentationCornerRadius(24)
        .presentationBackground(ThemeColor(argb: 0xFF0D_0D0D).color)
        .modifier(FittedCardOnPad())
        // A container: without this the identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.mixView")
        .onAppear {
            #if DEBUG
            guard MixSample.requested == nil else { return }
            #endif
            let mix = mix ?? MixViewModel(player: player)
            self.mix = mix
            mix.open()
        }
        .onDisappear { mix?.close() }
        .task(id: outgoing) { await readColours(of: outgoing) }
        .task(id: incoming) { await readColours(of: incoming) }
        .onChange(of: mix?.isUnavailable == true) { _, unavailable in
            guard unavailable else { return }
            dismiss()
            player.notice = QueueNotice(message: L10n.automixOverviewUnavailable, symbol: nil)
        }
    }

    @ViewBuilder
    private func card(outgoing: URL?, incoming: URL?) -> some View {
        #if DEBUG
        if let sample = MixSample.requested {
            sample.card
        } else {
            liveCard(outgoing: outgoing, incoming: incoming)
        }
        #else
        liveCard(outgoing: outgoing, incoming: incoming)
        #endif
    }

    private func liveCard(outgoing: URL?, incoming: URL?) -> some View {
        MixCard(
            transition: mix?.transition,
            outgoingWave: mix?.outgoingWave ?? .loading, incomingWave: mix?.incomingWave ?? .loading,
            outgoingColours: waveColours(outgoing), incomingColours: waveColours(incoming),
            // Gone once the blend is over, rather than parked at its end.
            progress: player.isSmartMixInProgress ? { [mix] in mix?.progress() } : nil,
            isPlaying: player.isPlaying
        )
    }

    /// The cover's own colours at once when the player has already read them.
    private func waveColours(_ url: URL?) -> MixWaveColours {
        guard let url else { return .standard }
        return colours[url] ?? app.palettes.cachedMeshPalette(for: url).map(MixWaveColours.init(cover:)) ?? .standard
    }

    private func readColours(of url: URL?) async {
        guard let url, colours[url] == nil, let palette = await app.palettes.meshPalette(for: url) else { return }
        colours[url] = MixWaveColours(cover: palette)
    }
}

/// iPad's form sheet has one fixed size before iOS 18; from there it can be the card's own.
private struct FittedCardOnPad: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *), UIDevice.current.userInterfaceIdiom == .pad {
            content.presentationSizing(.form.fitted(horizontal: true, vertical: true))
        } else {
            content
        }
    }
}
