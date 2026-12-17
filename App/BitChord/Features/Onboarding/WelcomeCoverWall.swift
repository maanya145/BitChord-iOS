import SwiftUI
import UIKit

/// The welcome pages' backdrop: large covers on a wall that leans away from the reader and runs
/// off every edge of the screen, its columns sliding slowly past each other.
struct WelcomeCoverWall: View {
    let covers: [UIImage]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Layers(covers: covers, drifts: !reduceMotion)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The wall is layers rather than views because it never stops moving: an animation that
    /// repeats for ever costs the app a pass on every frame as a view, and nothing as a layer,
    /// where the system runs it.
    private struct Layers: UIViewRepresentable {
        let covers: [UIImage]
        let drifts: Bool

        func makeUIView(context: Context) -> WelcomeWallView { WelcomeWallView() }

        func updateUIView(_ view: WelcomeWallView, context: Context) {
            view.show(covers, drifts: drifts)
        }
    }
}

final class WelcomeWallView: UIView {
    private var covers: [UIImage] = []
    private var drifts = false
    /// The size the columns were last laid out for.
    private var built = CGSize.zero
    private let wall = CALayer()
    /// Each column with how far one pass of its loop carries it: up for one, down for the next.
    private var columns: [(strip: CALayer, travel: CGFloat, seconds: Double)] = []

    private static let drift = "drift"

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isUserInteractionEnabled = false
        wall.anchorPoint = .zero
        wall.allowsEdgeAntialiasing = true
        layer.addSublayer(wall)
        // The system drops a layer's animations when the app leaves the screen.
        NotificationCenter.default.addObserver(
            self, selector: #selector(resume), name: UIApplication.willEnterForegroundNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ covers: [UIImage], drifts: Bool) {
        if !covers.elementsEqual(self.covers, by: ===) {
            self.covers = covers
            built = .zero
            setNeedsLayout()
        }
        self.drifts = drifts
        resume()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != built { build() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        resume()
    }

    private func build() {
        built = bounds.size
        columns.forEach { $0.strip.removeFromSuperlayer() }
        columns = []
        // A window with no size yet has no wall to lay out.
        guard !covers.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
        let layout = WelcomeWallLayout(screen: bounds.size)
        let pitch = layout.tile + layout.gap

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wall.bounds = CGRect(origin: .zero, size: layout.grid)
        wall.position = CGPoint(
            x: bounds.midX + layout.shift.width - layout.grid.width / 2,
            y: bounds.midY + layout.shift.height - layout.grid.height / 2
        )
        wall.transform = layout.tilt
        for column in 0..<layout.columns {
            let strip = CALayer()
            strip.anchorPoint = .zero
            strip.bounds = CGRect(x: 0, y: 0, width: layout.tile, height: 2 * layout.loop)
            // Every other column sits half a cover higher, so no row reads as a line, and
            // slides the other way.
            let rises = column.isMultiple(of: 2)
            strip.position = CGPoint(x: CGFloat(column) * pitch, y: rises ? -layout.tile * 0.46 : -layout.loop)
            // Each column is drawn twice over, so that a slide of one column's length ends on
            // the picture it began with and the loop has no seam.
            for row in 0..<2 * layout.rows {
                let tile = CALayer()
                tile.frame = CGRect(x: 0, y: CGFloat(row) * pitch, width: layout.tile, height: layout.tile)
                tile.contents = covers[(column * layout.rows + row % layout.rows) % covers.count].cgImage
                tile.contentsGravity = .resizeAspectFill
                tile.cornerRadius = layout.tile * 0.04
                tile.cornerCurve = .continuous
                tile.masksToBounds = true
                tile.allowsEdgeAntialiasing = true
                strip.addSublayer(tile)
            }
            wall.addSublayer(strip)
            columns.append((strip, rises ? -layout.loop : layout.loop, layout.loopSeconds))
        }
        CATransaction.commit()
        resume()
    }

    /// Sets every column sliding that should be and is not, and stills them all otherwise.
    @objc private func resume() {
        for column in columns {
            guard drifts, window != nil else {
                column.strip.removeAnimation(forKey: Self.drift)
                continue
            }
            guard column.strip.animation(forKey: Self.drift) == nil else { continue }
            let slide = CABasicAnimation(keyPath: "position.y")
            slide.byValue = column.travel
            slide.duration = column.seconds
            slide.repeatCount = .infinity
            slide.timingFunction = CAMediaTimingFunction(name: .linear)
            column.strip.add(slide, forKey: Self.drift)
        }
    }
}

/// The wall for one screen. Sizes follow the screen's height, so a phone and an iPad see
/// covers of the same proportion and the wider one simply sees more columns; a tall, narrow
/// window follows its width instead, so it still shows several across.
private struct WelcomeWallLayout {
    let rows: Int
    /// One column's length takes this long to pass: a cover about every sixteen seconds.
    var loopSeconds: Double { Double(rows) * 16 }

    let tile: CGFloat
    let gap: CGFloat
    let columns: Int
    let grid: CGSize
    /// The length of one column, covers and gaps: the distance after which it repeats.
    let loop: CGFloat
    /// How far the wall's centre sits from the screen's.
    let shift: CGSize
    let tilt: CATransform3D

    init(screen: CGSize) {
        let scale = min(screen.height / 956, screen.width / 440)
        tile = 144 * scale
        gap = 12 * scale
        // Enough to cover the width once the wall is turned, and even, so a gap between two
        // columns falls near the middle rather than one cover dead centre.
        // Wider than the screen by a share of it: turned away, the far columns draw in.
        columns = 2 * Int((screen.width / (tile + gap) / 2 * 1.4 + 0.8).rounded(.up))
        // Taller than the screen by enough to cover it once turned and staggered.
        rows = Int((screen.height / (tile + gap)).rounded(.up)) + 2
        grid = CGSize(
            width: CGFloat(columns) * tile + CGFloat(columns - 1) * gap,
            height: CGFloat(rows) * tile + CGFloat(rows - 1) * gap
        )
        loop = CGFloat(rows) * (tile + gap)
        shift = CGSize(width: 43 * scale, height: 60 * screen.height / 956)

        // Turned about its own centre, seen from a little above the middle of the screen.
        let centre = CGPoint(x: grid.width / 2, y: grid.height / 2)
        let eye = CGPoint(x: centre.x - shift.width, y: centre.y - shift.height - screen.height * 0.05)
        var lens = CATransform3DIdentity
        lens.m34 = -1 / (1100 * screen.height / 956)
        tilt = [
            CATransform3DMakeTranslation(-centre.x, -centre.y, 0),
            CATransform3DMakeRotation(4 * .pi / 180, 0, 0, 1),
            CATransform3DMakeRotation(-20 * .pi / 180, 0, 1, 0),
            CATransform3DMakeRotation(9 * .pi / 180, 1, 0, 0),
            CATransform3DMakeTranslation(centre.x - eye.x, centre.y - eye.y, 0),
            lens,
            CATransform3DMakeTranslation(eye.x, eye.y, 0),
        ].reduce(CATransform3DIdentity, CATransform3DConcat)
    }
}
