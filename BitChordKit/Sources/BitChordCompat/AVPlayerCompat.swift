import AVFoundation
import ObjectiveC

public extension AVPlayer {
    /// `defaultRate` (iOS 16): the rate `play()` starts at. Before iOS 16, where there is no such
    /// setting, backed by an associated object on this instance instead — a plain stub returning a
    /// hardcoded 1 would silently drop any rate requested while a deck is paused or has no item yet
    /// (nothing live to carry `.rate`), so the next `play()`/`playImmediately(atRate:)` would always
    /// start at 1× regardless of what was asked for.
    var compatDefaultRate: Float {
        get {
            if #available(iOS 16.0, macOS 13.0, *) { return defaultRate }
            return (objc_getAssociatedObject(self, &Self.compatDefaultRateKey) as? Float) ?? 1
        }
        set {
            if #available(iOS 16.0, macOS 13.0, *) {
                defaultRate = newValue
            } else {
                objc_setAssociatedObject(self, &Self.compatDefaultRateKey, newValue, .OBJC_ASSOCIATION_RETAIN)
            }
        }
    }

    private static var compatDefaultRateKey: UInt8 = 0
}
