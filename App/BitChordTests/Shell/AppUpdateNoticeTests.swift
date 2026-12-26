import XCTest
import BitChordCore
@testable import BitChord

@MainActor
final class AppUpdateNoticeTests: XCTestCase {
    /// A launch whose one check has found a newer release.
    private func launch() async -> (notice: AppUpdateNotice, checks: HTTPRecordingStub) {
        let stub = HTTPRecordingStub { _ in
            .json(#"{"apps":[{"versions":[{"version":"999.0","buildVersion":"9","localizedDescription":"Fixes"}]}]}"#)
        }
        let notice = AppUpdateNotice()
        notice.checkOnce(after: .zero, session: stub.session)
        notice.checkOnce(after: .zero, session: stub.session)
        // The check runs at background priority: a runner still settling can hold it back for a while.
        await waitUntil("the release is found", timeout: 40) { notice.available != nil }
        return (notice, stub)
    }

    private func makeScreen() -> UIViewController {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let screen = UIViewController()
        window.rootViewController = screen
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in window.isHidden = true }
        return screen
    }

    func testItShowsItselfOnceALaunchAndReopensByHand() async throws {
        let (notice, checks) = await launch()
        let update = try XCTUnwrap(notice.available)
        let router = AppRouter(), screen = makeScreen()
        await notice.showOnce(in: router, over: { screen })
        XCTAssertEqual(router.sheet, .update(update))

        router.dismissSheet()
        XCTAssertFalse(notice.isWaitingToShow)
        await notice.showOnce(in: router, over: { screen })
        XCTAssertNil(router.sheet, "closed, it stays closed")

        notice.present(in: router)
        XCTAssertEqual(router.sheet, .update(update))
        XCTAssertEqual(checks.requests.count, 1, "one check a launch")

        let next = await launch().notice
        XCTAssertTrue(next.isWaitingToShow, "the next launch offers it again")
    }

    func testOpenedByHandFirstItDoesNotComeUpAgain() async {
        let (notice, _) = await launch()
        let router = AppRouter(), screen = makeScreen()
        notice.present(in: router)
        router.dismissSheet()
        await notice.showOnce(in: router, over: { screen })
        XCTAssertNil(router.sheet)
    }

    /// A UI test launch checks nothing, so a release can't cover what the test drives.
    func testAUITestLaunchChecksNothing() async {
        let answer = #"{"apps":[{"versions":[{"version":"999.0","buildVersion":"9","localizedDescription":"Fixes"}]}]}"#
        let uiTest = HTTPRecordingStub { _ in .json(answer) }
        let normal = HTTPRecordingStub { _ in .json(answer) }
        let notice = AppUpdateNotice()
        notice.checkOnce(after: .zero, session: uiTest.session, launch: AppLaunchOptions(isUITest: true))
        notice.checkOnce(after: .zero, session: normal.session, launch: AppLaunchOptions())
        await waitUntil("one of the launches checks") { !uiTest.requests.isEmpty || !normal.requests.isEmpty }
        XCTAssertTrue(uiTest.requests.isEmpty, "a UI test launch asks the update source nothing")
    }

    /// 1.0.2's alert saved the build on Later and on Download, and hid it from then on.
    func testABuildSavedByAnOlderVersionsLaterIsStillOffered() async {
        let key = "dismissed_update_builds"
        let saved = UserDefaults.standard.object(forKey: key)
        addTeardownBlock { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set(["9"], forKey: key)
        let (notice, _) = await launch()
        XCTAssertTrue(notice.isWaitingToShow)
    }

    func testDownloadOpensThePageAndLeavesTheReleaseOnOffer() async {
        let (notice, _) = await launch()
        let router = AppRouter()
        var opened: [URL] = []
        router.openExternalURL = { opened.append($0) }
        notice.present(in: router)
        AppUpdateNotice.download(in: router)
        XCTAssertEqual(opened, [AppUpdate.downloadURL])
        XCTAssertNil(router.sheet)
        XCTAssertNotNil(notice.available)
    }

    func testItWaitsForAScreensOwnSheetAndStopsWhenCancelled() async {
        let (notice, _) = await launch()
        let router = AppRouter(), screen = makeScreen()
        screen.present(UIViewController(), animated: false)

        let cancelled = Task { await notice.showOnce(in: router, over: { screen }, checkingEvery: .milliseconds(20)) }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(router.sheet)
        cancelled.cancel()
        await cancelled.value
        XCTAssertTrue(notice.isWaitingToShow, "a wait cut short doesn't use up the launch's showing")

        let waiting = Task { await notice.showOnce(in: router, over: { screen }, checkingEvery: .milliseconds(20)) }
        await withCheckedContinuation { done in screen.dismiss(animated: false) { done.resume() } }
        await waiting.value
        XCTAssertNotNil(router.sheet)
    }
}
