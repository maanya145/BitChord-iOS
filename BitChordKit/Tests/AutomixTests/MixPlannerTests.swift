import AudioDSP
import XCTest
@testable import Automix

/// Android's MixPlannerTest (and so the desktop player's), on the same numbers: every app must mix a
/// pair the same way.
final class MixPlannerTests: XCTestCase {
    private func analysis(
        bpm: Double = 120,
        duration: Double = 240,
        outroStart: Double = 216,
        contentEnd: Double = 0,
        audibleStart: Double? = nil,
        tailBeats: BeatSide? = nil,
        vocals: [CurveWindow] = [],
        levels: [CurveWindow] = []
    ) -> TrackAnalysis {
        TrackAnalysis(
            status: TrackAnalysis.statusReady,
            duration: duration,
            bpm: bpm,
            beatInterval: 60 / bpm,
            beatConfidence: 0.9,
            downbeats: [0.5],
            firstBeat: 0.5,
            key: "A minor",
            keyConfidence: 0.9,
            audibleStartTime: audibleStart,
            introEndTime: 16,
            contentEndTime: contentEnd,
            outroStartTime: outroStart,
            energyCurve: (0 ..< 240).map { EnergySample(time: Double($0) * duration / 240, energy: 0.5) },
            tailBeats: tailBeats,
            vocalWindows: vocals,
            levelWindows: levels
        )
    }

    private func beats(_ confidence: Double) -> BeatSide { BeatSide(beats: [], downbeats: [], bpm: 120, confidence: confidence) }

    /// A curve at 10 frames a second from `start`: each value in order, for that many seconds.
    private func curve(_ start: Double, _ parts: (value: Float, seconds: Int)...) -> CurveWindow {
        CurveWindow(startTime: start, frameRate: 10, values: parts.flatMap { [Float](repeating: $0.value, count: $0.seconds * 10) })
    }

    private func plan(_ out: TrackAnalysis, _ into: TrackAnalysis, earliest: Double = 0, seamReason: String? = nil) -> MixPlan {
        MixPlanner.plan(MixPlanInput(
            out: out, into: into, outID: "a", inID: "b",
            outDuration: out.duration, inDuration: into.duration,
            earliest: earliest, maxBars: 16, seamReason: seamReason
        ))
    }

    private func facts(
        haveAnalysis: Bool = true,
        outGrid: Bool = true,
        beatLocked: Bool = true,
        keysClash: Bool = false,
        vocalClash: Bool = false,
        soft: Bool = false,
        strongEntry: Bool = false,
        runway: Double = 60,
        bars: Int = 10,
        inID: String = "b"
    ) -> PairFacts {
        PairFacts(
            haveAnalysis: haveAnalysis, outGrid: outGrid, beatLocked: beatLocked, keysClash: keysClash,
            vocalClash: vocalClash, soft: soft, strongEntry: strongEntry,
            runwaySeconds: runway, barsAvailable: bars, outID: "a", inID: inID
        )
    }

    // MARK: The strategy

    func testJoinsGaplessWithTooLittleRoomAndCrossfadesWithoutAnalysis() {
        XCTAssertEqual(MixStrategy.select(facts(runway: 1)).style.id, .seam)
        XCTAssertEqual(MixStrategy.select(facts(haveAnalysis: false)).style.id, .crossfade)
    }

    func testRoutesEachKindOfPairToItsStrategy() {
        XCTAssertEqual(MixStrategy.select(facts()).strategy, "groove")
        XCTAssertEqual(MixStrategy.select(facts(keysClash: true)).strategy, "groove-clash")
        XCTAssertEqual(MixStrategy.select(facts(vocalClash: true)).style.id, .beatEchoOut)
        XCTAssertEqual(MixStrategy.select(facts(beatLocked: false)).strategy, "phrase")
        XCTAssertEqual(MixStrategy.select(facts(beatLocked: false, vocalClash: true)).style.id, .echoOut)
        XCTAssertEqual(MixStrategy.select(facts(soft: true)).style.id, .softLanding)
        XCTAssertEqual(MixStrategy.select(facts(outGrid: false, beatLocked: false)).style.id, .crossfade)
    }

    func testBreaksATieByThePairTheSameWayEveryTime() {
        let picks = ["b", "c", "d", "e", "f", "g"].map { MixStrategy.select(facts(inID: $0)).selected }
        XCTAssertEqual(picks, ["b", "c", "d", "e", "f", "g"].map { MixStrategy.select(facts(inID: $0)).selected })
        XCTAssertEqual(Set(picks), [.bassSwap, .filterSweep])
        // djb2("a:b"), unsigned: the number Android and the desktop get.
        XCTAssertEqual(MixStrategy.pairHash("a", "b"), 193_484_642)
    }

    func testPrefersTheEarlyHandoverWhenTheNextSongComesInStrong() {
        XCTAssertEqual(MixStrategy.select(facts(strongEntry: true)).selected, .earlyHandover)
    }

    func testSwapsALongStyleForAShorterOneWhenItsBarsDoNotFit() {
        let decision = MixStrategy.select(facts(bars: 4))
        XCTAssertEqual(decision.style.id, .quickSwap)
        XCTAssertEqual(decision.substitute?.hasPrefix("short-runway "), true)
        XCTAssertEqual(decision.substitute?.hasSuffix(" → quick-swap"), true)
    }

    // MARK: The planner

    func testBeatMatchesAPairOneTempoApartOnTheOutgoingPhrase() {
        let plan = plan(analysis(), analysis(bpm: 118))
        XCTAssertTrue(plan.style.beatMatched)
        XCTAssertEqual(plan.rate, 120.0 / 118, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(plan.duration, 20)
        // 8 bars at 120 BPM: 16 s, on a phrase of the outgoing grid from the downbeat at 0.5.
        XCTAssertEqual(plan.bars, 8)
        let phrases = (plan.mixOut - 0.5) / 16
        XCTAssertEqual(phrases, phrases.rounded(), accuracy: 1e-6)
        XCTAssertLessThanOrEqual(plan.mixOut + plan.duration, 240)
    }

    func testCapsABlendAtAQuarterOfAShortSong() {
        XCTAssertLessThanOrEqual(plan(analysis(duration: 40, outroStart: 36), analysis()).duration, 10)
    }

    func testPlacesAPairItCannotStretchOnThePhraseAtTheIncomingTempo() {
        let plan = plan(analysis(), analysis(bpm: 90))
        XCTAssertEqual(plan.decision.strategy, "phrase")
        XCTAssertEqual(plan.rate, 1)
    }

    func testGivesALoosePulseSongASoftLandingIntoItsAudibleEnd() {
        let plan = plan(analysis(contentEnd: 231, tailBeats: beats(0.4)), analysis(audibleStart: 1.2))
        XCTAssertEqual(plan.style.id, .softLanding)
        XCTAssertEqual(plan.mixOut + plan.duration, 231 - 0.3, accuracy: 1e-6)
        XCTAssertEqual(plan.mixIn, 1.2, accuracy: 1e-6)
    }

    func testJoinsTwoSongsFromOneAlbumGaplessWhenTold() {
        let plan = plan(analysis(contentEnd: 238), analysis(), seamReason: "same album")
        XCTAssertEqual(plan.style.id, .seam)
        XCTAssertLessThan(plan.duration, 0.2)
        XCTAssertEqual(plan.mixOut, 238 - 0.08, accuracy: 1e-6)
    }

    func testKeepsTwoVocalsFromOverlapping() {
        let plan = plan(analysis(vocals: [curve(170, (0.6, 70))]), analysis(vocals: [curve(0, (0.6, 45))]))
        XCTAssertTrue(plan.facts.vocalClash)
        XCTAssertEqual(plan.decision.strategy, "groove-clash")
    }

    func testNeverStartsEarlierThanTheEarliestPointItIsGiven() {
        let plan = plan(analysis(), analysis(), earliest: 230)
        XCTAssertGreaterThanOrEqual(plan.mixOut, 230)
        XCTAssertLessThanOrEqual(plan.mixOut + plan.duration, 240)
    }

    func testAnUnanalysedPairCrossfadesAtTheEnd() {
        let plan = plan(analysis(), TrackAnalysis())
        XCTAssertEqual(plan.style.id, .crossfade)
        XCTAssertEqual(plan.mixOut + plan.duration, 240 - 0.3, accuracy: 1e-6)
    }

    func testReadsKeysOntoTheCamelotWheel() throws {
        func key(_ name: String) throws -> MixPlanner.CamelotKey { try XCTUnwrap(MixPlanner.camelot(name), name) }
        XCTAssertEqual(try key("A minor"), .init(number: 8, minor: true))
        XCTAssertEqual(try key("C major"), .init(number: 8, minor: false))
        XCTAssertEqual(try key("F minor"), .init(number: 4, minor: true))
        XCTAssertEqual(try key("F♯ major"), .init(number: 2, minor: false))
        XCTAssertNil(MixPlanner.camelot(""))
        XCTAssertTrue(MixPlanner.clash(try key("A minor"), try key("F minor")))
        XCTAssertFalse(MixPlanner.clash(try key("A minor"), try key("C major")), "relatives share every note")
    }

    func testAnEchoOutCuesTheIncomingSongAndStartsItPartWayIn() {
        let plan = plan(analysis(vocals: [curve(170, (0.6, 70))]), analysis(bpm: 90, vocals: [curve(0, (0.6, 45))]))
        XCTAssertEqual(plan.style.id, .echoOut)
        XCTAssertEqual(plan.style.inStartsAt, 0.4)
        XCTAssertGreaterThan(plan.echoSeconds, 0)
        XCTAssertLessThanOrEqual(plan.echoSeconds, MixPlan.maxEchoSeconds)
    }

    func testAGaplessJoinKeepsASoftIntroAndSkipsOnlySilence() {
        // Two seconds of silence, six of a soft intro 30 dB down, then the song.
        let soft = analysis(audibleStart: 8, levels: [curve(0, (0, 2), (0.45, 6), (0.95, 22))])
        let plan = plan(analysis(contentEnd: 238), soft, seamReason: "same album")
        XCTAssertEqual(plan.style.id, .seam)
        XCTAssertEqual(plan.mixIn, 2, accuracy: 1e-6)
    }

    func testASongsSoundEndsAtItsLastAudibleMomentNotItsLastLoudOne() {
        // A fade-out to the end of the file: still sound, so the join waits for it.
        let fading = analysis(contentEnd: 225, levels: [curve(0, (0.95, 30)), curve(210, (0.95, 15), (0.4, 15))])
        XCTAssertGreaterThan(plan(fading, analysis(), seamReason: "same album").mixOut, 239)
    }

    func testAMidSongOutroDoesNotPullTheMixIntoTheMiddle() {
        // The analyzer read an energy dip at 1:40 of a 4:00 song as its outro.
        let plan = plan(analysis(outroStart: 100, tailBeats: beats(0.9)), analysis())
        XCTAssertGreaterThanOrEqual(plan.mixOut, 0.75 * 240)
        XCTAssertLessThanOrEqual(plan.mixOut + plan.duration, 240)
        // Ridden into the end instead, as with no outro at all.
        XCTAssertGreaterThanOrEqual(plan.mixOut + plan.duration, 240 - 0.3 - 2 * 2 - 16 * 2)
    }

    func testEveryMixStartsInTheLastQuarter() {
        for duration in [40.0, 90, 180, 240, 420] {
            for outro in [0.0, 0.3, 0.5, 0.7, 0.9].map({ $0 * duration }) {
                for tail in [nil, beats(0.3), beats(0.9)] {
                    let plan = plan(analysis(duration: duration, outroStart: outro, tailBeats: tail), analysis())
                    XCTAssertGreaterThanOrEqual(
                        plan.mixOut, 0.75 * duration - 1e-6, "\(plan.style.id) on a \(duration) s song, outro at \(outro)"
                    )
                }
            }
        }
    }

    // MARK: The lanes

    func testHoldsTheEndsAndSweepsAFilterInOctaves() {
        let out = MixStyle.of(.filterHandover).out
        XCTAssertEqual(out.value(.highPass, at: 0), 20)
        XCTAssertEqual(out.value(.highPass, at: 1), 1_800, accuracy: 1e-6)
        // Halfway in octaves between 20 and 1800 Hz is their geometric mean.
        XCTAssertEqual(out.value(.highPass, at: 0.5), (20.0 * 1_800).squareRoot(), accuracy: 1e-6)
        XCTAssertEqual(MixStyle.of(.crossfade).out.value(.highPass, at: 0.5), 20)
    }

    func testCrossesGainsAtEqualPower() {
        let style = MixStyle.of(.bassSwap)
        let out = style.out.value(.gain, at: 0.5), into = style.into.value(.gain, at: 0.5)
        XCTAssertEqual(out * out + into * into, 1, accuracy: 1e-6)
    }
}
