// Saves Home section order and visibility in the layout format shared with Android.
import Foundation

public struct HomeLayout: Codable, Equatable, Sendable {
    public struct Section: Codable, Equatable, Identifiable, Sendable {
        public let key: String
        public let title: String
        public var visible: Bool
        public var id: String { key }

        public init(key: String, title: String, visible: Bool = true) {
            self.key = key
            self.title = title
            self.visible = visible
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            key = try values.decode(String.self, forKey: .key)
            title = try values.decode(String.self, forKey: .title)
            // Android omits fields whose values match their defaults.
            visible = try values.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        }
    }

    public static let topPicks = "top_picks"
    public static let recents = "recents"
    public static let moods = "find_your_mood"

    public static func shelfKey(_ title: String) -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name == recents ? recents : "shelf:" + name
    }

    public var sections: [Section]

    public init(sections: [Section] = []) {
        self.sections = sections
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(sections: try values.decodeIfPresent([Section].self, forKey: .sections) ?? [])
    }

    public func isVisible(_ key: String) -> Bool {
        sections.first { $0.key == key }?.visible ?? true
    }

    /// Only the editor retains absent shelves. New shelves follow the saved order in feed order.
    public func arranged(_ natural: [Section], editing: Bool = false) -> [Section] {
        let current = Dictionary(natural.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var result: [Section] = []
        for saved in sections where seen.insert(saved.key).inserted {
            guard editing || (saved.visible && current[saved.key] != nil) else { continue }
            var row = current[saved.key] ?? saved
            row.visible = saved.visible
            result.append(row)
        }
        for row in natural where seen.insert(row.key).inserted {
            if editing || row.visible { result.append(row) }
        }
        return result
    }
}
