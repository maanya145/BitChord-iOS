import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UIKit

/// The pictures a widget draws, baked once per track (ports widget/MediaWidgetArt.kt).
///
/// A widget can't blur at run time: WidgetKit renders the view once into an archived snapshot, and
/// materials there don't sample what is under them. So, as on Android, the soft foot the transport
/// sits on and the 4×1's body are drawn here on the CPU, from the cover the app copied into the App
/// Group, and handed to the views as plain images.
struct WidgetArt {
    /// Crisp original cover artwork scaled for sharp widget rendering.
    var cover: UIImage
    /// Subtle blurred foot layer matching cover size.
    var softened: UIImage
    /// Gaussian blurred texture kept for frosted 2×2/4×2/4×4 Glass backgrounds.
    var body: UIImage
    /// Original crisp unblurred artwork used for the recognizable upper poster band.
    var softPillBody: UIImage
    /// Smoothly blurred ArtworkMesh backdrop matching BitChord's Legacy Mesh Gradient OFF look.
    var pillDistorted: UIImage
    /// Primary vibrant/representative ambient color extracted from the cover (RGB 0...1).
    var accentRed: Double
    var accentGreen: Double
    var accentBlue: Double
    /// Secondary contrasting color extracted from the cover (RGB 0...1).
    var secondaryRed: Double
    var secondaryGreen: Double
    var secondaryBlue: Double
    /// Perceived brightness (0...1) used to adapt contrast overlay opacity automatically.
    var luminance: Double

    /// Longest side kept for widget snapshot rendering (kept compact to respect WidgetKit's ~30 MB limit).
    static let maxPixels: CGFloat = 540
    /// Lightweight cover budget for Lock Screen widgets (avoids CoreImage blur overhead inside tight WidgetKit memory limits).
    static let compactPixels: CGFloat = 160
    /// Extension blur canvas longest side: Gaussian blur looks identical while cutting CI surface memory by >10x.
    static let extensionBlurPixels: CGFloat = 144

    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let sharedCache: NSCache<NSString, CachedArtBox> = {
        let cache = NSCache<NSString, CachedArtBox>()
        cache.countLimit = 4
        return cache
    }()

    private final class CachedArtBox: NSObject {
        let art: WidgetArt
        init(_ art: WidgetArt) { self.art = art }
    }

    private static func cachedFileKey(for url: URL, variant: String) -> NSString {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let bytes = values?.fileSize ?? 0
        return "\(variant)|\(url.path)|\(mtime)|\(bytes)" as NSString
    }

    /// Loads and bakes the art for a snapshot using downsampled ImageIO decoding and an in-process cache
    /// so concurrent WidgetKit timeline/snapshot calls stay well within the ~30 MB extension Jetsam budget.
    static func load(for snapshot: NowPlayingSnapshot?) -> WidgetArt? {
        guard let url = snapshot?.artworkFileURL else { return nil }
        let key = cachedFileKey(for: url, variant: "home")
        if let cached = sharedCache.object(forKey: key) {
            return cached.art
        }
        guard let cover = downsampleFromDisk(url: url, maxPixels: maxPixels) else {
            return nil
        }
        guard let art = makeExtensionArt(fromCover: cover) else { return nil }
        sharedCache.setObject(CachedArtBox(art), forKey: key)
        return art
    }

    /// Loads a low-memory compact art payload for Lock Screen widgets without CoreImage blur/mesh passes.
    static func loadCompact(for snapshot: NowPlayingSnapshot?, maxPixels: CGFloat = compactPixels) -> WidgetArt? {
        guard let url = snapshot?.artworkFileURL else { return nil }
        let key = cachedFileKey(for: url, variant: "compact-\(Int(maxPixels))")
        if let cached = sharedCache.object(forKey: key) {
            return cached.art
        }
        guard let cover = downsampleFromDisk(url: url, maxPixels: maxPixels) else {
            return nil
        }
        guard let art = makeCompactFromCover(cover) else { return nil }
        sharedCache.setObject(CachedArtBox(art), forKey: key)
        return art
    }

    /// Hardware/ImageIO downsampler that decodes straight to `maxPixels` without inflating full-res bitmaps into extension RAM.
    private static func downsampleFromDisk(url: URL, maxPixels: CGFloat) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixels),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    /// Builds a memory-lightweight `WidgetArt` retaining crisp downscaled cover & extracted palette colors.
    static func makeCompact(from image: UIImage, maxPixels: CGFloat = compactPixels) -> WidgetArt? {
        guard let cover = downscaled(image, maxPixels: maxPixels) else { return nil }
        return makeCompactFromCover(cover)
    }

    private static func makeCompactFromCover(_ cover: UIImage) -> WidgetArt? {
        let palette = extractPalette(from: cover)
        return WidgetArt(
            cover: cover,
            softened: cover,
            body: cover,
            softPillBody: cover,
            pillDistorted: cover,
            accentRed: palette.primary.r,
            accentGreen: palette.primary.g,
            accentBlue: palette.primary.b,
            secondaryRed: palette.secondary.r,
            secondaryGreen: palette.secondary.g,
            secondaryBlue: palette.secondary.b,
            luminance: palette.luminance
        )
    }

    /// Builds extension-budgeted `WidgetArt` from an already-downsampled cover (`~1–2 MB` peak instead of multi-pass full-res CI).
    private static func makeExtensionArt(fromCover cover: UIImage) -> WidgetArt? {
        let tinyBody: UIImage
        if let thumb = downscaled(cover, maxPixels: extensionBlurPixels),
           let ci = CIImage(image: thumb),
           let blurredThumb = blurred(ci, radius: 10, darken: 0) {
            tinyBody = blurredThumb
        } else {
            tinyBody = cover
        }
        let pillMesh = meshBackdrop(from: tinyBody) ?? tinyBody
        let palette = extractPalette(from: cover)
        return WidgetArt(
            cover: cover,
            softened: cover,
            body: tinyBody,
            softPillBody: cover,
            pillDistorted: pillMesh,
            accentRed: palette.primary.r,
            accentGreen: palette.primary.g,
            accentBlue: palette.primary.b,
            secondaryRed: palette.secondary.r,
            secondaryGreen: palette.secondary.g,
            secondaryBlue: palette.secondary.b,
            luminance: palette.luminance
        )
    }

    static func make(from image: UIImage) -> WidgetArt? {
        guard let cover = downscaled(image), let input = CIImage(image: cover) else { return nil }
        let extent = input.extent
        let side = max(extent.width, extent.height)
        guard let body = blurred(input, radius: side * 0.036, darken: 0) else { return nil }
        let pillMesh = meshBackdrop(from: cover) ?? body
        let palette = extractPalette(from: cover)
        return WidgetArt(
            cover: cover,
            softened: cover,
            body: body,
            softPillBody: cover,
            pillDistorted: pillMesh,
            accentRed: palette.primary.r,
            accentGreen: palette.primary.g,
            accentBlue: palette.primary.b,
            secondaryRed: palette.secondary.r,
            secondaryGreen: palette.secondary.g,
            secondaryBlue: palette.secondary.b,
            luminance: palette.luminance
        )
    }

    private static func downscaled(_ image: UIImage, maxPixels: CGFloat = WidgetArt.maxPixels) -> UIImage? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, maxPixels / max(size.width * image.scale, size.height * image.scale))
        let target = CGSize(width: (size.width * image.scale * scale).rounded(), height: (size.height * image.scale * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    private struct RGBColor {
        var r: Double
        var g: Double
        var b: Double
    }

    private struct ExtractedPalette {
        var primary: RGBColor
        var secondary: RGBColor
        var luminance: Double
    }

    /// Samples a 16×16 grid directly from the cover to extract genuine dominant + secondary colors and brightness
    /// without crushing vibrant dark covers (e.g. red-on-black posters) into flat brownish mud.
    private static func extractPalette(from image: UIImage) -> ExtractedPalette {
        guard let cgImage = image.cgImage else {
            return ExtractedPalette(
                primary: RGBColor(r: 0.14, g: 0.16, b: 0.22),
                secondary: RGBColor(r: 0.08, g: 0.09, b: 0.14),
                luminance: 0.25
            )
        }
        let dim = 16
        var pixels = [UInt8](repeating: 0, count: dim * dim * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return ExtractedPalette(
                primary: RGBColor(r: 0.14, g: 0.16, b: 0.22),
                secondary: RGBColor(r: 0.08, g: 0.09, b: 0.14),
                luminance: 0.25
            )
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dim, height: dim))

        var lumSum = 0.0
        var bestPrimary = UIColor(red: 0.14, green: 0.16, blue: 0.22, alpha: 1)
        var bestPrimaryScore = -1.0
        var bestHue = 0.0

        var bestSecondary = UIColor(red: 0.08, green: 0.09, blue: 0.14, alpha: 1)
        var bestSecondaryScore = -1.0

        for idx in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[idx]) / 255.0
            let g = Double(pixels[idx + 1]) / 255.0
            let b = Double(pixels[idx + 2]) / 255.0
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            lumSum += lum

            let color = UIColor(red: r, green: g, blue: b, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 1
            color.getHue(&h, saturation: &s, brightness: &v, alpha: &a)

            // Favor vivid, well-lit artwork colors over near-black ink so posters keep authentic hue character.
            let score = Double(s) * 2.4 + (v > 0.14 && v < 0.92 ? Double(v) * 0.65 : 0.05)
            if score > bestPrimaryScore {
                bestPrimaryScore = score
                bestPrimary = color
                bestHue = Double(h)
            }
        }

        for idx in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[idx]) / 255.0
            let g = Double(pixels[idx + 1]) / 255.0
            let b = Double(pixels[idx + 2]) / 255.0
            let color = UIColor(red: r, green: g, blue: b, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 1
            color.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            let hueDist = abs(Double(h) - bestHue)
            let circularDist = min(hueDist, 1.0 - hueDist)
            let secScore = (Double(s) * 1.4 + circularDist * 1.2) * (v > 0.10 ? 1.0 : 0.3)
            if secScore > bestSecondaryScore {
                bestSecondaryScore = secScore
                bestSecondary = color
            }
        }

        let avgLuminance = min(1.0, max(0.0, lumSum / Double(dim * dim)))
        return ExtractedPalette(
            primary: tunedDarkColor(from: bestPrimary),
            secondary: tunedDarkColor(from: bestSecondary, darker: true),
            luminance: avgLuminance
        )
    }

    /// Balances saturation & darkens gracefully so overlay gradients match the artwork without neon oversaturation or mud.
    private static func tunedDarkColor(from color: UIColor, darker: Bool = false) -> RGBColor {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 1
        color.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        let tunedSat = s > 0.07 ? min(0.88, max(s * 1.05, 0.35)) : s
        let floorV: CGFloat = darker ? 0.12 : 0.20
        let ceilV: CGFloat = darker ? 0.28 : 0.44
        let tunedVal = min(ceilV, max(floorV, v * (darker ? 0.45 : 0.65)))
        let tuned = UIColor(hue: h, saturation: tunedSat, brightness: tunedVal, alpha: 1)
        var r: CGFloat = 0.12, g: CGFloat = 0.13, b: CGFloat = 0.18
        tuned.getRed(&r, green: &g, blue: &b, alpha: &a)
        return RGBColor(r: Double(r), g: Double(g), b: Double(b))
    }

    /// A Gaussian blur that doesn't darken at the edges: the input is clamped to extent first, so
    /// the blur samples the border's own colour past the edge instead of transparent black
    /// (the "nothing to sample past the edge" problem MediaWidgetArt describes).
    private static func blurred(_ input: CIImage, radius: CGFloat, darken: CGFloat) -> UIImage? {
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = input.clampedToExtent()
        blur.radius = Float(radius)
        guard var output = blur.outputImage?.cropped(to: input.extent) else { return nil }
        if darken > 0 {
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = output
            exposure.ev = Float(-darken * 3)
            output = exposure.outputImage ?? output
        }
        guard let cg = context.createCGImage(output, from: input.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// Builds BitChord's Legacy-Mesh-OFF `ArtworkMesh` texture: 6×6 cover color grid with the
    /// seam row held flat and lower rows flipped & cyclically shifted, smoothstep-resampled and blurred.
    private static func meshBackdrop(from image: UIImage) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let sampleSize = 72
        var pixels = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        let gridDim = 6
        let cells = gridDim * gridDim
        var rSum = [Double](repeating: 0, count: cells)
        var gSum = [Double](repeating: 0, count: cells)
        var bSum = [Double](repeating: 0, count: cells)
        var counts = [Int](repeating: 0, count: cells)

        // CoreGraphics draws origin bottom-left -> top-of-image is y = 0 in buffer depending on orientation,
        // flip row mapping so row 0 aligns with the poster dissolve band and rows 1..5 carry the cover body.
        var signature: UInt64 = 1_469_598_103_934_665_603
        for y in 0..<sampleSize {
            let flippedRow = min(gridDim - 1, ((sampleSize - 1 - y) * gridDim) / sampleSize)
            for x in 0..<sampleSize {
                let col = min(gridDim - 1, (x * gridDim) / sampleSize)
                let cell = flippedRow * gridDim + col
                let offset = (y * sampleSize + x) * 4
                let r = Double(pixels[offset])
                let g = Double(pixels[offset + 1])
                let b = Double(pixels[offset + 2])
                rSum[cell] += r
                gSum[cell] += g
                bSum[cell] += b
                counts[cell] += 1
                if (x & 7) == 0 && (y & 7) == 0 {
                    signature = (signature ^ UInt64(pixels[offset])) &* 1_099_511_628_211
                }
            }
        }

        // Lift saturation gently (vibrance 1.12) and floor lightness (0.045) matching ArtworkMesh.lifted.
        var grid = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: cells)
        for idx in 0..<cells {
            let n = Double(max(counts[idx], 1))
            let base = UIColor(
                red: (rSum[idx] / n) / 255.0,
                green: (gSum[idx] / n) / 255.0,
                blue: (bSum[idx] / n) / 255.0,
                alpha: 1
            )
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
            base.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            let lifted = UIColor(hue: h, saturation: min(1, s * 1.12), brightness: max(0.06, b), alpha: 1)
            var lr: CGFloat = 0, lg: CGFloat = 0, lb: CGFloat = 0
            lifted.getRed(&lr, green: &lg, blue: &lb, alpha: &a)
            grid[idx] = (Double(lr), Double(lg), Double(lb))
        }

        // Cyclically rotate and optionally mirror rows below the seam (row 0 stays locked at the seam).
        let mirror = ((signature >> 3) & 1) == 1
        let shift = Int((signature >> 8) % UInt64(gridDim - 1)) + 1
        var arranged = grid
        for row in 1..<gridDim {
            let base = row * gridDim
            for col in 0..<gridDim {
                let src = mirror ? (gridDim - 1 - col) : col
                arranged[base + col] = grid[base + (src + shift) % gridDim]
            }
        }

        // Smoothstep-resample into a 36×36 texture so cell boundaries dissolve smoothly before Gaussian blur.
        let texSize = 36
        var texPixels = [UInt8](repeating: 255, count: texSize * texSize * 4)
        func smoothstep(_ t: Double) -> Double {
            let x = min(1, max(0, t))
            return x * x * (3 - 2 * x)
        }
        func mixRGB(_ a: (r: Double, g: Double, b: Double), _ b: (r: Double, g: Double, b: Double), _ t: Double) -> (r: Double, g: Double, b: Double) {
            (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t)
        }

        for ty in 0..<texSize {
            let fy = (Double(ty) + 0.5) / Double(texSize) * Double(gridDim) - 0.5
            let y0 = min(gridDim - 1, max(0, Int(floor(fy))))
            let y1 = min(gridDim - 1, y0 + 1)
            let wy = smoothstep(fy - Double(y0))
            for tx in 0..<texSize {
                let fx = (Double(tx) + 0.5) / Double(texSize) * Double(gridDim) - 0.5
                let x0 = min(gridDim - 1, max(0, Int(floor(fx))))
                let x1 = min(gridDim - 1, x0 + 1)
                let wx = smoothstep(fx - Double(x0))
                let top = mixRGB(arranged[y0 * gridDim + x0], arranged[y0 * gridDim + x1], wx)
                let bot = mixRGB(arranged[y1 * gridDim + x0], arranged[y1 * gridDim + x1], wx)
                let final = mixRGB(top, bot, wy)
                let idx = (ty * texSize + tx) * 4
                texPixels[idx] = UInt8(min(255, max(0, Int((final.r * 255).rounded()))))
                texPixels[idx + 1] = UInt8(min(255, max(0, Int((final.g * 255).rounded()))))
                texPixels[idx + 2] = UInt8(min(255, max(0, Int((final.b * 255).rounded()))))
            }
        }

        guard let provider = CGDataProvider(data: Data(texPixels) as CFData),
              let texCG = CGImage(
                width: texSize,
                height: texSize,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: texSize * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else { return nil }

        // Draw smoothstep texture into compact widget-proportioned canvas and apply ArtworkMeshBackdropStyle gaussian polish.
        let canvas = CGSize(width: 240, height: 120)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let scaled = UIGraphicsImageRenderer(size: canvas, format: format).image { rc in
            rc.cgContext.interpolationQuality = .high
            rc.cgContext.draw(texCG, in: CGRect(origin: .zero, size: canvas))
        }
        guard let ci = CIImage(image: scaled) else { return scaled }
        return blurred(ci, radius: 17, darken: 0) ?? scaled
    }
}
