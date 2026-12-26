// View model shaping NowPlayingSnapshot data into text, symbols, opacities, and progress for widget views.

import Foundation

/// What a widget draws for a snapshot: the text, glyphs, labels and which controls are live.
///
/// The decisions MediaWidget.views / MediaWidgetPill.views make, kept apart from the drawing so they
/// can be tested without WidgetKit.
struct WidgetFace: Equatable {
    /// Whether anything has ever played. Without a track every button is dimmed and opens the app,
    /// because a control that opens the library is more use than one that does nothing.
    var hasTrack: Bool
    /// The 2×2 / 4×2 title line.
    var title: String
    /// Nil hides the artist line (blank artist or no track).
    var artist: String?
    /// Optional trimmed album title.
    var albumName: String?
    /// The 4×1's single-line summary: "Title - Artist", the title alone, or "Nothing played yet".
    var pillTitle: String
    var isPlaying: Bool
    var isLiked: Bool
    var isExplicit: Bool
    var shuffleEnabled: Bool
    /// Dimmed at the ends of the queue, as the media notification does.
    var previousEnabled: Bool
    var nextEnabled: Bool
    /// Normalized playback progress (`0...1`) for progress bars and Lock Screen rings.
    var progress: Double
    /// Formatted elapsed timestamp (`MM:SS`) and total duration (`MM:SS`) for the 4×1 wavy player.
    var elapsedText: String
    var durationText: String
    /// Elapsed seconds for live wave phase progression and interval calculation.
    var elapsedSeconds: TimeInterval = 0
    /// Live clock range for `Text(timerInterval:)` in WidgetKit while actively playing.
    var timerInterval: ClosedRange<Date>? = nil
    /// Audio output label shown at top-left of the 4×1 Material-You player.
    var outputName: String
    var outputLabel: String {
        outputName == "Phone speaker" ? SharedStrings.widgetPhoneSpeaker : outputName
    }
    /// Real playback pipeline phase reflected by the One UI widget.
    var statusKind: StatusKind
    var statusDetail: String?

    enum StatusKind: Equatable {
        case idle
        case loading
        case playing
        case paused
        case ended
        case failed
    }

    init(_ snapshot: NowPlayingSnapshot?, at date: Date = .now) {
        hasTrack = snapshot != nil
        let title = snapshot?.title ?? ""
        let artist = snapshot?.artist.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let album = snapshot?.albumName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.title = snapshot == nil ? SharedStrings.widgetNothingPlayed : title
        self.artist = artist.isEmpty ? nil : artist
        self.albumName = album.isEmpty ? nil : album
        if snapshot == nil {
            pillTitle = SharedStrings.widgetNothingPlayed
        } else if artist.isEmpty {
            pillTitle = title
        } else {
            pillTitle = "\(title) - \(artist)"
        }
        isPlaying = snapshot?.isPlaying ?? false
        isLiked = snapshot?.isLiked ?? false
        isExplicit = snapshot?.isExplicit ?? false
        shuffleEnabled = snapshot?.shuffleEnabled ?? false
        previousEnabled = snapshot?.hasPrevious ?? false
        nextEnabled = snapshot?.hasNext ?? false
        let output = snapshot?.outputName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        outputName = output.isEmpty ? "Phone speaker" : output
        statusDetail = snapshot?.statusMessage
        if snapshot == nil {
            statusKind = .idle
        } else {
            switch snapshot?.playbackStatus {
            case "resolving", "buffering": statusKind = .loading
            case "failed": statusKind = .failed
            case "ended": statusKind = .ended
            case "paused": statusKind = .paused
            case "playing": statusKind = .playing
            default: statusKind = (snapshot?.isPlaying ?? false) ? .playing : .paused
            }
        }
        if let snapshot, snapshot.durationMs > 0 {
            let activelyPlaying = snapshot.isPlaying && statusKind == .playing
            let elapsedSinceWrite = activelyPlaying ? max(0, date.timeIntervalSince(snapshot.updatedAt)) : 0
            let effectiveMs = min(snapshot.durationMs, max(0, snapshot.positionMs + Int64(elapsedSinceWrite * 1_000)))
            let seconds = Double(effectiveMs) / 1_000.0
            let durationSeconds = Double(snapshot.durationMs) / 1_000.0
            elapsedSeconds = seconds
            progress = min(1, max(0, Double(effectiveMs) / Double(snapshot.durationMs)))
            elapsedText = Self.formatClock(effectiveMs)
            durationText = Self.formatClock(snapshot.durationMs)
            if activelyPlaying {
                let start = date.addingTimeInterval(-seconds)
                let end = start.addingTimeInterval(durationSeconds)
                timerInterval = end > date ? (start...end) : nil
            } else {
                timerInterval = nil
            }
        } else {
            elapsedSeconds = 0
            progress = 0
            elapsedText = "00:00"
            durationText = "00:00"
            timerInterval = nil
        }
    }

    private static func formatClock(_ ms: Int64) -> String {
        let totalSeconds = max(0, Int(ms / 1_000))
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// "Artist · Album" for wider cards, falling back gracefully when either is missing.
    var subtitleWithAlbum: String? {
        switch (artist, albumName) {
        case (let a?, let b?) where a.caseInsensitiveCompare(b) != .orderedSame:
            return "\(a) · \(b)"
        case (let a?, _):
            return a
        case (_, let b?):
            return b
        case (nil, nil):
            return nil
        }
    }

    /// The play/pause glyph follows `playWhenReady` (the snapshot's `isPlaying`), so a tap flips it
    /// at once even while a stream is still resolving.
    var toggleSymbol: String { isPlaying ? "pause.fill" : "play.fill" }
    var toggleLabel: String { isPlaying ? SharedStrings.widgetPause : SharedStrings.widgetPlay }
    var likeSymbol: String { isLiked ? "heart.fill" : "heart" }
    var explicitSymbol: String { "e.square.fill" }
    var likeLabel: String { isLiked ? SharedStrings.removeFromLiked : SharedStrings.like }
    var shuffleLabel: String { shuffleEnabled ? SharedStrings.shuffleOn : SharedStrings.shuffleOff }

    /// Opacity of a control (MediaWidget's ALPHA_ENABLED 255 / ALPHA_DISABLED 90).
    static let enabledOpacity = 1.0
    static let disabledOpacity = 90.0 / 255.0

    func opacity(_ control: WidgetTransportAction) -> Double {
        guard hasTrack else { return Self.disabledOpacity }
        switch control {
        case .previous: return previousEnabled ? Self.enabledOpacity : Self.disabledOpacity
        case .next: return nextEnabled ? Self.enabledOpacity : Self.disabledOpacity
        case .togglePlayPause, .like, .shuffle: return Self.enabledOpacity
        }
    }

    /// What the widget gallery shows before anything has played (the Android picker's preview
    /// layout with stand-in text over the placeholder cover).
    static var previewSnapshot: NowPlayingSnapshot {
        NowPlayingSnapshot(
            videoId: "preview",
            title: SharedStrings.widgetPreviewTitle,
            artist: SharedStrings.widgetPreviewArtist,
            isPlaying: false,
            isLiked: false,
            shuffleEnabled: false,
            repeatMode: "OFF",
            hasNext: true,
            hasPrevious: true,
            positionMs: 0,
            durationMs: 0,
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }
}
