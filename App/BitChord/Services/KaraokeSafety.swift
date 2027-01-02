// Checks iOS app headroom and times the first full SCNet window for this device and build.
import Automix
import Foundation
import Observation
import os

@MainActor @Observable
final class KaraokeSafety {
    private static let log = Logger(subsystem: "com.music.bitchord", category: "Karaoke")
    private static let verdictKey = "karaoke.deviceBenchmark"
    private let revision: String
    private var capable: Bool?
    var tooSlow: Bool { capable == false }

    init() {
        let info = ProcessInfo.processInfo
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        revision = "\(build)-\(KaraokeModel.modelRevision)-\(info.physicalMemory)-\(info.processorCount)"
        let stored = UserDefaults.standard.dictionary(forKey: Self.verdictKey)
        if stored?["revision"] as? String == revision {
            capable = stored?["capable"] as? Bool
        }
    }

    static var hot: Bool { TrackAnalyzer.deviceIsHot }

    var startFailure: String? {
        if tooSlow { return "karaoke_setting_unsupported" }
        if Self.hot { return "karaoke_hot" }
        #if !targetEnvironment(simulator)
        // SCNet peaked near 960 MB in local measurements. Leave room for playback and UI.
        if os_proc_available_memory() < 1_200_000_000 { return "karaoke_memory" }
        #endif
        return nil
    }

    /// Like Android, count decoding and resampling, exclude the model download and setup.
    /// Avoid a persistent rejection from a short tail, suspended app or throttled CPU.
    func accepts(window: KaraokeWindow, step: Double, elapsed: Duration, canMeasure: Bool) -> Bool {
        if let capable { return capable }
        guard window.end - window.start >= KaraokeModel.segmentSeconds * 0.9 else { return true }
        let fast = elapsed <= .seconds(step / 1.8)
        Self.log.info("Karaoke window took \(elapsed.description), meets 1.8x target: \(fast)")
        guard canMeasure else { return fast }
        capable = fast
        UserDefaults.standard.set(["revision": revision, "capable": fast], forKey: Self.verdictKey)
        return fast
    }
}
