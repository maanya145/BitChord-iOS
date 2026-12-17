// Parses YouTube Most Replayed heatmaps from anonymous youtube.com next JSON responses
// (BestPart.parseHeatmap). Taken from K007-K's fork, commit 7d25f7c27.
import BitChordCore
import Foundation

extension BestPartHeatmap {
    /// Extracts the `MARKER_TYPE_HEATMAP` curve from a `youtube.com/youtubei/v1/next` response, or `nil` if absent.
    public static func parse(from answer: InnerTubeJSON) -> BestPartHeatmap? {
        for element in findAll(answer, key: "macroMarkersListEntity") {
            guard let markersList = element["markersList"]?.objectValue,
                  markersList["markerType"]?.primitiveContent == "MARKER_TYPE_HEATMAP",
                  let rawMarkers = markersList["markers"]?.arrayValue else {
                continue
            }

            let markers: [(start: Int64, length: Int64, heat: Float)] = rawMarkers.compactMap { item in
                guard let obj = item.objectValue,
                      let startText = obj["startMillis"]?.primitiveContent,
                      let start = Int64(startText),
                      let lengthText = obj["durationMillis"]?.primitiveContent,
                      let length = Int64(lengthText),
                      let heatText = obj["intensityScoreNormalized"]?.primitiveContent,
                      let heat = Float(heatText),
                      heat.isFinite else {
                    return nil
                }
                return (start, length, min(max(heat, 0), 1))
            }
            .sorted { $0.start < $1.start }

            guard markers.count >= BestPartAnalyzer.minMarkers else { continue }
            let sortedLengths = markers.map(\.length).sorted()
            let segment = sortedLengths[markers.count / 2]
            guard segment > 0 else { continue }
            return BestPartHeatmap(segmentMs: segment, intensity: markers.map(\.heat))
        }
        return nil
    }

    private static func findAll(_ element: InnerTubeJSON, key targetKey: String) -> [InnerTubeJSON] {
        var matches: [InnerTubeJSON] = []
        func walk(_ node: InnerTubeJSON) {
            switch node {
            case .object(let object):
                for (key, value) in object.entries {
                    if key == targetKey {
                        matches.append(value)
                    } else {
                        walk(value)
                    }
                }
            case .array(let array):
                for item in array { walk(item) }
            default:
                break
            }
        }
        walk(element)
        return matches
    }
}
