// Custom SwiftUI Canvas and blurred backdrop artwork for Home's Top Picks and Find Your Mood tiles.

import BitChordCore
import Canvas
import SwiftUI

/// The BitChord 3-arc wave mark rendered at crisp vector quality (`ic_logo`, `730:484` aspect).
struct WaveMark: View {
    var height: CGFloat = 15
    var tint: Color = .white

    static let aspectRatio: CGFloat = 730.0 / 484.0

    var body: some View {
        Image(decorative: "bch-logo")
            .renderingMode(.template)
            .resizable()
            .aspectRatio(Self.aspectRatio, contentMode: .fit)
            .frame(height: height)
            .foregroundStyle(tint)
            .accessibilityHidden(true)
    }
}

// MARK: - Release & Featured Portrait Cards

/// Latest Release / New Release Mix artwork: full cover dissolving into a blurred lower backdrop behind the caption.
struct TopPickReleaseArt: View {
    let artworkUrl: String?
    let canvas: CanvasArtwork?
    let animateCanvas: Bool
    let pausedForScroll: Bool

    @State private var renderedClip: String?

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            ZStack(alignment: .top) {
                Color.black

                // Blurred lower backdrop extension matching Android's `ReleaseArt`.
                ArtworkImage(croppedArtworkURL(artworkUrl, width: ArtworkSize.card), pixels: ArtworkSize.card, cornerRadius: 0)
                    .frame(width: w, height: proxy.size.height * 0.46)
                    .blur(radius: 32, opaque: true)
                    .frame(maxHeight: .infinity, alignment: .bottom)

                // Darkening readability wash toward caption foot.
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.56),
                        .init(color: .black.opacity(0.14), location: 0.68),
                        .init(color: .black.opacity(0.46), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // Sharp square cover at top whose lower 22% fades into the blurred backdrop.
                ArtworkImage(croppedArtworkURL(artworkUrl, width: ArtworkSize.header), pixels: ArtworkSize.header, cornerRadius: 0)
                    .frame(width: w, height: w)
                    .overlay {
                        if let canvas, animateCanvas {
                            PlayerCanvasView(
                                canvas: canvas,
                                isPlaying: true,
                                pausedForTransition: pausedForScroll,
                                onRenderedChange: { rendered in
                                    if rendered { renderedClip = canvas.url }
                                    else if renderedClip == canvas.url { renderedClip = nil }
                                }
                            )
                            .opacity(renderedClip == canvas.url ? 1 : 0)
                            .animation(.easeOut(duration: 0.32), value: renderedClip)
                        }
                    }
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0.78),
                                .init(color: .clear, location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
        }
    }
}

/// Full 3:4 portrait artist photo with optional motion loop and darkened lower third for readable text.
struct TopPickArtistPortraitArt: View {
    let artworkUrl: String?
    let canvas: CanvasArtwork?
    let animateCanvas: Bool
    let pausedForScroll: Bool

    var body: some View {
        ZStack {
            Color(.secondarySystemBackground)
            ArtworkImage(
                url: croppedArtworkURL(artworkUrl, width: ArtworkSize.header * 3 / 4, height: ArtworkSize.header)
                    .flatMap(URL.init(string:)),
                pixels: ArtworkSize.header,
                cornerRadius: 0
            )
            if let canvas, animateCanvas {
                PlayerCanvasView(
                    canvas: canvas,
                    isPlaying: true,
                    pausedForTransition: pausedForScroll
                )
            }
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.45),
                    .init(color: .black.opacity(0.45), location: 0.72),
                    .init(color: .black.opacity(0.82), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

// MARK: - Artist Collage Card

struct CollagePalette {
    let top: Color
    let bottom: Color
    let eyebrow: Color

    static let all: [CollagePalette] = [
        CollagePalette(top: Color(hex: 0x8F3F00), bottom: Color(hex: 0xFF6A0F), eyebrow: Color(hex: 0xFFC48A)),
        CollagePalette(top: Color(hex: 0x2D8A20), bottom: Color(hex: 0x4FD22C), eyebrow: Color(hex: 0xCBFFA3)),
        CollagePalette(top: Color(hex: 0x173E9E), bottom: Color(hex: 0x2F7BFF), eyebrow: Color(hex: 0xC0D8FF)),
        CollagePalette(top: Color(hex: 0x4A1E99), bottom: Color(hex: 0x8A4BFF), eyebrow: Color(hex: 0xDCC8FF)),
        CollagePalette(top: Color(hex: 0x0B6E6E), bottom: Color(hex: 0x14B8A6), eyebrow: Color(hex: 0xB5FFF3)),
        CollagePalette(top: Color(hex: 0x8E1426), bottom: Color(hex: 0xF0364F), eyebrow: Color(hex: 0xFFC4CC)),
    ]

    static func forName(_ name: String) -> CollagePalette {
        let hash = MoodColor.javaHashCode(name) & Int32.max
        return all[Int(hash) % all.count]
    }
}

/// Multi-circle artist collage over a vivid gradient (`ArtistCollageArt`).
struct ArtistCollageArt: View {
    let images: [String]
    let palette: CollagePalette

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let slots: [(cx: CGFloat, cy: CGFloat, d: CGFloat)] = switch images.count {
            case 0: []
            case 1: [(0.50, 0.34, 0.66)]
            case 2: [(0.40, 0.28, 0.60), (0.72, 0.52, 0.36)]
            default: [(0.37, 0.257, 0.594), (0.76, 0.48, 0.333), (0.457, 0.608, 0.29)]
            }

            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [palette.top, palette.bottom],
                    startPoint: .top,
                    endPoint: .bottom
                )

                ForEach(Array(zip(slots, images).enumerated()), id: \.offset) { _, entry in
                    let (slot, url) = entry
                    let diameter = w * slot.d
                    let px = slot.d > 0.5 ? ArtworkSize.header : ArtworkSize.card
                    ArtworkImage(croppedArtworkURL(url, width: px), pixels: px, cornerRadius: 0)
                        .frame(width: diameter, height: diameter)
                        .background(Color.black.opacity(0.18))
                        .clipShape(Circle())
                        .position(x: w * slot.cx, y: h * slot.cy)
                }
            }
        }
    }
}

// MARK: - Personal & Discovery Vector Stations

/// Warm coral/pink folded-chevron station graphic (`PersonalStationArt`).
struct PersonalStationArt: View {
    let animate: Bool

    private static let layers: [(rest: CGFloat, deep: Color, light: Color)] = [
        (1.00, Color(hex: 0xFE5E83), Color(hex: 0xFA6196)),
        (0.66, Color(hex: 0xFE5065), Color(hex: 0xFC657C)),
        (0.43, Color(hex: 0xFB594C), Color(hex: 0xFC776D)),
        (0.21, Color(hex: 0xFB6729), Color(hex: 0xF98A48)),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: animate ? (1.0 / 30.0) : nil, paused: !animate)) { context in
            let phase: CGFloat = animate
                ? CGFloat(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 9.0) / 9.0)
                : 0
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                let bgShading = GraphicsContext.Shading.linearGradient(
                    Gradient(stops: [
                        .init(color: Color(hex: 0xF7334F), location: 0.0),
                        .init(color: Color(hex: 0xFA6094), location: 0.38),
                        .init(color: Color(hex: 0xF02A4A), location: 0.75),
                        .init(color: Color(hex: 0xEE213D), location: 1.0),
                    ]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: w, y: 0)
                )
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: bgShading)

                for (index, layer) in Self.layers.enumerated() {
                    let waveVal = sin(2 * CGFloat.pi * (phase + CGFloat(index) * 0.19))
                    let tip = index == 0 ? layer.rest : layer.rest + 0.07 * waveVal
                    var path = Path()
                    path.move(to: .zero)
                    path.addLine(to: CGPoint(x: w * tip, y: h / 2))
                    path.addLine(to: CGPoint(x: 0, y: h))
                    path.closeSubpath()

                    let shading = GraphicsContext.Shading.linearGradient(
                        Gradient(colors: [layer.deep, layer.light]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: w * layer.rest, y: 0)
                    )
                    ctx.fill(path, with: shading)
                }
            }
        }
    }
}

/// Violet chevron with sweeping indigo/blue/teal prism shards (`DiscoveryStationArt`).
struct DiscoveryStationArt: View {
    let animate: Bool

    private static let edges: [CGFloat] = [0.0, 0.24, 0.44, 0.62, 0.78, 0.91, 1.02]
    private static let topColors = [
        Color(hex: 0x3A2496), Color(hex: 0x2F4FB0), Color(hex: 0x3B30A0),
        Color(hex: 0x2E7FB8), Color(hex: 0x27988A), Color(hex: 0x3C8DA8),
    ]
    private static let bottomColors = [
        Color(hex: 0x3A2496), Color(hex: 0x333EA4), Color(hex: 0x2F62B6),
        Color(hex: 0x288B99), Color(hex: 0x3477BA), Color(hex: 0x42A296),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: animate ? (1.0 / 30.0) : nil, paused: !animate)) { context in
            let phase: CGFloat = animate
                ? CGFloat(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 9.0) / 9.0)
                : 0
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                let bg = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [Color(hex: 0x2A869F), Color(hex: 0x3477BA)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: w, y: h)
                )
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: bg)

                func drawFan(edgeY: CGFloat, colors: [Color], offset: CGFloat) {
                    var previous = Self.edges[0]
                    for i in 1..<Self.edges.count {
                        let rest = Self.edges[i]
                        let waveVal = sin(2 * CGFloat.pi * (phase + offset + CGFloat(i) * 0.11))
                        let edge = i == Self.edges.count - 1 ? rest : rest + 0.06 * waveVal
                        var path = Path()
                        path.move(to: CGPoint(x: w, y: h / 2))
                        path.addLine(to: CGPoint(x: w * previous, y: edgeY))
                        path.addLine(to: CGPoint(x: w * edge, y: edgeY))
                        path.closeSubpath()

                        let base = colors[(i - 1) % colors.count]
                        let midX = w * (Self.edges[i - 1] + Self.edges[i]) / 2
                        let shading = GraphicsContext.Shading.linearGradient(
                            Gradient(colors: [base.blended(with: .white, fraction: 0.10), base]),
                            startPoint: CGPoint(x: w, y: h / 2),
                            endPoint: CGPoint(x: midX, y: edgeY)
                        )
                        ctx.fill(path, with: shading)
                        previous = edge
                    }
                }

                drawFan(edgeY: 0, colors: Self.topColors, offset: 0)
                drawFan(edgeY: h, colors: Self.bottomColors, offset: 0.5)

                var arrow = Path()
                arrow.move(to: .zero)
                arrow.addLine(to: CGPoint(x: w, y: h / 2))
                arrow.addLine(to: CGPoint(x: 0, y: h))
                arrow.closeSubpath()
                ctx.fill(
                    arrow,
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: Color(hex: 0x502798), location: 0.0),
                            .init(color: Color(hex: 0x421C88), location: 0.55),
                            .init(color: Color(hex: 0x4A2292), location: 1.0),
                        ]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: w, y: 0)
                    )
                )

                let inner = 0.08 + 0.04 * sin(2 * CGFloat.pi * (phase + 0.25))
                var innerArrow = Path()
                innerArrow.move(to: CGPoint(x: 0, y: h * inner))
                innerArrow.addLine(to: CGPoint(x: w * (0.9 - inner), y: h / 2))
                innerArrow.addLine(to: CGPoint(x: 0, y: h * (1 - inner)))
                innerArrow.closeSubpath()
                ctx.fill(innerArrow, with: .color(Color(hex: 0x3C1981).opacity(0.35)))
            }
        }
    }
}

// MARK: - Mood Emblem Styling & Artwork

struct MoodArtStyle {
    let background: Color
    let stroke: Color
    let periodSeconds: Double
    let eyebrow: Color

    static func forMood(_ mood: TopPickMood) -> MoodArtStyle {
        func style(_ bg: UInt32, _ stroke: UInt32, _ ms: Int, eyebrow: UInt32? = nil) -> MoodArtStyle {
            let bgColor = Color(hex: bg)
            let strokeColor = Color(hex: stroke)
            let eye = eyebrow.map(Color.init(hex:)) ?? strokeColor.blended(with: .white, fraction: 0.35)
            return MoodArtStyle(background: bgColor, stroke: strokeColor, periodSeconds: Double(ms) / 1000.0, eyebrow: eye)
        }
        switch mood {
        case .energy: return style(0x1EBD38, 0xE2F6A2, 3_000, eyebrow: 0xE8FF9C)
        case .relax: return style(0x31AFF3, 0xB4E9FF, 5_600, eyebrow: 0xD6F3FF)
        case .feelingBlue: return style(0x253AB2, 0x6CC4FF, 3_700, eyebrow: 0xA9DBFF)
        case .feelGood: return style(0xF2A900, 0xFFE8A0, 4_000, eyebrow: 0xFFF27A)
        case .focus: return style(0xF28400, 0xFFD6A4, 3_600, eyebrow: 0xFFE2B8)
        case .heartbreak: return style(0xEA3520, 0xFFA690, 2_700, eyebrow: 0xFFC9BC)
        case .love: return style(0xF34CA0, 0xFFB8DC, 1_700, eyebrow: 0xFFD0EA)
        case .afterHours: return style(0x3A1F78, 0xC9B6FF, 4_500)
        case .aloneTime: return style(0x2C6E8C, 0xA9E2F5, 4_000)
        case .chill: return style(0x138A86, 0xA6F0E6, 5_000)
        case .commuting: return style(0x17855F, 0xA8EFD0, 2_400)
        case .eatingCooking: return style(0xD9621A, 0xFFD3A8, 3_200)
        case .evening: return style(0x2A3A8C, 0xB8C6FF, 6_000)
        case .fitness: return style(0x8DB014, 0xEFFFA8, 2_000)
        case .gaming: return style(0x239A2A, 0xB8FFB0, 6_000)
        case .home: return style(0x0E8A6C, 0xA8F2DB, 4_000)
        case .morning: return style(0xF08C1A, 0xFFE2A6, 5_000)
        case .motivation: return style(0xC01E4A, 0xFFB3C6, 1_800)
        case .outdoors: return style(0x4C8A1E, 0xD4F5A8, 6_000)
        case .party: return style(0xC2287A, 0xFFC0E0, 3_000)
        case .sleep: return style(0x26266E, 0xC2C6FF, 4_500)
        case .social: return style(0xE0507A, 0xFFD0DE, 3_000)
        case .sports: return style(0x1C6CD0, 0xB8D8FF, 3_000)
        case .summertime: return style(0xFF8C00, 0xFFE6A8, 8_000)
        case .holiday: return style(0xC62828, 0xFFC8C8, 8_000)
        case .weekend: return style(0x7A3CC2, 0xE2CCFF, 2_400)
        case .wellbeing: return style(0x36A98A, 0xC6F7E6, 5_000)
        case .work: return style(0x3E63C9, 0xC4D2FF, 2_000)
        }
    }
}

/// Custom vector stroke emblem mood tile for both Top Picks (3:4 portrait) and Find Your Mood (1:1 tile).
struct MoodArt: View {
    let mood: TopPickMood
    var square = false
    var animate = false

    private var style: MoodArtStyle { MoodArtStyle.forMood(mood) }

    var body: some View {
        TimelineView(.animation(minimumInterval: animate ? (1.0 / 30.0) : nil, paused: !animate)) { context in
            let phase: CGFloat = animate
                ? CGFloat(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: style.periodSeconds) / style.periodSeconds)
                : mood.restingPhase

            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(style.background))
                let w = size.width
                let h = size.height
                let side = square ? w * 0.70 : min(w * 0.84, h * 0.62)
                let frame = EmblemFrame(
                    left: (w - side) / 2,
                    top: square ? (h - side) / 2 : h * 0.37 - side / 2,
                    side: side
                )
                let lineWidth: CGFloat = square ? 2.0 : 2.5
                let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                drawEmblem(in: &ctx, mood: mood, f: frame, phase: phase, color: style.stroke, stroke: stroke)
            }
        }
    }
}

private struct EmblemFrame {
    let left: CGFloat
    let top: CGFloat
    let side: CGFloat

    func x(_ f: CGFloat) -> CGFloat { left + side * f }
    func y(_ f: CGFloat) -> CGFloat { top + side * f }
    func at(_ px: CGFloat, _ py: CGFloat) -> CGPoint { CGPoint(x: x(px), y: y(py)) }
    var center: CGPoint { at(0.5, 0.5) }
}

private func moodWave(_ phase: CGFloat, _ offset: CGFloat) -> CGFloat {
    sin(2 * CGFloat.pi * (phase + offset))
}

private func edgeFade(_ share: CGFloat) -> CGFloat {
    if share > 0.85 { return min(max((1 - share) / 0.15, 0), 1) }
    if share < 0.15 { return min(max(share / 0.15, 0), 1) }
    return 1
}

private func easeInOut(_ t: CGFloat) -> CGFloat {
    0.5 - 0.5 * cos(CGFloat.pi * min(max(t, 0), 1))
}

private func drawEmblem(
    in ctx: inout GraphicsContext,
    mood: TopPickMood,
    f: EmblemFrame,
    phase: CGFloat,
    color: Color,
    stroke: StrokeStyle
) {
    let side = f.side
    let tau = 2 * CGFloat.pi

    switch mood {
    case .energy:
        let path = boltPath(f)
        let t = (phase - 0.28) / 0.26
        let flash = (t >= 0 && t <= 1) ? sin(CGFloat.pi * t) : 0
        if flash > 0 {
            ctx.drawLayer { layer in
                layer.translateBy(x: side * 0.07 * flash, y: 0)
                layer.stroke(path, with: .color(color.opacity(0.55 * flash)), style: stroke)
            }
            ctx.drawLayer { layer in
                layer.translateBy(x: -side * 0.05 * flash, y: 0)
                layer.stroke(path, with: .color(color.opacity(0.35 * flash)), style: stroke)
            }
        }
        ctx.stroke(path, with: .color(color), style: stroke)

    case .relax:
        let stones: [(cy: CGFloat, w: CGFloat, h: CGFloat)] = [
            (0.17, 0.44, 0.18), (0.38, 0.68, 0.28), (0.66, 0.84, 0.36),
        ]
        for (idx, stone) in stones.enumerated() {
            let sway = moodWave(phase, CGFloat(idx) * 0.22)
            let center = CGPoint(x: f.x(0.5 + 0.015 * sway), y: f.y(stone.cy))
            let rect = CGRect(
                x: center.x - side * stone.w / 2,
                y: center.y - side * stone.h / 2,
                width: side * stone.w,
                height: side * stone.h
            )
            ctx.drawLayer { layer in
                layer.translateBy(x: center.x, y: center.y)
                layer.rotate(by: .degrees(4 * sway))
                layer.translateBy(x: -center.x, y: -center.y)
                layer.stroke(Path(ellipseIn: rect), with: .color(color), style: stroke)
            }
        }

    case .feelingBlue:
        let full = spiralPath(f)
        let from: CGFloat
        let to: CGFloat
        if phase < 0.35 {
            from = 0; to = 1
        } else if phase < 0.80 {
            from = easeInOut((phase - 0.35) / 0.45); to = 1
        } else {
            from = 0; to = easeInOut((phase - 0.80) / 0.20)
        }
        if to > from {
            ctx.stroke(full.trimmedPath(from: from, to: to), with: .color(color), style: stroke)
        }

    case .feelGood:
        let star = fourPointStarPath(f)
        let pulse = 0.9 + 0.1 * (0.5 + 0.5 * cos(tau * phase))
        ctx.drawLayer { layer in
            layer.translateBy(x: f.center.x, y: f.center.y)
            layer.rotate(by: .degrees(8 * moodWave(phase, 0)))
            layer.scaleBy(x: pulse, y: pulse)
            layer.translateBy(x: -f.center.x, y: -f.center.y)
            layer.stroke(star, with: .color(color), style: stroke)
        }

    case .focus:
        for i in 0..<4 {
            let share = (CGFloat(i + 1) - phase) / 4
            let r = side * 0.5 * share
            let rect = CGRect(x: f.center.x - r, y: f.center.y - r, width: r * 2, height: r * 2)
            ctx.stroke(Path(ellipseIn: rect), with: .color(color.opacity(edgeFade(share))), style: stroke)
        }

    case .heartbreak:
        let heart = heartPath(f)
        let dash = side * 0.075
        let gap = side * 0.055
        let dashedStroke = StrokeStyle(
            lineWidth: stroke.lineWidth,
            lineCap: .round,
            lineJoin: .round,
            dash: [dash, gap],
            dashPhase: phase * (dash + gap) * 2
        )
        ctx.stroke(heart, with: .color(color), style: dashedStroke)

    case .love:
        let heart = heartPath(f)
        func bump(_ at: CGFloat) -> CGFloat {
            let d = (phase - at) / 0.06
            return exp(-d * d)
        }
        let beat = 1 + 0.07 * (bump(0.15) + 0.7 * bump(0.38))
        ctx.drawLayer { layer in
            layer.translateBy(x: f.center.x, y: f.center.y)
            layer.scaleBy(x: beat, y: beat)
            layer.translateBy(x: -f.center.x, y: -f.center.y)
            layer.stroke(heart, with: .color(color), style: stroke)
        }

    case .afterHours:
        ctx.stroke(crescentPath(f), with: .color(color), style: stroke)
        let stars: [(CGFloat, CGFloat, CGFloat)] = [(0.80, 0.22, 0.07), (0.86, 0.58, 0.05), (0.68, 0.82, 0.04)]
        for (idx, item) in stars.enumerated() {
            let twinkle = 0.25 + 0.75 * (0.5 + 0.5 * moodWave(phase, CGFloat(idx) / 3))
            ctx.stroke(sparklePath(center: f.at(item.0, item.1), r: side * item.2), with: .color(color.opacity(twinkle)), style: stroke)
        }

    case .aloneTime:
        let center = f.at(0.5, 0.55)
        for i in 0..<4 {
            let share = (CGFloat(i) + phase) / 4
            let rx = side * 0.5 * share
            let rect = CGRect(x: center.x - rx, y: center.y - rx * 0.42, width: rx * 2, height: rx * 0.84)
            ctx.stroke(Path(ellipseIn: rect), with: .color(color.opacity(edgeFade(share))), style: stroke)
        }

    case .chill:
        ctx.drawLayer { layer in
            layer.clip(to: Path(CGRect(x: f.left, y: f.top, width: side, height: side)))
            for (row, yPos) in ([0.32, 0.50, 0.68] as [CGFloat]).enumerated() {
                var p = Path()
                for k in 0...60 {
                    let u = CGFloat(k) / 60
                    let py = yPos + 0.05 * sin(tau * (u / 0.33 - phase - CGFloat(row) * 0.15))
                    let pt = f.at(u, py)
                    if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                layer.stroke(p, with: .color(color), style: stroke)
            }
        }

    case .commuting:
        var road = Path()
        road.move(to: f.at(0.06, 0.95)); road.addLine(to: f.at(0.44, 0.14))
        road.move(to: f.at(0.94, 0.95)); road.addLine(to: f.at(0.56, 0.14))
        road.move(to: f.at(0.15, 0.14)); road.addLine(to: f.at(0.85, 0.14))
        ctx.stroke(road, with: .color(color), style: stroke)
        for k in 0..<5 {
            let u = (CGFloat(k) / 5 + phase).truncatingRemainder(dividingBy: 1)
            let y0 = 0.18 + 0.77 * u * u
            let y1 = min(y0 + 0.02 + 0.08 * u, 0.95)
            var dash = Path()
            dash.move(to: f.at(0.5, y0))
            dash.addLine(to: f.at(0.5, y1))
            ctx.stroke(dash, with: .color(color.opacity(edgeFade(u))), style: stroke)
        }

    case .eatingCooking:
        var bowl = Path()
        bowl.addArc(center: f.at(0.5, 0.60), radius: side * 0.36, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
        bowl.move(to: f.at(0.05, 0.60)); bowl.addLine(to: f.at(0.95, 0.60))
        ctx.stroke(bowl, with: .color(color), style: stroke)
        for (idx, xBase) in ([0.36, 0.50, 0.64] as [CGFloat]).enumerated() {
            let rise = (phase + CGFloat(idx) / 3).truncatingRemainder(dividingBy: 1)
            var p = Path()
            for k in 0...24 {
                let u = CGFloat(k) / 24
                let px = xBase + 0.035 * sin(tau * (u * 1.2 + rise))
                let py = 0.50 - 0.30 * u - 0.10 * rise
                if k == 0 { p.move(to: f.at(px, py)) } else { p.addLine(to: f.at(px, py)) }
            }
            ctx.stroke(p, with: .color(color.opacity(sin(CGFloat.pi * rise))), style: stroke)
        }

    case .evening:
        let horizon: CGFloat = 0.62
        let sink = 0.10 * (0.5 - 0.5 * cos(tau * phase))
        ctx.drawLayer { layer in
            layer.clip(to: Path(CGRect(x: f.left - side, y: f.top - side, width: side * 3, height: f.y(horizon) - (f.top - side))))
            let sunCenter = f.at(0.5, horizon - 0.02 + sink)
            let r = side * 0.26
            layer.stroke(Path(ellipseIn: CGRect(x: sunCenter.x - r, y: sunCenter.y - r, width: r * 2, height: r * 2)), with: .color(color), style: stroke)
        }
        var lines = Path()
        lines.move(to: f.at(0.04, horizon)); lines.addLine(to: f.at(0.96, horizon))
        lines.move(to: f.at(0.20, horizon + 0.11)); lines.addLine(to: f.at(0.80, horizon + 0.11))
        lines.move(to: f.at(0.36, horizon + 0.22)); lines.addLine(to: f.at(0.64, horizon + 0.22))
        ctx.stroke(lines, with: .color(color), style: stroke)

    case .fitness:
        let pts: [(CGFloat, CGFloat)] = [
            (0, 0.55), (0.28, 0.55), (0.36, 0.42), (0.44, 0.76), (0.52, 0.18), (0.60, 0.84), (0.67, 0.55), (1.0, 0.55),
        ]
        var trace = Path()
        for (i, pt) in pts.enumerated() {
            if i == 0 { trace.move(to: f.at(pt.0, pt.1)) } else { trace.addLine(to: f.at(pt.0, pt.1)) }
        }
        ctx.stroke(trace, with: .color(color.opacity(0.30)), style: stroke)
        let head = min(phase * 1.4, 1.0)
        let tail = max(phase * 1.4 - 0.45, 0.0)
        if head > tail {
            ctx.stroke(trace.trimmedPath(from: tail, to: head), with: .color(color), style: stroke)
        }

    case .gaming:
        for (idx, frac) in ([0.90, 0.62, 0.34] as [CGFloat]).enumerated() {
            let turn = (idx % 2 == 0 ? 1.0 : -1.0) * phase * 90
            let boxSide = side * frac
            let rect = CGRect(x: f.center.x - boxSide / 2, y: f.center.y - boxSide / 2, width: boxSide, height: boxSide)
            ctx.drawLayer { layer in
                layer.translateBy(x: f.center.x, y: f.center.y)
                layer.rotate(by: .degrees(turn))
                layer.translateBy(x: -f.center.x, y: -f.center.y)
                layer.stroke(Path(rect), with: .color(color), style: stroke)
            }
        }

    case .home:
        let pts: [(CGFloat, CGFloat)] = [
            (0.50, 0.10), (0.94, 0.50), (0.82, 0.50), (0.82, 0.92), (0.18, 0.92), (0.18, 0.50), (0.06, 0.50),
        ]
        var house = Path()
        for (i, pt) in pts.enumerated() {
            if i == 0 { house.move(to: f.at(pt.0, pt.1)) } else { house.addLine(to: f.at(pt.0, pt.1)) }
        }
        house.closeSubpath()
        ctx.stroke(house, with: .color(color), style: stroke)
        let door = CGRect(x: f.x(0.41), y: f.y(0.66), width: side * 0.18, height: side * 0.26)
        ctx.stroke(Path(door), with: .color(color), style: stroke)
        let windowRect = CGRect(x: f.x(0.27), y: f.y(0.56), width: side * 0.10, height: side * 0.10)
        let glow = 0.5 + 0.5 * moodWave(phase, 0)
        ctx.fill(Path(windowRect), with: .color(color.opacity(0.15 + 0.45 * glow)))
        ctx.stroke(Path(windowRect), with: .color(color), style: stroke)

    case .morning:
        let horizon: CGFloat = 0.72
        let sun = f.at(0.5, horizon - 0.03 - 0.05 * (0.5 + 0.5 * moodWave(phase, 0)))
        ctx.drawLayer { layer in
            layer.clip(to: Path(CGRect(x: f.left - side, y: f.top - side, width: side * 3, height: f.y(horizon) - (f.top - side))))
            let r = side * 0.20
            layer.stroke(Path(ellipseIn: CGRect(x: sun.x - r, y: sun.y - r, width: r * 2, height: r * 2)), with: .color(color), style: stroke)
            var rays = Path()
            for k in 0..<9 {
                let angle = CGFloat.pi + (CGFloat(k) + 0.5) * CGFloat.pi / 9 + phase * 0.35
                rays.move(to: CGPoint(x: sun.x + side * 0.28 * cos(angle), y: sun.y + side * 0.28 * sin(angle)))
                rays.addLine(to: CGPoint(x: sun.x + side * 0.38 * cos(angle), y: sun.y + side * 0.38 * sin(angle)))
            }
            layer.stroke(rays, with: .color(color), style: stroke)
        }
        var line = Path()
        line.move(to: f.at(0.04, horizon)); line.addLine(to: f.at(0.96, horizon))
        ctx.stroke(line, with: .color(color), style: stroke)

    case .motivation:
        for k in 0..<3 {
            let u = (CGFloat(k) / 3 + phase).truncatingRemainder(dividingBy: 1)
            let yPos = 0.82 - 0.66 * u
            var p = Path()
            p.move(to: f.at(0.22, yPos + 0.17))
            p.addLine(to: f.at(0.50, yPos))
            p.addLine(to: f.at(0.78, yPos + 0.17))
            ctx.stroke(p, with: .color(color.opacity(sin(CGFloat.pi * u))), style: stroke)
        }

    case .outdoors:
        let pts: [(CGFloat, CGFloat)] = [(0.02, 0.86), (0.36, 0.36), (0.55, 0.62), (0.70, 0.44), (0.98, 0.86)]
        var ridge = Path()
        for (i, pt) in pts.enumerated() {
            if i == 0 { ridge.move(to: f.at(pt.0, pt.1)) } else { ridge.addLine(to: f.at(pt.0, pt.1)) }
        }
        ridge.move(to: f.at(0.02, 0.86)); ridge.addLine(to: f.at(0.98, 0.86))
        ctx.stroke(ridge, with: .color(color), style: stroke)
        let c = f.at(0.78 + 0.02 * moodWave(phase, 0.25), 0.20 + 0.02 * moodWave(phase, 0))
        let r = side * 0.09
        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(color), style: stroke)

    case .party:
        let stars: [(CGFloat, CGFloat, CGFloat)] = [
            (0.24, 0.24, 0.14), (0.72, 0.18, 0.11), (0.52, 0.50, 0.17),
            (0.20, 0.72, 0.10), (0.80, 0.66, 0.13), (0.56, 0.88, 0.08),
        ]
        for (idx, item) in stars.enumerated() {
            let pop = 0.85 + 0.15 * moodWave(phase, CGFloat(idx) / 6)
            let spin = (idx % 2 == 0 ? 1.0 : -1.0) * phase * 360
            let center = f.at(item.0, item.1)
            let star = fivePointStarPath(center: center, r: side * item.2)
            ctx.drawLayer { layer in
                layer.translateBy(x: center.x, y: center.y)
                layer.rotate(by: .degrees(spin))
                layer.scaleBy(x: pop, y: pop)
                layer.translateBy(x: -center.x, y: -center.y)
                layer.stroke(star, with: .color(color), style: stroke)
            }
        }

    case .sleep:
        let breath = 1 + 0.04 * moodWave(phase, 0)
        ctx.drawLayer { layer in
            layer.translateBy(x: f.center.x, y: f.center.y)
            layer.scaleBy(x: breath, y: breath)
            layer.translateBy(x: -f.center.x, y: -f.center.y)
            var lid = Path()
            lid.addArc(center: f.at(0.5, 0.43), radius: side * 0.34, startAngle: .degrees(20), endAngle: .degrees(160), clockwise: false)
            layer.stroke(lid, with: .color(color), style: stroke)
            var lashes = Path()
            for k in 0..<5 {
                let a = (30 + CGFloat(k) * 30) * CGFloat.pi / 180
                let base = f.at(0.5 + 0.34 * cos(a), 0.43 + 0.26 * sin(a))
                let tip = CGPoint(x: base.x + side * 0.08 * cos(a), y: base.y + side * 0.10 * sin(a))
                lashes.move(to: base); lashes.addLine(to: tip)
            }
            layer.stroke(lashes, with: .color(color), style: stroke)
        }

    case .social:
        let gap = 0.12 + 0.07 * moodWave(phase, 0)
        let r = side * 0.27
        let leftC = f.at(0.5 - gap, 0.5)
        let rightC = f.at(0.5 + gap, 0.5)
        ctx.stroke(Path(ellipseIn: CGRect(x: leftC.x - r, y: leftC.y - r, width: r * 2, height: r * 2)), with: .color(color), style: stroke)
        ctx.stroke(Path(ellipseIn: CGRect(x: rightC.x - r, y: rightC.y - r, width: r * 2, height: r * 2)), with: .color(color), style: stroke)

    case .sports:
        let r = side * 0.44
        let rect = CGRect(x: f.center.x - r, y: f.center.y - r, width: r * 2, height: r * 2)
        ctx.stroke(Path(ellipseIn: rect), with: .color(color), style: stroke)
        ctx.drawLayer { layer in
            layer.clip(to: Path(ellipseIn: rect))
            layer.translateBy(x: f.center.x, y: f.center.y)
            layer.rotate(by: .degrees(phase * 360))
            layer.translateBy(x: -f.center.x, y: -f.center.y)
            let seamR = r * 0.95
            let leftRect = CGRect(x: f.center.x - r * 1.25 - seamR, y: f.center.y - seamR, width: seamR * 2, height: seamR * 2)
            let rightRect = CGRect(x: f.center.x + r * 1.25 - seamR, y: f.center.y - seamR, width: seamR * 2, height: seamR * 2)
            layer.stroke(Path(ellipseIn: leftRect), with: .color(color), style: stroke)
            layer.stroke(Path(ellipseIn: rightRect), with: .color(color), style: stroke)
        }

    case .summertime:
        let r = side * 0.22
        ctx.stroke(Path(ellipseIn: CGRect(x: f.center.x - r, y: f.center.y - r, width: r * 2, height: r * 2)), with: .color(color), style: stroke)
        ctx.drawLayer { layer in
            layer.translateBy(x: f.center.x, y: f.center.y)
            layer.rotate(by: .degrees(phase * 30))
            layer.translateBy(x: -f.center.x, y: -f.center.y)
            var rays = Path()
            for k in 0..<12 {
                let a = CGFloat(k) * tau / 12
                rays.move(to: CGPoint(x: f.center.x + side * 0.31 * cos(a), y: f.center.y + side * 0.31 * sin(a)))
                rays.addLine(to: CGPoint(x: f.center.x + side * 0.46 * cos(a), y: f.center.y + side * 0.46 * sin(a)))
            }
            layer.stroke(rays, with: .color(color), style: stroke)
        }

    case .holiday:
        ctx.drawLayer { layer in
            layer.translateBy(x: f.center.x, y: f.center.y)
            layer.rotate(by: .degrees(phase * 60))
            layer.translateBy(x: -f.center.x, y: -f.center.y)
            var flake = Path()
            for k in 0..<6 {
                let a = CGFloat(k) * tau / 6
                let dx = cos(a), dy = sin(a)
                flake.move(to: f.center)
                flake.addLine(to: CGPoint(x: f.center.x + side * 0.46 * dx, y: f.center.y + side * 0.46 * dy))
                for d in [0.22, 0.34] as [CGFloat] {
                    let base = CGPoint(x: f.center.x + side * d * dx, y: f.center.y + side * d * dy)
                    for turn in [-0.785, 0.785] as [CGFloat] {
                        let ba = a + turn
                        flake.move(to: base)
                        flake.addLine(to: CGPoint(x: base.x + side * 0.10 * cos(ba), y: base.y + side * 0.10 * sin(ba)))
                    }
                }
            }
            layer.stroke(flake, with: .color(color), style: stroke)
        }

    case .weekend:
        let outerR = side * 0.46
        let innerR = side * 0.16
        let holeR = side * 0.025
        ctx.stroke(Path(ellipseIn: CGRect(x: f.center.x - outerR, y: f.center.y - outerR, width: outerR * 2, height: outerR * 2)), with: .color(color), style: stroke)
        ctx.stroke(Path(ellipseIn: CGRect(x: f.center.x - innerR, y: f.center.y - innerR, width: innerR * 2, height: innerR * 2)), with: .color(color), style: stroke)
        ctx.fill(Path(ellipseIn: CGRect(x: f.center.x - holeR, y: f.center.y - holeR, width: holeR * 2, height: holeR * 2)), with: .color(color))
        ctx.drawLayer { layer in
            layer.translateBy(x: f.center.x, y: f.center.y)
            layer.rotate(by: .degrees(phase * 360))
            layer.translateBy(x: -f.center.x, y: -f.center.y)
            var grooves = Path()
            for frac in [0.36, 0.27] as [CGFloat] {
                let gr = side * frac
                grooves.move(to: CGPoint(x: f.center.x + gr * cos(200 * .pi / 180), y: f.center.y + gr * sin(200 * .pi / 180)))
                grooves.addArc(center: f.center, radius: gr, startAngle: .degrees(200), endAngle: .degrees(270), clockwise: false)
                grooves.move(to: CGPoint(x: f.center.x + gr * cos(20 * .pi / 180), y: f.center.y + gr * sin(20 * .pi / 180)))
                grooves.addArc(center: f.center, radius: gr, startAngle: .degrees(20), endAngle: .degrees(90), clockwise: false)
            }
            layer.stroke(grooves, with: .color(color), style: stroke)
        }

    case .wellbeing:
        let open = 0.85 + 0.15 * moodWave(phase, 0)
        let base = f.at(0.5, 0.84)
        for angle in [-62.0, -31.0, 0.0, 31.0, 62.0] as [CGFloat] {
            ctx.drawLayer { layer in
                layer.translateBy(x: base.x, y: base.y)
                layer.rotate(by: .degrees(angle * open))
                layer.translateBy(x: -base.x, y: -base.y)
                var petal = Path()
                petal.move(to: base)
                petal.addQuadCurve(to: f.at(0.5, 0.14 + (1 - open) * 0.30), control: f.at(0.66, 0.52))
                petal.addQuadCurve(to: base, control: f.at(0.34, 0.52))
                layer.stroke(petal, with: .color(color), style: stroke)
            }
        }

    case .work:
        let screen = CGRect(x: f.x(0.16), y: f.y(0.18), width: side * 0.68, height: side * 0.48)
        ctx.stroke(Path(roundedRect: screen, cornerRadius: side * 0.03), with: .color(color), style: stroke)
        var laptop = Path()
        laptop.move(to: f.at(0.04, 0.78)); laptop.addLine(to: f.at(0.96, 0.78))
        laptop.move(to: f.at(0.16, 0.66)); laptop.addLine(to: f.at(0.04, 0.78))
        laptop.move(to: f.at(0.84, 0.66)); laptop.addLine(to: f.at(0.96, 0.78))
        laptop.move(to: f.at(0.28, 0.36)); laptop.addLine(to: f.at(0.64, 0.36))
        let typed = 0.28 + 0.36 * min(phase * 1.25, 1.0)
        laptop.move(to: f.at(0.28, 0.48)); laptop.addLine(to: f.at(typed, 0.48))
        if Int(phase * 4) % 2 == 0 {
            laptop.move(to: f.at(typed + 0.04, 0.43)); laptop.addLine(to: f.at(typed + 0.04, 0.53))
        }
        ctx.stroke(laptop, with: .color(color), style: stroke)
    }
}

private func boltPath(_ f: EmblemFrame) -> Path {
    let pts: [(CGFloat, CGFloat)] = [
        (0.486, 0.123), (0.886, 0.123), (0.532, 0.509), (0.877, 0.509),
        (0.114, 0.895), (0.409, 0.614), (0.105, 0.614),
    ]
    var p = Path()
    for (i, pt) in pts.enumerated() {
        if i == 0 { p.move(to: f.at(pt.0, pt.1)) } else { p.addLine(to: f.at(pt.0, pt.1)) }
    }
    p.closeSubpath()
    return p
}

private func fourPointStarPath(_ f: EmblemFrame) -> Path {
    var p = Path()
    p.move(to: f.at(0.50, 0.06))
    p.addQuadCurve(to: f.at(0.94, 0.50), control: f.at(0.56, 0.44))
    p.addQuadCurve(to: f.at(0.50, 0.94), control: f.at(0.56, 0.56))
    p.addQuadCurve(to: f.at(0.06, 0.50), control: f.at(0.44, 0.56))
    p.addQuadCurve(to: f.at(0.50, 0.06), control: f.at(0.44, 0.44))
    p.closeSubpath()
    return p
}

private func sparklePath(center: CGPoint, r: CGFloat) -> Path {
    var p = Path()
    p.move(to: CGPoint(x: center.x, y: center.y - r))
    p.addQuadCurve(to: CGPoint(x: center.x + r, y: center.y), control: CGPoint(x: center.x + r * 0.12, y: center.y - r * 0.12))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y + r), control: CGPoint(x: center.x + r * 0.12, y: center.y + r * 0.12))
    p.addQuadCurve(to: CGPoint(x: center.x - r, y: center.y), control: CGPoint(x: center.x - r * 0.12, y: center.y + r * 0.12))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y - r), control: CGPoint(x: center.x - r * 0.12, y: center.y - r * 0.12))
    p.closeSubpath()
    return p
}

private func fivePointStarPath(center: CGPoint, r: CGFloat) -> Path {
    var p = Path()
    for i in 0..<10 {
        let radius = i % 2 == 0 ? r : r * 0.45
        let angle = CGFloat(i) * CGFloat.pi / 5 - CGFloat.pi / 2
        let pt = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
    }
    p.closeSubpath()
    return p
}

private func crescentPath(_ f: EmblemFrame) -> Path {
    let center = f.at(0.42, 0.52)
    let r = f.side * 0.34
    let disc = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
    let biteCenter = f.at(0.42 + 0.34 * 0.5, 0.52 - 0.34 * 0.3)
    let br = r * 0.88
    let bite = Path(ellipseIn: CGRect(x: biteCenter.x - br, y: biteCenter.y - br, width: br * 2, height: br * 2))
    return disc.subtracting(bite)
}

private func heartPath(_ f: EmblemFrame) -> Path {
    let r: CGFloat = 0.24
    var p = Path()
    p.move(to: f.at(0.50, 0.92))
    p.addLine(to: f.at(0.28 - r * 0.707, 0.30 + r * 0.707))
    p.addArc(center: f.at(0.28, 0.30), radius: f.side * r, startAngle: .degrees(135), endAngle: .degrees(330), clockwise: false)
    p.addArc(center: f.at(0.72, 0.30), radius: f.side * r, startAngle: .degrees(210), endAngle: .degrees(45), clockwise: false)
    p.closeSubpath()
    return p
}

private func spiralPath(_ f: EmblemFrame) -> Path {
    let turns: CGFloat = 5.5
    let steps = 280
    var p = Path()
    for k in 0...steps {
        let t = CGFloat(k) / CGFloat(steps)
        let angle = CGFloat.pi + t * turns * 2 * CGFloat.pi
        let rx = 0.38 * (1 - 0.72 * t)
        let ry = 0.075 * (1 - 0.55 * t)
        let pt = f.at(0.5 + rx * cos(angle), 0.10 + 0.78 * t + ry * sin(angle))
        if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
    }
    return p
}

private extension TopPickMood {
    var restingPhase: CGFloat {
        switch self {
        case .fitness: return 0.55
        case .work: return 0.60
        default: return 0.0
        }
    }
}

/// Crops `mzstatic.com` square portraits or Google `=w...-h...` URLs cleanly with `-p` smart-crop.
func croppedArtworkURL(_ raw: String?, width: Int, height: Int? = nil) -> String? {
    guard let raw, !raw.isEmpty else { return nil }
    let h = height ?? width
    if var url = URLComponents(string: raw), url.host?.hasSuffix(".mzstatic.com") == true,
       url.path.hasPrefix("/image/thumb/") {
        var path = url.percentEncodedPath
        if let size = path.range(of: #"/\d+x\d+[a-z]*\.[^/]+$"#, options: .regularExpression) {
            path.removeSubrange(size)
        }
        url.percentEncodedPath = path + "/\(width)x\(h)cc.jpg"
        return url.string
    }
    if let range = raw.range(of: #"=w\d+-h\d+[^/?]*$"#, options: .regularExpression) {
        return raw.replacingCharacters(in: range, with: "=w\(width)-h\(h)-p-l90-rj")
    }
    return Artwork.resized(raw, to: max(width, h))
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }

    func blended(with other: Color, fraction: CGFloat) -> Color {
        let f = min(max(fraction, 0), 1)
        let a = UIColor(self)
        let b = UIColor(other)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return Color(
            red: r1 + (r2 - r1) * f,
            green: g1 + (g2 - g1) * f,
            blue: b1 + (b2 - b1) * f,
            opacity: a1 + (a2 - a1) * f
        )
    }
}
