// Single-clock motion primitives, haptic scheduler, kinetic text, counters, orbit rings, and confetti for Replay year stories.

import Replay
import SwiftUI

/// Single card clock snapshot so holding the card freezes every animation and the audio together.
@MainActor
struct SlideClock {
    let elapsedMs: Double
    let reduceMotion: Bool
    let beats: ReplayYearHapticBeats?
    /// A picture of the card for sharing, where nothing will move later.
    var still = false

    func beat(_ atMs: Int64, _ haptic: Haptic) {
        beats?.add(atMs: atMs, haptic: haptic)
    }

    static let settled = SlideClock(elapsedMs: 1_000_000, reduceMotion: true, beats: nil, still: true)
}

/// Schedules haptic hits keyed by slide millisecond timestamp and resolves the strongest hit per frame.
@MainActor
final class ReplayYearHapticBeats {
    private var scheduled: [Int64: Haptic] = [:]

    func reset() {
        scheduled.removeAll()
    }

    func add(atMs: Int64, haptic: Haptic) {
        if let existing = scheduled[atMs], weight(existing) >= weight(haptic) { return }
        scheduled[atMs] = haptic
    }

    func strongestBetween(afterMs: Double, untilMs: Double) -> Haptic? {
        guard untilMs > afterMs else { return nil }
        let from = Int64(floor(afterMs)) + 1
        let to = Int64(floor(untilMs))
        guard to >= from else { return nil }
        var best: Haptic?
        for (at, haptic) in scheduled where at >= from && at <= to {
            if let current = best, weight(current) >= weight(haptic) { continue }
            best = haptic
        }
        return best
    }

    private func weight(_ haptic: Haptic) -> Int {
        switch haptic {
        case .slam: return 3
        case .tap: return 2
        default: return 1
        }
    }
}

// MARK: - Curves

enum ReplayYearCurves {
    static let shakeMs: Double = 420

    static func window(_ t: Double, start: Int64, duration: Int64) -> Double {
        let span = max(1, Double(duration))
        return min(max((t - Double(start)) / span, 0), 1)
    }

    static func easeOutCubic(_ x: Double) -> Double {
        let inv = 1 - x
        return 1 - inv * inv * inv
    }

    static func easeInOutCubic(_ x: Double) -> Double {
        if x < 0.5 { return 4 * x * x * x }
        let k = -2 * x + 2
        return 1 - (k * k * k) / 2
    }

    static func easeOutBack(_ x: Double, overshoot: Double = 1.70158) -> Double {
        let c3 = overshoot + 1
        let y = x - 1
        return 1 + c3 * y * y * y + overshoot * y * y
    }

    static func inverseEaseInOutCubic(y: Double) -> Double {
        var lo = 0.0
        var hi = 1.0
        for _ in 0..<24 {
            let mid = (lo + hi) * 0.5
            if easeInOutCubic(mid) < y { lo = mid } else { hi = mid }
        }
        return (lo + hi) * 0.5
    }
}

// MARK: - View Modifiers

extension View {
    func slideEnter(
        clock: SlideClock,
        start: Int64,
        duration: Int64 = 560,
        fromY: CGFloat = 36,
        fromX: CGFloat = 0,
        fromScale: CGFloat = 1,
        fromRotation: Double = 0,
        haptic: Haptic? = .tick
    ) -> some View {
        if let haptic {
            clock.beat(start + (duration * 45) / 100, haptic)
        }
        let p = ReplayYearCurves.window(clock.elapsedMs, start: start, duration: duration)
        let alpha = ReplayYearCurves.easeOutCubic(min(1, p * 1.6))
        let e = clock.reduceMotion ? 1.0 : ReplayYearCurves.easeOutBack(p)
        let scale = clock.reduceMotion ? 1.0 : Double(fromScale) + (1 - Double(fromScale)) * e
        let tx = clock.reduceMotion ? 0 : fromX * CGFloat(1 - e)
        let ty = clock.reduceMotion ? 0 : fromY * CGFloat(1 - e)
        let rot = clock.reduceMotion ? 0 : fromRotation * (1 - e)
        return self
            .opacity(alpha)
            .scaleEffect(scale)
            .rotationEffect(.degrees(rot))
            .offset(x: tx, y: ty)
    }

    func slideSlam(
        clock: SlideClock,
        start: Int64,
        duration: Int64 = 480,
        fromScale: CGFloat = 2.6
    ) -> some View {
        clock.beat(start + (duration * 6) / 10, .slam)
        let t = clock.elapsedMs
        let p = ReplayYearCurves.window(t, start: start, duration: duration)
        let alpha = ReplayYearCurves.easeOutCubic(min(1, p * 2.2))
        let e = ReplayYearCurves.easeOutBack(p, overshoot: 1.2)
        let scale = clock.reduceMotion ? 1.0 : Double(fromScale) + (1 - Double(fromScale)) * e
        let after = t - Double(start + duration)
        let (dx, rot): (CGFloat, Double) = (!clock.reduceMotion && after >= 0 && after <= ReplayYearCurves.shakeMs)
            ? {
                let decay = exp(-after / 90.0)
                return (CGFloat(sin(after / 14.0) * 14.0 * decay), sin(after / 19.0) * 2.2 * decay)
            }()
            : (0, 0)
        return self
            .opacity(alpha)
            .scaleEffect(scale)
            .rotationEffect(.degrees(rot))
            .offset(x: dx, y: 0)
    }

    func slideShake(clock: SlideClock, at: Int64) -> some View {
        let after = clock.elapsedMs - Double(at)
        let (dx, dy): (CGFloat, CGFloat) = (!clock.reduceMotion && after >= 0 && after <= ReplayYearCurves.shakeMs)
            ? {
                let decay = exp(-after / 110.0)
                return (CGFloat(sin(after / 11.0) * 7.0 * decay), CGFloat(cos(after / 13.0) * 5.0 * decay))
            }()
            : (0, 0)
        return self.offset(x: dx, y: dy)
    }

    func slideBreathe(
        clock: SlideClock,
        start: Int64,
        amount: Double = 0.025,
        periodMs: Double = 2_600
    ) -> some View {
        let after = clock.elapsedMs - Double(start)
        let s: Double
        if clock.reduceMotion || after <= 0 {
            s = 1
        } else {
            let ramp = min(1, after / 600.0)
            s = 1 + amount * ramp * sin(2 * Double.pi * after / periodMs)
        }
        return self.scaleEffect(s)
    }
}

// MARK: - Wrapping Flow Layout & Kinetic Text

/// Multi-line wrapping horizontal flow layout matching Compose `FlowRow`.
struct ReplayYearFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 2
    var centered: Bool = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        let rows = arrange(maxWidth: maxWidth, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = centered ? bounds.minX + (bounds.width - row.width) * 0.5 : bounds.minX
            for item in row.items {
                item.subview.place(
                    at: CGPoint(x: x, y: y + (row.height - item.size.height) * 0.5),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct RowItem {
        let subview: LayoutSubview
        let size: CGSize
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let nextWidth = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if !current.items.isEmpty && nextWidth > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.width = current.items.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.items.append(RowItem(subview: subview, size: size))
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

/// Word-by-word rising and turning entrance with light/heavy emphasis runs.
struct ReplayYearKineticText: View {
    let runs: [ReplayHeadlineRun]
    let start: Int64
    var fontSize: CGFloat = 30
    var tracking: CGFloat = -0.5
    var stagger: Int64 = 55
    var color: Color = .white
    var centered: Bool = false
    let clock: SlideClock

    var body: some View {
        let words: [(word: String, bold: Bool)] = runs.flatMap { run in
            run.text.split(separator: " ").map { (String($0), run.bold) }
        }
        let gap = fontSize * 0.20
        ReplayYearFlowLayout(spacing: gap, lineSpacing: 4, centered: centered) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, entry in
                Text(entry.word)
                    .font(.system(size: fontSize, weight: entry.bold ? .black : .medium))
                    .tracking(tracking)
                    .foregroundStyle(entry.bold ? color : color.opacity(0.82))
                    .slideEnter(
                        clock: clock,
                        start: start + Int64(index) * stagger,
                        fromY: 30,
                        fromRotation: index.isMultiple(of: 2) ? 7 : -5
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
    }
}

// MARK: - CountUp, OrbitRings, Confetti Burst

struct ReplayYearCountUp: View {
    let target: Int64
    let start: Int64
    let duration: Int64
    let fontSize: CGFloat
    var color: Color = .white
    var tracking: CGFloat = -3
    let clock: SlideClock
    let format: (Int64) -> String

    private static let countTicks = 14

    var body: some View {
        let _ = registerTicks()
        let p = clock.reduceMotion
            ? 1.0
            : ReplayYearCurves.easeOutCubic(ReplayYearCurves.window(clock.elapsedMs, start: start, duration: duration))
        let shown = Int64(Double(target) * p)
        return Text(format(shown))
            .font(.system(size: fontSize, weight: .black))
            .tracking(tracking)
            .foregroundStyle(color)
            .monospacedDigit()
    }

    private func registerTicks() {
        for k in 1..<Self.countTicks {
            let p = 1.0 - cbrt(1.0 - Double(k) / Double(Self.countTicks))
            clock.beat(start + Int64(Double(duration) * p), .tick)
        }
        clock.beat(start + duration, .tap)
    }
}

struct ReplayYearOrbitRings: View {
    let start: Int64
    let color: Color
    let clock: SlideClock

    var body: some View {
        Canvas { ctx, size in
            let t = clock.elapsedMs
            let grow = ReplayYearCurves.easeOutCubic(ReplayYearCurves.window(t, start: start, duration: 900))
            guard grow > 0 else { return }
            let turn = clock.reduceMotion ? 0 : t / 40.0
            let base = min(size.width, size.height) * 0.5
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            for i in 0..<3 {
                let radius = base * (0.62 + Double(i) * 0.17) * grow
                let angle = turn * (i.isMultiple(of: 2) ? 1.0 : -0.7) + Double(i) * 40.0
                let sweep = 250.0 - Double(i) * 50.0
                var path = Path()
                path.addArc(
                    center: center,
                    radius: radius,
                    startAngle: .degrees(angle),
                    endAngle: .degrees(angle + sweep),
                    clockwise: false
                )
                ctx.stroke(
                    path,
                    with: .color(color.opacity(0.55 - Double(i) * 0.14)),
                    style: StrokeStyle(lineWidth: 2.5 - Double(i) * 0.5, lineCap: .round)
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Confetti explosion rendered from pre-seeded deterministic particle arrays without per-frame allocations.
struct ReplayYearBurst: View {
    let at: Int64
    let colors: [Color]
    let clock: SlideClock
    var count: Int = 56
    var seed: Int = 7

    private static let burstSeconds = 1.6

    private struct Particle {
        let angle: Double
        let speedFactor: Double
        let spin: Double
        let side: Double
        let pick: Double
    }

    private let particles: [Particle]

    init(at: Int64, colors: [Color], clock: SlideClock, count: Int = 56, seed: Int = 7) {
        self.at = at
        self.colors = colors
        self.clock = clock
        self.count = count
        self.seed = seed

        var state = UInt64(bitPattern: Int64(seed)) ^ 0x9E37_79B9_7F4A_7C15
        func nextUnit() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF)
        }
        self.particles = (0..<count).map { _ in
            Particle(
                angle: nextUnit() * 2 * Double.pi,
                speedFactor: 0.45 + nextUnit() * 0.75,
                spin: nextUnit() * 360.0,
                side: 4.0 + nextUnit() * 7.0,
                pick: nextUnit()
            )
        }
    }

    var body: some View {
        if !clock.reduceMotion && !colors.isEmpty {
            Canvas { ctx, size in
                let t = (clock.elapsedMs - Double(at)) / 1_000.0
                guard t >= 0, t <= Self.burstSeconds else { return }
                let norm = t / Self.burstSeconds
                let fade = 1 - norm * norm
                let reach = min(size.width, size.height) * 0.5
                let gravity = reach * 0.9
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)

                for part in particles {
                    let speed = part.speedFactor * reach * 1.7
                    let drag = 1 - exp(-t * 3.2)
                    let x = center.x + cos(part.angle) * speed * drag / 3.2
                    let y = center.y + sin(part.angle) * speed * drag / 3.2 + gravity * t * t * 0.5
                    let colorIndex = min(colors.count - 1, max(0, Int(part.pick * Double(colors.count))))
                    let tint = colors[colorIndex].opacity(fade)

                    if part.pick > 0.5 {
                        ctx.drawLayer { layer in
                            layer.translateBy(x: x, y: y)
                            layer.rotate(by: .degrees(part.spin + t * 540.0))
                            let rect = CGRect(x: -part.side * 0.5, y: -part.side * 0.25, width: part.side, height: part.side * 0.5)
                            layer.fill(Path(rect), with: .color(tint))
                        }
                    } else {
                        let r = part.side / 2.6
                        let circle = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                        ctx.fill(circle, with: .color(tint))
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
