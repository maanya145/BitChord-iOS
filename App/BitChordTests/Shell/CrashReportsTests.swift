import XCTest
@testable import BitChord
@testable import BitChordCore
@testable import CrashReporting

@MainActor
final class CrashReportsTests: XCTestCase {
    private var events: [String] = []
    private let crash = Data("crash".utf8)

    private func make(_ settings: AppSettings, defaults: UserDefaults, inbox: String? = "inbox") -> CrashReports {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return CrashReports(log: DiagnosticLog(directory: directory), settings: settings, defaults: defaults, inbox: inbox,
                            reporter: .init(start: { [weak self] in self?.events.append("start \($0)") },
                                            stop: { [weak self] in self?.events.append("stop") },
                                            send: { [weak self] in self?.events.append("send " + String(decoding: $0, as: UTF8.self)) }))
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "bitchord.crash-reports.tests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    func testNothingIsSentUntilTheListenerSaysYesAndThenThatCrashIsToo() throws {
        let settings = makeTestSettings()
        let reports = make(settings, defaults: try makeDefaults())
        reports.followSetting()
        reports.receive(crash)
        XCTAssertTrue(reports.isAsking)
        XCTAssertEqual(events, [])

        reports.answer(send: true)
        XCTAssertFalse(reports.isAsking)
        XCTAssertTrue(settings.sendCrashReports)
        XCTAssertEqual(events, ["start inbox", "send crash"])

        reports.receive(crash)
        XCTAssertFalse(reports.isAsking, "the recorder sends later crashes itself")
        settings.sendCrashReports = false
        reports.followSetting()
        XCTAssertEqual(events, ["start inbox", "send crash", "stop"])
    }

    func testNotNowSendsNothingAndIsNotAskedAgain() throws {
        let settings = makeTestSettings(), defaults = try makeDefaults()
        let reports = make(settings, defaults: defaults)
        reports.receive(crash)
        XCTAssertTrue(reports.isAsking, "the first crash asks")
        reports.answer(send: false)
        XCTAssertFalse(reports.isAsking)
        XCTAssertFalse(settings.sendCrashReports)

        let relaunched = make(settings, defaults: defaults)
        relaunched.receive(crash)
        XCTAssertFalse(relaunched.isAsking)
        XCTAssertEqual(events, [])
    }

    func testABuildWithNowhereToSendNeverAsks() throws {
        let reports = make(makeTestSettings(), defaults: try makeDefaults(), inbox: nil)
        reports.receive(crash)
        XCTAssertFalse(reports.isAsking)
    }

    func testAReportSaysWhichAppSystemAndDeviceAndNothingMore() {
        let sent = CrashReporter.essentials([
            "app": ["app_version": "1.0.3", "device_app_hash": "an ID", "app_start_time": "noon"],
            "os": ["name": "iPadOS", "version": "27.2", "rooted": false],
            "device": ["model": "iPad16,3", "locale": "en_IN", "free_storage": 1, "boot_time": "noon"],
            "culture": ["timezone": "Asia/Kolkata"],
        ])
        XCTAssertEqual(sent.mapValues { $0.keys.sorted() },
                       ["app": ["app_version"], "os": ["name", "version"], "device": ["model"]])
    }

    func testTheSystemsOwnReportKeepsTheCrashAndDropsTheRegion() throws {
        let report = Data(#"{"timeStampBegin":"noon","hangDiagnostics":[{}],"crashDiagnostics":[{"callStackTree":{"a":1},"diagnosticMetaData":{"osVersion":"27.2","regionFormat":"IN"}}]}"#.utf8)
        let sent = try XCTUnwrap(CrashReporter.essentials(systemReport: report))
        XCTAssertEqual(String(decoding: sent, as: UTF8.self),
                       #"{"crashDiagnostics":[{"callStackTree":{"a":1},"diagnosticMetaData":{"osVersion":"27.2"}}]}"#)
        XCTAssertNil(CrashReporter.essentials(systemReport: Data("not a report".utf8)))
    }

    func testCrashesOfOtherAppsInTheSameContainerAreLeftOut() throws {
        func crash(_ bundleID: String, _ binary: String) -> String {
            #"{"callStackTree":{"callStacks":[{"callStackRootFrames":[{"binaryName":"dyld","subFrames":[{"binaryName":"\#(binary)"}]}]}]},"diagnosticMetaData":{"bundleIdentifier":"\#(bundleID)"}}"#
        }
        func own(_ crashes: String...) -> Data? {
            CrashReporter.own(systemReport: Data(#"{"crashDiagnostics":[\#(crashes.joined(separator: ","))]}"#.utf8),
                              bundleID: "our.app", executable: "BitChord")
        }
        XCTAssertNil(own(crash("a.container", "Game")))
        let contained = crash("a.container", "BitChord"), installed = crash("our.app", "UIKitCore")
        let kept = try XCTUnwrap(own(contained, crash("a.container", "Game"), installed))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: kept) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: Data(#"{"crashDiagnostics":[\#(contained),\#(installed)]}"#.utf8)) as? NSDictionary)
    }

    func testTheQuestionWaitsForAnOpenSheetAndOffersSendFirst() async throws {
        let reports = make(makeTestSettings(), defaults: try makeDefaults())
        reports.receive(crash)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let screen = UIViewController(), sheet = UIViewController()
        window.rootViewController = screen
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        screen.present(sheet, animated: false)

        let asking = Task { await reports.ask(over: { screen }, checkingEvery: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertIdentical(screen.presentedViewController, sheet)

        await withCheckedContinuation { done in screen.dismiss(animated: false) { done.resume() } }
        await asking.value
        let question = try XCTUnwrap(screen.presentedViewController as? UIAlertController)
        XCTAssertEqual(question.preferredAction?.title, L10n.crashReportSend)
        XCTAssertEqual(question.actions.count, 2)
    }
}
