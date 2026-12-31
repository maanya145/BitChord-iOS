import BitChordCore
import CrashReporting
import MetricKit
import Observation
import UIKit

/// Crash reports: sent only by people who said yes, and asked about once, after a first crash.
///
/// With the setting on, ``CrashReporter`` records a crash and sends it on the next launch. Until
/// then iOS's own report (MetricKit hands an app its last crash soon after launch) tells the app it
/// crashed, so it can ask; a yes sends that one too. The report also sits beside the diagnostic
/// log, for "Share diagnostic log".
@MainActor @Observable
final class CrashReports {
    static let shared = CrashReports()
    /// The inbox this build sends to. Without one there is nothing to ask or to switch on.
    static var isAvailable: Bool { CrashReporter.inbox != nil }

    private(set) var isAsking = false

    private let log: DiagnosticLog
    private let settings: AppSettings
    private let defaults: UserDefaults
    private let inbox: String?
    private let reporter: Reporter
    private var unsent: Data?
    private var isRecording = false
    private var listener: Listener?
    private var tracker: AnyObject?
    private static let askedKey = "crash_reports_asked"

    struct Reporter {
        var start: (String) -> Void = CrashReporter.start
        var stop: () -> Void = CrashReporter.stop
        var send: (Data) -> Void = CrashReporter.send(systemReport:)
    }

    init(log: DiagnosticLog = .shared, settings: AppSettings = .shared, defaults: UserDefaults = .standard,
         inbox: String? = CrashReporter.inbox, reporter: Reporter = Reporter()) {
        self.log = log
        self.settings = settings
        self.defaults = defaults
        self.inbox = inbox
        self.reporter = reporter
    }

    /// As early in the launch as possible: what happens before it isn't recorded.
    func start() {
        guard listener == nil else { return }
        followSetting()
        tracker = ChangeTracker.track({ [settings] in settings.sendCrashReports }, initial: false) { [weak self] _ in
            self?.followSetting()
        }
        let listener = Listener { [weak self] report in self?.receive(report) }
        self.listener = listener
        MXMetricManager.shared.add(listener)
    }

    func followSetting() {
        guard let inbox, settings.sendCrashReports != isRecording else { return }
        isRecording.toggle()
        if isRecording { reporter.start(inbox) } else { reporter.stop() }
    }

    /// iOS's report of the last run's crash.
    func receive(_ report: Data) {
        log.saveCrashReport(report)
        guard inbox != nil, !settings.sendCrashReports, !defaults.bool(forKey: Self.askedKey) else { return }
        unsent = report
        isAsking = true
    }

    func answer(send: Bool) {
        defaults.set(true, forKey: Self.askedKey)
        isAsking = false
        defer { unsent = nil }
        guard send else { return }
        settings.sendCrashReports = true
        followSetting()
        if let unsent { reporter.send(unsent) }
    }

    /// Puts the question up once nothing else is on screen: UIKit drops an alert shown under a sheet.
    /// SwiftUI's alert can't colour one button, and the app's own accent is pink.
    func ask(over screen: @MainActor () -> UIViewController? = CrashReports.screen, checkingEvery interval: Duration = .seconds(1)) async {
        while isAsking, !Task.isCancelled {
            if let screen = screen(), screen.presentedViewController == nil {
                return screen.present(question(), animated: true)
            }
            try? await Task.sleep(for: interval)
        }
    }

    func question() -> UIAlertController {
        let alert = UIAlertController(title: L10n.crashReportTitle, message: L10n.crashReportBody, preferredStyle: .alert)
        let send = UIAlertAction(title: L10n.crashReportSend, style: .default) { [weak self] _ in self?.answer(send: true) }
        alert.addAction(UIAlertAction(title: L10n.listenTogetherNotNow, style: .cancel) { [weak self] _ in self?.answer(send: false) })
        alert.addAction(send)
        alert.preferredAction = send
        alert.view.tintColor = .systemBlue
        return alert
    }

    static func screen() -> UIViewController? {
        UIApplication.shared.connectedScenes.lazy
            .filter { $0.activationState == .foregroundActive }
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
    }

    private final class Listener: NSObject, MXMetricManagerSubscriber {
        private let onCrash: @MainActor (Data) -> Void

        init(onCrash: @escaping @MainActor (Data) -> Void) {
            self.onCrash = onCrash
        }

        /// Called off the main thread. Hangs and disk-write reports arrive here too; only crashes count.
        func didReceive(_ payloads: [MXDiagnosticPayload]) {
            guard let report = payloads.reversed().lazy.compactMap({ CrashReporter.own(systemReport: $0.jsonRepresentation()) }).first
            else { return }
            Task { @MainActor [onCrash] in onCrash(report) }
        }

        func didReceive(_ payloads: [MXMetricPayload]) {}
    }
}
