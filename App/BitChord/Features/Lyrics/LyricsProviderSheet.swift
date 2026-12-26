import BitChordCore
import Lyrics
import SwiftUI

/// What one provider row says and whether it can be tapped (LyricsProviderRow's rules).
struct LyricsProviderRowState: Equatable {
    enum Mark: Equatable {
        case spinner
        case check
        case cross
        case search
        case automatic
    }

    let source: LyricsSource
    let state: LyricsProviderState
    let current: Bool
    /// Remembered for this song: picked here before, and shown first whenever it plays.
    var chosen = false

    /// A running automatic request can still be picked, applied when that call completes. The
    /// provider showing now can be picked to keep it for the song, unless it already is; a known
    /// miss can't be picked.
    var enabled: Bool { !(current && chosen) && state != .notFound }

    /// A miss offers a fresh lookup in place of a pick.
    var retryable: Bool { state == .notFound && !current }

    var status: String {
        if current { return chosen ? L10n.lyricsProviderChosen : L10n.lyricsProviderCurrent }
        switch state {
        case .found: return L10n.lyricsProviderFound
        case .notFound: return L10n.lyricsProviderNotFound
        case .fetching: return L10n.lyricsProviderFetching
        case .notFetched: return L10n.lyricsProviderNotFetched
        }
    }

    var mark: Mark {
        if state == .fetching { return .spinner }
        if current || state == .found { return .check }
        if state == .notFound { return .cross }
        return .search
    }
}

/// The picker behind "Change" on the lyrics status line (ports ui/player/LyricsProviderSheet.kt):
/// every provider with where it stands for this track. A provider the automatic lookup already
/// found switches at once and closes the sheet; one not yet asked is asked now, and the sheet
/// closes when its lyrics arrive; a miss can be retried. A pick is remembered for the song,
/// and while one is, "Automatic" heads the list to forget it.
///
/// A player drawer on Android, so dark over the player whatever the app theme; the system sheet
/// supplies the handle and the drag to dismiss.
struct LyricsProviderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @Environment(LyricsSession.self) private var injectedSession: LyricsSession?
    /// Only reached when nothing injected the player's session: every row then reads "not
    /// fetched" and taps are inert, since there is no track to look up.
    @State private var detachedSession = LyricsSession()
    @State private var requested: LyricsSource?
    @State private var connecting = false
    /// 19 sp on Android, so it grows with the reader's text size like the rows under it.
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 19

    private var session: LyricsSession { injectedSession ?? detachedSession }

    var body: some View {
        VStack(spacing: 0) {
            Text(L10n.chooseLyricsProvider)
                .font(.system(size: titleSize, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 22)
                .padding(.bottom, 14)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(spacing: 6) {
                    if session.canReturnToAutomatic {
                        LyricsProviderRow(title: L10n.lyricsProviderAutomatic, status: L10n.lyricsProviderAutomaticSubtitle,
                                          mark: .automatic, current: false, enabled: true, identifier: "lyricsProvider.automatic") {
                            session.forgetChoice()
                            dismiss()
                        }
                    }
                    ForEach(settings.lyricsSourceOrder, id: \.self) { source in
                        let row = LyricsProviderRowState(
                            source: source,
                            state: session.providerStates[source] ?? .notFetched,
                            current: source == session.source,
                            chosen: source == session.chosenSource
                        )
                        LyricsProviderRow(row: row) {
                            if source == .spicyLyrics && !BetterLyricsConnection.shared.isConnected {
                                connecting = true
                            } else {
                                select(row)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: 640)
        .environment(\.colorScheme, .dark)
        .presentationDragIndicator(.visible)
        .presentationBackground { PlayerDrawerBackground() }
        .sheet(isPresented: $connecting, onDismiss: {
            guard BetterLyricsConnection.shared.isConnected else { return }
            requested = .spicyLyrics
            session.selectProvider(.spicyLyrics)
            if session.source == .spicyLyrics { dismiss() }
        }) { BetterLyricsVerification() }
        .onChange(of: session.source) { _, source in
            if let requested, source == requested { dismiss() }
        }
        // A container: without this the identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics.providerSheet")
    }

    private func select(_ row: LyricsProviderRowState) {
        let wasFound = row.state == .found
        requested = row.source
        session.selectProvider(row.source)
        if wasFound { dismiss() }
    }
}

private struct LyricsProviderRow: View {
    let title: String
    let status: String
    let mark: LyricsProviderRowState.Mark
    let current: Bool
    let enabled: Bool
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button {
            // Not `.disabled`: that would wash the row out on top of the row's own alphas.
            guard enabled else { return }
            Haptics.shared.play(.select)
            action()
        } label: {
            HStack(spacing: 13) {
                ZStack {
                    Circle().fill(.white.opacity(current ? 0.16 : 0.08))
                    switch mark {
                    case .spinner:
                        ProgressView().controlSize(.small).tint(.white.opacity(0.8))
                    case .check:
                        Image(systemName: "checkmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white.opacity(current ? 1 : 0.75))
                    case .cross:
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.4))
                    case .search:
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    case .automatic:
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(current ? .semibold : .regular))
                        .foregroundStyle(.white.opacity(current ? 1 : 0.85))
                        .lineLimit(1)
                    Text(status)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(current ? 0.7 : 0.5))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if mark == .cross {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.45))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(.white.opacity(current ? 0.10 : 0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityRemoveTraits(enabled ? [] : .isButton)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

extension LyricsProviderRow {
    init(row: LyricsProviderRowState, action: @escaping () -> Void) {
        if row.source == .spicyLyrics && !BetterLyricsConnection.shared.isConnected {
            self.init(title: row.source.label, status: L10n.betterLyricsConnect, mark: .search, current: false,
                      enabled: true, identifier: "lyricsProvider.\(row.source.rawValue)", action: action)
        } else if row.retryable {
            self.init(title: row.source.label, status: row.status + " · " + L10n.retry, mark: .cross, current: false,
                      enabled: true, identifier: "lyricsProvider.\(row.source.rawValue)", action: action)
        } else {
            self.init(title: row.source.label, status: row.status, mark: row.mark, current: row.current, enabled: row.enabled,
                      identifier: "lyricsProvider.\(row.source.rawValue)", action: action)
        }
    }
}
