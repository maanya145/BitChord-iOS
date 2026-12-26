// Shared transparent idle wallpaper storage, SpringBoard widget slot crop geometry, and App Group configuration.

import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import os
import UIKit

/// Normalized widget family used to compute exact iOS Home Screen wallpaper crops.
enum WidgetWallpaperSize: String, Codable, Sendable {
    case small
    case medium
    case large
}

/// Vertical grid row on the iOS Home Screen.
enum WidgetWallpaperRow: String, CaseIterable, Codable, Sendable {
    case top
    case middle
    case bottom

    var displayName: String {
        switch self {
        case .top: return SharedStrings.widgetSlotTop
        case .middle: return SharedStrings.widgetSlotMiddle
        case .bottom: return SharedStrings.widgetSlotBottom
        }
    }
}

/// Horizontal column on the iOS Home Screen for 2×2 widgets.
enum WidgetWallpaperColumn: String, CaseIterable, Codable, Sendable {
    case left
    case right

    var displayName: String {
        switch self {
        case .left: return SharedStrings.widgetSlotLeft
        case .right: return SharedStrings.widgetSlotRight
        }
    }
}

/// Concrete placement slot of a Home Screen widget.
enum WidgetWallpaperSlot: String, CaseIterable, Codable, Sendable {
    case topLeft
    case topRight
    case middleLeft
    case middleRight
    case bottomLeft
    case bottomRight
    case topWide
    case middleWide
    case bottomWide
    case topLarge
    case bottomLarge

    var displayName: String {
        switch self {
        case .topLeft: return SharedStrings.widgetSlotTopLeft
        case .topRight: return SharedStrings.widgetSlotTopRight
        case .middleLeft: return SharedStrings.widgetSlotMiddleLeft
        case .middleRight: return SharedStrings.widgetSlotMiddleRight
        case .bottomLeft: return SharedStrings.widgetSlotBottomLeft
        case .bottomRight: return SharedStrings.widgetSlotBottomRight
        case .topWide: return SharedStrings.widgetSlotTopSize("4×2 / 4×1")
        case .middleWide: return SharedStrings.widgetSlotMiddleSize("4×2 / 4×1")
        case .bottomWide: return SharedStrings.widgetSlotBottomSize("4×2 / 4×1")
        case .topLarge: return SharedStrings.widgetSlotTopSize("4×4")
        case .bottomLarge: return SharedStrings.widgetSlotBottomSize("4×4")
        }
    }

    static func slot(for size: WidgetWallpaperSize, row: WidgetWallpaperRow, column: WidgetWallpaperColumn = .left) -> WidgetWallpaperSlot {
        switch size {
        case .small:
            switch (row, column) {
            case (.top, .left): return .topLeft
            case (.top, .right): return .topRight
            case (.middle, .left): return .middleLeft
            case (.middle, .right): return .middleRight
            case (.bottom, .left): return .bottomLeft
            case (.bottom, .right): return .bottomRight
            }
        case .medium:
            switch row {
            case .top: return .topWide
            case .middle: return .middleWide
            case .bottom: return .bottomWide
            }
        case .large:
            switch row {
            case .top: return .topLarge
            case .middle, .bottom: return .bottomLarge
            }
        }
    }
}

/// User-configured transparent idle background settings shared via the App Group.
struct WidgetWallpaperConfig: Codable, Equatable, Sendable {
    var isEnabled: Bool = true
    var defaultRow: WidgetWallpaperRow = .middle
    var defaultColumn: WidgetWallpaperColumn = .left
    var dimOpacity: Double = 0.16
    var blurRadius: Double = 0
    var verticalOffsetFraction: Double = 0

    static let defaultsKey = "transparent_idle_wallpaper_config"

    static func load(from defaults: UserDefaults? = NowPlayingSnapshot.sharedDefaults) -> WidgetWallpaperConfig {
        guard let data = defaults?.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(WidgetWallpaperConfig.self, from: data) else {
            return WidgetWallpaperConfig()
        }
        return decoded
    }

    func save(to defaults: UserDefaults? = NowPlayingSnapshot.sharedDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults?.set(data, forKey: Self.defaultsKey)
        defaults?.synchronize()
    }
}

/// Stores and crops the user's Home Screen wallpaper screenshot cleanly for idle transparent widgets.
enum WidgetWallpaperStore {
    static let fileName = "home_screen_wallpaper.jpg"
    private static let logger = Logger(subsystem: "com.music.bitchord", category: "WidgetWallpaper")
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    static var fileURL: URL? {
        NowPlayingSnapshot.containerURL?.appending(path: fileName)
    }

    static var hasWallpaper: Bool {
        guard let url = fileURL else { return false }
        return FileManager.default.fileExists(atPath: url.path())
    }

    /// Normalizes orientation and saves the imported Home Screen screenshot into the App Group container.
    @discardableResult
    static func saveWallpaper(_ image: UIImage) -> Bool {
        guard let url = fileURL else { return false }
        let normalized = normalizeOrientation(image)
        guard let data = normalized.jpegData(compressionQuality: 0.90) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            logger.error("Failed to save transparent idle wallpaper: \(error.localizedDescription)")
            return false
        }
    }

    /// Removes the stored Home Screen wallpaper screenshot from the App Group container.
    static func clearWallpaper() {
        guard let url = fileURL else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path()) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            logger.error("Failed to remove transparent idle wallpaper: \(error.localizedDescription)")
        }
    }

    /// Loads the saved Home Screen screenshot for in-app previews.
    static func loadMasterImage() -> UIImage? {
        guard let url = fileURL, FileManager.default.fileExists(atPath: url.path()),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return UIImage(data: data)
    }

    /// Crops and optionally softens the exact Home Screen wallpaper slice for `slot` within WidgetKit memory limits.
    static func loadCroppedWallpaper(
        size: WidgetWallpaperSize,
        overrideRow: WidgetWallpaperRow? = nil,
        overrideColumn: WidgetWallpaperColumn? = nil,
        config: WidgetWallpaperConfig = WidgetWallpaperConfig.load()
    ) -> UIImage? {
        guard config.isEnabled,
              let url = fileURL,
              FileManager.default.fileExists(atPath: url.path()),
              let data = try? Data(contentsOf: url),
              let fullImage = UIImage(data: data),
              let cgImage = fullImage.cgImage else {
            return nil
        }

        let row = overrideRow ?? config.defaultRow
        let column = overrideColumn ?? config.defaultColumn
        let slot = WidgetWallpaperSlot.slot(for: size, row: row, column: column)
        let normRect = normalizedCropRect(
            for: slot,
            imageSize: CGSize(width: cgImage.width, height: cgImage.height),
            verticalOffsetFraction: config.verticalOffsetFraction
        )
        let pixelRect = CGRect(
            x: max(0, (normRect.minX * CGFloat(cgImage.width)).rounded()),
            y: max(0, (normRect.minY * CGFloat(cgImage.height)).rounded()),
            width: min(CGFloat(cgImage.width), max(16, (normRect.width * CGFloat(cgImage.width)).rounded())),
            height: min(CGFloat(cgImage.height), max(16, (normRect.height * CGFloat(cgImage.height)).rounded()))
        ).intersection(CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))

        guard pixelRect.width > 16, pixelRect.height > 16,
              let croppedCG = cgImage.cropping(to: pixelRect) else {
            return nil
        }

        let cropped = downscaleCropIfNeeded(UIImage(cgImage: croppedCG), maxLongestSide: 960)
        guard config.blurRadius > 0.2, let ci = CIImage(image: cropped) else {
            return cropped
        }
        return blurred(ci, radius: CGFloat(config.blurRadius) * 1.8) ?? cropped
    }

    /// SpringBoard normalized bounds calibrated from iOS Home Screen geometry across modern iPhone aspect ratios.
    static func normalizedCropRect(
        for slot: WidgetWallpaperSlot,
        imageSize: CGSize,
        verticalOffsetFraction: Double = 0
    ) -> CGRect {
        let iw = max(imageSize.width, 1)
        let ih = max(imageSize.height, 1)
        let aspect = ih / iw

        let marginX: CGFloat = 0.0655
        let smallW: CGFloat = 0.4088
        let wideW: CGFloat = 0.8690
        let colGap: CGFloat = 1 - 2 * marginX - 2 * smallW
        let leftX = marginX
        let rightX = marginX + smallW + colGap

        // Calibrated from real SpringBoard metrics: Dynamic Island (~2.17 aspect), Notch (~2.16), or classic Home button (~1.78).
        let topY: CGFloat
        let rowH: CGFloat
        let rowGap: CGFloat
        if aspect < 1.95 {
            topY = 0.046
            rowH = 0.214
            rowGap = 0.044
        } else if iw >= 1190 {
            // Dynamic Island displays (1206×2622, 1179×2556, 1290×2796, 1320×2868).
            topY = 0.1030
            rowH = 0.1880
            rowGap = 0.0416
        } else {
            // Standard notched Face ID iPhones (1170×2532, 1125×2436).
            topY = 0.0940
            rowH = 0.1875
            rowGap = 0.0415
        }

        let midY = topY + rowH + rowGap
        let botY = midY + rowH + rowGap
        let largeH = 2 * rowH + rowGap
        let offset = CGFloat(min(0.06, max(-0.06, verticalOffsetFraction)))

        let rect: CGRect
        switch slot {
        case .topLeft:
            rect = CGRect(x: leftX, y: topY, width: smallW, height: rowH)
        case .topRight:
            rect = CGRect(x: rightX, y: topY, width: smallW, height: rowH)
        case .middleLeft:
            rect = CGRect(x: leftX, y: midY, width: smallW, height: rowH)
        case .middleRight:
            rect = CGRect(x: rightX, y: midY, width: smallW, height: rowH)
        case .bottomLeft:
            rect = CGRect(x: leftX, y: botY, width: smallW, height: rowH)
        case .bottomRight:
            rect = CGRect(x: rightX, y: botY, width: smallW, height: rowH)
        case .topWide:
            rect = CGRect(x: leftX, y: topY, width: wideW, height: rowH)
        case .middleWide:
            rect = CGRect(x: leftX, y: midY, width: wideW, height: rowH)
        case .bottomWide:
            rect = CGRect(x: leftX, y: botY, width: wideW, height: rowH)
        case .topLarge:
            rect = CGRect(x: leftX, y: topY, width: wideW, height: largeH)
        case .bottomLarge:
            rect = CGRect(x: leftX, y: midY, width: wideW, height: largeH)
        }

        let shiftedY = min(max(0, rect.minY + offset), max(0, 1 - rect.height))
        return CGRect(x: rect.minX, y: shiftedY, width: rect.width, height: rect.height)
    }

    private static func normalizeOrientation(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    private static func downscaleCropIfNeeded(_ image: UIImage, maxLongestSide: CGFloat) -> UIImage {
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        let longest = max(w, h)
        guard longest > maxLongestSide, w > 0, h > 0 else { return image }
        let ratio = maxLongestSide / longest
        let target = CGSize(width: (w * ratio).rounded(), height: (h * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    private static func blurred(_ input: CIImage, radius: CGFloat) -> UIImage? {
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = input.clampedToExtent()
        blur.radius = Float(radius)
        guard let output = blur.outputImage?.cropped(to: input.extent),
              let cg = ciContext.createCGImage(output, from: input.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
