// Full-screen 9:16 Replay year stories player with Building screen, chorus-synced clips, haptics, and gestures.

import BitChordCore
import Lyrics
import OSLog
import Replay
import SwiftUI
import Theming

private let replayYearStoryLog = Logger(subsystem: "com.music.bitchord", category: "ReplayYearStories")

@MainActor
@Observable
final class ReplayYearStoryClock {
    var index = 0
    var forward = true
    var progress: Double = 0
    var ready = false
    var held = false
    var paused = false
    var suspended = false

    var isRunning: Bool { ready && !held && !paused && !suspended }
}

/// Full-screen animated year-in-review story player matching `ReplayYearStories.kt`.
struct ReplayYearStories: View {
    let year: ReplayYearModel
    let onClose: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase

    @State private var storyClock = ReplayYearStoryClock()
    @State private var sharing: ReplayYearSlide?
    @State private var muted = UserDefaults.standard.bool(forKey: "replay_year_muted")
    @State private var starts: [String: BestPartStart] = [:]
    @State private var clipPlayer: ReplayYearClipPlayer?
    @State private var beats = ReplayYearHapticBeats()
    @State private var lastBeatMs: Double = -1
    @State private var pressStarted: Date?
    @State private var paletteModel = MeshPaletteModel(cache: .shared)

    private static let pageMs: Double = 15_000
    private static let buildMinMs: Int64 = 1_200
    private static let buildMaxMs: Int64 = 2_500
    private static let primeDelay: Duration = .milliseconds(1_200)
    private static let snapLeadMs: Int64 = 250

    private var slides: [ReplayYearSlide] { year.slides }
    private var currentSlide: ReplayYearSlide {
        slides.indices.contains(storyClock.index) ? slides[storyClock.index] : .opener
    }
    private var reduceAnimation: Bool { settings.reduceAnimation || reduceMotion }
    private var audioHeld: Bool { storyClock.held || storyClock.paused || storyClock.suspended }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { proxy in
                let fitted = ReplayStories.fittedSize(in: proxy.size)
                let scale = ReplayStories.canvasScale(forWidth: fitted.width)
                let stageWidth = fitted.width / scale
                stage(width: stageWidth)
                    .frame(width: stageWidth, height: fitted.height / scale)
                    .scaleEffect(scale)
                    .frame(width: fitted.width, height: fitted.height)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .statusBarHidden(false)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .task { await prepareAndRunLookups() }
        .task { await runClockLoop() }
        .task(id: "\(storyClock.index)-\(storyClock.ready)") { await handleSlideChange() }
        .onChange(of: sharing, initial: true) {
            storyClock.paused = sharing != nil
            clipPlayer?.hold(audioHeld)
        }
        .onChange(of: scenePhase, initial: true) {
            storyClock.suspended = (scenePhase != .active) || voiceOver
            clipPlayer?.hold(audioHeld)
        }
        .onChange(of: voiceOver, initial: true) {
            storyClock.suspended = (scenePhase != .active) || voiceOver
            clipPlayer?.hold(audioHeld)
        }
        .onChange(of: storyClock.held) { clipPlayer?.hold(audioHeld) }
        .onDisappear { clipPlayer?.release() }
        .sheet(item: $sharing) { slide in
            ReplayYearShareSheet(year: year, slide: slide)
        }
        .accessibilityAction(.escape) { onClose() }
        .accessibilityIdentifier("replay.year.stories")
    }

    // MARK: - Stage

    private func stage(width: CGFloat) -> some View {
        let slide = currentSlide
        let artUrl = artworkUrl(for: slide)
        let url = artUrl.flatMap(URL.init(string:))
        let palette = paletteModel.currentPalette(for: url).rotated(degrees: Float(slide.hueDegrees))

        return ZStack(alignment: .top) {
            Color(red: 0x17 / 255, green: 0x17 / 255, blue: 0x1A / 255)
            ReplayMeshBackground(artwork: artUrl, hue: slide.hueDegrees)
                .id(slide)
                .transition(.opacity)
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.45), location: 0),
                    .init(color: .black.opacity(0.10), location: 0.35),
                    .init(color: .black.opacity(0.34), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            if !storyClock.ready {
                BuildingView()
            } else {
                let clock = SlideClock(
                    // The clock stands still for VoiceOver, so its cards are shown finished.
                    elapsedMs: voiceOver ? Self.pageMs : storyClock.progress * Self.pageMs, reduceMotion: reduceAnimation, beats: beats
                )
                ZStack {
                    ReplayYearSlideContent(slide: slide, year: year, palette: palette, clock: clock)
                        .id(storyClock.index)
                        .transition(cardTransition(for: slide))
                }
                .animation(reduceAnimation ? .easeInOut(duration: 0.22) : .easeInOut(duration: 0.38), value: storyClock.index)
            }

            // Under the buttons, so a tap on Share, Mute or Close does not also turn the card.
            Color.clear
                .contentShape(Rectangle())
                .gesture(storyGesture(width: width))
                .accessibilityHidden(true)

            ReplayYearChrome(
                year: year.year,
                count: slides.count,
                current: storyClock.index,
                progress: storyClock.progress,
                muted: muted,
                onMute: toggleMute,
                onClose: onClose,
                onStep: { ahead in
                    // Close is its own button: stepping past the last card by voice would end it unasked.
                    if !ahead || storyClock.index < slides.count - 1 { step(ahead: ahead) }
                }
            )

            if storyClock.ready {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            sharing = slide
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(Circle().fill(.white.opacity(0.18)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.shareMyReplay)
                        .accessibilityIdentifier("replay.year.share")
                    }
                    .padding(.trailing, 20)
                    .padding(.bottom, 18)
                }
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .task(id: url) { await paletteModel.load(url, artPixels: ArtworkSize.row) }
    }

    private func artworkUrl(for slide: ReplayYearSlide) -> String? {
        year.clips[slide]?.thumbnailUrl ?? year.summary.songs.first?.song.thumbnailUrl
    }

    private func cardTransition(for slide: ReplayYearSlide) -> AnyTransition {
        if reduceAnimation { return .opacity }
        switch slide.rawValue % 3 {
        case 0:
            let insert = AnyTransition.scale(scale: storyClock.forward ? 0.84 : 1.16).combined(with: .opacity)
            let remove = AnyTransition.scale(scale: storyClock.forward ? 1.18 : 0.85).combined(with: .opacity)
            return .asymmetric(insertion: insert, removal: remove)
        case 1:
            return .asymmetric(
                insertion: .move(edge: storyClock.forward ? .bottom : .top).combined(with: .opacity),
                removal: .move(edge: storyClock.forward ? .top : .bottom).combined(with: .opacity)
            )
        default:
            return .asymmetric(
                insertion: .move(edge: storyClock.forward ? .trailing : .leading).combined(with: .opacity),
                removal: .move(edge: storyClock.forward ? .leading : .trailing).combined(with: .opacity)
            )
        }
    }

    // MARK: - Gestures

    private func storyGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { _ in
                if pressStarted == nil {
                    pressStarted = Date()
                    storyClock.held = true
                }
            }
            .onEnded { value in
                let started = pressStarted ?? Date()
                pressStarted = nil
                storyClock.held = false
                guard storyClock.ready else { return }

                let dx = value.translation.width
                let dy = value.translation.height
                if abs(dx) > 55 && abs(dx) > abs(dy) {
                    step(ahead: layoutDirection == .rightToLeft ? dx > 0 : dx < 0)
                    return
                }
                let travelled = hypot(dx, dy)
                guard width > 0, travelled < 12, Date().timeIntervalSince(started) < 0.5 else { return }
                var fraction = max(0, min(1, Double(value.location.x / width)))
                if layoutDirection == .rightToLeft { fraction = 1 - fraction }
                step(ahead: fraction >= ReplayStoryPlayer.backZone)
            }
    }

    private func step(ahead: Bool) {
        if ahead && storyClock.index >= slides.count - 1 {
            onClose()
            return
        }
        let target = storyClock.index + (ahead ? 1 : -1)
        guard slides.indices.contains(target) else { return }
        storyClock.forward = target > storyClock.index
        beats.reset()
        lastBeatMs = -1
        storyClock.progress = 0
        storyClock.index = target
    }

    private func toggleMute() {
        muted.toggle()
        clipPlayer?.muted = muted
    }

    // MARK: - Timing, Audio & Best-Part Resolution

    private func prepareAndRunLookups() async {
        let player = ReplayYearClipPlayer(app: app)
        clipPlayer = player

        let songs = Array(Set(slides.compactMap { year.clips[$0] }))
        let preferences = LyricsPreferences(settings: settings)
        let startedAt = ContinuousClock.now

        for song in songs {
            if let cached = await BestPartStore.shared.cachedStart(for: song.videoId) {
                starts[song.videoId] = cached
            }
        }

        let localFiles: [String: URL] = Dictionary(
            uniqueKeysWithValues: songs.compactMap { song in
                PlaybackSourceFactory.localFileURL(of: song).map { (song.videoId, $0) }
            }
        )

        let lookupTask = Task {
            let maxConcurrency = 3
            var cursor = 0
            await withTaskGroup(of: (String, BestPartStart)?.self) { group in
                func enqueue() {
                    guard cursor < songs.count else { return }
                    let song = songs[cursor]
                    cursor += 1
                    group.addTask {
                        if Task.isCancelled { return nil }
                        let result = await BestPartStore.shared.startForStory(
                            song,
                            lyrics: app.lyrics,
                            preferences: preferences,
                            localFileURL: localFiles[song.videoId]
                        )
                        return (song.videoId, result)
                    }
                }
                for _ in 0..<min(maxConcurrency, songs.count) { enqueue() }
                while let result = await group.next() {
                    if let (id, start) = result {
                        starts[id] = start
                    }
                    enqueue()
                }
            }
        }

        let firstSong = year.clips[currentSlide]
        let deadline = startedAt + .milliseconds(Self.buildMaxMs)
        while !Task.isCancelled && ContinuousClock.now < deadline {
            if firstSong == nil || (firstSong.map { starts[$0.videoId] != nil } ?? true) {
                break
            }
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                lookupTask.cancel()
                return
            }
        }

        if let firstSong, let player = clipPlayer {
            player.prime(makeClip(for: firstSong, slide: currentSlide, player: player))
        }

        let elapsed = ContinuousClock.now - startedAt
        let elapsedMs = Int64(elapsed.components.seconds) * 1_000 + Int64(elapsed.components.attoseconds / 1_000_000_000_000_000)
        let remainingMin = Self.buildMinMs - elapsedMs
        if remainingMin > 0 {
            do {
                try await Task.sleep(for: .milliseconds(remainingMin))
            } catch {
                lookupTask.cancel()
                return
            }
        }
        storyClock.ready = true
        #if DEBUG
        if let startIndex = SocialDebugLaunch.yearSlideIndex, slides.indices.contains(startIndex) {
            storyClock.index = startIndex
            storyClock.progress = 0
        }
        #endif
    }

    private func runClockLoop() async {
        var lastTick = ContinuousClock.now
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .milliseconds(16))
            } catch {
                return
            }
            let now = ContinuousClock.now
            let delta = now - lastTick
            lastTick = now
            let dtSeconds = Double(delta.components.seconds) + Double(delta.components.attoseconds) / 1e18

            guard storyClock.isRunning else { continue }
            let clampedDt = min(dtSeconds, ReplayStoryPlayer.maxTick)
            let nextProgress = min(1.0, storyClock.progress + (clampedDt * 1_000.0) / Self.pageMs)
            let nowMs = nextProgress * Self.pageMs
            if let hit = beats.strongestBetween(afterMs: lastBeatMs, untilMs: nowMs) {
                if !(reduceAnimation && hit == .tick) {
                    Haptics.shared.play(hit)
                }
            }
            lastBeatMs = nowMs
            storyClock.progress = nextProgress
            if storyClock.progress >= 1.0 {
                if storyClock.index >= slides.count - 1 {
                    onClose()
                    return
                } else {
                    step(ahead: true)
                }
            }
        }
    }

    private func handleSlideChange() async {
        guard storyClock.ready, let clipPlayer else { return }
        let slide = currentSlide
        let song = year.clips[slide]
        clipPlayer.play(song.flatMap { makeClip(for: $0, slide: slide, player: clipPlayer) })

        let nextIndex = storyClock.index + 1
        if slides.indices.contains(nextIndex), let nextSong = year.clips[slides[nextIndex]] {
            do {
                try await Task.sleep(for: Self.primeDelay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            clipPlayer.prime(makeClip(for: nextSong, slide: slides[nextIndex], player: clipPlayer))
        }
    }

    private func makeClip(for song: Song, slide: ReplayYearSlide, player: ReplayYearClipPlayer) -> ReplayYearClipPlayer.Clip? {
        let best = starts[song.videoId]
            ?? BestPartStart(startMs: BestPartAnalyzer.fallbackMs(durationMs: Int64(song.durationMillis)), source: .fallback)
        let seekMs = max(0, best.startMs + Self.snapLeadMs - slide.revealAtMs)
        return player.clip(for: song, startMs: seekMs)
    }
}

// MARK: - Building Screen, Chrome & Static Share Render

private struct BuildingView: View {
    @State private var elapsedMs: Double = 0

    var body: some View {
        let clock = SlideClock(elapsedMs: elapsedMs, reduceMotion: false, beats: nil)
        let breathePhase = 1.0 + 0.04 * sin(2 * .pi * elapsedMs / 1_400.0)
        VStack(spacing: 20) {
            ReplayYearOrbitRings(start: 0, color: .white, clock: clock)
                .frame(width: 160, height: 160)
            Text(ReplayYearStrings.building)
                .font(.title3.weight(.heavy))
                .foregroundStyle(.white)
                .scaleEffect(breathePhase)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
        .task {
            let start = ContinuousClock.now
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(16))
                } catch {
                    return
                }
                let d = ContinuousClock.now - start
                elapsedMs = Double(d.components.seconds) * 1_000.0 + Double(d.components.attoseconds) / 1e15
            }
        }
    }
}

struct ReplayYearChrome: View {
    let year: Int
    let count: Int
    let current: Int
    let progress: Double
    let muted: Bool
    var still: Bool = false
    let onMute: () -> Void
    let onClose: () -> Void
    var onStep: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer()
                Button(action: onMute) {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(muted ? ReplayYearStrings.unmute : ReplayYearStrings.mute)

                Button(action: onClose) {
                    Image(systemName: AppSymbol.close)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.closeReplay)
                .accessibilityIdentifier("replay.year.close")
            }
            .padding(.top, 10)
            .opacity(still ? 0 : 1)

            HStack(spacing: 4) {
                ForEach(0..<max(1, count), id: \.self) { i in
                    let fraction = i < current ? 1.0 : (i > current ? 0.0 : progress)
                    Capsule()
                        .fill(.white.opacity(0.28))
                        .overlay(alignment: .leading) {
                            GeometryReader { proxy in
                                Capsule()
                                    .fill(.white)
                                    .frame(width: proxy.size.width * min(max(fraction, 0), 1))
                            }
                        }
                        .frame(height: 2.5)
                }
            }
            .padding(.top, 6)
            .opacity(still ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("\(current + 1) / \(count)")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: onStep(true)
                case .decrement: onStep(false)
                @unknown default: break
                }
            }
            .accessibilityIdentifier("replay.year.progress")

            HStack(spacing: 7) {
                Text(verbatim: "Replay \(year % 100)")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                WaveMark(height: 17, tint: .white.opacity(0.9))
                Text(verbatim: "BitChord")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .fixedSize()
            }
            .padding(.top, 14)
            .allowsHitTesting(false)
        }
        .padding(.horizontal, 20)
    }
}

/// Renders one slide at its finished state with control chrome hidden for export/sharing.
struct ReplayYearCardStill: View {
    let year: ReplayYearModel
    let slide: ReplayYearSlide
    let palette: MeshPalette
    let preloadedCovers: [String: UIImage]

    var body: some View {
        let rotated = palette.rotated(degrees: Float(slide.hueDegrees))
        let meshColors = MeshGradientColors(palette: rotated)
        ZStack(alignment: .top) {
            Color(red: 0x17 / 255, green: 0x17 / 255, blue: 0x1A / 255)
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(meshColors.base.color))
                for blob in MeshGradientLayout.blobs(colors: meshColors, phase: 0, in: size) {
                    let rect = CGRect(
                        x: blob.center.x - blob.radius,
                        y: blob.center.y - blob.radius,
                        width: blob.radius * 2,
                        height: blob.radius * 2
                    )
                    ctx.fill(
                        Path(ellipseIn: rect),
                        with: .radialGradient(
                            Gradient(colors: [blob.color.color, blob.color.withAlpha(0).color]),
                            center: blob.center,
                            startRadius: 0,
                            endRadius: blob.radius
                        )
                    )
                }
            }
            .blur(radius: MeshGradientLayout.defaultBlurRadius, opaque: true)
            .scaleEffect(MeshGradientLayout.overscale)
            LinearGradient(
                stops: MeshGradientLayout.scrimStops.map { .init(color: $0.color.color, location: $0.location) },
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.45), location: 0),
                    .init(color: .black.opacity(0.10), location: 0.35),
                    .init(color: .black.opacity(0.34), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            ReplayYearSlideContent(slide: slide, year: year, palette: rotated, clock: .settled)
                .environment(\.replayYearCoverImages, preloadedCovers)
            ReplayYearChrome(
                year: year.year,
                count: year.slides.count,
                current: year.slides.firstIndex(of: slide) ?? 0,
                progress: 1.0,
                muted: false,
                still: true,
                onMute: {},
                onClose: {}
            )
        }
        .frame(width: 390, height: 390 * 16 / 9)
        .clipped()
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
    }
}
