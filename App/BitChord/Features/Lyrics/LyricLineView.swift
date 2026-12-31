import Accelerate
import Lyrics
import SwiftUI
import UIKit

// Ports SweptLyricLine, sweepTo, riseWith, growEach, glowGrown and lyricParticles from
// ui/player/PlayerLyrics.kt.
//
// A lyric line with the sung part lit, the rest dimmed, and the boundary travelling across the
// words in time with the vocal. Three copies of the same layout, stacked as layers: the dim text,
// the bloom behind held notes, and the lit text clipped to whatever has been sung. Same layout, so
// the lit copy lands exactly on the dim one. SwiftUI's Text can only colour whole runs, which
// turns a sweep into a flicker, so the copies are drawn with TextKit (see LyricTextLayout).
//
// The dim copy's brightness and the bloom's strength are layer opacities, so Core Animation
// fades them. A line at rest is drawn once. The line being sung is drawn once too, as layers that
// the clock only moves (LyricLiveLine): nothing is redrawn per frame.

/// How far the word being sung lifts off the line (WORD_RISE).
private let wordRise: CGFloat = 2
/// The sweep's leading edge fades over this rather than ending on a cut (WIPE_FEATHER).
private let wipeFeather: CGFloat = 30
/// The share of the soft edge that runs ahead of the sung position: at 0.5 its middle sits on the
/// singing, at 1 it all runs ahead.
private let wipeAhead: CGFloat = 0.5
/// How far the bloom spreads off a letter (GLOW_RADIUS).
private let glowRadius: CGFloat = 6

/// What the line view needs to draw one voice.
struct LyricVoiceStyle: Equatable {
    var typeface: LyricTypeface
    var side = LyricSide.ownDirection
    /// Room inside the view for the bloom and the lift to spread into (GLOW_ROOM).
    var room: CGFloat = 0
    /// Word-synced lines sweep; others light whole.
    var sweeps = true
    /// Words lift and held notes swell (off with Reduce Motion).
    var rises = true
    /// The sweep's edge is feathered (only on the line being sung).
    var feather = false
    /// At most this many rows, ending in "…" (0: wrap freely). The strip over the scrubber is one.
    var maxLines = 0
    /// Takes only the width the words need rather than all it's offered (Compose's
    /// `weight(1f, fill = false)` slot), so what follows the line sits right after it.
    var hugs = false
}

/// Changes layers with no implicit animation, and leaves the change for the run loop to commit.
///
/// `CATransaction.begin()` and `commit()` would commit at once when no transaction is open. SwiftUI
/// measures and updates these views from its own graph update, where a commit lays out the hosting
/// view again, re-enters that update and aborts the app.
private func withoutActions(_ change: () -> Void) {
    let disabled = CATransaction.disableActions()
    CATransaction.setDisableActions(true)
    change()
    CATransaction.setDisableActions(disabled)
}

/// The UIKit side: the three layers and the arithmetic that fills them.
final class LyricLineUIView: UIView, LyricClockListener {
    private(set) var line = LyricLine(timeMs: 0, text: "")
    private(set) var style = LyricVoiceStyle(typeface: .synced)
    private var rightToLeftLayout = false
    private var layout: LyricTextLayout?
    private weak var clock: LyricFrameClock?

    private let dimLayer = CALayer()
    private let glowLayer = CALayer()
    private let litLayer = CALayer()
    private let particleLayer = LyricDrawingLayer()

    /// What the last frame drew, so a line nobody is singing isn't redrawn every frame.
    private var drawnPhase: Phase?
    /// The line being sung, as layers; built a little before it starts.
    private var live: LyricLiveLine?
    private var positionMs = 0
    /// The particle pass (0…1) while a translation toggle is resolving, nil otherwise.
    private var particlesStartedAt: CFTimeInterval?
    private static let particleDuration: CFTimeInterval = 0.54

    private enum Phase: Equatable {
        case before
        case after
        case live(Int)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = false
        isUserInteractionEnabled = false
        for sublayer in [dimLayer, glowLayer, litLayer, particleLayer] {
            sublayer.contentsScale = UIScreen.main.scale
            sublayer.masksToBounds = false
            layer.addSublayer(sublayer)
        }
        particleLayer.needsDisplayOnBoundsChange = true
        particleLayer.drawer = { [weak self] context in self?.drawParticles(in: context) }
        // Opacity changes are the line's own crossfades (tail, bloom), so leave the layers'
        // default actions alone and let configure() add each fade with its own endpoints.
        dimLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        glowLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        litLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        particleLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Configuration

    func configure(
        line: LyricLine,
        style: LyricVoiceStyle,
        rightToLeftLayout: Bool,
        dimAlpha: Double,
        glowAlpha: CGFloat,
        clock: LyricFrameClock?,
        animated: Bool
    ) {
        let relayout = line.text != self.line.text || style.typeface != self.style.typeface
            || style.side != self.style.side || rightToLeftLayout != self.rightToLeftLayout
            || style.room != self.style.room || style.maxLines != self.style.maxLines
        var unfeathered = style
        unfeathered.feather = self.style.feather
        // A line becoming the sung one, or giving it up, only changes the edge of the sweep, which
        // the live line reads each frame: nothing is laid out or drawn again.
        let featherOnly = !relayout && style.feather != self.style.feather && unfeathered == self.style && line == self.line
        let changed = !featherOnly && (relayout || line != self.line || style != self.style)
        self.line = line
        self.style = style
        self.rightToLeftLayout = rightToLeftLayout
        if relayout { layout = nil }
        if self.clock !== clock {
            self.clock?.removeListener(self)
            self.clock = clock
            clock?.addListener(self)
        }
        positionMs = clock?.positionMs ?? positionMs
        Self.setOpacity(dimLayer, Float(dimAlpha), animated: animated, spring: true)
        Self.setOpacity(glowLayer, Float(glowAlpha), animated: animated, spring: false)
        if changed {
            dropLive()
            setNeedsLayout()
            redraw(force: true)
        } else if featherOnly {
            // The edge softens or sharpens on the next frame; paused, there is no next frame.
            redraw(force: false)
        }
    }

    /// Stops listening to the clock (the row scrolled out of the lazy list).
    func detach() {
        clock?.removeListener(self)
        clock = nil
    }

    /// The line's own crossfade (the tail, the whole-copy lit state, the bloom): the fade is
    /// added with its endpoints rather than left to the layer's action — an action with no
    /// start or end animates nothing, so the new brightness would land in one frame.
    private static func setOpacity(_ layer: CALayer, _ value: Float, animated: Bool, spring: Bool) {
        let changed = value != layer.opacity
        let fade: CAAnimation?
        if changed, animated {
            let from = layer.presentation()?.opacity ?? layer.opacity
            if spring {
                // Compose's default spring for the text's own brightness (damping ratio 1,
                // stiffness 1500: PlayerLyrics.kt's animateFloatAsState on the unsung tail).
                let spring = CASpringAnimation(keyPath: "opacity")
                spring.mass = 1
                spring.stiffness = 1500
                spring.damping = 2 * (1500 as CGFloat).squareRoot()
                spring.duration = spring.settlingDuration
                spring.fromValue = from
                spring.toValue = value
                fade = spring
            } else {
                // The bloom's 420 ms FastOutSlowIn (PlayerLyrics.kt's glow tween).
                let tween = CABasicAnimation(keyPath: "opacity")
                tween.duration = 0.42
                tween.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
                tween.fromValue = from
                tween.toValue = value
                fade = tween
            }
        } else {
            fade = nil
        }
        // The model value lands with actions disabled, so only the animation above fades.
        withoutActions { layer.opacity = value }
        if let fade { layer.add(fade, forKey: "fade") }
    }

    /// Starts the translation particles over this line's letters.
    func playParticles() {
        particlesStartedAt = CACurrentMediaTime()
        clock?.animate(for: Self.particleDuration)
        particleLayer.setNeedsDisplay()
    }

    // MARK: Layout

    func textLayout(forWidth width: CGFloat) -> LyricTextLayout {
        let inner = max(width - style.room * 2, 1)
        if let layout, abs(layout.container.size.width - inner) < 0.5 { return layout }
        let fresh = LyricTextLayout(text: line.text, typeface: style.typeface, width: inner, side: style.side,
                                    rightToLeftLayout: rightToLeftLayout, maxLines: style.maxLines)
        layout = fresh
        return fresh
    }

    func fittingSize(forWidth width: CGFloat) -> CGSize {
        let measured = textLayout(forWidth: width)
        guard style.hugs else { return CGSize(width: width, height: measured.size.height + style.room * 2) }
        // The inked width, rounded up so laying out again at exactly that width wraps (or cuts)
        // at the same place.
        let inked = (measured.rows.map(\.right).max() ?? 0) - (measured.rows.map(\.left).min() ?? 0)
        let hugged = min(ceil(inked) + 1 + style.room * 2, width)
        return CGSize(width: hugged, height: measured.size.height + style.room * 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        _ = textLayout(forWidth: bounds.width)
        withoutActions {
            for sublayer in [dimLayer, glowLayer, litLayer, particleLayer] {
                sublayer.frame = bounds
            }
        }
        if let live, live.bounds != bounds { dropLive() }
        redraw(force: true)
    }

    // MARK: Clock

    func lyricClockDidTick(_ positionMs: Int) {
        self.positionMs = positionMs
        redraw(force: false)
    }

    private func phase(at position: Int) -> Phase {
        let lifted = style.rises && (line.isLifted(position) || line.isGrowing(position))
        if !style.sweeps { return position >= line.timeMs && !lifted ? .after : (lifted ? .live(position) : .before) }
        if position <= line.timeMs && !lifted { return .before }
        if position >= line.endMs && !lifted { return .after }
        return .live(position)
    }

    private func redraw(force: Bool) {
        let phase = phase(at: positionMs)
        let particlesRunning = particlesStartedAt.map { CACurrentMediaTime() - $0 < Self.particleDuration + 0.05 } ?? false
        if particlesRunning || particlesStartedAt != nil { particleLayer.setNeedsDisplay() }
        if !particlesRunning { particlesStartedAt = nil }
        guard case .live(let position) = phase else {
            if case .before = phase, style.sweeps || (style.rises && !line.words.isEmpty), positionMs >= line.timeMs - Self.prepareMs { prepareLive(now: false) }
            guard force || phase != drawnPhase || live?.isShown == true else { return }
            drawnPhase = phase
            live?.hide()
            if phase == .after { live = nil }
            paint()
            return
        }
        prepareLive(now: true)
        guard let live else { return }
        drawnPhase = phase
        if !live.isShown {
            live.show(in: dimLayer, lit: litLayer, glow: glowLayer)
            // The static copies step aside for the layers.
            paint()
        }
        live.update(position: position, sweeps: style.sweeps, feather: style.feather)
    }

    /// Draws the line's pieces before the page sets off for it, off the main thread, so neither
    /// the move's first frame nor the one the line starts on has to. `now`: it is being sung
    /// already (a seek into it).
    private static let prepareMs = LyricFocus.scrollLeadRange.upperBound + 400
    private var liveGeneration = 0
    private var preparing: Int?

    private func prepareLive(now: Bool) {
        guard live == nil, let layout = currentLayout else { return }
        let line = line, origin = origin, bounds = bounds, rises = style.rises
        let scale = dimLayer.contentsScale, sigma = glowSigma(scale: scale)
        if now {
            let drawn = LyricLiveLine.draw(line: line, layout: layout, origin: origin, rises: rises, scale: scale, glowSigma: sigma)
            live = LyricLiveLine(line: line, layout: layout, origin: origin, bounds: bounds, drawn: drawn)
            return
        }
        guard preparing != liveGeneration else { return }
        let generation = liveGeneration
        preparing = generation
        let text = layout.text, typeface = layout.typeface, width = layout.container.size.width, side = layout.side
        let rightToLeftLayout = layout.rightToLeftLayout, maxLines = layout.maxLines
        DispatchQueue.global(qos: .userInitiated).async {
            // Its own layout: TextKit's objects belong to the thread that uses them.
            let own = LyricTextLayout(text: text, typeface: typeface, width: width, side: side,
                                      rightToLeftLayout: rightToLeftLayout, maxLines: maxLines)
            let drawn = LyricLiveLine.draw(line: line, layout: own, origin: origin, rises: rises, scale: scale, glowSigma: sigma)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.preparing == generation else { return }
                    self.preparing = nil
                    guard self.live == nil, self.bounds == bounds, let layout = self.currentLayout else { return }
                    self.live = LyricLiveLine(line: line, layout: layout, origin: origin, bounds: bounds, drawn: drawn)
                }
            }
        }
    }

    /// Drops the layers of a line that changed under them; the next frame lays it out again.
    private func dropLive() {
        live?.hide()
        live = nil
        liveGeneration += 1
        preparing = nil
        drawnPhase = nil
    }

    // MARK: Drawing

    private var origin: CGPoint { CGPoint(x: style.room, y: style.room) }

    /// The copies of a line at rest: the dim one, and the lit one (the same picture) once it has
    /// been sung; lines with no word timings are one brightness, carried by the dim layer's
    /// opacity. The line being sung is its layers instead (``LyricLiveLine``). Drawn by the same
    /// renderer as those layers, so a line lands on the same pixels as it starts and stops moving;
    /// a layer's own drawing put the glyphs half a pixel off them.
    private func paint() {
        let picture = live?.isShown == true ? nil : restingPicture()
        withoutActions {
            dimLayer.contents = picture
            litLayer.contents = style.sweeps && positionMs >= line.endMs ? picture : nil
        }
    }

    /// The line at rest, drawn once per layout and size: a line changes phase as it starts and
    /// stops being sung, and a seek changes many at once, but the glyphs stay the same picture.
    private var rested: (layout: LyricTextLayout, size: CGSize, origin: CGPoint, scale: CGFloat, image: CGImage?)?

    private func restingPicture() -> CGImage? {
        guard let layout = currentLayout, bounds.width > 0, bounds.height > 0 else { return nil }
        let size = bounds.size, origin = origin, scale = dimLayer.contentsScale
        if let rested, rested.layout === layout, rested.size == size, rested.origin == origin, rested.scale == scale {
            return rested.image
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            for row in layout.rows { layout.draw(row.glyphs, at: origin) }
        }.cgImage
        rested = (layout, size, origin, scale, image)
        return image
    }

    /// Compose's `Modifier.blur(GLOW_RADIUS)` in device pixels: Skia turns a blur radius into a
    /// Gaussian's standard deviation as 0.57735 r + 0.5.
    private func glowSigma(scale: CGFloat) -> CGFloat {
        0.57735 * glowRadius * scale + 0.5
    }

    /// A field of tiny glyph-like particles resolving into the new text (LyricsTranslationMotion).
    private func drawParticles(in context: CGContext) {
        guard let started = particlesStartedAt, let layout = currentLayout else { return }
        let value = CGFloat((CACurrentMediaTime() - started) / Self.particleDuration)
        guard value > 0, value < 1 else { return }
        let ns = layout.text as NSString
        var candidates: [Int] = []
        for index in 0..<ns.length {
            if let scalar = UnicodeScalar(ns.character(at: index)), CharacterSet.alphanumerics.contains(scalar) { candidates.append(index) }
        }
        var generator = SeededGenerator(seed: UInt64(bitPattern: Int64(layout.text.hashValue)))
        candidates.shuffle(using: &generator)
        for index in candidates.prefix(18) {
            let glyph = layout.box(ofCharacter: index)
            let anchor = CGPoint(x: glyph.midX + origin.x, y: glyph.midY + origin.y)
            let drift = CGPoint(x: (CGFloat.random(in: 0...1, using: &generator) - 0.5) * 12, y: -(5 + CGFloat.random(in: 0...1, using: &generator) * 11))
            let radius = 0.65 + CGFloat.random(in: 0...1, using: &generator) * 0.65
            let delay = 0.16 * CGFloat(index) / CGFloat(max(ns.length, 1))
            let t = min(max((value - delay) / 0.84, 0), 1)
            let envelope = sin(.pi * t)
            let ease = 1 - (1 - t) * (1 - t)
            let center = CGPoint(x: anchor.x + drift.x * ease, y: anchor.y + drift.y * ease + 3 * t * t)
            context.setFillColor(UIColor.white.withAlphaComponent(envelope * 0.07).cgColor)
            context.fillEllipse(in: CGRect(x: center.x - radius * 2.7, y: center.y - radius * 2.7, width: radius * 5.4, height: radius * 5.4))
            context.setFillColor(UIColor.white.withAlphaComponent(envelope * 0.58).cgColor)
            context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        }
    }

    private var currentLayout: LyricTextLayout? {
        bounds.width > 0 ? textLayout(forWidth: bounds.width) : nil
    }
}

/// The line being sung, as layers. Each word, and each letter of a held note, is drawn once and
/// moved by its layer's transform; the sweep is a gradient mask on each directional run’s lit copy; a held
/// note's bloom is each letter blurred once and faded by opacity. Redrawn through Core Graphics
/// on every frame instead, the line being sung was about half of the lyrics' CPU time.
private final class LyricLiveLine {
    private struct Piece {
        /// The word it is, if it lifts with one.
        var word: Int?
        /// A letter of a held note: the note, and the letter's place in it.
        var held: GrowingWord?
        var letter = 0
        let dim: CALayer
        let lit: CALayer
        var glow: CALayer?
    }

    let bounds: CGRect
    private let line: LyricLine
    private let layout: LyricTextLayout
    private let fontSize: CGFloat
    private let origin: CGPoint
    private let dimRoot = CALayer()
    private let litRoot = CALayer()
    private let glowRoot = CALayer()
    private var pieces: [Piece] = []
    private var masks: [CAGradientLayer] = []
    private(set) var isShown = false

    /// One piece of the line, drawn: a run of text, a lifting word, or a letter of a held note.
    struct Drawn {
        var row: Int
        var word: Int?
        var held: GrowingWord?
        var letter = 0
        var image: CGImage
        var frame: CGRect
        /// What a letter of a held note swells about: its own centre.
        var pivot: CGPoint?
        var bloom: (image: CGImage, frame: CGRect)?
    }

    /// Draws every piece of `line`. Touches nothing shared, so it runs off the main thread with
    /// a layout of its own.
    static func draw(line: LyricLine, layout: LyricTextLayout, origin: CGPoint, rises: Bool, scale: CGFloat, glowSigma: CGFloat) -> [Drawn] {
        var drawn: [Drawn] = []
        let fontSize = layout.typeface.size
        let spans = line.wordSpans
        for (rowIndex, row) in layout.sweepRuns.enumerated() {
            func frame(for glyphs: NSRange) -> CGRect {
                var ink = layout.layoutManager.boundingRect(forGlyphRange: glyphs, in: layout.container)
                if row.truncatedFrom != nil {
                    // Bound hidden text by the strip, leaving room for overhanging marks.
                    ink = CGRect(x: -fontSize, y: ink.minY, width: layout.container.size.width + 2 * fontSize, height: ink.height)
                }
                let pad = fontSize * 0.3
                return ink.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -pad, dy: -pad).integral
            }
            func add(_ characters: Range<Int>, word: Int?) {
                guard !characters.isEmpty else { return }
                let glyphs = layout.glyphs(for: characters)
                let box = frame(for: glyphs)
                guard let image = image(box, scale: scale, draw: { layout.draw(glyphs, at: origin) }) else { return }
                drawn.append(Drawn(row: rowIndex, word: word, image: image, frame: box))
            }
            // Syllable timings can divide a joined word or a single shaped cluster. Keep
            // those glyphs together while the mask still follows every timed syllable.
            guard rises, row.truncatedFrom == nil, layout.canLiftWords(in: row, spans: spans) else {
                add(row.characters, word: nil)
                continue
            }

            var at = row.characters.lowerBound
            for index in line.words.indices {
                guard let span = spans.kGetSafe(index) else { continue }
                let start = max(span.lowerBound, row.characters.lowerBound)
                let end = min(span.upperBound, row.characters.upperBound)
                guard start < end else { continue }
                add(at..<start, word: nil)
                at = end
                guard let held = line.growingAt(index), layout.canSeparateLetters(start..<end) else {
                    add(start..<end, word: index)
                    continue
                }
                // Letter by letter, each about its own centre, drawn at the screen's resolution like
                // the rest of the line: drawn finer and shrunk by the GPU, a letter came out lighter
                // than its neighbours and jagged as it swelled.
                for char in start..<end {
                    let (from, to) = layout.span(char..<(char + 1), row: rowIndex)
                    let center = CGPoint(x: (from + to) / 2 + origin.x, y: (row.top + row.bottom) / 2 + origin.y)
                    let glyphs = layout.glyphs(for: char..<(char + 1))
                    let frame = frame(for: glyphs)
                    let letter = { layout.draw(glyphs, at: origin) }
                    guard let image = image(frame, scale: scale, draw: letter) else { continue }
                    let room = ceil(glowSigma * 3 / scale)
                    let glowFrame = frame.insetBy(dx: -room, dy: -room)
                    drawn.append(Drawn(row: rowIndex, word: index, held: held, letter: char - span.lowerBound, image: image, frame: frame, pivot: center,
                                       bloom: bloom(glowFrame, scale: scale, sigma: glowSigma, draw: letter).map { ($0, glowFrame) }))
                }
            }
            add(at..<row.characters.upperBound, word: nil)
        }
        return drawn
    }

    init(line: LyricLine, layout: LyricTextLayout, origin: CGPoint, bounds: CGRect, drawn: [Drawn]) {
        self.bounds = bounds
        self.line = line
        self.layout = layout
        self.origin = origin
        fontSize = layout.typeface.size
        for root in [dimRoot, litRoot, glowRoot] { root.frame = CGRect(origin: .zero, size: bounds.size) }
        let rows: [CALayer] = layout.sweepRuns.map { row in
            let lit = CALayer()
            lit.frame = CGRect(origin: .zero, size: bounds.size)
            let mask = CAGradientLayer()
            // Wider and taller than the line, so a swelling letter is never cut by the mask's edge.
            mask.frame = CGRect(x: -bounds.width, y: -bounds.height, width: bounds.width * 3, height: bounds.height * 3)
            mask.startPoint = CGPoint(x: 0, y: 0.5)
            mask.endPoint = CGPoint(x: 1, y: 0.5)
            let white = UIColor.white.cgColor, clear = UIColor.white.withAlphaComponent(0).cgColor
            mask.colors = row.rightToLeft ? [clear, clear, white, white] : [white, white, clear, clear]
            lit.mask = mask
            litRoot.addSublayer(lit)
            masks.append(mask)
            return lit
        }
        for piece in drawn where rows.indices.contains(piece.row) {
            let dim = Self.layer(piece.image, piece.frame, pivot: piece.pivot)
            let lit = Self.layer(piece.image, piece.frame, pivot: piece.pivot)
            let glow = piece.bloom.map { Self.layer($0.image, $0.frame, pivot: piece.pivot) }
            glow?.opacity = 0
            dimRoot.addSublayer(dim)
            rows[piece.row].addSublayer(lit)
            if let glow { glowRoot.addSublayer(glow) }
            pieces.append(Piece(word: piece.word, held: piece.held, letter: piece.letter, dim: dim, lit: lit, glow: glow))
        }
    }

    /// Swapped in and out with actions off: a layer's sublayers changing otherwise brings Core
    /// Animation's default quarter-second cross-dissolve, and the line dipped and faded in as it
    /// started and stopped being sung.
    func show(in dim: CALayer, lit: CALayer, glow: CALayer) {
        guard !isShown else { return }
        isShown = true
        withoutActions {
            dim.addSublayer(dimRoot)
            lit.addSublayer(litRoot)
            glow.addSublayer(glowRoot)
        }
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        withoutActions {
            for root in [dimRoot, litRoot, glowRoot] { root.removeFromSuperlayer() }
        }
    }

    /// Where everything is at `position`: the lift and swell of each piece, and each row's sweep.
    func update(position: Int, sweeps: Bool, feather: Bool) {
        withoutActions { place(position: position, sweeps: sweeps, feather: feather) }
    }

    private func place(position: Int, sweeps: Bool, feather: Bool) {
        for piece in pieces {
            guard let word = piece.word else { continue }
            var transform = CATransform3DIdentity
            var bloom: Float = 0
            if let held = piece.held, position >= held.startMs, position <= held.restsAtMs {
                let growth = held.sample(piece.letter, position)
                let fall = CGFloat(line.wordFall(word, position))
                transform = CATransform3DMakeTranslation(CGFloat(growth.shift) * fontSize, -CGFloat(growth.rise) * wordRise * fall, 0)
                transform = CATransform3DScale(transform, CGFloat(growth.scale), CGFloat(growth.scale), 1)
                bloom = growth.bloom
            } else {
                transform = CATransform3DMakeTranslation(0, -CGFloat(line.wordLift(word, position)) * wordRise, 0)
            }
            piece.dim.transform = transform
            piece.lit.transform = transform
            if let glow = piece.glow {
                glow.transform = transform
                glow.opacity = bloom > 0.01 ? bloom : 0
            }
        }
        litRoot.isHidden = !sweeps
        guard sweeps else { return }
        let revealed: Float = position >= line.endMs ? Float(layout.length) : (position <= line.timeMs ? 0 : line.revealedChars(position))
        let width = bounds.width * 3
        func at(_ x: CGFloat) -> NSNumber { NSNumber(value: Double(min(max((x + bounds.width) / width, 0), 1))) }
        for (index, row) in layout.sweepRuns.enumerated() {
            let mask = masks[index]
            let rightToLeft = row.rightToLeft
            if revealed <= Float(row.characters.lowerBound) {
                mask.locations = rightToLeft ? [0, 1, 1, 1] : [0, 0, 0, 1]
                continue
            }
            if revealed >= Float(row.truncatedFrom ?? row.characters.upperBound) {
                mask.locations = rightToLeft ? [0, 0, 0, 1] : [0, 1, 1, 1]
                continue
            }
            let edge = layout.sweepEdge(revealed: revealed, row: index, spans: line.wordSpans)
            // Soft: lit up to `start`, gone by `width` past it, along the reading direction.
            let fade = feather ? layout.featheredEdge(edge: edge, row: index, feather: wipeFeather, ahead: wipeAhead) : (start: edge, lead: edge, width: 0)
            let start = fade.start + origin.x
            mask.locations = rightToLeft
                ? [0, at(start - fade.width), at(start), 1]
                : [0, at(start), at(start + fade.width), 1]
        }
    }

    /// A Gaussian blur of `source` into `target` (same size) as three box blurs, which land within
    /// a few percent of it at a fraction of the cost. `source` is used as scratch.
    private static func blur(_ source: CGContext, into target: CGContext, sigma: CGFloat) -> Bool {
        guard let a = source.data, let b = target.data else { return false }
        // Three passes of an odd box w wide spread as far as a Gaussian of (w² - 1) / 4 variance.
        let side = UInt32((((4 * sigma * sigma + 1).squareRoot() - 1) / 2).rounded()) * 2 + 1
        var first = vImage_Buffer(data: a, height: vImagePixelCount(source.height), width: vImagePixelCount(source.width), rowBytes: source.bytesPerRow)
        var second = vImage_Buffer(data: b, height: vImagePixelCount(target.height), width: vImagePixelCount(target.width), rowBytes: target.bytesPerRow)
        // Past the edges is dark, so the halo fades out rather than smearing the edge inwards.
        let flags = vImage_Flags(kvImageBackgroundColorFill)
        guard vImageBoxConvolve_Planar8(&first, &second, nil, 0, 0, side, side, 0, flags) == kvImageNoError,
              vImageBoxConvolve_Planar8(&second, &first, nil, 0, 0, side, side, 0, flags) == kvImageNoError else { return false }
        return vImageBoxConvolve_Planar8(&first, &second, nil, 0, 0, side, side, 0, flags) == kvImageNoError
    }

    private static func layer(_ image: CGImage, _ frame: CGRect, pivot: CGPoint? = nil) -> CALayer {
        let layer = CALayer()
        layer.contents = image
        layer.contentsScale = CGFloat(image.width) / frame.width
        if let pivot {
            layer.anchorPoint = CGPoint(x: (pivot.x - frame.minX) / frame.width, y: (pivot.y - frame.minY) / frame.height)
        }
        layer.frame = frame
        layer.actions = ["transform": NSNull(), "opacity": NSNull(), "position": NSNull(), "bounds": NSNull()]
        return layer
    }

    /// `draw` (in the line's coordinates) cut out at `frame`, white on clear.
    private static func image(_ frame: CGRect, scale: CGFloat, draw: () -> Void) -> CGImage? {
        guard frame.width > 0, frame.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: frame.size, format: format).image { context in
            context.cgContext.translateBy(x: -frame.minX, y: -frame.minY)
            draw()
        }.cgImage
    }

    /// A letter's bloom: drawn into a greyscale bitmap, blurred there, and laid down as white
    /// through it (glowGrown), once, at the letter's resting size.
    private static func bloom(_ frame: CGRect, scale: CGFloat, sigma: CGFloat, draw: () -> Void) -> CGImage? {
        let width = Int((frame.width * scale).rounded(.up)), height = Int((frame.height * scale).rounded(.up))
        func bitmap() -> CGContext? {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        }
        guard width > 0, height > 0, let letters = bitmap(), let blurred = bitmap() else { return nil }
        // Layout coordinates run down the page, as UIKit's do.
        letters.translateBy(x: 0, y: CGFloat(height))
        letters.scaleBy(x: scale, y: -scale)
        letters.translateBy(x: -frame.minX, y: -frame.minY)
        UIGraphicsPushContext(letters)
        draw()
        UIGraphicsPopContext()
        guard blur(letters, into: blurred, sigma: sigma), let mask = blurred.makeImage() else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: frame.size, format: format).image { context in
            let box = CGRect(origin: .zero, size: frame.size)
            let cg = context.cgContext
            cg.translateBy(x: 0, y: box.height)
            cg.scaleBy(x: 1, y: -1)
            cg.clip(to: box, mask: mask)
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(box)
        }.cgImage
    }
}

/// A layer that hands its drawing to a closure (a CALayer delegate without the UIView baggage).
final class LyricDrawingLayer: CALayer {
    var drawer: ((CGContext) -> Void)?

    override func draw(in ctx: CGContext) {
        drawer?(ctx)
    }
}

/// Deterministic randomness, so a line's particles are the same field every time it resolves.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

extension Array {
    fileprivate func kGetSafe(_ index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - SwiftUI

/// One voice of a lyric row, drawn by ``LyricLineUIView`` off the panel's frame clock.
struct LyricVoice: UIViewRepresentable {
    let line: LyricLine
    let style: LyricVoiceStyle
    /// The dim copy's brightness: the unsung tail, or the whole line when it doesn't sweep.
    let dimAlpha: Double
    let glowAlpha: CGFloat
    let clock: LyricFrameClock?
    /// Bumped to play the translation particles over this voice.
    var particleTrigger = 0
    /// Whether the line's own crossfades are disabled. The strip passes its Reduce settings; the
    /// panel does not, as Android's fades keep running under either.
    var reduceMotion = false

    @Environment(\.layoutDirection) private var layoutDirection

    final class Coordinator {
        var particleTrigger = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> LyricLineUIView {
        let view = LyricLineUIView()
        context.coordinator.particleTrigger = particleTrigger
        configure(view, animated: false)
        return view
    }

    func updateUIView(_ view: LyricLineUIView, context: Context) {
        configure(view, animated: !reduceMotion)
        if particleTrigger != context.coordinator.particleTrigger {
            context.coordinator.particleTrigger = particleTrigger
            if particleTrigger > 0 { view.playParticles() }
        }
    }

    private func configure(_ view: LyricLineUIView, animated: Bool) {
        view.configure(
            line: line,
            style: style,
            rightToLeftLayout: layoutDirection == .rightToLeft,
            dimAlpha: dimAlpha,
            glowAlpha: glowAlpha,
            clock: clock,
            animated: animated
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LyricLineUIView, context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        guard width.isFinite, width > 0 else { return nil }
        configure(uiView, animated: false)
        return uiView.fittingSize(forWidth: width)
    }

    static func dismantleUIView(_ view: LyricLineUIView, coordinator: Coordinator) {
        view.detach()
    }
}
