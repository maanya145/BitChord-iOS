import AVFoundation

public extension AVPlayer {
    /// `defaultRate` (iOS 16): the rate `play()` starts at. Always 1 before iOS 16, where there is
    /// no such setting.
    var compatDefaultRate: Float {
        get {
            if #available(iOS 16.0, *) { return defaultRate }
            return 1
        }
        set {
            if #available(iOS 16.0, *) { defaultRate = newValue }
        }
    }
}
