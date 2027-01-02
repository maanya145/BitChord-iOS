// Parses YouTube Most Replayed heatmaps from anonymous youtube.com next JSON responses
// (BestPart.parseHeatmap). Taken from K007-K's fork, commit 7d25f7c27.
import BitChordCore
import Foundation

extension BestPartHeatmap {
    /// Extracts the `MARKER_TYPE_HEATMAP` curve from a `youtube.com/youtubei/v1/next` response, or `nil` if absent.
    public static func parse(from answer: InnerTubeJSON) -> BestPartHeatmap? {
        for element in InnerTubeParser.collectRenderers(answer, "macroMarkersListEntity") {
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

            // Each marker is a slot in time: one dropped would move every later one a slot early.
            guard markers.count == rawMarkers.count, markers.count >= BestPartAnalyzer.minMarkers else { continue }
            let sortedLengths = markers.map(\.length).sorted()
            let segment = sortedLengths[markers.count / 2]
            guard segment > 0 else { continue }
            return BestPartHeatmap(segmentMs: segment, intensity: markers.map(\.heat))
        }
        return nil
    }
}
