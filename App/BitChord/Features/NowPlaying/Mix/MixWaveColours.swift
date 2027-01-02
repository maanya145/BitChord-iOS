import SwiftUI
import Theming
import UIKit

/// One deck's three wave layers, lows outermost (Android's `WaveColors`).
struct MixWaveColours: Hashable {
    var low: Color
    var mid: Color
    var high: Color

    /// Until a cover's own colours are in, and for a song without a cover.
    static let standard = MixWaveColours(low: ThemeColor(argb: 0xFF2E_45E6).color,
                                         mid: ThemeColor(argb: 0xFFE0_8B35).color,
                                         high: ThemeColor(argb: 0xFFF1_DDC4).color)
    /// For a sleeve with no real colour in it: greys rather than an invented tint.
    static let grey = MixWaveColours(low: ThemeColor(argb: 0xFF7D_7D86).color,
                                     mid: ThemeColor(argb: 0xFFB9_B9C2).color,
                                     high: ThemeColor(argb: 0xFFF2_F2F5).color)

    /// Below this saturation a colour reads as grey.
    private static let greySaturation: CGFloat = 0.14
    /// The least hue gap, in degrees, that keeps the mids apart from the lows.
    private static let leastHueGap: CGFloat = 35
}

extension MixWaveColours {
    /// The cover's most vivid colour for the lows, the colour furthest from it in hue for the mids,
    /// a pale tint of the first for the highs. Each is lifted so it reads on the dark card.
    init(cover: MeshPalette) {
        let colours = cover.colors.map(Self.hsb)
        guard let main = colours.indices.max(by: { Self.vividness(colours[$0]) < Self.vividness(colours[$1]) }) else {
            self = .standard
            return
        }
        let vivid = colours[main]
        guard vivid.saturation >= Self.greySaturation else {
            self = .grey
            return
        }
        let contrast = colours.indices
            .filter { $0 != main && colours[$0].saturation >= Self.greySaturation && Self.gap(colours[$0].hue, vivid.hue) >= Self.leastHueGap }
            .map { (hue: colours[$0].hue, gap: Self.gap(colours[$0].hue, vivid.hue), saturation: colours[$0].saturation) }
            .max { $0.gap * $0.saturation < $1.gap * $1.saturation }
            .map { $0.hue }
            // Nothing far enough round the wheel: a neighbour of the main hue, so the layers still part.
            ?? (vivid.hue + 40).truncatingRemainder(dividingBy: 360)
        low = Color(hue: vivid.hue / 360, saturation: min(max(vivid.saturation, 0.55), 0.9), brightness: 0.88)
        mid = Color(hue: contrast / 360, saturation: 0.62, brightness: 0.95)
        high = Color(hue: vivid.hue / 360, saturation: 0.16, brightness: 1)
    }

    private typealias HSB = (hue: CGFloat, saturation: CGFloat, brightness: CGFloat)

    private static func hsb(_ colour: ThemeColor) -> HSB {
        var out: HSB = (0, 0, 0)
        UIColor(red: colour.red, green: colour.green, blue: colour.blue, alpha: 1)
            .getHue(&out.hue, saturation: &out.saturation, brightness: &out.brightness, alpha: nil)
        out.hue *= 360
        return out
    }

    private static func vividness(_ colour: HSB) -> CGFloat {
        colour.saturation * (0.4 + colour.brightness)
    }

    private static func gap(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let distance = abs(a - b)
        return min(distance, 360 - distance)
    }
}
