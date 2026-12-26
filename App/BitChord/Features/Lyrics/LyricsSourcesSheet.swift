import BitChordCore
import Lyrics
import SwiftUI
import WebKit

/// The rules behind the sources list (LyricsSourcesDialog.kt's `onToggle` / `toggleable`).
enum LyricsSourceSelection {
    /// The set after tapping `source`, or nil when the tap is refused: the last source standing
    /// can't be unticked — an empty list is indistinguishable from switching lyrics off, and
    /// there is already a switch for that.
    static func toggling(_ source: LyricsSource, in selected: Set<LyricsSource>) -> Set<LyricsSource>? {
        if selected.contains(source) {
            guard selected.count > 1 else { return nil }
            return selected.subtracting([source])
        }
        return selected.union([source])
    }

    /// Whether the row can be tapped (the last enabled one reads as disabled rather than looking
    /// clickable and silently doing nothing).
    static func isToggleable(_ source: LyricsSource, in selected: Set<LyricsSource>) -> Bool {
        !selected.contains(source) || selected.count > 1
    }

    /// The priority order after a drag. Priority and participation are separate questions, so a
    /// row moves whether or not it is ticked.
    static func moving(_ order: [LyricsSource], from offsets: IndexSet, to destination: Int) -> [LyricsSource] {
        var order = order
        order.move(fromOffsets: offsets, toOffset: destination)
        return order
    }
}

/// Which lyric databases the player may ask, and in which order (ports
/// ui/components/LyricsSourcesDialog.kt): the sources with a tick each, dragged by their handles
/// to reorder; then "Prioritize syllable lyrics", Reset to default and Done.
///
/// Android draws this as a frosted iOS-style alert. A system alert can't hold a reorderable list,
/// so on iOS it is a sheet laid out like that alert — the title and explanation centred on top,
/// the list, and the same three action rows pinned under it — with the system's own reorder
/// handles (which sit on the trailing edge on iOS).
struct LyricsSourcesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @State private var connecting = false
    @State private var confirmingDisconnect = false
    private let connection = BetterLyricsConnection.shared

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                Text(L10n.lyricsSources)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.lyricsSourcesOrder)
                    .font(.footnote)
                    .foregroundStyle(.primary)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.top, 22)
            .padding(.bottom, 19)

            List {
                ForEach(settings.lyricsSourceOrder, id: \.self) { source in
                    sourceRow(source)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                }
                .onMove { offsets, destination in
                    Haptics.shared.play(.select)
                    settings.lyricsSourceOrder = LyricsSourceSelection.moving(settings.lyricsSourceOrder, from: offsets, to: destination)
                }
                betterLyricsRow
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 44)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
            .accessibilityIdentifier("lyricsSources.list")

            Divider()
            syllableSyncRow
            Divider()
            AlertActionRow(label: L10n.resetToDefault, emphasised: false) {
                Haptics.shared.play(.tap)
                settings.resetLyricsSourceSettings()
            }
            .accessibilityIdentifier("lyricsSources.reset")
            Divider()
            AlertActionRow(label: L10n.done, emphasised: true) { dismiss() }
                .accessibilityIdentifier("lyricsSources.done")
        }
        .sheet(isPresented: $connecting) { BetterLyricsVerification() }
        .confirmationDialog(L10n.betterLyricsDisconnect, isPresented: $confirmingDisconnect) {
            Button(L10n.disconnect, role: .destructive) { connection.disconnect() }
            Button(L10n.cancel, role: .cancel) {}
        }
        .presentationDetents([.large])
        .presentationBackground(.regularMaterial)
        // A container: without this the identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics.sourcesSheet")
    }

    private func sourceRow(_ source: LyricsSource) -> some View {
        let checked = settings.lyricsSources.contains(source)
        let toggleable = LyricsSourceSelection.isToggleable(source, in: settings.lyricsSources)
        return Button {
            guard let next = LyricsSourceSelection.toggling(source, in: settings.lyricsSources) else { return }
            Haptics.shared.play(checked ? .toggleOff : .toggleOn)
            settings.lyricsSources = next
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(source.label)
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(toggleable ? 1 : 0.5))
                        .lineLimit(1)
                    Text(source.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if checked {
                    Image(systemName: AppSymbol.check)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 9)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!toggleable)
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityValue(checked ? L10n.enabled : "")
        .accessibilityHint(L10n.dragToReorder)
        .accessibilityIdentifier("lyricsSources.\(source.rawValue)")
    }

    private var betterLyricsRow: some View {
        let configured = connection.isConnected
        return Button {
            if configured { confirmingDisconnect = true }
            else { connecting = true }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(configured ? L10n.betterLyricsDisconnect : L10n.betterLyricsConnect)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    Text(configured ? L10n.connected : L10n.betterLyricsConnectDetail)
                        .font(.caption)
                        .foregroundStyle(configured ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: configured ? "checkmark.shield.fill" : "link")
                    .font(.body)
                    .foregroundStyle(configured ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(AlertRowButtonStyle())
        .accessibilityIdentifier("lyricsSources.betterLyrics")
    }

    /// Not a source to ask or not, but a rule about what to do once one has answered — so a row
    /// of its own under the list.
    private var syllableSyncRow: some View {
        Button {
            Haptics.shared.play(settings.prioritizeSyllableSync ? .toggleOff : .toggleOn)
            settings.prioritizeSyllableSync.toggle()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.prioritizeSyllableLyrics)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    Text(L10n.prioritizeSyllableLyricsSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if settings.prioritizeSyllableSync {
                    Image(systemName: AppSymbol.check)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(AlertRowButtonStyle())
        .accessibilityAddTraits(settings.prioritizeSyllableSync ? .isSelected : [])
        .accessibilityIdentifier("lyricsSources.syllableSync")
    }
}

/// An action row of the alert this sheet stands in for: full width, tinted text, a wash when
/// pressed instead of a ripple.
struct AlertActionRow: View {
    let label: String
    let emphasised: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.body.weight(emphasised ? .semibold : .regular))
                .foregroundStyle(.tint)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(AlertRowButtonStyle())
    }
}

struct AlertRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.primary.opacity(0.09) : .clear)
    }
}

// MARK: - BetterLyrics verification

struct BetterLyricsVerification: View {
    @Environment(\.dismiss) private var dismiss
    @State private var attempt = UUID()
    @State private var challenge: String?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Text(L10n.betterLyricsHelp)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if BetterLyricsConnection.challengeURL == nil {
                        Text(L10n.betterLyricsFailed)
                    } else if failed {
                        Text(L10n.betterLyricsFailed)
                        Button(L10n.retry) {
                            challenge = nil
                            failed = false
                            attempt = UUID()
                        }
                        .buttonStyle(.bordered)
                    } else if challenge != nil {
                        ProgressView(L10n.betterLyricsVerifying)
                    } else if let url = BetterLyricsConnection.challengeURL {
                        ProgressView(L10n.betterLyricsVerifying)
                        BetterLyricsChallenge(url: url) { [attempt] token in
                            guard self.attempt == attempt, challenge == nil, !failed else { return }
                            if let token { challenge = token }
                            else { failed = true }
                        }
                        .id(attempt)
                        .frame(maxWidth: .infinity, minHeight: 220)
                        .task(id: attempt) {
                            // A blocked widget script can leave the host page loaded but silent.
                            do {
                                try await Task.sleep(for: .seconds(120))
                                if challenge == nil { failed = true }
                            } catch is CancellationError {
                                return
                            } catch {
                                DebugLog.w("BetterLyrics", "Verification timer failed")
                                failed = true
                            }
                        }
                    }
                }
                .multilineTextAlignment(.center)
                .padding(.vertical, 24)
                .padding(.horizontal, 10)
            }
            .navigationTitle(L10n.betterLyricsConnect)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.cancel) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(.regularMaterial)
        .task(id: challenge) {
            guard let challenge else { return }
            do {
                try await BetterLyricsConnection.shared.connect(challenge: challenge)
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
    }
}

/// Only the hosted BetterLyrics challenge can deliver its result to the native sheet.
private struct BetterLyricsChallenge: UIViewRepresentable {
    let url: URL
    let finish: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(url: url, finish: finish) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let bridge = config.userContentController
        bridge.add(context.coordinator, contentWorld: .defaultClient, name: "betterLyrics")
        // The hosted page posts to its parent, which is itself when loaded at the top level.
        let script = """
        window.addEventListener('message', event => {
            if (event.source !== window || event.origin !== location.origin) return;
            const data = event.data;
            if (!data || !['turnstile-token', 'turnstile-error', 'turnstile-timeout', 'turnstile-expired'].includes(data.type)) return;
            window.webkit.messageHandlers.betterLyrics.postMessage(data.type === 'turnstile-token' ? data.token : '');
        });
        document.addEventListener('DOMContentLoaded', () => {
            const meta = document.createElement('meta');
            meta.name = 'viewport';
            meta.content = 'width=device-width, initial-scale=1';
            document.head.appendChild(meta);
            document.body.style.display = 'flex';
            document.body.style.justifyContent = 'center';
        });
        """
        bridge.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart,
                                          forMainFrameOnly: true, in: .defaultClient))
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.scrollView.backgroundColor = .clear
        view.load(URLRequest(url: url, timeoutInterval: 30))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "betterLyrics", contentWorld: .defaultClient)
        view.stopLoading()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let url: URL
        let finish: (String?) -> Void

        init(url: URL, finish: @escaping (String?) -> Void) {
            self.url = url
            self.finish = finish
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            if action.targetFrame?.isMainFrame == false || action.request.url == url {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            let origin = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame, origin.protocol == "https", origin.host == url.host,
                  message.webView?.url == url, let value = message.body as? String else { return }
            finish(value.isEmpty ? nil : value)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finish(nil)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finish(nil)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(nil) }
    }
}
