// Animated REPLAY'26 split-flap pill shown beside the BitChord wave mark on Home.

import BitChordCore
import SwiftUI
import Theming

/// Compact `REPLAY'XX ▶` pill beside Home's wave mark that opens Replay stories (`ReplayYearButton.kt`).
struct ReplayYearButton: View {
    let badge: ReplayYearBadge
    var height: CGFloat = 22
    let onOpen: () -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tintModel = ArtworkTintModel(cache: .shared)
    @State private var pressScale: CGFloat = 1
    @Environment(\.scenePhase) private var scenePhase
    @State private var appeared = false
    @State private var visible = false
    @State private var holding = false
    @State private var cycleStart = Date.timeIntervalSinceReferenceDate

    private static let fallbackFill = Color(red: 0xE5 / 255, green: 0x24 / 255, blue: 0x3B / 255)
    private static let glyphStagger = 0.045
    private static let glyphDuration = 0.380
    private static let playDuration = 0.300
    private static let outStagger = 0.030
    private static let outDuration = 0.240
    private static let loopPause = 5.0

    private var glyphs: [String] {
        let suffix = String(format: "%02d", badge.year % 100)
        return ("REPLAY'\(suffix)").map(String.init)
    }

    private var paused: Bool {
        settings.reduceAnimation || reduceMotion
    }

    private var fill: Color {
        let url = badge.artworkUrl.flatMap { Artwork.resized($0, to: ArtworkSize.row) }.flatMap(URL.init(string:))
        guard let seed = tintModel.currentSeed(for: url) else {
            return Self.fallbackFill
        }
        return Self.pillColor(from: seed.palette(dark: true))
    }

    var body: some View {
        let letters = Array(glyphs.enumerated())
        let count = letters.count
        let fillColor = fill
        let active = appeared && visible && scenePhase == .active && !paused
        let inTotal = Double(count) * Self.glyphStagger + Self.glyphDuration + Self.playDuration
        let outTotal = Double(count) * Self.outStagger + Self.outDuration
        let cyclePeriod = inTotal + Self.loopPause + outTotal

        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !active || holding)) { context in
            let elapsed = context.date.timeIntervalSinceReferenceDate - cycleStart
            let cyclePos = !active || holding ? inTotal : max(0, elapsed).truncatingRemainder(dividingBy: cyclePeriod)
            let inTime = min(cyclePos, inTotal)
            let outTime = cyclePos > (inTotal + Self.loopPause)
                ? (cyclePos - inTotal - Self.loopPause)
                : 0

            Button {
                Haptics.shared.play(.tap)
                onOpen()
            } label: {
                HStack(spacing: 0.5) {
                    ForEach(letters, id: \.offset) { index, glyph in
                        let dir: CGFloat = (index % 2 == 0) ? -1 : 1
                        let p = Self.window(inTime, start: Double(index) * Self.glyphStagger, duration: Self.glyphDuration)
                        let q = Self.window(outTime, start: Double(index) * Self.outStagger, duration: Self.outDuration)
                        let span = height * 1.15
                        let yOffset = dir * span * (1 - Self.backOut(p)) - dir * span * q * q
                        Text(glyph)
                            .font(.system(size: height * 0.50, weight: .black))
                            .foregroundStyle(.white)
                            .offset(y: yOffset)
                    }
                    let pPlay = Self.window(inTime, start: Double(count) * Self.glyphStagger + Self.glyphDuration / 2, duration: Self.playDuration)
                    let qPlay = Self.window(outTime, start: 0, duration: Self.outDuration)
                    let playScale = (0.6 + 0.4 * Self.backOut(pPlay)) * (1 - qPlay)
                    let playAlpha = min(1, pPlay * 2) * (1 - qPlay)
                    Image(systemName: "play.fill")
                        .font(.system(size: height * 0.42, weight: .bold))
                        .foregroundStyle(.white)
                        .scaleEffect(playScale)
                        .opacity(playAlpha)
                        .padding(.leading, height * 0.16)
                }
                .padding(.leading, height * 0.42)
                .padding(.trailing, height * 0.30)
                .frame(height: height)
                .background(fillColor, in: Capsule(style: .continuous))
                .clipShape(Capsule(style: .continuous))
                .scaleEffect(pressScale)
            }
            .buttonStyle(.plain)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        withAnimation(.easeOut(duration: 0.12)) { pressScale = 0.96 }
                    }
                    .onEnded { _ in
                        withAnimation(.easeOut(duration: 0.12)) { pressScale = 1.0 }
                    }
            )
            .accessibilityLabel(badge.contentDescription)
            .accessibilityIdentifier("home.replayYear")
        }
        .onAppear { appeared = true }
        .onDisappear { appeared = false }
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.frame(in: .scrollView).maxY > 0
        } action: { visible = $0 }
        .task(id: active) {
            guard active else { return }
            // During the five-second hold no glyph moves. Wake at the exit animation.
            while !Task.isCancelled {
                let phase = (Date.timeIntervalSinceReferenceDate - cycleStart)
                    .truncatingRemainder(dividingBy: cyclePeriod)
                let end = inTotal + Self.loopPause
                holding = phase >= inTotal && phase < end
                let next = phase < inTotal ? inTotal : (holding ? end : cyclePeriod + inTotal)
                do { try await Task.sleep(for: .seconds(next - phase)) }
                catch { return }
            }
        }
        .task(id: badge.artworkUrl) {
            let url = badge.artworkUrl.flatMap { Artwork.resized($0, to: ArtworkSize.row) }.flatMap(URL.init(string:))
            await tintModel.load(url, artPixels: ArtworkSize.row)
        }
    }

    private static func window(_ t: Double, start: Double, duration: Double) -> CGFloat {
        CGFloat(min(max((t - start) / duration, 0), 1))
    }

    private static func backOut(_ x: CGFloat) -> CGFloat {
        let c1: CGFloat = 1.9
        let c3 = c1 + 1
        let y = x - 1
        return 1 + c3 * y * y * y + c1 * y * y
    }

    private static func pillColor(from palette: ArtworkPalette) -> Color {
        let candidates = [palette.accent.color, palette.wash.color, palette.elevated.color]
        var bestHSL: (h: CGFloat, s: CGFloat, l: CGFloat)?
        var bestScore: CGFloat = -1

        for color in candidates {
            let ui = UIColor(color)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { continue }
            let hsl = Self.hsl(r: r, g: g, b: b)
            let score = hsl.s * (1 - abs(hsl.l - 0.5))
            if score > bestScore {
                bestScore = score
                bestHSL = hsl
            }
        }
        guard let picked = bestHSL, picked.s > 0.08 else { return fallbackFill }
        let sat = min(max(picked.s, 0.55), 0.85)
        let fill = Self.color(h: picked.h, s: sat, l: 0.40)
        if ThemeColor.white.contrastRatio(over: fill) >= 4.5 { return fill.color }
        // At 0.25 even the brightest allowed yellow stays below 0.184 luminance.
        return Self.color(h: picked.h, s: sat, l: 0.25).color
    }

    private static func hsl(r: CGFloat, g: CGFloat, b: CGFloat) -> (h: CGFloat, s: CGFloat, l: CGFloat) {
        let mx = max(r, max(g, b))
        let mn = min(r, min(g, b))
        let l = (mx + mn) / 2
        if mx == mn { return (0, 0, l) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        let rawH: CGFloat
        if mx == r {
            rawH = (g - b) / d + (g < b ? 6 : 0)
        } else if mx == g {
            rawH = (b - r) / d + 2
        } else {
            rawH = (r - g) / d + 4
        }
        let hue = (rawH * 60 + 360).truncatingRemainder(dividingBy: 360)
        return (hue, s, l)
    }

    private static func color(h: CGFloat, s: CGFloat, l: CGFloat) -> ThemeColor {
        let c = (1 - abs(2 * l - 1)) * s
        let x = c * (1 - abs((h / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c / 2
        let (r1, g1, b1): (CGFloat, CGFloat, CGFloat) = switch h {
        case 0..<60: (c, x, 0)
        case 60..<120: (x, c, 0)
        case 120..<180: (0, c, x)
        case 180..<240: (0, x, c)
        case 240..<300: (x, 0, c)
        default: (c, 0, x)
        }
        return ThemeColor(red: r1 + m, green: g1 + m, blue: b1 + m)
    }
}
