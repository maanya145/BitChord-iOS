import Foundation
import os

/// What one track goes out through during an Automix transition: a DJ mixer's filters, its
/// three-band EQ, and an echo. ``open`` changes nothing.
public struct TransitionEffects: Hashable, Sendable {
    /// A low-pass at or above this is doing nothing audible, so it counts as off.
    public static let openHz: Float = 20_000

    /// A high-pass at or below this is doing nothing audible, so it counts as off.
    public static let offHz: Float = 20

    public static let open = TransitionEffects()

    public var lowPassHz: Float
    public var highPassHz: Float
    /// The EQ's bass, mid and treble, in dB.
    public var lowDb: Float
    public var midDb: Float
    public var highDb: Float
    public var echo: Echo?

    /// A feedback delay: the track's last beat keeps repeating, darker and thinner each time, after
    /// its dry signal is gone.
    public struct Echo: Hashable, Sendable {
        /// Between repeats. A new delay starts a new echo.
        public var delaySeconds: Float
        /// How much of the signal is fed into the delay, and how much of it is passed through.
        public var send: Float
        public var dry: Float

        public init(delaySeconds: Float, send: Float, dry: Float) {
            self.delaySeconds = delaySeconds
            self.send = send
            self.dry = dry
        }
    }

    public init(lowPassHz: Float = Self.openHz, highPassHz: Float = Self.offHz,
                lowDb: Float = 0, midDb: Float = 0, highDb: Float = 0, echo: Echo? = nil) {
        self.lowPassHz = lowPassHz
        self.highPassHz = highPassHz
        self.lowDb = lowDb
        self.midDb = midDb
        self.highDb = highDb
        self.echo = echo
    }

    /// Pinned to what the processor can render. NaN reads as "off": once in a glide it would turn
    /// every coefficient, and then the filter state, into NaN for the rest of the item.
    var usable: TransitionEffects {
        func pin(_ value: Float, _ off: Float, _ range: ClosedRange<Float>) -> Float {
            value.isNaN ? off : min(max(value, range.lowerBound), range.upperBound)
        }
        typealias DSP = TransitionFilterProcessor
        return TransitionEffects(
            lowPassHz: pin(lowPassHz, Self.openHz, DSP.minHz...Self.openHz),
            highPassHz: pin(highPassHz, Self.offHz, Self.offHz...DSP.maxHighPassHz),
            lowDb: pin(lowDb, 0, DSP.eqRangeDb), midDb: pin(midDb, 0, DSP.eqRangeDb), highDb: pin(highDb, 0, DSP.eqRangeDb),
            echo: echo.map {
                Echo(delaySeconds: pin($0.delaySeconds, 0, 0...DSP.maxEchoSeconds), send: pin($0.send, 0, 0...1), dry: pin($0.dry, 1, 0...1))
            }
        )
    }
}

/// Renders a track's ``TransitionEffects`` through an Automix transition.
///
/// ## The filters
///
/// A topology-preserving (trapezoidal-integrator) state-variable filter, two
/// second-order sections cascaded to a 24 dB/octave Butterworth response — the
/// usual DJ-filter slope.
///
/// ## The EQ
///
/// A mixer's bass, mid and treble knobs: a low shelf at 250 Hz, a peak at 1 kHz and a high shelf at
/// 4 kHz (the Audio EQ Cookbook's, slope 1).
///
/// ## The echo
///
/// A feedback delay after both. A low-pass and a high-pass in its loop make each repeat darker and
/// thinner than the last (a tape echo, not a copy machine) and keep the low end from piling up.
///
/// ## Automation
///
/// `apply` sets targets; the processor glides its cutoffs towards them
/// geometrically (so a sweep sounds even across octaves), and its bands evenly in dB, every
/// `glideFrames` frames. The echo's two levels ramp across each block. Safe to call from any
/// thread, as often as a transition ticks.
public final class TransitionFilterProcessor: FloatAudioProcessor, @unchecked Sendable {

    /// Nothing musical wants the low end lifted above this, and a typo shouldn't be able to.
    public static let maxHighPassHz: Float = 2_000

    private struct RenderState {
        var sampleRate: Float = 0
        var channelCount = 0
        var currentLowPassHz: Float = TransitionEffects.openHz
        var currentHighPassHz: Float = TransitionEffects.offHz
        /// Two integrator states per second-order section, per channel.
        var lowState: UnsafeMutablePointer<Float>?
        var highState: UnsafeMutablePointer<Float>?
        var stateCount = 0
        /// Whether the integrators hold anything since they were last cleared.
        var filterStateDirty = false

        var currentDb: (low: Float, mid: Float, high: Float) = (0, 0, 0)
        /// Two states per band, per channel.
        var eqState: UnsafeMutablePointer<Float>?
        var eqStateDirty = false

        /// The echo's ring, one second long; zero-filled memory the system only backs once an echo
        /// writes to it.
        var ring: UnsafeMutablePointer<Float>?
        /// The delay the running echo was started with; 0 while there is none.
        var echoSeconds: Float = 0
        var echoFrames = 0
        var echoPosition = 0
        var echoSend: Float = 0
        var echoDry: Float = 1
        /// The loop's one-pole low-pass and high-pass, per channel.
        var echoLow: UnsafeMutablePointer<Float>?
        var echoHigh: UnsafeMutablePointer<Float>?
        var echoLowCoefficient: Float = 0
        var echoHighCoefficient: Float = 0

        /// What was last published to `settled`, so the audio thread only writes on change.
        var publishedSettled = true
    }

    /// What the processor is aimed at, for the control side, and the same values for the audio thread:
    /// low-pass, high-pass, the three bands, then the echo's delay (0 for none), send and dry.
    private let target = OSAllocatedUnfairLock(initialState: TransitionEffects.open)
    private let aimed = FloatTripleBuffer(initial: TransitionFilterProcessor.values(of: .open))

    /// 0 while the audio thread is still gliding back from something.
    private let settled = AtomicWord(1)

    private let render: UnsafeMutablePointer<RenderState>
    private let coefficients: UnsafeMutablePointer<Float>
    private let lowA1: UnsafeMutablePointer<Float>
    private let lowA2: UnsafeMutablePointer<Float>
    private let lowA3: UnsafeMutablePointer<Float>
    private let highA1: UnsafeMutablePointer<Float>
    private let highA2: UnsafeMutablePointer<Float>
    private let highA3: UnsafeMutablePointer<Float>
    private let highK: UnsafeMutablePointer<Float>
    /// Per band: b0, b1, b2, a1, a2, normalised.
    private let eqCoefficients: UnsafeMutablePointer<Float>

    public init() {
        let stages = Self.stages
        render = .allocate(capacity: 1)
        render.initialize(to: RenderState())
        coefficients = .allocate(capacity: stages * 7)
        coefficients.initialize(repeating: 0, count: stages * 7)
        lowA1 = coefficients
        lowA2 = coefficients + stages
        lowA3 = coefficients + stages * 2
        highA1 = coefficients + stages * 3
        highA2 = coefficients + stages * 4
        highA3 = coefficients + stages * 5
        highK = coefficients + stages * 6
        eqCoefficients = .allocate(capacity: Self.eqBands * 5)
        eqCoefficients.initialize(repeating: 0, count: Self.eqBands * 5)
    }

    deinit {
        freeState()
        render.deallocate()
        coefficients.deallocate()
        eqCoefficients.deallocate()
    }

    // ---- Settings side -----------------------------------------------------

    /// Aims the effects. ``TransitionEffects/open`` is the state this returns to between transitions.
    public func apply(_ effects: TransitionEffects) {
        let effects = effects.usable
        target.withLock {
            guard $0 != effects else { return }
            $0 = effects
            aimed.publish { slot in slot.update(from: Self.values(of: effects), count: Self.valueCount) }
        }
    }

    private static let valueCount = 8

    private static func values(of effects: TransitionEffects) -> [Float] {
        [effects.lowPassHz, effects.highPassHz, effects.lowDb, effects.midDb, effects.highDb,
         effects.echo?.delaySeconds ?? 0, effects.echo?.send ?? 0, effects.echo?.dry ?? 1]
    }

    /// What the processor is aiming at.
    public var targetEffects: TransitionEffects { target.withLock { $0 } }

    /// Whether anything is aimed somewhere audible, or still gliding back from there.
    public var isFiltering: Bool { targetEffects != .open || settled.load() == 0 }

    // ---- Audio side --------------------------------------------------------

    public func configure(sampleRate: Double, channelCount: Int) {
        let rs = render
        rs.pointee.sampleRate = Float(sampleRate)
        rs.pointee.channelCount = max(channelCount, 0)
        let required = rs.pointee.channelCount * Self.stages * 2
        freeState()
        if required > 0 {
            let channels = rs.pointee.channelCount
            func zeroed(_ count: Int) -> UnsafeMutablePointer<Float> {
                let memory = UnsafeMutablePointer<Float>.allocate(capacity: count)
                memory.initialize(repeating: 0, count: count)
                return memory
            }
            rs.pointee.lowState = zeroed(required)
            rs.pointee.highState = zeroed(required)
            rs.pointee.eqState = zeroed(channels * Self.eqBands * 2)
            rs.pointee.echoLow = zeroed(channels)
            rs.pointee.echoHigh = zeroed(channels)
            rs.pointee.stateCount = required
            let ringLength = Int(rs.pointee.sampleRate * Self.maxEchoSeconds) * channels
            if ringLength > 0 {
                rs.pointee.ring = calloc(ringLength, MemoryLayout<Float>.stride)?.bindMemory(to: Float.self, capacity: ringLength)
            }
        }
        rs.pointee.echoLowCoefficient = Self.onePole(Self.echoLowPassHz, rs.pointee.sampleRate)
        rs.pointee.echoHighCoefficient = Self.onePole(Self.echoHighPassHz, rs.pointee.sampleRate)
        rs.pointee.echoSeconds = 0
        rs.pointee.echoDry = 1
        snapToTarget()
    }

    private func freeState() {
        let rs = render
        rs.pointee.lowState?.deallocate()
        rs.pointee.highState?.deallocate()
        rs.pointee.eqState?.deallocate()
        rs.pointee.echoLow?.deallocate()
        rs.pointee.echoHigh?.deallocate()
        free(rs.pointee.ring)
        rs.pointee.lowState = nil
        rs.pointee.highState = nil
        rs.pointee.eqState = nil
        rs.pointee.echoLow = nil
        rs.pointee.echoHigh = nil
        rs.pointee.ring = nil
        rs.pointee.stateCount = 0
    }

    /// Runs the effects over [channels] in place. Headroom is preserved: nothing is clamped to ±1.
    public func process(_ channels: DSPChannels) {
        let rs = render
        guard channels.frameCount > 0, rs.pointee.channelCount >= 1, rs.pointee.sampleRate > 0,
              channels.channelCount == rs.pointee.channelCount else { return }
        let aim = aimed.acquire().values
        let filtersSettled = filter(channels, targetLow: aim[0], targetHigh: aim[1])
        let eqSettled = equalize(channels, target: (aim[2], aim[3], aim[4]))
        if aim[5] > 0 {
            echo(channels, seconds: aim[5], targetSend: aim[6], targetDry: aim[7])
        } else {
            rs.pointee.echoSeconds = 0
            rs.pointee.echoDry = 1
        }
        publish(settled: filtersSettled && eqSettled)
    }

    /// Returns whether the filters are parked, or have arrived where they are aimed.
    private func filter(_ channels: DSPChannels, targetLow: Float, targetHigh: Float) -> Bool {
        let rs = render
        let channelCount = rs.pointee.channelCount
        let frameCount = channels.frameCount
        guard let lowState = rs.pointee.lowState, let highState = rs.pointee.highState else { return true }

        let parked = targetLow >= TransitionEffects.openHz && targetHigh <= TransitionEffects.offHz &&
            rs.pointee.currentLowPassHz >= TransitionEffects.openHz - Self.settledHz &&
            rs.pointee.currentHighPassHz <= TransitionEffects.offHz + Self.settledHz
        if parked {
            // What the integrators held when the last transition ended would otherwise be the first
            // thing the next one's filter put out, heard as a click.
            if rs.pointee.filterStateDirty {
                lowState.update(repeating: 0, count: rs.pointee.stateCount)
                highState.update(repeating: 0, count: rs.pointee.stateCount)
                rs.pointee.filterStateDirty = false
            }
            return true
        }
        rs.pointee.filterStateDirty = true

        let stride = channels.stride
        let stages = Self.stages
        var remaining = frameCount
        var frameOffset = 0
        while remaining > 0 {
            let subBlock = min(remaining, Self.glideFrames)
            rs.pointee.currentLowPassHz = Self.glide(rs.pointee.currentLowPassHz, targetLow)
            rs.pointee.currentHighPassHz = Self.glide(rs.pointee.currentHighPassHz, targetHigh)
            let lowOn = rs.pointee.currentLowPassHz < TransitionEffects.openHz - Self.settledHz
            let highOn = rs.pointee.currentHighPassHz > TransitionEffects.offHz + Self.settledHz
            if lowOn { updateLowCoefficients() }
            if highOn { updateHighCoefficients() }

            var channel = 0
            while channel < channelCount {
                let base = channels.base(of: channel)
                let low = lowState + channel * stages * 2
                let high = highState + channel * stages * 2
                var frame = 0
                while frame < subBlock {
                    let index = (frameOffset + frame) * stride
                    var sample = base[index]
                    if lowOn {
                        var stage = 0
                        while stage < stages {
                            let integrators = low + stage * 2
                            let ic1 = integrators[0]
                            let ic2 = integrators[1]
                            let v3 = sample - ic2
                            let v1 = lowA1[stage] * ic1 + lowA2[stage] * v3
                            let v2 = ic2 + lowA2[stage] * ic1 + lowA3[stage] * v3
                            integrators[0] = 2 * v1 - ic1
                            integrators[1] = 2 * v2 - ic2
                            sample = v2
                            stage += 1
                        }
                    }
                    if highOn {
                        var stage = 0
                        while stage < stages {
                            let integrators = high + stage * 2
                            let ic1 = integrators[0]
                            let ic2 = integrators[1]
                            let v3 = sample - ic2
                            let v1 = highA1[stage] * ic1 + highA2[stage] * v3
                            let v2 = ic2 + highA2[stage] * ic1 + highA3[stage] * v3
                            integrators[0] = 2 * v1 - ic1
                            integrators[1] = 2 * v2 - ic2
                            sample -= highK[stage] * v1 + v2
                            stage += 1
                        }
                    }
                    base[index] = sample
                    frame += 1
                }
                channel += 1
            }
            frameOffset += subBlock
            remaining -= subBlock
        }
        return rs.pointee.currentLowPassHz >= TransitionEffects.openHz - Self.settledHz &&
            rs.pointee.currentHighPassHz <= TransitionEffects.offHz + Self.settledHz
    }

    // ---- EQ ----------------------------------------------------------------

    /// Returns whether the three bands are flat.
    private func equalize(_ channels: DSPChannels, target: (low: Float, mid: Float, high: Float)) -> Bool {
        let rs = render
        guard let state = rs.pointee.eqState else { return true }
        let channelCount = rs.pointee.channelCount
        func flat() -> Bool {
            let db = rs.pointee.currentDb
            return target == (0, 0, 0) && abs(db.low) < Self.settledDb && abs(db.mid) < Self.settledDb && abs(db.high) < Self.settledDb
        }
        if flat() {
            rs.pointee.currentDb = (0, 0, 0)
            if rs.pointee.eqStateDirty {
                state.update(repeating: 0, count: channelCount * Self.eqBands * 2)
                rs.pointee.eqStateDirty = false
            }
            return true
        }
        rs.pointee.eqStateDirty = true

        let stride = channels.stride
        let coefficients = eqCoefficients
        var frameOffset = 0
        while frameOffset < channels.frameCount {
            let subBlock = min(channels.frameCount - frameOffset, Self.glideFrames)
            let db = rs.pointee.currentDb
            let next = (Self.stepDb(db.low, target.low), Self.stepDb(db.mid, target.mid), Self.stepDb(db.high, target.high))
            if next != db {
                rs.pointee.currentDb = next
                updateEqCoefficients()
            }
            var channel = 0
            while channel < channelCount {
                let base = channels.base(of: channel)
                var band = 0
                while band < Self.eqBands {
                    // A biquad, transposed direct form II.
                    let c = coefficients + band * 5
                    let states = state + (channel * Self.eqBands + band) * 2
                    var s1 = states[0]
                    var s2 = states[1]
                    var frame = 0
                    while frame < subBlock {
                        let index = (frameOffset + frame) * stride
                        let x = base[index]
                        let y = c[0] * x + s1
                        s1 = c[1] * x - c[3] * y + s2
                        s2 = c[2] * x - c[4] * y
                        base[index] = y
                        frame += 1
                    }
                    states[0] = s1
                    states[1] = s2
                    band += 1
                }
                channel += 1
            }
            frameOffset += subBlock
        }
        return flat()
    }

    @inline(__always)
    private static func stepDb(_ current: Float, _ target: Float) -> Float {
        let next = current + (target - current) * glideRate
        return abs(target - next) < settledDb / 4 ? target : next
    }

    private func updateEqCoefficients() {
        let db = render.pointee.currentDb
        setShelf(band: 0, high: false, hz: 250, db: db.low)
        setPeak(band: 1, hz: 1_000, db: db.mid, q: 0.6)
        setShelf(band: 2, high: true, hz: 4_000, db: db.high)
    }

    private func setPeak(band: Int, hz: Float, db: Float, q: Double) {
        let a = pow(10, Double(db) / 40)
        let w0 = 2 * Double.pi * Double(usableCutoff(hz)) / Double(render.pointee.sampleRate)
        let alpha = sin(w0) / (2 * q)
        set(band: band, b: (1 + alpha * a, -2 * cos(w0), 1 - alpha * a), a: (1 + alpha / a, -2 * cos(w0), 1 - alpha / a))
    }

    /// A shelf of slope 1. The high shelf is the low one with the sign of every cosine turned.
    private func setShelf(band: Int, high: Bool, hz: Float, db: Float) {
        let a = pow(10, Double(db) / 40)
        let w0 = 2 * Double.pi * Double(usableCutoff(hz)) / Double(render.pointee.sampleRate)
        let sign = high ? -1.0 : 1.0
        let c = sign * cos(w0)
        let k = 2 * sqrt(a) * sin(w0) / 2 * sqrt(2)
        set(band: band,
            b: (a * ((a + 1) - (a - 1) * c + k), sign * 2 * a * ((a - 1) - (a + 1) * c), a * ((a + 1) - (a - 1) * c - k)),
            a: ((a + 1) + (a - 1) * c + k, sign * -2 * ((a - 1) + (a + 1) * c), (a + 1) + (a - 1) * c - k))
    }

    private func set(band: Int, b: (Double, Double, Double), a: (Double, Double, Double)) {
        let c = eqCoefficients + band * 5
        c[0] = Float(b.0 / a.0)
        c[1] = Float(b.1 / a.0)
        c[2] = Float(b.2 / a.0)
        c[3] = Float(a.1 / a.0)
        c[4] = Float(a.2 / a.0)
    }

    // ---- Echo --------------------------------------------------------------

    private func echo(_ channels: DSPChannels, seconds: Float, targetSend: Float, targetDry: Float) {
        let rs = render
        guard let ring = rs.pointee.ring, let low = rs.pointee.echoLow, let high = rs.pointee.echoHigh else { return }
        let channelCount = rs.pointee.channelCount
        if rs.pointee.echoSeconds != seconds {
            rs.pointee.echoSeconds = seconds
            rs.pointee.echoFrames = max(1, Int(seconds * rs.pointee.sampleRate))
            rs.pointee.echoPosition = 0
            rs.pointee.echoSend = 0
            ring.update(repeating: 0, count: rs.pointee.echoFrames * channelCount)
            low.update(repeating: 0, count: channelCount)
            high.update(repeating: 0, count: channelCount)
        }
        let delay = rs.pointee.echoFrames
        let lowCoefficient = rs.pointee.echoLowCoefficient
        let highCoefficient = rs.pointee.echoHighCoefficient
        let stride = channels.stride
        let frameCount = channels.frameCount
        let sendStep = (targetSend - rs.pointee.echoSend) / Float(frameCount)
        let dryStep = (targetDry - rs.pointee.echoDry) / Float(frameCount)
        var channel = 0
        while channel < channelCount {
            let base = channels.base(of: channel)
            var position = rs.pointee.echoPosition
            var send = rs.pointee.echoSend
            var dry = rs.pointee.echoDry
            var frame = 0
            while frame < frameCount {
                send += sendStep
                dry += dryStep
                let input = base[frame * stride]
                let slot = position * channelCount + channel
                let delayed = ring[slot]
                low[channel] += lowCoefficient * (delayed - low[channel])
                high[channel] += highCoefficient * (low[channel] - high[channel])
                ring[slot] = input * send + (low[channel] - high[channel]) * Self.echoFeedback
                base[frame * stride] = input * dry + delayed * Self.echoWet
                position += 1
                if position == delay { position = 0 }
                frame += 1
            }
            channel += 1
        }
        rs.pointee.echoPosition = (rs.pointee.echoPosition + frameCount) % delay
        rs.pointee.echoSend = targetSend
        rs.pointee.echoDry = targetDry
    }

    /// The coefficient of a one-pole smoother with its corner at [hz].
    private static func onePole(_ hz: Float, _ sampleRate: Float) -> Float {
        sampleRate > 0 ? Float(1 - exp(-2 * Double.pi * Double(hz) / Double(sampleRate))) : 0
    }

    // ---- State -------------------------------------------------------------

    public func flush() {
        let rs = render
        rs.pointee.lowState?.update(repeating: 0, count: rs.pointee.stateCount)
        rs.pointee.highState?.update(repeating: 0, count: rs.pointee.stateCount)
        rs.pointee.eqState?.update(repeating: 0, count: rs.pointee.channelCount * Self.eqBands * 2)
        // What the ring holds is from before the jump: the next block starts the echo over.
        rs.pointee.echoSeconds = 0
        snapToTarget()
    }

    public func reset() {
        apply(.open)
        freeState()
        render.pointee.channelCount = 0
        render.pointee.sampleRate = 0
        snapToTarget()
    }

    // ---- Filter ------------------------------------------------------------

    private func snapToTarget() {
        let aim = aimed.acquire().values
        render.pointee.currentLowPassHz = aim[0]
        render.pointee.currentHighPassHz = aim[1]
        render.pointee.currentDb = (aim[2], aim[3], aim[4])
        if render.pointee.sampleRate > 0 { updateEqCoefficients() }
        publish(settled: true)
    }

    private func publish(settled isSettled: Bool) {
        guard isSettled != render.pointee.publishedSettled else { return }
        settled.store(isSettled ? 1 : 0)
        render.pointee.publishedSettled = isSettled
    }

    @inline(__always)
    private static func glide(_ current: Float, _ target: Float) -> Float {
        let from = log(max(current, minHz))
        let to = log(max(target, minHz))
        return exp(from + (to - from) * glideRate)
    }

    private func usableCutoff(_ hz: Float) -> Float {
        min(max(hz, Self.minHz), render.pointee.sampleRate * Self.maxCutoffFraction)
    }

    private func updateLowCoefficients() {
        let sampleRate = render.pointee.sampleRate
        guard sampleRate > 0 else { return }
        let g = Float(tan(Double.pi * Double(usableCutoff(render.pointee.currentLowPassHz)) / Double(sampleRate)))
        var stage = 0
        while stage < Self.stages {
            let k = 1 / Self.butterworthQ(stage)
            let a1 = 1 / (1 + g * (g + k))
            lowA1[stage] = a1
            lowA2[stage] = g * a1
            lowA3[stage] = g * (g * a1)
            stage += 1
        }
    }

    private func updateHighCoefficients() {
        let sampleRate = render.pointee.sampleRate
        guard sampleRate > 0 else { return }
        let g = Float(tan(Double.pi * Double(usableCutoff(render.pointee.currentHighPassHz)) / Double(sampleRate)))
        var stage = 0
        while stage < Self.stages {
            let k = 1 / Self.butterworthQ(stage)
            let a1 = 1 / (1 + g * (g + k))
            highA1[stage] = a1
            highA2[stage] = g * a1
            highA3[stage] = g * (g * a1)
            highK[stage] = k
            stage += 1
        }
    }

    // ---- Constants ---------------------------------------------------------

    static let minHz: Float = 10

    /// Two cascaded second-order sections: 24 dB/octave.
    static let stages = 2

    /// Section Qs for a maximally flat (Butterworth) fourth-order response.
    @inline(__always)
    static func butterworthQ(_ stage: Int) -> Float {
        stage == 0 ? 0.54120 : 1.30656
    }

    /// Frames between coefficient updates. About 1.5 ms at 44.1 kHz.
    static let glideFrames = 64

    /// Per-sub-block glide fraction. About a 30 ms time constant, just under one fade tick.
    static let glideRate: Float = 0.05

    /// How close to a parked value counts as parked, so a glide terminates.
    static let settledHz: Float = 1

    /// Keeps `tan` away from its pole at Nyquist.
    static let maxCutoffFraction: Float = 0.45

    static let eqBands = 3

    /// A full kill is -12 dB in the styles; a mixer's knobs stop at +6.
    static let eqRangeDb: ClosedRange<Float> = -24...6

    /// How close to flat counts as flat.
    static let settledDb: Float = 0.05

    /// Bounds the ring.
    static let maxEchoSeconds: Float = 1

    /// Each repeat at 40% of the one before, so five of them take it to about -40 dB. Kept short on
    /// purpose: a long run of repeats over the incoming song was heard as the outgoing one glitching.
    public static let echoFeedback: Float = 0.4

    /// How loud the repeats come back against the dry signal they echo.
    public static let echoWet: Float = 0.5

    /// Corners of the loop's one-pole filters: each repeat loses air above and rumble below.
    static let echoLowPassHz: Float = 3_500
    static let echoHighPassHz: Float = 250
}
