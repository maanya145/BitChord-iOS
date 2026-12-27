import Foundation

/// How a path appended with ``Foundation/URL/appendingPath(_:directoryHint:)`` reads.
public enum URLDirectoryHint: Sendable {
    case isDirectory
    case notDirectory
    case inferFromPath
}

public extension URL {
    /// `URL.appending(path:directoryHint:)` (iOS 16+) on iOS 15's `appendingPathComponent`.
    func appendingPath(_ path: String, directoryHint: URLDirectoryHint = .inferFromPath) -> URL {
        switch directoryHint {
        case .isDirectory: return appendingPathComponent(path, isDirectory: true)
        case .notDirectory: return appendingPathComponent(path, isDirectory: false)
        case .inferFromPath: return appendingPathComponent(path)
        }
    }

    /// `URL(filePath:)` (iOS 16+).
    init(compatFilePath path: String, isDirectory: Bool? = nil) {
        if let isDirectory {
            self.init(fileURLWithPath: path, isDirectory: isDirectory)
        } else {
            self.init(fileURLWithPath: path)
        }
    }

    /// `URL.path(percentEncoded:)` (iOS 16+). Before that, `.path` is always percent-decoded, and
    /// the percent-encoded form comes from `URLComponents` instead (iOS 7+).
    func compatPath(percentEncoded: Bool = true) -> String {
        if #available(iOS 16.0, macOS 13.0, *) {
            return path(percentEncoded: percentEncoded)
        }
        if percentEncoded {
            return URLComponents(url: self, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? path
        }
        return path
    }

    /// `URL.applicationSupportDirectory` (iOS 16+).
    static var compatApplicationSupportDirectory: URL { directory(.applicationSupportDirectory) }
    /// `URL.cachesDirectory` (iOS 16+).
    static var compatCachesDirectory: URL { directory(.cachesDirectory) }
    /// `URL.documentsDirectory` (iOS 16+).
    static var compatDocumentsDirectory: URL { directory(.documentDirectory) }
    /// `URL.temporaryDirectory` (iOS 16+).
    static var compatTemporaryDirectory: URL { FileManager.default.temporaryDirectory }

    private static func directory(_ directory: FileManager.SearchPathDirectory) -> URL {
        FileManager.default.urls(for: directory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }
}
