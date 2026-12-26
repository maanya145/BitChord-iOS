import AudioDSP
import Automix
import XCTest

final class KaraokeMixerTests: XCTestCase {
    private func render(_ mixer: KaraokeMixer, from start: Int, count: Int) {
        var samples = [Float](repeating: 0, count: count * 2)
        samples.withUnsafeMutableBufferPointer {
            let audio = DSPChannels(interleaved: $0.baseAddress!, channelCount: 2, frameCount: count)
            mixer.render(audio, rate: 44_100, position: Int64(start), end: Int64(start + count))
        }
    }

    func testHardEndingIsDryBeforeTheDeckChangesItems() {
        let mixer = KaraokeMixer()
        mixer.begin(item: "outgoing")
        mixer.publish(item: "outgoing", windows: [], mix: KaraokeMix(), sourceEnd: 16384.0 / 44100)
        render(mixer, from: 0, count: 8192)
        XCTAssertGreaterThan(mixer.latency, 0)
        render(mixer, from: 8192, count: 4096)
        XCTAssertEqual(mixer.latency, 0)
        var tail = [Float](repeating: 0, count: 8192)
        tail[8190] = 1
        tail.withUnsafeMutableBufferPointer {
            let audio = DSPChannels(interleaved: $0.baseAddress!, channelCount: 2, frameCount: 4096)
            mixer.render(audio, rate: 44100, position: 12288, end: 16384)
        }
        XCTAssertEqual(tail[8190], 1)
        mixer.begin(item: "incoming")
        render(mixer, from: 0, count: 8192)
        XCTAssertEqual(mixer.latency, 0)
    }

    func testStopKeepsRenderingOnlyUntilTheRampDrains() {
        let mixer = KaraokeMixer()
        mixer.begin(item: "song")
        XCTAssertFalse(mixer.needsRender)
        mixer.publish(item: "song", windows: [], mix: KaraokeMix())
        XCTAssertTrue(mixer.needsRender)
        render(mixer, from: 0, count: 8192)
        XCTAssertGreaterThan(mixer.latency, 0)
        mixer.publish(item: nil, windows: [], mix: KaraokeMix())
        render(mixer, from: 8192, count: 256)
        XCTAssertTrue(mixer.needsRender)
        render(mixer, from: 8448, count: 1024)
        XCTAssertFalse(mixer.needsRender)
    }
}
