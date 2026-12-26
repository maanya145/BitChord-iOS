import Foundation

/// Bind once per Now Playing session. Progress, artwork and lyric updates can arrive frequently.
@MainActor
struct NowPlayingParent {
    private let bind: () -> Bool
    private var bound = false

    init(bind: @escaping () -> Bool) {
        self.bind = bind
    }

    mutating func update(hasItem: Bool) {
        if !hasItem {
            bound = false
        } else if !bound {
            bound = bind()
        }
    }
}

#if os(iOS) && BITCHORD_SIDELOAD
/// A re-signer can leave MediaRemote targeting an App ID that SpringBoard can't open.
/// Only the sideload IPA uses this private API. Keep the framework loaded for the
/// lifetime of the cached function pointers and leave normal publication alone if absent.
extension NowPlayingParent {
    private typealias LocalOrigin = @convention(c) () -> OpaquePointer?
    private typealias SetParent = @convention(c) (OpaquePointer, CFString) -> Void

    static let sideloaded: NowPlayingParent? = {
        guard let installedID = Bundle.main.bundleIdentifier, !installedID.isEmpty,
              let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY),
              let get = dlsym(handle, "MRMediaRemoteGetLocalOrigin"),
              let set = dlsym(handle, "MRMediaRemoteSetParentApplication") else { return nil }

        let origin = unsafeBitCast(get, to: LocalOrigin.self)
        let setParent = unsafeBitCast(set, to: SetParent.self)
        return NowPlayingParent {
            guard let local = origin() else { return false }
            setParent(local, installedID as CFString)
            return true
        }
    }()
}
#endif
