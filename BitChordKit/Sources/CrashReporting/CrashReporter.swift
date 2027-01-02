import Foundation
import Sentry

/// Sends crashes, and only crashes, to the project's crash inbox (Sentry).
///
/// Everything else the SDK can watch is off: usage sessions, screens, taps, network calls, logs and
/// performance. A crash caught in one run is sent at the start of the next.
public enum CrashReporter {
    /// `https://<public key>@<our relay>/<project>`. The relay is on our own domain because DNS ad
    /// blockers refuse Sentry's. The key only allows sending. Nil hides the feature.
    public static let inbox: String? = "https://c2e4dbbf2ff9ed78aaa7ccd1f8c4ac17@reports.zolsia.com/4512605342531584"

    public static func start(_ inbox: String) {
        SentrySDK.start { configure($0, inbox: inbox) }
    }

    /// Stops recording and sending.
    public static func stop() { SentrySDK.close() }

    /// Sends iOS's own report of a crash that happened before recording was on.
    public static func send(systemReport: Data) {
        guard let systemReport = essentials(systemReport: systemReport) else { return }
        SentrySDK.capture(message: "Crash from before reports were on") { scope in
            scope.addAttachment(Attachment(data: systemReport, filename: "crash.json", contentType: "application/json"))
        }
    }

    /// `systemReport` without what other apps did, or nil when no crash of ours is left. Inside an app
    /// container iOS files every app in it under the container and hands each of them all of it.
    public static func own(systemReport: Data, bundleID: String? = Bundle.main.bundleIdentifier,
                           executable: String? = Bundle.main.infoDictionary?["CFBundleExecutable"] as? String) -> Data? {
        guard var report = try? JSONSerialization.jsonObject(with: systemReport) as? [String: Any] else { return nil }
        for (kind, value) in report {
            guard let diagnostics = value as? [[String: Any]] else { continue }
            report[kind] = diagnostics.filter { diagnostic in
                let about = diagnostic["diagnosticMetaData"] as? [String: Any]
                if let bundleID, about?["bundleIdentifier"] as? String == bundleID { return true }
                guard let executable, let tree = diagnostic["callStackTree"] else { return false }
                return runs(executable, in: tree)
            }
        }
        guard let crashes = report["crashDiagnostics"] as? [[String: Any]], !crashes.isEmpty else { return nil }
        return try? JSONSerialization.data(withJSONObject: report, options: .sortedKeys)
    }

    /// Whether a frame of `callStackTree` is in `executable`. A loop: frames nest as deep as the stack was.
    private static func runs(_ executable: String, in callStackTree: Any) -> Bool {
        var left: [Any] = [callStackTree]
        while let node = left.popLast() {
            if let frame = node as? [String: Any] {
                if frame["binaryName"] as? String == executable { return true }
                left += Array(frame.values)
            } else if let list = node as? [Any] {
                left += list
            }
        }
        return false
    }

    static func configure(_ options: Options, inbox: String) {
        options.dsn = inbox
        options.sendDefaultPii = false
        options.enableAutoSessionTracking = false
        options.enableAutoPerformanceTracing = false
        options.enableAppHangTracking = false
        options.enableWatchdogTerminationTracking = false
        options.enableAutoBreadcrumbTracking = false
        options.enableNetworkBreadcrumbs = false
        options.enableNetworkTracking = false
        options.enableCaptureFailedRequests = false
        options.enableFileIOTracing = false
        options.enableCoreDataTracing = false
        options.enableSwizzling = false
        options.sendClientReports = false
        options.maxBreadcrumbs = 0
        options.beforeSend = { event in
            event.user = nil // the SDK makes up an ID for each install
            event.context = event.context.map(essentials)
            return event
        }
    }

    /// iOS's report without the region, the times and anything that isn't a crash.
    static func essentials(systemReport: Data) -> Data? {
        let kept: Set<String> = [
            "appVersion", "appBuildVersion", "bundleIdentifier", "osVersion", "deviceType", "platformArchitecture",
            "exceptionType", "exceptionCode", "signal", "terminationReason", "virtualMemoryRegionInfo", "objectiveCexceptionReason",
        ]
        guard let report = try? JSONSerialization.jsonObject(with: systemReport) as? [String: Any],
              let crashes = report["crashDiagnostics"] as? [[String: Any]] else { return nil }
        let trimmed = crashes.map { crash in
            var crash = crash
            crash["diagnosticMetaData"] = (crash["diagnosticMetaData"] as? [String: Any])?.filter { kept.contains($0.key) }
            return crash
        }
        return try? JSONSerialization.data(withJSONObject: ["crashDiagnostics": trimmed], options: .sortedKeys)
    }

    /// What it takes to look into a crash: the app's version, iOS's version and the kind of device.
    /// The SDK also adds the language, storage, memory, boot time and more.
    static func essentials(_ context: [String: [String: Any]]) -> [String: [String: Any]] {
        let kept: [String: Set<String>] = [
            "app": ["app_identifier", "app_version", "app_build", "in_foreground"],
            "os": ["name", "version", "build"],
            "device": ["family", "model", "arch"],
        ]
        return context.reduce(into: [:]) { result, entry in
            guard let names = kept[entry.key] else { return }
            result[entry.key] = entry.value.filter { names.contains($0.key) }
        }
    }
}
