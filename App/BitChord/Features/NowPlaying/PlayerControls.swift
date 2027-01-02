import AVFoundation
import BitChordCore
import MediaPlayer
import PlaybackPolicy
import SwiftUI

// Ports ui/player/PlayerThinSlider.kt (Apple Music's hairline scrubber) and PlayerControls.kt: the
// scrubber with its times and quality badge, the transport, the volume row, the round glyphs, the
// lyrics / output / queue row with its capsules, the output caption, the marquee credits. The
// player is drawn in white alphas over its artwork-coloured backdrop whatever the app's theme, as
// on Android and in Apple Music.

/// Apply additive artwork color only to the foreground, leaving glass and button states intact.
private struct ArtworkInk: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    let darkMenu: Bool

    func body(content: Content) -> some View {
        let blend = !reduceTransparency && contrast != .increased
            && (!darkMenu || scheme == .dark)
        content
            .opacity(blend ? 0.88 : 1)
            .blendMode(blend ? .plusLighter : .normal)
    }
}

extension View {
    func artworkInk(darkMenu: Bool = false) -> some View {
        modifier(ArtworkInk(darkMenu: darkMenu))
    }
}

// MARK: - Thin slider

/// A hairline capsule with no thumb that thickens under the finger and settles back on release.
/// One gesture takes taps and drags alike.
struct PlayerThinSlider: View {
    var value: Double
    var onChange: (Double) -> Void
    var onEnd: () -> Void = {}
    /// The drag was taken away (a system gesture, the view covered) without a release.
    var onCancel: () -> Void = {}
    /// A travelling sheen across the whole bar while a version switch fetches and measures the
    /// other cut: a wait with no fraction to draw, shown on the bar itself rather than beside it.
    var loading = false
    /// The span, as fractions of the track, the next Automix transition is planned to occupy —
    /// drawn as a brighter stretch of the unplayed bar.
    var transitionWindow: ClosedRange<Double>?
    /// A real mix is being heard: the fill covers the whole bar, through both songs.
    var mixing = false
    /// What the fill breathes with during one.
    var pulse: MixPulse?
    var idleHeight: CGFloat = 7
    var activeHeight: CGFloat = 12

    @State private var dragging = false
    /// Resets on its own when the system takes the touch away, which `onEnded` never hears about.
    @GestureState private var touching = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let height = dragging ? activeHeight : idleHeight
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.26))
                if let window = transitionWindow, window.upperBound > window.lowerBound {
                    let from = width * min(max(window.lowerBound, 0), 1)
                    let to = width * min(max(window.upperBound, 0), 1)
                    MixWindowMarker(span: to - from)
                        .offset(x: from)
                        .frame(width: width, alignment: .leading)
                        .clipShape(Capsule())
                        .transition(.opacity.animation(.easeInOut(duration: 0.5)))
                }
                // A drag always shows the finger, through a mix as well.
                let covered = mixing && !dragging
                let filled = covered ? width : width * min(max(value, 0), 1)
                if filled > 0 && !loading {
                    Capsule().fill(Color.white.opacity(0.92))
                        .frame(width: min(max(filled, height), width))
                        .animation(PlayerMixMotion.cover, value: mixing)
                        .modifier(MixBreathing(pulse: dragging ? nil : pulse, rest: 0.1))
                        .transition(.opacity)
                }
                if loading {
                    SliderSheen(reduceMotion: reduceMotion)
                        .clipShape(Capsule())
                        .transition(.opacity)
                }
            }
            .frame(height: height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, touching, _ in touching = true }
                    .onChanged { gesture in
                        dragging = true
                        onChange(min(max(gesture.location.x / width, 0), 1))
                    }
                    .onEnded { _ in
                        dragging = false
                        onEnd()
                    }
            )
            .onChange(of: touching) { _, now in
                guard !now, dragging else { return }
                dragging = false
                onCancel()
            }
        }
        // Drawn and read left to right whatever the language, as Android's canvas-drawn bar is:
        // mirrored, the fill grew from the right while the finger was still read from the left.
        .environment(\.layoutDirection, .leftToRight)
        .frame(height: activeHeight + 22)
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: dragging)
        .animation(.easeInOut(duration: 0.45), value: loading)
    }
}

/// The next mix on the bar: brighter than the unplayed track, dissolving into it at both ends. A blend
/// has no hard edge in time, so neither has its marker.
struct MixWindowMarker: View {
    let span: CGFloat

    /// How much of `span` each end takes to dissolve, in points.
    static func feather(of span: CGFloat) -> CGFloat {
        min(min(max(span * 0.4, 6), 40), span / 2)
    }

    var body: some View {
        let share = span > 0 ? Self.feather(of: span) / span : 0
        // Smoothstep, so there is no line to see where the ramp meets the middle.
        let ramp = (0...6).map { step -> Gradient.Stop in
            let t = Double(step) / 6
            return Gradient.Stop(color: .white.opacity(0.5 * t * t * (3 - 2 * t)), location: share * t)
        }
        let fall = ramp.reversed().map { Gradient.Stop(color: $0.color, location: 1 - $0.location) }
        LinearGradient(stops: ramp + fall, startPoint: .leading, endPoint: .trailing)
            .frame(width: max(span, 0))
    }
}

enum PlayerMixMotion {
    /// The fill gliding out to the whole bar and back, and the badge giving way to "Mixing".
    static let cover: Animation = .timingCurve(0.4, 0, 0.2, 1, duration: 0.7)
}

/// A band at the progress fill's brightness sweeping the bar about once a second, reversing at each
/// end rather than jumping back to the start.
private struct SliderSheen: View {
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            GeometryReader { proxy in
                let band = proxy.size.width * 0.34
                let cycle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2)
                // Held still in the middle under Reduce Motion: a paused sweep froze wherever the
                // clock happened to be, sometimes off the end of the bar.
                let t = reduceMotion ? 0.5 : (cycle < 1 ? cycle : 2 - cycle)
                let x = -band + t * (proxy.size.width + band)
                LinearGradient(colors: [.clear, .white.opacity(0.92), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .offset(x: x)
            }
        }
    }
}

// MARK: - Scrubber

/// The seek bar with a centered quality badge between elapsed time and remaining or total time.
/// Its own view: the position ticks four times a second and only this should redraw with it.
struct PlayerScrubberView: View {
    let scrub: PlayerScrub
    var loading = false
    var badge: PlaybackQualityBadge?
    /// "Mixing" was tapped.
    var onMixing: () -> Void = {}

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// One clock for the bar and the label, so they breathe on the same beat.
    @State private var pulse = MixPulse()

    private var networkRetryAt: Date? {
        player.currentSong.flatMap { player.sources.networkWait.waiting[$0.videoId] }
    }

    /// Only while the song has no stream (still resolving, failed or stopped): a song an add-on
    /// plays keeps its elapsed and remaining. Duration can't tell: it starts at the catalogue's.
    private var refusalHint: Bool {
        // Only a song YouTube serves: an add-on row or a file on the device never asked YouTube.
        guard let song = player.currentSong, song.localUri == nil, BestPartStore.isYouTubeVideoID(song.videoId),
              player.sources.networkWait.showsRefusalHint(for: song.videoId) else { return false }
        switch player.pipelineStatus {
        case .idle, .resolving, .failed: return true
        case .buffering, .playing, .paused, .ended: return false
        }
    }

    var body: some View {
        let length = player.duration
        let duration = length.isFinite ? max(length, 0) : 0
        let shown = scrub.shown(position: player.position, duration: duration)
        let labels = PlayerTime.labels(fraction: shown, duration: duration, showTotal: settings.showTotalDuration)
        let showTotal = settings.showTotalDuration
        let trailing = labels.remaining
        // VoiceOver says "remaining" in the selected language, so omit the visual minus sign.
        let spokenTime = String(trailing.trimmingPrefix("-"))
        let window = scrub.scrubbing ? nil : player.engine.transitionWindow.map { $0.start...$0.end }
        let mixing = player.isSmartMixInProgress
        VStack(spacing: 0) {
            PlayerThinSlider(
                value: shown,
                onChange: { scrub.drag(to: $0) },
                onEnd: {
                    // On release only: ticking the whole way along the bar turns a scrub into a
                    // rattle, and the beat that matters is where the playhead landed.
                    let fraction = scrub.release()
                    Haptics.shared.play(.select)
                    player.seek(to: fraction * max(player.duration, 0))
                },
                onCancel: { scrub.cancel() },
                loading: loading,
                transitionWindow: window,
                mixing: mixing,
                pulse: pulse
            )
            ZStack {
                HStack {
                    Text(labels.elapsed)
                    Spacer()
                    Text(duration > 0 ? trailing : "--:--")
                }
                .font(AppTheme.Typeface.styled(.caption, .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
                .artworkInk()
                // Reserve the pill's vertical padding while the decoder is still measuring.
                .padding(.vertical, 2)
                .opacity(networkRetryAt == nil && !refusalHint ? 1 : 0)
                if let retryAt = networkRetryAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(L10n.youtubeNetworkRetry(after: max(0, Int(ceil(retryAt.timeIntervalSince(context.date))))))
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                } else if refusalHint {
                    Text(L10n.youtubeNetworkRefusing)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                } else if let badge {
                    PlayerQualityBadgeView(badge: badge)
                        .padding(.horizontal, 44)
                        .opacity(mixing ? 0 : 1)
                        .animation(PlayerMixMotion.cover, value: mixing)
                }
            }
            .offset(y: -9)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(networkRetryAt != nil ? L10n.youtubeNetworkLimited
            : refusalHint ? L10n.youtubeNetworkRefusing
            : (mixing ? nil : badge).map { "\(L10n.nowPlaying), \($0.playerLabel)" } ?? L10n.nowPlaying)
        .accessibilityValue(duration > 0
            ? L10n.playbackProgress(elapsed: labels.elapsed, trailing: spokenTime, showTotal: showTotal)
            : labels.elapsed)
        .accessibilityAdjustableAction { direction in
            let step: TimeInterval = 10
            let target = direction == .increment ? player.position + step : max(player.position - step, 0)
            player.seek(to: min(target, duration))
        }
        .accessibilityIdentifier("nowPlaying.scrubber")
        // Outside the scrubber's one element, so VoiceOver finds it as the button it is.
        .overlay(alignment: .bottom) {
            if mixing, networkRetryAt == nil, !refusalHint {
                PlayerMixingLabel(pulse: pulse, action: onMixing)
                    .offset(y: -9)
                    .transition(.opacity.animation(PlayerMixMotion.cover))
            }
        }
        .background {
            MixPulseDriver(pulse: pulse, beating: mixing && player.isPlaying && !reduceMotion && !settings.reduceAnimation,
                           beat: player.mixBeat)
        }
        .onChange(of: player.position) { _, position in
            scrub.positionDidChange(position, duration: duration)
        }
        .onChange(of: player.currentSong.map { "\($0.id)|\($0.videoId)" } ?? "") {
            scrub.trackDidChange()
        }
    }
}

struct PlayerQualityGlyph: View {
    let badge: PlaybackQualityBadge
    var compact = false
    @ScaledMetric(relativeTo: .caption) private var scale: CGFloat = 1
    /// Cap height of `.caption` (the system font at 12 pt), scaled with it.
    @ScaledMetric(relativeTo: .caption) private var capHeight: CGFloat = 8.455

    var body: some View {
        Group {
            if let asset = badge.playerAsset {
                // Dolby's mark stands on the baseline at cap height, as Apple Music sets it;
                // the wave keeps its size, centred on the capitals.
                let onBaseline = badge == .dolbyAtmos
                let height = onBaseline ? capHeight : asset.size.height * scale
                Image(asset.name)
                    .resizable()
                    .frame(width: height * asset.size.width / asset.size.height, height: height)
                    // The compact copy the mini player draws runs at the smaller size Android
                    // gives its inline badge; the wave keeps its size there.
                    .scaleEffect(onBaseline && compact ? 10.0 / 13.0 : 1)
                    .alignmentGuide(.firstTextBaseline) { d in
                        onBaseline ? d.height : (d.height + capHeight) / 2
                    }
            } else {
                Image(systemName: "headphones")
                    .font(.caption2.weight(.semibold))
            }
        }
        .foregroundStyle(.white.opacity(badge.shimmers ? 0.7 : 0.45))
        .accessibilityHidden(true)
    }
}

/// Keep the pulse local to the pending badge so playback ticks don't restart the animation.
struct PlayerQualityBadgeView: View {
    let badge: PlaybackQualityBadge
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if badge.isUpgrading && !settings.reduceAnimation && !reduceMotion {
            pill.phaseAnimator([false, true]) { content, dimmed in
                content.opacity(dimmed ? 0.45 : 1)
            } animation: { _ in .easeInOut(duration: 0.9) }
        } else {
            pill
        }
    }

    private var pill: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            PlayerQualityGlyph(badge: badge)
            if badge.shimmers {
                PlayerShimmerText(text: badge.playerLabel, font: .caption.weight(.semibold))
            } else {
                Text(badge.playerLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
    }
}

/// A highlight band sweeping the text every three seconds.
struct PlayerShimmerText: View {
    let text: String
    var font: Font = .caption.weight(.semibold)
    var baseAlpha: Double = 0.55

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(.white.opacity(baseAlpha))
            .overlay {
                if !reduceMotion && !settings.reduceAnimation {
                    TimelineView(.animation) { context in
                        GeometryReader { proxy in
                            let width = proxy.size.width
                            let band = width * 0.6
                            let progress = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3) / 3
                            let center = -band + progress * (width + 2 * band)
                            LinearGradient(
                                stops: [
                                    .init(color: .white.opacity(baseAlpha), location: 0),
                                    .init(color: .white, location: 0.5),
                                    .init(color: .white.opacity(baseAlpha), location: 1),
                                ],
                                startPoint: .leading, endPoint: .trailing
                            )
                            .frame(width: band * 2)
                            .offset(x: center - band)
                        }
                        .mask(Text(text).font(font))
                    }
                }
            }
    }
}

// MARK: - Transport

/// Previous, play/pause, next. `compact` is the landscape player on a phone.
struct PlayerTransportRow: View {
    @Environment(\.playerControlScale) private var controlScale
    var isPlaying: Bool
    /// While the stream resolves and buffers, the play glyph would be a lie.
    var isLoading: Bool
    var previousEnabled: Bool
    var nextEnabled: Bool
    var compact = false
    var onPrevious: () -> Void
    var onPlayPause: () -> Void
    var onNext: () -> Void

    var body: some View {
        let skip: CGFloat = compact ? 30 : 36 * controlScale
        let play: CGFloat = compact ? 40 : 50 * controlScale
        let touch: CGFloat = compact ? 64 : 84 * controlScale
        HStack {
            Spacer(minLength: 0)
            Button {
                Haptics.shared.play(.skipPrevious)
                onPrevious()
            } label: {
                Image(systemName: AppSymbol.previous).font(.system(size: skip)).frame(width: touch * 0.75, height: touch)
            }
            .disabled(!previousEnabled)
            .opacity(previousEnabled ? 1 : 0.3)
            .accessibilityLabel(L10n.widgetPrevious)
            .accessibilityIdentifier("nowPlaying.previous")
            Spacer(minLength: 0)
            ZStack {
                if isLoading {
                    ProgressView().controlSize(.large).tint(.white)
                } else {
                    Button {
                        Haptics.shared.play(isPlaying ? .pause : .resume)
                        onPlayPause()
                    } label: {
                        Image(systemName: isPlaying ? AppSymbol.pause : AppSymbol.play)
                            .font(.system(size: play))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: touch, height: touch)
                    }
                    .accessibilityLabel(isPlaying ? L10n.pause : L10n.play)
                    .accessibilityIdentifier("nowPlaying.playPause")
                }
            }
            .frame(width: touch, height: touch)
            Spacer(minLength: 0)
            Button {
                Haptics.shared.play(.skipNext)
                onNext()
            } label: {
                Image(systemName: AppSymbol.next).font(.system(size: skip)).frame(width: touch * 0.75, height: touch)
            }
            .disabled(!nextEnabled)
            .opacity(nextEnabled ? 1 : 0.3)
            .accessibilityLabel(L10n.widgetNext)
            .accessibilityIdentifier("nowPlaying.next")
            Spacer(minLength: 0)
        }
        .buttonStyle(PlayerGlyphButtonStyle())
        .foregroundStyle(.white)
        .artworkInk()
        .animation(.easeOut(duration: 0.2), value: previousEnabled)
        .animation(.easeOut(duration: 0.2), value: nextEnabled)
    }
}

/// A glyph that dips when pressed, with a soft disc behind it, as Apple Music's transport does.
struct PlayerGlyphButtonStyle: ButtonStyle {
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let animate = !settings.reduceAnimation && !reduceMotion
        configuration.label
            .background(
                Circle()
                    .fill(.foreground.opacity(configuration.isPressed ? 0.12 : 0))
                    .padding(6)
            )
            .scaleEffect(animate && configuration.isPressed ? 0.86 : 1)
            .animation(animate ? .spring(response: 0.3, dampingFraction: 0.6) : nil, value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

// MARK: - Volume

/// The system volume between its two speaker glyphs. iOS lets an app move the volume only through
/// MPVolumeView, so the bar is the system's slider, drawn thin, with no knob of its own — Android's
/// ThinSlider (ui/player/ThinSlider.kt) and the song bar above draw the same way.
struct PlayerVolumeRow: View {
    var onDraggingChange: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill")
            PlayerSystemVolumeSlider(onDraggingChange: onDraggingChange)
                .frame(height: 32)
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.55))
        .artworkInk()
        .accessibilityElement(children: .contain)
    }
}

struct PlayerSystemVolumeSlider: UIViewRepresentable {
    /// A finger landed on the bar (true) or let go of it (false).
    var onDraggingChange: (Bool) -> Void = { _ in }

    func makeUIView(context: Context) -> CentredVolumeView {
        let view = CentredVolumeView(frame: .zero)
        view.onDraggingChange = onDraggingChange
        view.tintColor = .white
        view.setMinimumVolumeSliderImage(Self.track(alpha: 0.92), for: .normal)
        view.setMaximumVolumeSliderImage(Self.track(alpha: 0.26), for: .normal)
        view.setVolumeThumbImage(Self.thumb(), for: .normal)
        return view
    }

    func updateUIView(_ view: CentredVolumeView, context: Context) {
        view.onDraggingChange = onDraggingChange
    }

    /// Taken off screen mid-touch, the slider never reports the touch ending: let go for it.
    static func dismantleUIView(_ view: CentredVolumeView, coordinator: ()) {
        view.onDraggingChange(false)
    }

    /// A 6 pt capsule, stretchable across its middle.
    private static func track(alpha: CGFloat) -> UIImage {
        let size = CGSize(width: 7, height: 6)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            UIColor.white.withAlphaComponent(alpha).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3).fill()
        }
        return image.resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: 3, bottom: 0, right: 3))
    }

    /// No knob at all: a 1×1 clear point. UISlider ends the fill at the thumb's frame, so the old
    /// dot's transparent inset showed a dark gap between the fill and the dot at full volume.
    static func thumb() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    }
}

/// MPVolumeView lays its slider at the top of its bounds, at the slider's own height, so in the
/// 32 pt row the bar rode above the speaker glyphs' centre. The slider's place is the
/// view's documented override point; here it moves to the vertical centre.
final class CentredVolumeView: MPVolumeView {
    var onDraggingChange: (Bool) -> Void = { _ in }

    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        Self.centred(super.volumeSliderRect(forBounds: bounds), in: bounds)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // MPVolumeView builds its own slider, and builds it again on a route change, so every
        // slider it holds is asked on every layout to report its touches, once.
        for slider in subviews.compactMap({ $0 as? UISlider }) where !slider.allTargets.contains(self) {
            slider.addTarget(self, action: #selector(touchBegan), for: .touchDown)
            slider.addTarget(self, action: #selector(touchEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
    }

    /// A slider rebuilt from under the finger never reports the touch ending: let go for it.
    override func willRemoveSubview(_ subview: UIView) {
        super.willRemoveSubview(subview)
        if (subview as? UISlider)?.isTracking == true { onDraggingChange(false) }
    }

    @objc private func touchBegan() { onDraggingChange(true) }
    @objc private func touchEnded() { onDraggingChange(false) }

    /// `rect` moved up or down until its centre sits on `bounds`' centre line; x and size kept.
    static func centred(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        rect.offsetBy(dx: 0, dy: bounds.midY - rect.midY)
    }
}

// MARK: - Round glyphs

/// The translucent disc used for the like control and the menu. `active` brightens the disc rather
/// than only the glyph: it sits on artwork of any colour, and a white icon on a white-ish sleeve
/// has no tint change left to make.
struct PlayerCircleGlyph: View {
    let symbol: String
    var active = false

    var body: some View {
        let shape = Circle()
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .contentTransition(.symbolEffect(.replace))
            .foregroundStyle(.white)
            .artworkInk()
            .frame(width: 34, height: 34)
            .background {
                PlayerGlassFill(shape: shape, fill: Color.white.opacity(active ? 0.14 : 0.04),
                                    tint: Color.black.opacity(0.18), fallback: Color.white.opacity(active ? 0.34 : 0.18))
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(active ? 0.30 : 0.14), lineWidth: 0.5)
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.18), value: active)
    }
}

// MARK: - Tap windows

/// Drops a tap that lands inside the window of the last one. Toggling shuffle replaces the upcoming
/// stretch of the queue, and AutoPlay's work is heavier still: one tap is all a toggle can usefully
/// mean in that window, so the rest are dropped, haptic included (PlayerControls.kt).
struct PlayerTapThrottle {
    static let shuffle: TimeInterval = 0.4
    static let autoplay: TimeInterval = 0.7

    let window: TimeInterval
    private var last: Date?

    init(window: TimeInterval) {
        self.window = window
    }

    mutating func allow(now: Date = Date()) -> Bool {
        if let last, now.timeIntervalSince(last) < window { return false }
        last = now
        return true
    }
}

// MARK: - Lyrics / output / queue row

/// Output stays available in both layouts while Queue shows the playback controls inline.
struct PlayerActionRow: View {
    @Environment(AppSettings.self) private var settings
    let panes: PlayerPaneState
    var shuffleEnabled: Bool
    var repeatMode: RepeatMode
    var autoplayEnabled: Bool
    var party: PlayerPartyBadge
    var onToggleLyrics: () -> Void
    var onToggleQueue: () -> Void
    var onToggleShuffle: () -> Void
    var onCycleRepeat: () -> Void
    var onToggleAutoplay: () -> Void
    var onOpenOutput: () -> Void
    var onParty: () -> Void
    var controlsLocked = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var modeBadge: QueueModeIcon? {
        if repeatMode == .one { return .repeatOne }
        if shuffleEnabled { return .shuffle }
        if repeatMode == .all { return .repeatAll }
        return nil
    }

    private var queueStatus: String {
        guard !panes.queueOpen else { return "" }
        var labels: [String] = []
        if shuffleEnabled { labels.append(L10n.shuffleOn) }
        if repeatMode != .off { labels.append(PlayerRepeatText.label(repeatMode)) }
        if autoplayEnabled { labels.append(L10n.autoplayOn) }
        return labels.joined(separator: ", ")
    }

    var body: some View {
        HStack {
            BottomGlyph(symbol: AppSymbol.lyricsQuote, highlighted: panes.lyricsOpen,
                        label: panes.lyricsOpen ? L10n.closeLyrics : L10n.openLyrics) {
                Haptics.shared.play(.tap)
                onToggleLyrics()
            }
            .accessibilityIdentifier("nowPlaying.lyrics")
            Spacer(minLength: 8)
            if settings.showListenTogetherButton || party.inParty {
                outputPill
            } else {
                BottomGlyph(symbol: "headphones", label: L10n.audioOutput) {
                    Haptics.shared.play(.tap)
                    onOpenOutput()
                }
                .accessibilityIdentifier("nowPlaying.output")
            }
            Spacer(minLength: 8)
            BottomGlyph(symbol: AppSymbol.queue, highlighted: panes.queueOpen, label: L10n.upNext) {
                Haptics.shared.play(panes.queueOpen ? .tap : .expand)
                onToggleQueue()
            }
            .overlay {
                ZStack {
                    if !panes.queueOpen, let modeBadge { badge(modeBadge, bottom: false) }
                    if !panes.queueOpen, autoplayEnabled { badge(.autoplay, bottom: true) }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .animation(.easeInOut(duration: 0.18), value: panes.queueOpen)
                .animation(.easeInOut(duration: 0.18), value: modeBadge)
                .animation(.easeInOut(duration: 0.18), value: autoplayEnabled)
                .transaction { transaction in
                    if reduceMotion || settings.reduceAnimation {
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
                }
            }
            .accessibilityValue(queueStatus)
            .accessibilityActions {
                if !controlsLocked && !panes.queueOpen {
                    Button(shuffleEnabled ? L10n.shuffleOff : L10n.shuffleOn, action: onToggleShuffle)
                    Button(PlayerRepeatText.nextLabel(repeatMode), action: onCycleRepeat)
                    Button(autoplayEnabled ? L10n.autoplayOff : L10n.autoplayOn, action: onToggleAutoplay)
                }
            }
            .accessibilityIdentifier("nowPlaying.queue")
        }
    }

    private func badge(_ icon: QueueModeIcon, bottom: Bool) -> some View {
        icon
            .frame(width: 15, height: 15)
            .foregroundStyle(.white)
            .frame(width: 17, height: 17)
            .background(Color.black.opacity(0.55), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.5))
            .id(icon)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
            .offset(x: 14, y: bottom ? 12 : -12)
    }

    private var outputPill: some View {
        Pill {
            PillSegment(symbol: "headphones", highlighted: false, width: 64, label: L10n.audioOutput) {
                Haptics.shared.play(.tap)
                onOpenOutput()
            }
            .accessibilityIdentifier("nowPlaying.output")
            PillDivider()
            PillSegment(symbol: "person.fill", highlighted: party.inParty, width: 64,
                        trailing: party.inParty ? "\(party.members)" : nil,
                        label: party.inParty ? L10n.listenTogetherOpenCount(party.members) : L10n.listenTogetherOpen) {
                Haptics.shared.play(.tap)
                onParty()
            }
        }
    }
}

enum PlayerRepeatText {
    static func nextLabel(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: L10n.repeatAll
        case .all: L10n.repeatOne
        case .one: L10n.repeatOff
        }
    }

    static func label(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: return L10n.repeatOff
        case .all: return L10n.repeatAll
        case .one: return L10n.repeatOne
        }
    }
}

private struct BottomGlyph: View {
    let symbol: String
    var highlighted = false
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.white.opacity(highlighted ? 1 : 0.78))
                .artworkInk()
                .frame(width: 44, height: 44)
                .background {
                    if highlighted {
                        PlayerGlassFill(shape: Circle(), fill: Color.white.opacity(0.14),
                                            tint: Color.white.opacity(0.08), fallback: Color.white.opacity(0.22))
                    }
                }
                .overlay {
                    if highlighted {
                        Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(PlayerBottomDiscButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .animation(.easeOut(duration: 0.2), value: highlighted)
    }
}

private struct PlayerBottomDiscButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

/// Several controls joined into one capsule by hairlines: the shape the player uses for a set of
/// choices that answer the same question.
private struct Pill<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let shape = Capsule(style: .continuous)
        HStack(spacing: 0) { content }
            .frame(height: 44)
            .background {
                PlayerGlassFill(shape: shape, fill: Color.white.opacity(0.06),
                                    tint: Color.black.opacity(0.22), fallback: Color.white.opacity(0.14))
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
            }
            .clipShape(shape)
    }
}

private struct PillDivider: View {
    var body: some View {
        Rectangle().fill(Color.white.opacity(0.16)).frame(width: 0.5, height: 24)
    }
}

private struct PillSegment: View {
    let symbol: String
    var highlighted: Bool
    var width: CGFloat
    var trailing: String?
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                if let trailing {
                    Text(trailing).font(.footnote.weight(.bold))
                }
            }
            .foregroundStyle(.white.opacity(highlighted ? 1 : 0.75))
            .artworkInk()
            .frame(width: width, height: 44)
            .background(Color.white.opacity(highlighted ? 0.14 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .animation(.easeOut(duration: 0.2), value: highlighted)
    }
}

// MARK: - Party badge

/// The three facts about a Listen Together party the player draws.
struct PlayerPartyBadge: Hashable {
    var inParty = false
    var members = 0
    var hostFirstName: String?

    /// The host's first name, as the output line shortens the account's ("Kushagra's Jam").
    static func firstName(of displayName: String?) -> String? {
        guard let first = displayName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .first, !first.isEmpty else { return nil }
        return String(first)
    }

    var jamName: String {
        hostFirstName.map(L10n.listenTogetherJam) ?? L10n.listenTogetherJamUnnamed
    }
}

// MARK: - Output caption

/// The line under the controls: normally the output, and the party's name whenever there is one.
/// It shimmers when the device is receiving hi-res music at the quality it was sent in.
struct PlayerOutputCaption: View {
    let outputName: String
    var party: PlayerPartyBadge
    var shines: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if !party.inParty && shines {
                    PlayerShimmerText(text: outputName, font: .caption2.weight(.semibold))
                } else {
                    Text(party.inParty ? party.jamName : outputName)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                        .artworkInk()
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: 260)
            .frame(minHeight: 20)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("nowPlaying.outputCaption")
    }
}

// MARK: - Marquee

/// Keep punctuation outside the buttons. A linked band name may itself contain a comma or "&".
struct PlayerArtistSegment {
    let text: String
    let artist: ArtistCredit.Reference?

    static func line(for song: Song) -> [Self] {
        let text = song.artist
        var parts: [Self] = []
        var cursor = text.startIndex
        func append(_ range: Range<String.Index>, id: String?) {
            if cursor < range.lowerBound {
                parts.append(Self(text: String(text[cursor..<range.lowerBound]), artist: nil))
            }
            let name = String(text[range])
            parts.append(Self(text: name, artist: .init(name: name, browseId: id)))
            cursor = range.upperBound
        }

        // Source runs carry the original identities, even when a joiner is a localized word.
        for credit in song.artists where !credit.name.isEmpty {
            if let range = text.range(of: credit.name, options: .caseInsensitive, range: cursor..<text.endIndex) {
                append(range, id: credit.browseId)
            }
        }
        if parts.isEmpty {
            // Plain bylines and older saved queues only have a page ID for the lead artist.
            let separator = #/\s*[,，•·・、]\s*|\s+[&＆]\s+/#
            var start = text.startIndex
            func appendName(until end: String.Index) {
                let name = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, let range = text.range(of: name, range: start..<end) else { return }
                append(range, id: parts.isEmpty && song.artists.isEmpty ? song.artistId : nil)
            }
            for cut in text.matches(of: separator) {
                appendName(until: cut.range.lowerBound)
                start = cut.range.upperBound
            }
            appendName(until: text.endIndex)
        }
        if cursor < text.endIndex { parts.append(Self(text: String(text[cursor...]), artist: nil)) }
        return parts
    }
}

/// Draw two copies of an overflowing line so its text and tap targets scroll as one.
struct PlayerMarqueeText: View {
    let text: String
    var font: Font
    var color: Color = .white
    var enabled = true
    var startDelay: TimeInterval = 0
    var onOverflowChange: (Bool) -> Void = { _ in }
    var credits: [PlayerArtistSegment] = []
    var onArtist: ((ArtistCredit.Reference) -> Void)?

    static let pointsPerSecond: CGFloat = 26
    static let gap: CGFloat = 48
    static let rest: TimeInterval = 5
    static let artistStagger: TimeInterval = 3

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppSettings.self) private var settings
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var started = Date()

    private var overflowing: Bool { textWidth > boxWidth + 0.5 && boxWidth > 0 }
    private var scrolls: Bool { enabled && !reduceMotion && !settings.reduceAnimation && overflowing }

    var body: some View {
        let moving = scrolls
        let origin = started
        let travel = textWidth + Self.gap
        Text(text)
            .font(font)
            .lineLimit(1)
            .hidden()
            .overlay(alignment: .leading) {
                TimelineView(.animation(paused: !moving)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(origin) - startDelay)
                    let duration = Double(travel / Self.pointsPerSecond)
                    let phase = elapsed.truncatingRemainder(dividingBy: duration + Self.rest)
                    let moved = moving && phase < duration ? CGFloat(phase) * Self.pointsPerSecond : 0
                    HStack(spacing: Self.gap) {
                        line
                        if moving { line }
                    }
                    .fixedSize()
                    .offset(x: -moved)
                    .frame(width: boxWidth, alignment: .leading)
                    .mask { fade(moved: moved, travel: travel) }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .background {
                line.fixedSize().hidden().allowsHitTesting(false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityRepresentation {
                if onArtist != nil { line } else { Text(text) }
            }
            .onChange(of: overflowing, initial: true) { _, value in onOverflowChange(value) }
            .onChange(of: "\(text)|\(moving)|\(textWidth)|\(startDelay)") { _, _ in started = Date() }
    }

    @ViewBuilder
    private var line: some View {
        if let onArtist {
            HStack(spacing: 0) {
                ForEach(Array(credits.enumerated()), id: \.offset) { index, segment in
                    if let artist = segment.artist {
                        Button { onArtist(artist) } label: {
                            Text(verbatim: segment.text).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(.isLink)
                        .accessibilityIdentifier(index == 0 ? "nowPlaying.artist" : "nowPlaying.artist.\(index)")
                    } else {
                        Text(verbatim: segment.text).accessibilityHidden(true)
                    }
                }
            }
            .font(font).foregroundStyle(color).lineLimit(1)
        } else {
            Text(text).font(font).foregroundStyle(color).lineLimit(1)
        }
    }

    @ViewBuilder
    private func fade(moved: CGFloat, travel: CGFloat) -> some View {
        if overflowing {
            let leading = min(max(min(moved, travel - moved) / 14, 0), 1)
            HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(1 - leading), .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 12)
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 18)
            }
        } else {
            Rectangle().fill(.black)
        }
    }
}
