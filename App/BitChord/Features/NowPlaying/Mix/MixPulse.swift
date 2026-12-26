import Automix
import BitChordCore
import Observation
import Playback
import SwiftUI

/// Where a blend is in the beat it is being heard on.
struct MixBeat: Equatable {
    /// How far into the beat, 0..<1; 0 is the beat itself.
    var phase: Double
    /// How long that beat lasts as heard, in seconds.
    var length: TimeInterval

    init(phase: Double, length: TimeInterval) {
        self.phase = phase
        self.length = length
    }

    /// Read off the song heard most: the outgoing one until the hand-over, the incoming one after.
    /// The other stands in when that one has no known tempo.
    init?(blend: BlendReadout, speed: Double, outgoing: BeatGrid?, incoming: BeatGrid?) {
        let out = (grid: outgoing, position: blend.outgoingPosition, rate: speed)
        let into = (grid: incoming, position: blend.incomingPosition, rate: speed * blend.spec.incomingRate)
        for side in blend.handedOff ? [into, out] : [out, into] {
            guard side.rate > 0, let place = side.grid?.place(at: side.position), place.beat > 0 else { continue }
            self.init(phase: place.since / place.beat, length: place.beat / side.rate)
            return
        }
        return nil
    }
}

/// The breathing's own beat clock (Android's `rememberMixPulse`). Positions read off the decks wobble
/// by a few milliseconds, which drawn straight is a pulse that lurches: this runs freely at the
/// blend's tempo and only leans towards the beat it reads.
struct MixClock {
    /// How long the pulse takes to swell in and to settle.
    static let fade: TimeInterval = 0.9
    /// A breath's length while neither song's tempo is known.
    static let breath: TimeInterval = 1.8
    /// Share of the phase error taken back in a 60 Hz frame.
    static let pull = 0.06

    private(set) var phase = 0.0
    private var locked = false
    /// How far the pulse has swelled in, 0...1, before easing.
    private var depth = 0.0

    var isSettled: Bool { depth == 0 }

    /// How far below full the pulse is: 0 on the beat, 1 halfway to the next.
    var dip: Double {
        let wave = 0.5 + 0.5 * cos(2 * .pi * phase)
        return depth * depth * (3 - 2 * depth) * (1 - wave * wave)
    }

    mutating func advance(by elapsed: TimeInterval, beat: MixBeat?, beating: Bool) {
        // A dropped frame or a stay in the background must not fling the phase forward.
        let step = min(max(elapsed, 0), 0.1)
        depth = min(max(depth + (beating ? step : -step) / Self.fade, 0), 1)
        if let beat, beat.length > 0 {
            phase += step / beat.length
            // The shorter way round to where the beat is. The first time there is nothing on screen
            // to jump, so it goes all the way.
            let error = beat.phase - phase
            let nearest = error - error.rounded()
            phase += locked ? nearest * (1 - pow(1 - Self.pull, step * 60)) : nearest
            locked = true
        } else {
            phase += step / Self.breath
            if beating { locked = false }
        }
        phase -= phase.rounded(.down)
        if !beating, isSettled { locked = false }
    }
}

/// What the seek bar and the "Mixing" label breathe with: one clock, so they can't drift apart.
@MainActor
@Observable
final class MixPulse {
    /// How far below full the pulse is right now, 0...1.
    private(set) var dip = 0.0
    /// Whether the clock has to run: through a mix, and until the pulse has settled after it.
    private(set) var isRunning = false

    @ObservationIgnored private var clock = MixClock()
    @ObservationIgnored private var last: Date?
    @ObservationIgnored private var beating = false

    func setBeating(_ beating: Bool) {
        self.beating = beating
        if beating { isRunning = true }
    }

    func tick(at now: Date, beat: MixBeat?) {
        clock.advance(by: last.map { now.timeIntervalSince($0) } ?? 0, beat: beat, beating: beating)
        last = now
        dip = clock.dip
        if !beating, clock.isSettled {
            isRunning = false
            last = nil
        }
    }
}

/// Runs a ``MixPulse``. Nothing here ticks outside a mix.
struct MixPulseDriver: View {
    let pulse: MixPulse
    /// Off while the mix is paused, and with reduced motion: the pulse settles to a steady bar.
    let beating: Bool
    let beat: () -> MixBeat?

    var body: some View {
        Color.clear
            .overlay {
                if pulse.isRunning {
                    TimelineView(.animation) { context in
                        Color.clear.onChange(of: context.date, initial: true) { _, now in
                            pulse.tick(at: now, beat: beat())
                        }
                    }
                }
            }
            .onChange(of: beating, initial: true) { _, beating in pulse.setBeating(beating) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Fades its content to `rest` between beats. The only view that reads the pulse, so a frame of it
/// redraws nothing else.
struct MixBreathing: ViewModifier {
    let pulse: MixPulse?
    /// The opacity left halfway between two beats.
    let rest: Double

    func body(content: Content) -> some View {
        content.opacity(1 - (1 - rest) * (pulse?.dip ?? 0))
    }
}

/// "Mixing", in the quality badge's place while a real mix is heard. Opens the mix view.
struct PlayerMixingLabel: View {
    let pulse: MixPulse
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.shared.play(.tap)
            action()
        } label: {
            Text(L10n.mixing)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                // Only to half: text fading further stops reading as a word.
                .modifier(MixBreathing(pulse: pulse, rest: 0.5))
                .artworkInk()
                .padding(.vertical, 2)
                // Room for a finger to the sides and below; above is the seek bar's.
                .padding(.horizontal, 24)
                .padding(.bottom, 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.bottom, -14)
        .accessibilityHint(L10n.automixOverview)
        .accessibilityIdentifier("nowPlaying.mixing")
    }
}

extension PlayerController {
    /// The beat the mix is on now; nil outside one, and while neither song's tempo is known.
    func mixBeat() -> MixBeat? {
        guard let blend, let automix, let pair = automix.pairStatus else { return nil }
        return MixBeat(
            blend: blend, speed: Double(settings.effectivePlaybackSpeed),
            outgoing: AutomixTransitionPlanner.beatGrid(automix.analyzer.analysis(for: pair.currentId)),
            incoming: AutomixTransitionPlanner.beatGrid(automix.analyzer.analysis(for: pair.nextId))
        )
    }

    /// Whether the player's menu offers "Automix overview": Automix is on and nothing about `song`
    /// or the session keeps it from mixing.
    func offersAutomixOverview(for song: Song) -> Bool {
        settings.effectiveAutomix && !isInParty && karaoke == nil && !song.isVideo && !song.isVideoOrigin
    }
}
