// Renders signature vectors and paper scans as transparent ink while preserving autograph photos.

import BitChordCore
import CoreGraphics
import Foundation
import ImageIO
import WebKit

public final class SignatureInk: Sendable {
    public let image: CGImage
    public let isTemplate: Bool

    private init(_ image: CGImage, template: Bool) {
        self.image = image
        isTemplate = template
    }

    static func decode(_ data: Data, svg: Bool) async -> SignatureInk? {
        do {
            let vector = svg || String(decoding: data.prefix(4096), as: UTF8.self).contains("<svg")
            let bytes = vector ? try await rasterize(data) : data
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return ink(from: image)
        } catch {
            if !Task.isCancelled { DebugLog.w("SignatureInk", "Unable to render signature image") }
            return nil
        }
    }

    /// WebKit decodes the SVG as image data in a blank, nonpersistent view. Provider markup is
    /// never inserted into the document or evaluated as code.
    @MainActor
    private static func rasterize(_ data: Data) async throws -> Data {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        defer { view.stopLoading() }
        do {
            let result = try await view.callAsyncJavaScript("""
                const image = new Image();
                image.src = "data:image/svg+xml;base64," + encoded;
                await image.decode();
                if (!image.naturalWidth || !image.naturalHeight) return null;
                const scale = 1600 / Math.max(image.naturalWidth, image.naturalHeight);
                const canvas = document.createElement("canvas");
                canvas.width = Math.max(1, Math.round(image.naturalWidth * scale));
                canvas.height = Math.max(1, Math.round(image.naturalHeight * scale));
                canvas.getContext("2d").drawImage(image, 0, 0, canvas.width, canvas.height);
                return canvas.toDataURL("image/png").split(",")[1];
                """, arguments: ["encoded": data.base64EncodedString()], in: nil, contentWorld: .defaultClient)
            guard let encoded = result as? String, let png = Data(base64Encoded: encoded) else {
                throw URLError(.cannotDecodeContentData)
            }
            return png
        } catch {
            if !Task.isCancelled { DebugLog.d("SignatureInk", "SVG decoding failed") }
            throw error
        }
    }

    private static func ink(from image: CGImage) -> SignatureInk? {
        let width = image.width, height = image.height
        let layout = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: layout), let buffer = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = buffer.assumingMemoryBound(to: UInt8.self)
        let count = width * height
        var paper = 0, clear = 0, ink = 0
        for i in stride(from: 0, to: count * 4, by: 4) {
            let alpha = Int(pixels[i + 3])
            if alpha == 0 { clear += 1; continue }
            // RGB is premultiplied, so alpha minus luminance is darkness times source alpha.
            let luma = (299 * Int(pixels[i]) + 587 * Int(pixels[i+1]) + 114 * Int(pixels[i+2]) + 500) / 1000
            if luma > 234 { paper += 1 }
            let mask = UInt8(max(0, alpha - luma))
            if mask > 16 { ink += 1 }
            for channel in 0...3 { pixels[i + channel] = mask }
        }
        guard clear < count else { return nil }
        // A transparent vector or PNG already has an alpha mask. Keep opaque photos in color.
        guard paper * 100 >= count * 55 else { return SignatureInk(image, template: clear > count / 4) }
        guard ink > 0, let result = context.makeImage() else { return nil }
        return SignatureInk(result, template: true)
    }
}
