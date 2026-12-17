import SwiftUI

/// The pictures on the welcome wall: the covers of a chart playlist, read as the pages open so a
/// new install sees what is being played now.
enum WelcomeCovers {
    /// Apple Music's "Top Songs of 2026: Global", the owner's choice of chart.
    static let playlist = URL(string: "https://music.apple.com/us/playlist/top-songs-of-2026-global/pl.1b3ee59190e3494db8306f4f53316ef0")!

    /// The chart's covers in its own order, each once. Empty when too few can be had (no network):
    /// the pages stand without them.
    static func load(count: Int = 54, pixels: Int = 450) async -> [UIImage] {
        let live = await page().map { artwork(inPlaylistPage: $0, pixels: pixels) } ?? []
        let urls = live.count >= 12 ? live : snapshot.compactMap { URL(string: "https://\($0)/\(pixels)x\(pixels)bb.jpg") }
        let loaded = await withTaskGroup(of: (Int, UIImage?).self) { group in
            for (index, url) in urls.prefix(count).enumerated() {
                group.addTask { (index, await ArtworkImageCache.shared.image(for: url, pixels: pixels)) }
            }
            var images: [(Int, UIImage)] = []
            for await (index, image) in group {
                if let image { images.append((index, image)) }
            }
            return images.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return loaded.count >= 8 ? loaded : []
    }

    /// The track covers a playlist's web page names, sized to `pixels`, in page order and each
    /// once. The page carries every picture as a template ending in a size slot; tracks' are the
    /// ones filed under Music, which leaves out the playlist's own artwork.
    static func artwork(inPlaylistPage html: String, pixels: Int) -> [URL] {
        let template = #/(https://is\d-ssl\.mzstatic\.com/image/thumb/Music[^"\\]+?)/\{w\}x\{h\}[a-z]*\.\{f\}/#
        var seen = Set<Substring>()
        return html.matches(of: template).compactMap { match in
            guard seen.insert(match.output.1).inserted else { return nil }
            return URL(string: "\(match.output.1)/\(pixels)x\(pixels)bb.jpg")
        }
    }

    private static func page() async -> String? {
        let request = URLRequest(url: playlist, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The chart as it stood on 2026-12-12, for when the page can't be read or changes its shape.
    private static let snapshot = [
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/e2/91/4d/e2914d0a-7f1d-f04c-fbf4-c50b38548838/196873638690.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/08/e2/21/08e22164-7c0b-1522-818f-e0e74f62dc49/25UMGIM69703.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music211/v4/35/b9/06/35b90629-a873-14f8-4789-ffc324960038/26UMGIM63614.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music211/v4/e1/15/42/e1154273-8ecd-5702-e6e6-597f28001681/25UMGIM82363.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music211/v4/2d/46/e0/2d46e0bc-8ab9-85dd-4b56-ee6951351034/25UM1IM19577.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/90/5e/7e/905e7ed5-a8fa-a8f3-cd06-0028fdf3afaa/199066342442.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music126/v4/73/08/1a/73081a96-0f7c-b5f8-2757-5c17fb714323/12UMGIM31899.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music211/v4/46/78/fb/4678fb84-d19e-f11b-93ff-4dc17660bff8/075679619075.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music211/v4/a1/ba/64/a1ba6484-f462-1b88-ddff-d4c014d5f265/196874018361.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music211/v4/99/49/24/9949241c-e52c-3018-eae8-c686013a7474/25UM1IM68216.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music211/v4/7e/e6/82/7ee682bd-1b17-6adc-be63-b5af1bdff369/26UMGIM51126.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music115/v4/32/4f/fd/324ffda2-9e51-8f6a-0c2d-c6fd2b41ac55/074643811224.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/e8/e5/c6/e8e5c690-a958-622e-eb62-0dce6059300e/075679599360.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/b0/d2/bb/b0d2bb76-41a2-1bb1-586c-107b63e4181d/5026854077819.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/7f/39/61/7f396123-be56-bc11-eaab-976441808e58/26UMGIM63622.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/1d/1b/f9/1d1bf9b1-44c6-9a6c-6ffb-c158488c06ce/26UMGIM39303.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/f9/09/36/f9093663-c05f-7f95-0a60-4e95d52fbb22/25UMGIM93915.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music211/v4/ed/46/bf/ed46bf4e-7cb9-965a-54f3-03059977fe6c/075679589293.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/e0/f9/f1/e0f9f1f3-a088-b28d-6760-a28accabc705/4547366775181.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music211/v4/83/cb/bc/83cbbc49-cfad-aeaf-3292-0dd428290d81/198704942365_Cover.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/11/ae/f2/11aef294-f57c-bab9-c9fc-529162984e62/24UMGIM85348.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music211/v4/1e/ef/26/1eef2600-29f4-5423-3052-26874afd2947/25UMGIM46050.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music122/v4/93/e7/aa/93e7aa59-da8b-15bc-2992-5803f70fe8fa/17UM1IM55478.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music122/v4/65/f2/06/65f2067b-a8ea-239c-c219-8e0f0282dcea/196589073693.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/f0/53/d1/f053d15c-e4b0-7577-dc4d-2ab7d192e1b9/25UM1IM42518.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/e1/b7/09/e1b7098f-d6e1-2b18-fd6f-8390110908eb/24UMGIM50612.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/d0/ef/b6/d0efb685-73be-fdee-58c9-be655f4cd4fd/24UMGIM51924.rgb.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/9d/58/bb/9d58bb3a-c6b5-4c3d-fbba-50872d2712f4/5056494917336.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music211/v4/ee/a9/73/eea973e3-0b43-973a-9a60-12f2a7d50c8f/075679591555.jpg",
        "is1-ssl.mzstatic.com/image/thumb/Music221/v4/ab/12/71/ab12714b-1572-c7b0-27ff-2dfa3c860e6f/075679590756.jpg",
    ]
}
