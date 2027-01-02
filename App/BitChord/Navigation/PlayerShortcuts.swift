// Hardware keyboard commands shared by the tab shell and the full-screen player.
import Combine
import SwiftUI
import UIKit

struct PlayerShortcuts: ViewModifier {
    @Environment(PlayerController.self) private var player
    @Environment(\.scenePhase) private var phase
    @State private var editing = false
    let enabled: Bool
    let search: () -> Void
    let lyrics: () -> Void
    let escape: (() -> Void)?

    private static let editingChanges = Publishers.MergeMany([
        UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification,
        UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification
    ].map { NotificationCenter.default.publisher(for: $0) })

    func body(content: Content) -> some View {
        content
            .onReceive(Self.editingChanges) { event in
                editing = event.name == UITextField.textDidBeginEditingNotification ||
                    event.name == UITextView.textDidBeginEditingNotification
            }
            .background {
                // Remove bindings entirely during text entry so the editor gets spaces,
                // arrow keys, find and cancellation, even with the software keyboard hidden.
                if enabled && phase == .active && !editing {
                    ZStack {
                        command(L10n.search, "/", action: search)
                        command(L10n.search, "f", modifiers: .command, action: search)
                        if let escape { command(L10n.close, .escape, action: escape) }
                        if player.currentSong != nil {
                            command(L10n.controlPlayPause, .space) { player.togglePlayPause() }
                            command(L10n.widgetPrevious, .leftArrow) { _ = player.previous() }
                            command(L10n.controlNextTrack, .rightArrow) { _ = player.next() }
                            command(L10n.openLyrics, "l", action: lyrics)
                            command(L10n.like, "f") { player.toggleLike() }
                            command(player.engine.isMuted ? L10n.playbackUnmute : L10n.playbackMute, "m") {
                                player.engine.isMuted.toggle()
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .frame(width: 0, height: 0)
                    .clipped()
                    .accessibilityHidden(true)
                    .contentShape(Rectangle())
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // Keep a way back to audible playback if the keyboard disconnects.
                if enabled && player.engine.isMuted {
                    Button {
                        player.engine.isMuted = false
                    } label: {
                        Image(systemName: "speaker.slash.fill")
                            .frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle())
                    }
                    .accessibilityLabel(L10n.playbackUnmute)
                    .padding(.trailing, 12)
                    .padding(.bottom, 148)
                }
            }
    }

    private func command(_ title: String, _ key: KeyEquivalent, modifiers: EventModifiers = [],
                         action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(verbatim: title) }
            .keyboardShortcut(key, modifiers: modifiers)
    }
}
