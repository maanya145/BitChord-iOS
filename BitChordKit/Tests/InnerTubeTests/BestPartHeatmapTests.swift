import XCTest
import BitChordCore
import BitChordTestSupport
@testable import InnerTube

/// Ported from ReplayBestPartTest.kt (the parser half), plus the shape of the anonymous request
/// that fetches the curve. The network is stubbed: nothing here leaves the machine.
final class BestPartHeatmapTests: XCTestCase {
    private let segment = 2_400

    /// A youtube.com `next` answer with a chapters entity first (same shape, to be skipped) and then
    /// `markers` as the entity of `type`. The marker at `unreadable` has a start that isn't a number.
    private func nextAnswer(_ markers: [Float], type: String = "MARKER_TYPE_HEATMAP", unreadable: Int? = nil) -> InnerTubeJSON {
        let items = markers.enumerated().map { index, heat in
            let start = index == unreadable ? "soon" : "\(index * segment)"
            return #"{"startMillis":"\#(start)","durationMillis":"\#(segment)","intensityScoreNormalized":\#(heat)}"#
        }.joined(separator: ",")
        return json("""
        {"frameworkUpdates":{"entityBatchUpdate":{"mutations":[
          {"payload":{"macroMarkersListEntity":{"markersList":{"markerType":"MARKER_TYPE_CHAPTERS","markers":[]}}}},
          {"payload":{"macroMarkersListEntity":{"markersList":{"markerType":"\(type)","markers":[\(items)]}}}}
        ]}}}
        """)
    }

    private var curve: [Float] {
        (0..<100).map { $0 == 0 ? 1 : 0.6 - 0.003 * Float($0) + (($0 >= 40 && $0 <= 50) ? 0.25 : 0) }
    }

    func testTheHeatMarkersAreReadOutOfTheNextAnswer() throws {
        let heat = try XCTUnwrap(BestPartHeatmap.parse(from: nextAnswer(curve)))
        XCTAssertEqual(heat.segmentMs, Int64(segment))
        XCTAssertEqual(heat.intensity.count, 100)
        XCTAssertEqual(heat.intensity[0], 1)
    }

    func testAnAnswerWithoutHeatMarkersHasNoCurve() {
        XCTAssertNil(BestPartHeatmap.parse(from: nextAnswer(curve, type: "MARKER_TYPE_CHAPTERS")))
        XCTAssertNil(BestPartHeatmap.parse(from: json(#"{"contents":"nothing"}"#)))
    }

    func testAVideoWithTooFewMarkersHasNoCurve() {
        XCTAssertNil(BestPartHeatmap.parse(from: nextAnswer(Array(repeating: 0.5, count: 6))))
    }

    /// Each marker is a slot in time, so a curve missing one would put every later slot early.
    func testACurveWithAnUnreadableMarkerIsNotUsed() {
        XCTAssertNil(BestPartHeatmap.parse(from: nextAnswer(curve, unreadable: 5)))
    }

    func testHeatIsHeldToZeroThroughOne() throws {
        var values = curve
        values[3] = 7
        values[4] = -2
        let heat = try XCTUnwrap(BestPartHeatmap.parse(from: nextAnswer(values)))
        XCTAssertEqual(heat.intensity[3], 1)
        XCTAssertEqual(heat.intensity[4], 0)
    }

    func testTheCurveGoesStraightIntoTheAnalyser() throws {
        let heat = try XCTUnwrap(BestPartHeatmap.parse(from: nextAnswer(curve)))
        let start = try XCTUnwrap(BestPartAnalyzer.peakMs(heat: heat, durationMs: 240_000))
        XCTAssertTrue((Int64(38 * segment)...Int64(41 * segment)).contains(start), "started at \(start)")
    }

    // MARK: webNext

    func testWebNextAsksAnonymouslyAsThePlainWebClient() async throws {
        let stub = InnerTubeStub()
        stub.stub.register(host: "www.youtube.com", path: "/youtubei/v1/next", response: .json(#"{"contents":{}}"#))
        let client = stub.makeClient(language: "fr")
        // Signed in: the client's own headers must not carry the account either.
        await client.setCookie("SAPISID=secret; SID=secret")

        _ = try await client.webNext(videoId: "dQw4w9WgXcQ")

        let request = try XCTUnwrap(stub.stub.requests(toPath: "/youtubei/v1/next").first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.host(), "www.youtube.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-YouTube-Client-Name"), "1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-YouTube-Client-Version"), InnerTubeClient.webClientVersion)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://www.youtube.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "fr,en-US;q=0.8,en;q=0.7")
        for header in ["Cookie", "Authorization", "X-Goog-AuthUser", "X-Goog-PageId", "X-Goog-Visitor-Id"] {
            XCTAssertNil(request.value(forHTTPHeaderField: header), header)
        }
        // The test session has no cookie jar to attach anything, so the flag is what shows that
        // webNext keeps a real one from attaching the listener's cookies.
        XCTAssertFalse(request.httpShouldHandleCookies, "webNext must not let a cookie jar attach cookies")

        let body = InnerTubeStub.body(of: request)
        XCTAssertEqual(body.s("videoId"), "dQw4w9WgXcQ")
        let clientContext = body.o("context").o("client")
        XCTAssertEqual(clientContext.s("clientName"), "WEB")
        XCTAssertEqual(clientContext.s("hl"), "fr")
        XCTAssertEqual(clientContext.s("gl"), "US")
        // Not a YouTube Music request: no playlist, so no watch-page visit for the account.
        XCTAssertNil(body.s("playlistId"))
        XCTAssertNil(body.o("context").o("user").s("onBehalfOfUser"))
    }
}
