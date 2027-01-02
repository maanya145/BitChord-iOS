// Center-crops tall portrait canvas videos (such as 9:16 Spotify Canvases) into 3:4 MP4 clips for the iOS lock screen.

@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

enum CanvasClipCropResult: Sendable {
    case alreadyValidTall
    case cropped
    case unsuitable
}

enum CanvasClipCropper {
    /// Minimum aspect ratio below which a portrait clip is narrower than 3:4 (0.75 - 10% tolerance)
    /// and should be center-cropped to 3:4.
    private static let narrowPortraitThreshold: CGFloat = 0.675

    /// Center-crops `sourceURL` into `destinationURL` as a 3:4 MP4 when its oriented aspect is
    /// narrower than 3:4 (for example 9:16 Spotify Canvases).
    static func cropTo3x4IfNeeded(sourceURL: URL, destinationURL: URL) async -> CanvasClipCropResult {
        do {
            let asset = AVURLAsset(url: sourceURL)
            guard let sourceTrack = try await asset.loadTracks(withMediaType: .video).first else {
                return .unsuitable
            }
            let naturalSize = try await sourceTrack.load(.naturalSize)
            let preferredTransform = try await sourceTrack.load(.preferredTransform)
            let transformed = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
            let displaySize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
            guard displaySize.width >= 2, displaySize.height >= 2 else { return .unsuitable }

            let aspect = displaySize.width / displaySize.height
            if abs(aspect - 0.75) <= 0.075 {
                return .alreadyValidTall
            }
            guard aspect < narrowPortraitThreshold else {
                return .unsuitable
            }

            let targetWidth = CGFloat((Int(displaySize.width.rounded(.down)) / 2) * 2)
            let targetHeight = CGFloat((Int((Double(targetWidth) / 0.75).rounded()) / 2) * 2)
            guard targetWidth >= 2, targetHeight >= 2, targetHeight <= displaySize.height else {
                return .unsuitable
            }

            let duration = try await asset.load(.duration)
            guard duration.isValid, duration > .zero else { return .unsuitable }
            let nominalFrameRate = try await sourceTrack.load(.nominalFrameRate)
            let fps = Int32(max(1, min(120, Int((nominalFrameRate > 0 ? nominalFrameRate : 30).rounded()))))

            let composition = AVMutableComposition()
            guard let compTrack = composition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) else {
                return .unsuitable
            }
            try compTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: duration),
                of: sourceTrack,
                at: .zero
            )

            let cropX = (displaySize.width - targetWidth) / 2
            let cropY = (displaySize.height - targetHeight) / 2
            let layerTransform = preferredTransform.concatenating(
                CGAffineTransform(
                    translationX: -transformed.origin.x - cropX,
                    y: -transformed.origin.y - cropY
                )
            )

            let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compTrack)
            layerInstruction.setTransform(layerTransform, at: .zero)

            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
            instruction.layerInstructions = [layerInstruction]

            let videoComposition = AVMutableVideoComposition()
            videoComposition.renderSize = CGSize(width: targetWidth, height: targetHeight)
            videoComposition.frameDuration = CMTime(value: 1, timescale: fps)
            videoComposition.instructions = [instruction]

            guard let exporter = AVAssetExportSession(
                asset: composition,
                presetName: AVAssetExportPresetHighestQuality
            ) else {
                return .unsuitable
            }
            exporter.videoComposition = videoComposition
            exporter.shouldOptimizeForNetworkUse = false

            try? FileManager.default.removeItem(at: destinationURL)
            if #available(iOS 18.0, macOS 15.0, *) {
                try await exporter.export(to: destinationURL, as: .mp4)
            } else {
                exporter.outputURL = destinationURL
                exporter.outputFileType = .mp4
                await withCheckedContinuation { continuation in
                    exporter.exportAsynchronously {
                        continuation.resume()
                    }
                }
                guard exporter.status == .completed else {
                    if let error = exporter.error {
                        canvasLogWarning("CanvasClipCropper: export failed: \(error.localizedDescription)")
                    }
                    return .unsuitable
                }
            }
            return FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false))
                ? .cropped
                : .unsuitable
        } catch {
            canvasLogWarning("CanvasClipCropper: failed to crop clip: \(error.localizedDescription)")
            return .unsuitable
        }
    }
}
