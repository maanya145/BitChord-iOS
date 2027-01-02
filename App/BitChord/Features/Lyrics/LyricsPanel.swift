import BitChordCore
import Lyrics
import SwiftUI

/// The full lyrics, inside Now Playing (ports `LyricsPanel` and its translate / romanize discs
/// from ui/player/PlayerLyrics.kt and NowPlayingScreen.kt).
///
/// Apple Music's lyrics view: big tight type, the line being sung lit word by word, everything
/// else falling out of focus the further it is from it. Scrolling by hand clears the blur and
/// suspends the auto-follow so you can read ahead; a moment after you stop it goes back to the
/// song. Tapping a line seeks to it.
///
/// The lyrics come from the player's ``LyricsSession`` in the environment (one lookup shared with
/// the strip over the scrubber and the provider sheet); without one — the panel shown on its own —
/// it looks the playing track up itself. Translation state likewise comes from an injected
/// ``LyricsTranslationController`` when the player provides one, so the status line and the strip
/// agree with the panel; otherwise the panel keeps its own.
struct LyricsPanel: View {
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(AppSettings.self) private var settings
    @Environment(LyricsSession.self) private var injectedSession: LyricsSession?
    @Environment(LyricsTranslationController.self) private var injectedTranslation: LyricsTranslationController?
    @Environment(LyricsShareController.self) private var share: LyricsShareController?
    @Environment(\.lyricsPanelChrome) private var chrome
    @Environment(\.scenePhase) private var scenePhase

    @State private var ownSession: LyricsSession?
    @State private var ownTranslation = LyricsTranslationController()
    @State private var clock = LyricFrameClock()

    private var session: LyricsSession? { injectedSession ?? ownSession }
    private var translation: LyricsTranslationController { injectedTranslation ?? ownTranslation }
    private var exportableSubLines: [LyricLine]? { session?.allowsExport == true ? translation.subLines : nil }
    private var exportableLines: [LyricLine]? { session?.allowsExport == true ? session?.lines : nil }
    private var trackKey: String { player?.currentSong?.videoId ?? "" }
    private var offsetMs: Int { session?.offsetMs(global: settings.lyricsOffsetMs) ?? settings.lyricsOffsetMs }

    var body: some View {
        LyricsPanelContent(
            lines: session?.lines ?? [],
            subLines: exportableSubLines,
            allowsExport: session?.allowsExport == true,
            spicyCredit: session?.spicyCredit,
            looking: !(session?.isChecked ?? false),
            trackKey: trackKey,
            clock: clock,
            isPlaying: player?.isPlaying ?? false,
            translation: translation,
            onSeek: seek
        )
        .background {
            if let player {
                LyricClockFeed(player: player, clock: clock, offsetMs: offsetMs, trackKey: trackKey)
            }
        }
        .onAppear {
            if injectedSession == nil, ownSession == nil {
                ownSession = LyricsSession(repository: app?.lyrics ?? .shared)
            }
        }
        .task(id: ownLookupKey) { loadOwnLookup() }
        .onChange(of: translationKey, initial: true) {
            translation.configure(
                trackId: trackKey,
                lines: exportableLines,
                preferredLanguage: settings.translationLanguage,
                appLanguageTag: LanguageBundle.override ?? LyricsTranslationTarget.appLanguageTag
            )
        }
        .onChange(of: runnable, initial: true) { clock.isRunnable = runnable }
        // The panel's own lines, and the player's sleeve, for the card: the pick indexes into these
        // and the sheet draws them, so a new track or a re-fetched verse starts the pick over rather
        // than leaving stale indices behind.
        .onChange(of: shareKey, initial: true) {
            share?.configure(song: player?.currentSong, trackKey: trackKey, lines: exportableLines ?? [],
                             subLines: exportableSubLines,
                             artworkUrl: player?.currentSong?.thumbnailUrl)
        }
        // `onDisappear` stops the display link; coming back with nothing else changed (a cover
        // dismissed over the player) has to start it again rather than wait for the next report,
        // and catch up with the engine first.
        .onAppear {
            clock.isRunnable = runnable
            clock.resume()
        }
        .onChange(of: translation.notice) { _, notice in
            guard let notice else { return }
            player?.notice = QueueNotice(message: LyricsStatus.message(for: notice.kind), symbol: nil)
        }
        .onDisappear { clock.stop() }
    }

    /// Inactive is still on screen (under Control Center, or a window not in front): the words keep
    /// moving there, as the page behind is seen through the blur.
    private var runnable: Bool {
        chrome.active && scenePhase != .background
    }

    /// Everything the translation is keyed on (Android: `remember(trackId, translationLanguage,
    /// lyrics)`). The whole line list, not a summary of it: another provider's answer for the same
    /// song usually has the same line count and first line but different timings, and the
    /// translation and the strip must follow it.
    private var translationKey: TranslationKey {
        TranslationKey(track: trackKey, language: settings.translationLanguage, lines: exportableLines,
                       session: session.map(ObjectIdentifier.init))
    }

    private struct TranslationKey: Equatable {
        var track: String
        var language: String
        var lines: [LyricLine]?
        var session: ObjectIdentifier?
    }

    /// Everything the pick mode's lines and card are keyed on (Android's
    /// `LaunchedEffect(song.videoId, lines)` and the artwork the card carries).
    private struct ShareKey: Equatable {
        var song: Song?
        var lines: [LyricLine]
        var subLines: [LyricLine]?
        var artworkUrl: String?
    }

    private var shareKey: ShareKey {
        ShareKey(song: player?.currentSong, lines: exportableLines ?? [], subLines: exportableSubLines,
                 artworkUrl: player?.currentSong?.thumbnailUrl)
    }

    private var ownLookupKey: String {
        guard injectedSession == nil, ownSession != nil, let player, let song = player.currentSong else { return "" }
        return "\(song.videoId)|\(player.copyDuration ?? -1)|\(settings.syncedLyrics)|\(settings.lyricsSources.count)|"
            + "\(settings.lyricsSourceOrder)|\(settings.prioritizeSyllableSync)"
            + "|\(settings.lyricsSources.map(\.rawValue).sorted())|\(BetterLyricsConnection.shared.expiresAt?.timeIntervalSince1970 ?? 0)"
    }

    /// The panel on its own does the player's lookup (the same inputs MainViewModel uses).
    private func loadOwnLookup() {
        guard injectedSession == nil, let session = ownSession, let player else { return }
        guard let song = player.currentSong else { return session.reset() }
        if player.copyDuration == nil, session.videoId == song.videoId { session.refreshConnection() }
        guard let length = CurrentTrackLyrics.matchLength(player, matched: session.videoId) else { return }
        let durationMs = length > 0 ? Int(length * 1_000) : song.durationMillis
        session.load(
            LyricsTrack(videoId: song.videoId, title: song.title, artist: song.artist, album: song.albumName,
                        durationMs: durationMs, localFileURL: PlaybackSourceFactory.localFileURL(of: song)),
            preferences: LyricsPreferences(settings: settings)
        )
    }

    /// Tapping a line lands on it with the listener's offset applied.
    private func seek(to lineTimeMs: Int) {
        guard let player else { return }
        let target = LyricsOffset.seekTarget(lineTimeMs: lineTimeMs, offsetMs: offsetMs)
        Haptics.shared.play(.select)
        player.seek(to: Double(target) / 1_000)
        clock.report(positionMs: lineTimeMs, isPlaying: player.isPlaying)
    }
}

/// Feeds the player's position reports into a lyric clock (the panel's and the strip's). Its own
/// view so the 4×-a-second position tick re-renders this and nothing else. It also hands the
/// clock a direct line to the player, so the clock can re-sync the moment frames resume instead
/// of waiting for the next report to come through SwiftUI.
struct LyricClockFeed: View {
    let player: PlayerController
    let clock: LyricFrameClock
    let offsetMs: Int
    let trackKey: String

    var body: some View {
        let position = LyricsOffset.adjustedPosition(positionMs: Int(player.position * 1_000), offsetMs: offsetMs)
        let playing = player.isPlaying
        Color.clear
            .onChange(of: player.speed, initial: true) { syncRate() }
            .onChange(of: trackKey, initial: true) {
                connect()
                clock.reset(positionMs: position, isPlaying: playing)
            }
            .onChange(of: position) {
                syncRate()
                clock.report(positionMs: position, isPlaying: playing)
            }
            .onChange(of: playing) {
                syncRate()
                clock.report(positionMs: position, isPlaying: playing)
            }
            .onChange(of: player.karaoke?.delayMs ?? 0) { clock.reset(positionMs: position, isPlaying: playing) }
            .onChange(of: offsetMs) {
                connect()
                clock.reset(positionMs: position, isPlaying: playing)
            }
            .onAppear { connect() }
            .accessibilityHidden(true)
    }

    private func connect() {
        let offset = offsetMs
        clock.source = { [weak player] in
            guard let player else { return (0, false) }
            return (LyricsOffset.adjustedPosition(positionMs: Int(player.position * 1_000), offsetMs: offset), player.isPlaying)
        }
        clock.live = { [weak player] in
            guard let player else { return 0 }
            return LyricsOffset.adjustedPosition(positionMs: max(0, Int(player.engine.livePosition * 1_000) - (player.karaoke?.delayMs ?? 0)), offsetMs: offset)
        }
    }

    /// The rate the audio really plays at, beat-matching stretch and silence skipping included;
    /// the speed setting while the player is paused and its rate reads 0.
    private func syncRate() {
        let live = player.engine.liveRate
        clock.rate = Double(live > 0 ? live : player.speed)
    }
}

/// The panel proper, fed with plain values so it can be hosted without a player (tests, previews,
/// the debug screens).
struct LyricsPanelContent: View {
    let lines: [LyricLine]
    /// Romanized or translated copies of `lines`, index for index, drawn small under each line.
    let subLines: [LyricLine]?
    var allowsExport = true
    var spicyCredit: SpicyLyricsCredit? = nil
    /// Whether the lookup for this track is still out.
    let looking: Bool
    let trackKey: String
    let clock: LyricFrameClock
    let isPlaying: Bool
    let translation: LyricsTranslationController
    let onSeek: (Int) -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(\.lyricsPanelChrome) private var chrome
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(LyricsShareController.self) private var share: LyricsShareController?
    @Environment(PlayerController.self) private var player: PlayerController?
    @State private var model = LyricsPanelModel()

    var body: some View {
        let picking = share?.picking ?? false
        ZStack(alignment: .bottom) {
            if lines.isEmpty {
                emptyState
            } else {
                LyricsList(
                    model: model,
                    subLines: subLines,
                    spicyCredit: spicyCredit,
                    trackKey: trackKey,
                    clock: clock,
                    playing: isPlaying && chrome.active,
                    blurEnabled: settings.lyricsBlur && !settings.reduceDynamicBlur,
                    glowing: !reduceMotion && !settings.reduceDynamicBlur && settings.lyricsBlur,
                    rises: !systemReduceMotion,
                    reduceMotion: reduceMotion,
                    systemReduceMotion: systemReduceMotion,
                    particleTrigger: reduceMotion ? 0 : translation.transition,
                    picking: picking,
                    picks: share?.picks ?? [],
                    canPick: share != nil && allowsExport,
                    onPick: { refused(share?.pick($0) ?? false) },
                    onToggle: { refused(share?.toggle($0) ?? false) },
                    onSeek: onSeek
                )
            }
            LyricsTranslationDiscs(translation: translation, hasLyrics: !lines.isEmpty,
                                   shown: chrome.active && chrome.controlsOpen && !picking,
                                   translationAllowed: allowsExport)
                .padding(.bottom, 4)
            if settings.karaokeFeature, let session = player?.karaoke, chrome.active, !picking {
                KaraokeLevels(session: session)
                    .id(ObjectIdentifier(session))
                    .opacity(chrome.controlsOpen ? 1 : 0)
                    .allowsHitTesting(chrome.controlsOpen)
                    .accessibilityHidden(!chrome.controlsOpen)
                    .padding(.bottom, 52)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            // The bar arrives and leaves without a transition of its own: it is an instruction over
            // the words, and one that has to be legible the instant it is on.
            if let share, share.picking {
                LyricsPickBar(shareEnabled: share.canShare,
                              onCancel: { share.cancel() },
                              onShare: { share.share() })
            }
        }
        .onChange(of: lines, initial: true) {
            model.setLines(lines)
            model.update(positionMs: clock.positionMs)
        }
        .onAppear {
            let panel = model
            clock.onTick = { [weak panel] position in panel?.update(positionMs: position) }
            model.update(positionMs: clock.positionMs)
        }
        // A container: without this the identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics.panel")
    }

    /// Either setting turns off the glow, the particles and the sub-lyric reveal. Only iOS's own
    /// Reduce Motion changes how the page moves: Android's "Reduce animation" leaves the scroll,
    /// fades, blur and scale running, and iOS's setting swaps the travel for a short ease.
    private var reduceMotion: Bool { settings.reduceAnimation || systemReduceMotion }

    /// A line that will not fit on the card says so for itself, the way every other refusal in this
    /// player is worded (Android's `showMessage`). The bar is not the place to say it: it is two
    /// buttons over somebody's words, and a line that stays dim is the answer.
    private func refused(_ refused: Bool) {
        guard refused else { return }
        player?.notice = QueueNotice(message: L10n.lyricsSharePickLimit, symbol: nil)
    }

    @ViewBuilder
    private var emptyState: some View {
        Group {
            // "None" is a finding, and only worth reporting once the lookup has come back with it.
            if looking {
                LyricsSkeleton()
                    .accessibilityHidden(true)
            } else {
                Text(L10n.noLyricsForTrack)
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("lyrics.empty")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture { if !chrome.controlsOpen { chrome.onRevealControls() } }
    }
}

// MARK: - The list

/// The scrolling stack of lines, its auto-follow, and the hand-scroll hand-over.
private struct LyricsList: View {
    let model: LyricsPanelModel
    let subLines: [LyricLine]?
    let spicyCredit: SpicyLyricsCredit?
    let trackKey: String
    let clock: LyricFrameClock
    let playing: Bool
    let blurEnabled: Bool
    let glowing: Bool
    let rises: Bool
    let reduceMotion: Bool
    let systemReduceMotion: Bool
    let particleTrigger: Int
    /// A pick is open: the page holds still, the lower-half tap stands down, and the rows light up
    /// rather than seek.
    let picking: Bool
    /// Which lines are chosen, as indices into the list.
    let picks: Set<Int>
    /// Whether this panel can turn picked lines into a card at all.
    let canPick: Bool
    let onPick: (Int) -> Void
    let onToggle: (Int) -> Void
    let onSeek: (Int) -> Void

    @Environment(\.lyricsPanelChrome) private var chrome
    /// The list's own height, not the panel's: the panel's changes on every frame of the controls'
    /// slide, and the margins made from it moved the page under the finger.
    @State private var viewportHeight: CGFloat = 0
    /// Keyed to the track, not the lines: toggling a translation replaces every line while the
    /// reader's place in the song is unchanged, and must not snap the page back to the top.
    @State private var placedTrack: String?
    @State private var visibleRows: Set<Int> = []
    /// The page's last move, and whether it is still under way.
    @State private var followScroll = FollowScroll()
    /// When a line that landed mid-move gets its follow: the latest the move can take, brought
    /// forward as the move ends. A `.task(id:)` waits on it, so the wait dies with the panel and a
    /// cancelled wait skips the follow.
    @State private var catchUpAt: Date?
    /// The instrumental row standing open: the one the page is on. It opens and closes inside the
    /// page's own move, so the rows around it travel with the page.
    @State private var openGap: Int?
    @State private var scrollTravel: CGFloat = 0
    @State private var lastDragY: CGFloat?
    /// Rows skip rendering again when nothing they show has changed, so their closures can be a
    /// render old: they act through this, which always holds the panel's current actions.
    @State private var actions = LyricRowActions()

    private func contributor(_ role: String, _ person: SpicyLyricsCredit.Contributor) -> some View {
        HStack {
            Text(role)
            Link(destination: person.url) { Text(verbatim: person.username).underline() }
        }
    }

    var body: some View {
        let _ = { actions.model = model; actions.onSeek = onSeek; actions.pick = onPick; actions.toggle = onToggle }()
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.lines.enumerated()), id: \.offset) { index, line in
                        row(index: index, line: line)
                            .id(index)
                            .onAppear { visibleRows.insert(index) }
                            .onDisappear { visibleRows.remove(index) }
                    }
                    if let spicyCredit {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: "Spicy Lyrics · BetterLyrics").font(.subheadline.bold())
                            contributor(L10n.spicyLyricsUploaded, spicyCredit.uploader)
                            if let maker = spicyCredit.maker {
                                contributor(L10n.spicyLyricsMade, maker)
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.8))
                        .tint(.white)
                        .padding(.horizontal, LyricsPanelMetrics.glowRoom)
                        .padding(.vertical, 20)
                    }
                }
                .padding(.horizontal, max(chrome.bleed - LyricsPanelMetrics.glowRoom, 0))
                // Room to scroll the last line up to the top of the page.
                .padding(.bottom, viewportHeight * 0.8)
                .animation(reduceMotion ? nil : LyricMotion.easing(milliseconds: 460), value: subLines == nil)
            }
            .scrollBounceBehavior(.basedOnSize)
            // The followed line rests at this margin, whatever its height: see followAnchor.
            .contentMargins(.top, model.isSynced ? followTop : LyricsPanelMetrics.plainTop, for: .scrollContent)
            // One height while the controls slide: resized on each of their frames, the list stopped
            // following the finger for the whole 0.37 s and took up again as they landed.
            // It runs on under them, and the mask below moves the edge you see.
            .frame(height: chrome.listHeight, alignment: .top)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { viewportHeight = $0 }
            // minHeight 0: without it this frame takes the list's height, not the panel's, and the
            // column overflows with the controls pushed off the screen.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            // Masked before bleeding out: a mask applied after the negative padding is sized to the
            // panel's own column, which shaved the bloom and every start-aligned line's first
            // letters, and knocked the platform-drawn lines off their frames.
            .mask(fadingEdges)
            .padding(.horizontal, -chrome.bleed)
            .modifier(ScrollInteractionTracking(model: model, onTravel: travel))
            .background(alignment: .topLeading) { FollowMoveMarker(scroll: followScroll) }
            .simultaneousGesture(SpatialTapGesture(coordinateSpace: .local).onEnded { value in
                // With the controls away, a tap in the lower half of the page that lands on no line
                // brings them back; a tap on a synced line jumps to it instead. A pick has the whole
                // panel to itself: the transport must not surface under somebody choosing lines.
                guard !chrome.controlsOpen, !picking, !model.isScrolling, value.location.y >= viewportHeight / 2 else { return }
                actions.reveal(chrome.onRevealControls)
            })
            .onChange(of: followKey, initial: true) { follow(proxy) }
            .onChange(of: model.isScrolling) { _, scrolling in chrome.onScrollingChange(scrolling) }
            .task(id: catchUpAt) {
                guard let wake = catchUpAt else { return }
                do { try await Task.sleep(for: .seconds(max(wake.timeIntervalSinceNow, 0))) } catch { return }
                catchUpAt = nil
                follow(proxy, catchingUp: true)
            }
            .task(id: BrowseTimer(browsing: model.browsing, activeOnScreen: activeOnScreen, scrolling: model.isScrolling, playing: playing)) {
                // Paused, there's no song to follow back to: a hand scroll stays where it was left.
                guard playing, model.browsing, activeOnScreen, !model.isScrolling else { return }
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled { model.browsing = false }
            }
            .task(id: BrowseTimer(browsing: model.browsing, activeOnScreen: false, scrolling: model.isScrolling, playing: playing)) {
                guard playing, model.browsing, !model.isScrolling else { return }
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { model.browsing = false }
            }
        }
    }

    private struct BrowseTimer: Hashable {
        var browsing: Bool
        var activeOnScreen: Bool
        var scrolling: Bool
        var playing: Bool
    }

    private struct FollowKey: Equatable {
        var focus: Int
        var browsing: Bool
        var picking: Bool
        var controlsOpen: Bool
        var active: Bool
        var track: String
        var height: CGFloat
    }

    private var followKey: FollowKey {
        FollowKey(focus: model.focusLine, browsing: model.browsing, picking: picking, controlsOpen: chrome.controlsOpen,
                  active: chrome.active, track: trackKey, height: viewportHeight > 0 ? 1 : 0)
    }

    private var followTop: CGFloat { LyricsPanelMetrics.followTop(viewport: viewportHeight) }

    private var activeOnScreen: Bool { visibleRows.contains(model.focusLine) }

    /// Keeps the line being sung at its resting place, a quarter of the way down the page, arriving on the run-up's own duration
    /// and curve so the move ends as the words start.
    private func follow(_ proxy: ScrollViewProxy, catchingUp: Bool = false) {
        let focus = model.focusLine
        let gap = model.lines.indices.contains(focus) && model.lines[focus].isGap ? focus : nil
        guard chrome.active, model.isSynced, !model.browsing, !picking, model.lines.indices.contains(focus), viewportHeight > 0 else {
            // No move to ride on: the break still opens and closes, on its own.
            if gap != openGap { withAnimation(LyricMotion.settle) { openGap = gap } }
            return
        }
        // An animated scrollTo issued while the last one is still running is lost: the page
        // finishes the old move and the sung line rests a row low. Android retargets
        // the running scroll; here a line that lands mid-move follows once that move is over. Only
        // a move on this track counts: a new track's first placement has no running move to wait for.
        let now = Date()
        if let left = followScroll.remaining(track: trackKey, now: now) {
            if catchUpAt == nil { catchUpAt = now.addingTimeInterval(left + FollowScroll.frame) }
            return
        }
        // Moving now: a wait still under way is for a line this move already covers.
        if catchUpAt != nil { catchUpAt = nil }
        // Sets off the run-up ahead of the line and rests on it a moment before it is sung.
        let move = min(LyricFocus.scrollLeadMs(model.lines, positionMs: clock.positionMs), LyricFocus.moveMs)
        let lead = catchingUp
            ? LyricMotion.catchUpMs(lineStartMs: model.lines[focus].timeMs, positionMs: clock.positionMs, runUpMs: move, rate: clock.rate)
            : LyricMotion.durationMs(songMs: move, rate: clock.rate)
        let motion = LyricMotion.follow(
            placed: placedTrack == trackKey,
            systemReduceMotion: systemReduceMotion,
            rowOnScreen: visibleRows.contains(focus),
            leadMs: lead
        )
        placedTrack = trackKey
        let duration = Double(motion.durationMs) / 1_000
        guard let animation = motion.animation else {
            followScroll.began(track: trackKey, now: now, duration: duration)
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                openGap = gap
                proxy.scrollTo(focus, anchor: LyricsPanelMetrics.followAnchor)
            }
            return
        }
        // The break's row opens or closes in the same transaction as the scroll. Changed
        // on its own clock, the rows around it jumped as it did, a move still running was cut short,
        // and the line after it, already at the top, was pulled up past it: a ScrollView keeps its
        // offset when a row above shrinks, where Android's list keeps the top line in place.
        withAnimation(animation) {
            openGap = gap
            proxy.scrollTo(focus, anchor: LyricsPanelMetrics.followAnchor)
        }
        // The move starts with the next frame drawn, not now: timed from here, a late frame had the
        // waiting line follow while the page was still moving, and that follow was lost. The marker
        // starts in the same frame, on the same curve, so its end is the move's.
        let number = followScroll.began(track: trackKey, now: now, duration: duration, grace: FollowScroll.grace)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            followScroll.marker.toggle()
        } completion: {
            let ended = Date()
            guard followScroll.ended(number, now: ended), catchUpAt != nil else { return }
            let left = followScroll.remaining(track: trackKey, now: ended) ?? 0
            catchUpAt = ended.addingTimeInterval(left + FollowScroll.frame)
        }
    }

    /// Reading on hides the player; coming back up brings it out again. Direction comes from the
    /// finger's own travel, and a change of mind starts the count over.
    private func travel(_ delta: CGFloat) {
        guard delta != 0 else { return }
        if scrollTravel != 0, (scrollTravel > 0) != (delta > 0) { scrollTravel = 0 }
        scrollTravel += delta
        if scrollTravel >= LyricsPanelMetrics.controlsScrollSlop {
            scrollTravel = 0
            chrome.onHideControls()
        } else if scrollTravel <= -LyricsPanelMetrics.controlsScrollSlop {
            scrollTravel = 0
            // A pick owns the panel: the transport must not surface under somebody choosing lines
            // (Android's `onReveal = { if (!picking) onRevealControls() }`).
            if !picking { chrome.onRevealControls() }
        }
    }

    private var fadingEdges: some View {
        VStack(spacing: 0) {
            // Slow to start: with an even fade, the feet of a line that has scrolled away still
            // stood in a row under the edge.
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(0.12), location: 0.4),
                .init(color: .black.opacity(0.55), location: 0.7),
                .init(color: .black, location: 1),
            ], startPoint: .top, endPoint: .bottom)
                .frame(height: LyricsPanelMetrics.edgeFade)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: LyricsPanelMetrics.edgeFade)
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func row(index: Int, line: LyricLine) -> some View {
        let synced = model.isSynced
        if !synced && GeniusProvider.isSectionHeader(line.text) {
            LyricSectionHeader(text: line.text, first: index == 0)
        } else if !synced && line.isGap {
            Color.clear.frame(height: 14)
        } else {
            let offset = model.offset(of: index)
            let distance = model.distance(of: index)
            let active = model.isActive(index)
            let alpha = LyricRowStyle.alpha(synced: synced, active: active, browsing: model.browsing, distance: distance)
            let blur = LyricRowStyle.blur(synced: synced, active: active, browsing: model.browsing, distance: distance, blurEnabled: blurEnabled)
            if line.isGap {
                LyricGapRow(
                    line: line,
                    until: model.lines.indices.contains(index + 1) ? model.lines[index + 1].timeMs : line.endMs,
                    open: openGap == index,
                    active: active,
                    playing: playing,
                    alpha: alpha,
                    blur: blur,
                    clock: clock,
                    systemReduceMotion: systemReduceMotion,
                    picking: picking,
                    canSeek: synced,
                    onTap: { seek(line) }
                )
            } else {
                let focus = model.focusLine
                LyricRow(
                    line: model.shown(index),
                    sub: subLines.flatMap { $0.indices.contains(index) ? $0[index] : nil },
                    active: active,
                    started: model.hasStarted(index),
                    sung: offset < 0,
                    synced: synced,
                    alignEnd: model.isDuet && line.alignment == .end,
                    duet: model.isDuet,
                    browsing: model.browsing,
                    alpha: alpha,
                    blur: blur,
                    glowing: glowing,
                    rises: rises,
                    reduceMotion: reduceMotion,
                    systemReduceMotion: systemReduceMotion,
                    clock: clock,
                    // Only the rows in front of the reader get the particle pass.
                    particleTrigger: (synced ? abs(index - focus) <= 1 : index < 4) ? particleTrigger : 0,
                    picking: picking,
                    picked: picks.contains(index),
                    canPick: canPick,
                    onTap: { [actions] in actions.seek(line) },
                    onPick: { [actions] in actions.pick(index) },
                    onToggle: { [actions] in actions.toggle(index) }
                )
                // Every visible row rendering again whenever the panel does cost the page a frame
                // as each line change began.
                .equatable()
            }
        }
    }

    private func seek(_ line: LyricLine) { actions.seek(line) }
}

/// Follows the reader's own scrolling: a drag starts a browse, and the finger's travel decides
/// whether the player's controls go away or come back. Only direct input counts — the panel
/// scrolls itself every time a line lands, and that is not somebody reading on.
private struct ScrollInteractionTracking: ViewModifier {
    let model: LyricsPanelModel
    let onTravel: (CGFloat) -> Void

    @State private var interacting = false
    @State private var lastOffset: CGFloat?
    @State private var lastDrag: CGFloat?
    @GestureState private var dragging = false

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollPhaseChange { _, phase in
                    interacting = phase == .interacting
                    if phase == .interacting, !model.browsing { model.browsing = true }
                    let scrolling = phase == .interacting || phase == .decelerating
                    if scrolling != model.isScrolling { model.isScrolling = scrolling }
                    if phase != .interacting { lastOffset = nil }
                }
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, offset in
                    guard interacting else { return }
                    if let lastOffset { onTravel(offset - lastOffset) }
                    lastOffset = offset
                }
        } else {
            // iOS 17 has no scroll phases; a simultaneous drag sees the same finger.
            content.simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { value in
                        if !model.browsing { model.browsing = true }
                        if !model.isScrolling { model.isScrolling = true }
                        if let lastDrag { onTravel(-(value.translation.height - lastDrag)) }
                        lastDrag = value.translation.height
                    }
                    .onEnded { _ in
                        lastDrag = nil
                        model.isScrolling = false
                    }
            )
            .onChange(of: dragging) { _, now in
                if !now {
                    lastDrag = nil
                    model.isScrolling = false
                }
            }
        }
    }
}

/// The page's last move: whether it is still under way, and which track's lines it was moving over.
/// Only `marker` is observed, so a move does not render the list again.
@Observable
final class FollowScroll {
    /// A frame past a move's end, before the page is sent off again.
    static let frame: TimeInterval = 0.02
    /// How long past its duration a move may take to report its end. After that it is taken to be
    /// over, so a report that never comes can't hold the page still.
    static let grace: TimeInterval = 1

    /// Flipped inside each move's animation: see ``FollowMoveMarker``.
    var marker = false
    @ObservationIgnored private var move = 0
    @ObservationIgnored private var endsAt: Date?
    @ObservationIgnored private var busyUntil: Date?
    @ObservationIgnored private var busyTrack: String?

    /// The longest the page's move can still take, or nil when it is free to take another. A move
    /// over another track's lines says nothing about this one's.
    func remaining(track: String, now: Date) -> TimeInterval? {
        guard busyTrack == track, let busy = busyUntil, now < busy else { return nil }
        return busy.timeIntervalSince(now)
    }

    /// Notes a move setting off, and returns its number for ``ended(_:now:)``.
    @discardableResult
    func began(track: String, now: Date, duration: TimeInterval, grace: TimeInterval = 0) -> Int {
        move += 1
        busyTrack = track
        endsAt = now.addingTimeInterval(duration)
        busyUntil = now.addingTimeInterval(duration + grace)
        return move
    }

    /// A move's animation reports its end. Reported before its time is up, the move still gets that
    /// time. False for a move that another has taken over from.
    func ended(_ number: Int, now: Date) -> Bool {
        guard number == move, let endsAt else { return false }
        busyUntil = max(endsAt, now)
        return true
    }
}

/// Animates along with each of the page's moves, unseen, so the move has an end to report:
/// `scrollTo` has none of its own. A view of its own, so only this renders as it flips.
private struct FollowMoveMarker: View {
    let scroll: FollowScroll

    var body: some View {
        Color.black
            .opacity(0.001)
            .frame(width: 1, height: 1)
            .offset(x: scroll.marker ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Rows

/// Dips under a finger the way a button does, and scales about the side the lead's words sit at, so
/// the edge they are read from stays put as the line lights and dims.
private struct LyricRowButtonStyle: ButtonStyle {
    let active: Bool
    /// The lead's words sit at the row's trailing side: the right in a left-to-right layout, the
    /// left in a right-to-left one.
    let trailing: Bool
    let systemReduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // A scale's anchor follows the layout direction: in a right-to-left layout 0 is the right edge.
            .scaleEffect(LyricRowStyle.scale(pressed: configuration.isPressed, active: active), anchor: UnitPoint(x: trailing ? 1 : 0, y: 0.5))
            .animation(LyricMotion.easing(milliseconds: configuration.isPressed ? 120 : 400, reduceMotion: systemReduceMotion), value: configuration.isPressed)
            .animation(LyricMotion.handover(reduceMotion: systemReduceMotion), value: active)
    }
}

/// The long press that starts a pick, or folds the line under the finger into one. Off where the
/// platform has no card to put the lines on, so a press that did nothing is never the only sign.
private struct LyricPickGesture: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content.highPriorityGesture(
            LongPressGesture(minimumDuration: 0.5).onEnded { _ in action() },
            including: enabled ? .all : .none
        )
    }
}

/// One line of the song: the lead, its translation or romanization, and the answering vocal
/// under it. They are one row — they scale and dim together, and tapping any of them seeks.
private struct LyricRow: View {
    let line: LyricLine
    let sub: LyricLine?
    let active: Bool
    /// The line has started being sung; it can be active ahead of that, with the page on it.
    let started: Bool
    let sung: Bool
    let synced: Bool
    let alignEnd: Bool
    let duet: Bool
    let browsing: Bool
    let alpha: Double
    let blur: CGFloat
    let glowing: Bool
    let rises: Bool
    /// Either Reduce setting: the sub-lyric reveal is switched off.
    let reduceMotion: Bool
    /// iOS's own: movement gives way to a short ease.
    let systemReduceMotion: Bool
    let clock: LyricFrameClock
    let particleTrigger: Int
    /// A pick is open: a tap chooses the line rather than seeking to it.
    let picking: Bool
    /// This line is one of the chosen ones, and says so on its own row.
    let picked: Bool
    /// Whether a long press can start a pick here at all.
    let canPick: Bool
    let onTap: () -> Void
    let onPick: () -> Void
    let onToggle: () -> Void

    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let room = LyricsPanelMetrics.glowRoom
        let lead = synced ? LyricTypeface.synced : LyricTypeface.plain
        Button {
            if picking { onToggle() } else { onTap() }
        } label: {
            VStack(alignment: alignEnd ? .trailing : .leading, spacing: 0) {
                voice(line, typeface: lead, side: side(.ownDirection), room: room,
                      glow: active && started && glowing && !browsing ? LyricRowStyle.glowAlpha : 0, rises: rises)
                if let sub, sub.text.lyricDiffers(from: line.text) {
                    voice(sub, typeface: .sub, side: side(.beneath(line.text)), room: 0, glow: 0, particles: particleTrigger)
                        .padding(.horizontal, room)
                        .padding(.bottom, room)
                        .offset(y: -LyricsPanelMetrics.subTuck)
                        .opacity(LyricRowStyle.subAlpha)
                        .transition(subTransition)
                }
                if let backing = line.background {
                    voice(backing.withoutBracketPunctuation(), typeface: .backing, side: side(.ownDirection), room: 0, glow: 0)
                        .padding(.horizontal, room)
                        .padding(.bottom, room)
                        .opacity(LyricRowStyle.backingAlpha)
                    if let subBacking = sub?.background, subBacking.text.lyricDiffers(from: backing.text) {
                        voice(subBacking.withoutBracketPunctuation(), typeface: .subBacking,
                              side: side(.beneath(backing.withoutBracketPunctuation().text)), room: 0, glow: 0)
                            .padding(.horizontal, room)
                            .padding(.bottom, room)
                            .offset(y: -LyricsPanelMetrics.subTuck)
                            .opacity(LyricRowStyle.backingAlpha * LyricRowStyle.subAlpha)
                            .transition(subTransition)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: alignEnd ? .trailing : .leading)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(LyricRowButtonStyle(active: active, trailing: side(.ownDirection).isRight(line.text, rightToLeftLayout: layoutDirection == .rightToLeft) != (layoutDirection == .rightToLeft),
                                         systemReduceMotion: systemReduceMotion))
        // The chosen lines are marked on the row itself rather than with a mark beside it: a lane
        // down the side would have to be reserved for every line whether or not anybody was picking,
        // and this panel is words from edge to edge. Everything else dims a little instead, so what
        // is picked is read against what isn't.
        .background(rowFill, in: RoundedRectangle(cornerRadius: 10))
        // Long-press is the way in: a list of words gives no sign that pressing one does anything
        // beyond seeking. Where a card cannot be made there is nothing to pick, and a long press that
        // did nothing would be the only sign of it — so the gesture is off there.
        .disabled(!synced && !picking)
        // Outside `.disabled`: plain (untimed) lyrics have no seek, but their lines are still picked.
        .modifier(LyricPickGesture(enabled: canPick, action: onPick))
        // The lane the other voice sings in, kept clear.
        .padding(.leading, duet && alignEnd ? LyricsPanelMetrics.duetLane : 0)
        .padding(.trailing, duet && !alignEnd ? LyricsPanelMetrics.duetLane : 0)
        .opacity(alpha)
        .blur(radius: blur)
        .animation(LyricMotion.handover(reduceMotion: systemReduceMotion), value: alpha)
        .animation(LyricMotion.handover(reduceMotion: systemReduceMotion), value: blur)
        .compositingGroup()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("lyrics.line")
        .accessibilityAddTraits(synced ? .isButton : .isStaticText)
        .accessibilityAddTraits(active ? .isSelected : [])
        // A chosen line is announced as chosen. The trait is taken by the line being sung, so the
        // pick says it in the value instead of sharing a word with playback.
        .accessibilityValue(picked ? L10n.selected : "")
    }

    private var rowFill: Color {
        if picked { return .white.opacity(0.16) }
        if picking { return .white.opacity(0.05) }
        return .clear
    }

    private var subTransition: AnyTransition {
        reduceMotion ? .identity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: -12)),
            removal: .opacity.animation(.easeOut(duration: 0.26))
        )
    }

    /// A duet keeps every voice in its singer's lane; otherwise each sits by the way its words run.
    private func side(_ unlocked: LyricSide) -> LyricSide {
        duet ? .lane(end: alignEnd) : unlocked
    }

    private var accessibilityText: String {
        [line.text, sub.map(\.text), line.background?.withoutBracketPunctuation().text]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// Word-synced voices sweep; the rest light whole the moment they start, and hold back until
    /// then so a line-synced source agrees with a word-synced one about what "not yet" looks like.
    /// Only the lead's words lift: on the small lines under it (the answering voice, a translation)
    /// the movement competes with the line being read and makes the row look busy.
    private func voice(_ voice: LyricLine, typeface: LyricTypeface, side: LyricSide, room: CGFloat, glow: CGFloat, rises: Bool = false,
                       particles: Int = 0) -> some View {
        let sweeps = voice.isWordSynced
        let dim = sweeps
            ? LyricRowStyle.tailAlpha(sung: sung)
            : LyricRowStyle.litAlpha(synced: synced, sung: sung, active: active && started)
        return ScaledLyricVoice(
            line: voice,
            style: LyricVoiceStyle(typeface: typeface, side: side, room: room, sweeps: sweeps, rises: rises, feather: active),
            dimAlpha: dim,
            glowAlpha: glow,
            clock: clock,
            particleTrigger: particles
        )
    }
}

/// ``LyricVoice`` at the reader's Dynamic Type size.
private struct ScaledLyricVoice: View {
    let line: LyricLine
    let style: LyricVoiceStyle
    let dimAlpha: Double
    let glowAlpha: CGFloat
    let clock: LyricFrameClock
    let particleTrigger: Int

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        var scaled = style
        scaled.typeface = style.typeface.scaled(for: UIContentSizeCategory(dynamicTypeSize))
        return LyricVoice(line: line, style: scaled, dimAlpha: dimAlpha, glowAlpha: glowAlpha, clock: clock,
                          particleTrigger: particleTrigger)
    }
}

/// A break between verses, counted out rather than marked: three dots lighting in turn across the
/// interlude. The row opens as the page moves onto it and closes as the page moves off it, so the
/// list carries no hole through the verses either side.
///
/// Android opens it on its own stamp and closes it on the next line's, each after the page has
/// moved. Here it rides the page's move instead, a run-up earlier (see `LyricsList.follow`).
private struct LyricGapRow: View {
    let line: LyricLine
    let until: Int
    /// Whether the row stands open; animated by the transaction that changes it.
    let open: Bool
    let active: Bool
    let playing: Bool
    let alpha: Double
    let blur: CGFloat
    let clock: LyricFrameClock
    let systemReduceMotion: Bool
    /// A pick is open: a stray tap in the silence must not jump the song.
    let picking: Bool
    /// Whether the source stamps its lines at all. A gap is nothing to pick, so it only ever seeks.
    let canSeek: Bool
    let onTap: () -> Void

    var body: some View {
        let swell: CGFloat = open ? 1 : 0
        let metrics = LyricsPanelMetrics.self
        Button(action: onTap) {
            TimelineView(.animation(paused: !active || !playing)) { _ in
                let span = max(until - line.timeMs, 1)
                let through = min(max(Double(clock.positionMs - line.timeMs) / Double(span), 0), 1)
                HStack(spacing: metrics.gapDotGap) {
                    ForEach(0..<3, id: \.self) { dot in
                        let lit = min(max(through * 3 - Double(dot), 0), 1)
                        Circle()
                            .fill(.white.opacity(metrics.gapDotRest + (1 - metrics.gapDotRest) * lit))
                            .frame(width: metrics.gapDotSize, height: metrics.gapDotSize)
                    }
                }
            }
            .padding(metrics.glowRoom)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(!canSeek || picking)
        // Only the brightness rides the row's own clock. The size and fade of opening are
        // `openGap`'s transaction's: a second curve on them fought it when `open` and `active`
        // flipped together (first placement, a seek).
        .animation(LyricMotion.easing(milliseconds: active ? 400 : 350, reduceMotion: systemReduceMotion)) { row in
            row.opacity(alpha).blur(radius: blur)
        }
        .scaleEffect(metrics.gapRestScale + (1 - metrics.gapRestScale) * swell, anchor: .leading)
        .opacity(swell)
        .frame(height: (metrics.gapRowHeight + metrics.gapRowSpacing) * swell, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .accessibilityLabel(L10n.instrumental)
        // Open, not active: the row is laid out a run-up before the break starts.
        .accessibilityHidden(!open)
    }
}

/// A "[Chorus]"-style heading in plain (Genius) lyrics, drawn as a small chip.
private struct LyricSectionHeader: View {
    let text: String
    let first: Bool

    var body: some View {
        let title = text.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).trimmingCharacters(in: .whitespaces)
        Text(title.uppercased())
            .font(.system(size: 11.5, weight: .bold))
            .tracking(1.3)
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
            .padding(.horizontal, LyricsPanelMetrics.glowRoom)
            .padding(.top, first ? 6 : 24)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Stands in for the lyrics while the lookup is out: the shape of the page they will fill, a
/// band of light crossing the whole column.
private struct LyricsSkeleton: View {
    /// One entry per line of the song, one fraction per row it wraps to.
    private static let blocks: [[CGFloat]] = [
        [0.97, 0.54],
        [0.92, 0.99, 0.41],
        [0.68],
        [0.95, 0.73],
        [0.89, 0.96, 0.37],
    ]
    private static let period: TimeInterval = 1.4

    var body: some View {
        GeometryReader { geometry in
            let column = geometry.size.width
            TimelineView(.animation) { timeline in
                let sweep = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period
                VStack(alignment: .leading, spacing: 35) {
                    ForEach(Self.blocks.indices, id: \.self) { block in
                        VStack(alignment: .leading, spacing: 15) {
                            ForEach(Self.blocks[block].indices, id: \.self) { row in
                                bar(width: column * Self.blocks[block][row], column: column, sweep: sweep)
                            }
                        }
                    }
                }
            }
            // Where the first word of lyrics that follow the song will sit, so the words land on the bars.
            .padding(.top, LyricsPanelMetrics.followTop(viewport: geometry.size.height) + LyricsPanelMetrics.glowRoom)
        }
        // The page has more bars than a short panel has room for. They stay inside the panel,
        // fading out above the translation discs at its foot, rather than running on behind the
        // discs and over the scrubber, the transport and the volume row below it.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: LyricsPanelMetrics.edgeFade)
                Color.clear.frame(height: LyricsPanelMetrics.discRow)
            }
        }
    }

    /// Every bar sweeps against the column's width rather than its own, so one band crosses the page.
    private func bar(width: CGFloat, column: CGFloat, sweep: Double) -> some View {
        let band = column * 0.45
        let startX = -band + CGFloat(sweep) * (column + band * 2)
        return RoundedRectangle(cornerRadius: 4)
            .fill(.white.opacity(0.10))
            .overlay(alignment: .leading) {
                LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0.26), .white.opacity(0.10)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .offset(x: startX)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .frame(width: width, height: 26)
    }
}

// MARK: - Translate and romanize

/// Translation controls and the karaoke mixer,
/// floated over the lyrics rather than laid out under them so they cost the page no line. They
/// ride on the player's controls: away when the controls are.
private struct LyricsTranslationDiscs: View {
    @Environment(AppModel.self) private var app: AppModel?
    let translation: LyricsTranslationController
    let hasLyrics: Bool
    let shown: Bool
    let translationAllowed: Bool

    private var karaokeApp: AppModel? {
        guard let app, app.settings.karaokeFeature, !app.player.karaokeSafety.tooSlow else { return nil }
        return app
    }

    var body: some View {
        HStack {
            if translationAllowed {
                LyricsTranslationDisc(
                    kind: .romanize,
                    state: translation.romanizationState,
                    showing: translation.showingRomanization,
                    enabled: shown && hasLyrics
                ) { toggle(translation.romanizationState) { translation.toggleRomanization() } }
                if karaokeApp == nil { Spacer() }
                LyricsTranslationDisc(
                    kind: .translate,
                    state: translation.translationState,
                    showing: translation.showingTranslation,
                    enabled: shown && hasLyrics
                ) { toggle(translation.translationState) { translation.toggleTranslation() } }
            }
            if let app = karaokeApp {
                Spacer()
                KaraokeControl(app: app)
            }
        }
        .opacity(shown ? 1 : 0)
        .animation(.easeOut(duration: shown ? 0.22 : 0.16), value: shown)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
        .onChange(of: readyCount) { old, new in
            if new > old { Haptics.shared.play(.toggleOn) }
        }
    }

    /// How many versions have come back, so arriving at one plays the "on" haptic.
    private var readyCount: Int {
        [translation.translationState, translation.romanizationState].filter {
            if case .ready = $0 { return true }
            return false
        }.count
    }

    private func toggle(_ state: LyricsTranslationController.State, _ action: () -> Void) {
        if case .ready = state { Haptics.shared.play(.select) } else if state != .loading { Haptics.shared.play(.tap) }
        action()
    }
}

/// One disc, sized and lit like every other in the player; a request in flight takes the icon's
/// place.
struct LyricsTranslationDisc: View {
    enum Kind {
        case translate
        case romanize

        var symbol: String { self == .translate ? "translate" : "globe" }
    }

    let kind: Kind
    let state: LyricsTranslationController.State
    let showing: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        let shape = Circle()
        let loading = state == .loading
        let active = showing || loading
        let tint: Double = (!enabled || state == .sameLanguage) ? 0.42 : (active ? 1 : 0.78)
        Button(action: action) {
            ZStack {
                PlayerGlassFill(shape: shape, fill: .white.opacity(active ? 0.16 : 0.04),
                                    tint: Color.black.opacity(0.32), fallback: .white.opacity(active ? 0.34 : 0.18))
                shape.strokeBorder(Color.white.opacity(active ? 0.32 : 0.14), lineWidth: 0.5)
                if loading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white.opacity(tint))
                } else {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(tint))
                }
            }
            .frame(width: 34, height: 34)
            .animation(.easeOut(duration: 0.2), value: active)
            .frame(width: LyricsPanelMetrics.discRow, height: LyricsPanelMetrics.discRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(kind == .translate ? "lyrics.translate" : "lyrics.romanize")
    }

    private var label: String {
        if showing { return L10n.showOriginalLyrics }
        return kind == .translate ? L10n.translateLyrics : L10n.romanizeLyrics
    }
}

/// What tapping, picking and unpicking a row do, read at the tap. Holds the panel's model and
/// handlers, never the list: the list keeps this as its state.
@MainActor private final class LyricRowActions {
    var model: LyricsPanelModel?
    var onSeek: (Int) -> Void = { _ in }
    var pick: (Int) -> Void = { _ in }
    var toggle: (Int) -> Void = { _ in }
    /// The last tap that jumped to a line.
    private var seekedAt: Date?

    func seek(_ line: LyricLine) {
        guard model?.isSynced == true else { return }
        seekedAt = Date()
        onSeek(line.timeMs)
    }

    /// A lower-half tap that jumped to a line doesn't also bring the controls back. The row's tap
    /// and the panel's end on the same touch, in either order, so the check waits a turn.
    func reveal(_ show: @escaping () -> Void) {
        DispatchQueue.main.async { [self] in
            if let seekedAt, Date().timeIntervalSince(seekedAt) < 0.4 { return }
            show()
        }
    }
}

extension LyricRow: Equatable {
    /// The closures are left out: they reach the panel through `LyricRowActions`.
    static func == (a: LyricRow, b: LyricRow) -> Bool {
        a.line == b.line && a.sub == b.sub && a.active == b.active && a.started == b.started && a.sung == b.sung && a.synced == b.synced
            && a.alignEnd == b.alignEnd && a.duet == b.duet && a.browsing == b.browsing && a.alpha == b.alpha
            && a.blur == b.blur && a.glowing == b.glowing && a.rises == b.rises && a.reduceMotion == b.reduceMotion
            && a.systemReduceMotion == b.systemReduceMotion && a.clock === b.clock && a.particleTrigger == b.particleTrigger
            && a.picking == b.picking && a.picked == b.picked && a.canPick == b.canPick
    }
}
