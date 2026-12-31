import NaturalLanguage
import SwiftUI
import UIKit

// The measuring half of the lyric renderer (ports the TextLayoutResult arithmetic in
// ui/player/PlayerLyrics.kt: xOn, horizontalAt and the row walks behind sweepTo / riseWith /
// growEach).
//
// SwiftUI's Text can't say where a character sits, and the sweep has to cut *inside* a word, so
// each lyric line is laid out once with TextKit and every copy of it (dim, lit, glow) is drawn from
// that one layout. TextKit counts in UTF-16, the same unit the Lyrics module's word spans use.

/// One type setting of a lyric voice: size, leading and weight, scaled for Dynamic Type.
struct LyricTypeface: Hashable {
    var size: CGFloat
    var lineHeight: CGFloat
    var weight: UIFont.Weight

    /// The lead line of a synced page (Android: 34 sp ExtraBold on 41 sp).
    static let synced = LyricTypeface(size: 34, lineHeight: 41, weight: .heavy)
    /// Lyrics with no timing at all (Android: 30 sp ExtraBold on 38 sp).
    static let plain = LyricTypeface(size: 30, lineHeight: 38, weight: .heavy)
    /// The answering vocal hung under the lead (BACKING_FONT_SIZE / BACKING_LINE_HEIGHT).
    static let backing = LyricTypeface(size: 23, lineHeight: 29, weight: .heavy)
    /// A translation or romanization under the lead (SUB_LYRIC_FONT_SIZE, Bold).
    static let sub = LyricTypeface(size: 20, lineHeight: 25, weight: .bold)
    /// A translation or romanization under the answering vocal.
    static let subBacking = LyricTypeface(size: 16, lineHeight: 21, weight: .bold)
    /// The one-line strip over the scrubber (Android: titleMedium; here the strip's `.headline`).
    static let strip = LyricTypeface(size: 17, lineHeight: 22, weight: .semibold)

    /// The same setting at the reader's text size. Lyrics are display type, so the scale is
    /// capped at the first accessibility size: past that a single word no longer fits a line.
    func scaled(for category: UIContentSizeCategory) -> LyricTypeface {
        let capped: UIContentSizeCategory = category > .accessibilityMedium ? .accessibilityMedium : category
        let traits = UITraitCollection(preferredContentSizeCategory: capped)
        let factor = UIFontMetrics(forTextStyle: .title1).scaledValue(for: 1, compatibleWith: traits)
        return LyricTypeface(size: (size * factor).rounded(), lineHeight: (lineHeight * factor).rounded(), weight: weight)
    }

    var font: UIFont { UIFont.systemFont(ofSize: size, weight: weight) }
}

/// Which side of its row a lyric voice's words sit at.
enum LyricSide: Equatable {
    /// The side its own words start from: a Hebrew or Arabic line sits on the right even in an
    /// English app, an English one on the left in a Hebrew app.
    case ownDirection
    /// The side `line`'s words start from: a translation or romanization stays beneath the line it
    /// belongs to, whichever way its own words run.
    case beneath(_ line: String)
    /// A duet singer's lane, whichever way the words run: the layout's end or its start.
    case lane(end: Bool)

    /// Whether `text` sits at the right of its row, in a layout running right to left or not.
    func isRight(_ text: String, rightToLeftLayout: Bool) -> Bool {
        switch self {
        case .ownDirection: LyricTextLayout.isRightToLeft(text)
        case .beneath(let line): LyricTextLayout.isRightToLeft(line)
        case .lane(let end): end != rightToLeftLayout
        }
    }
}

/// A lyric line laid out at one width.
final class LyricTextLayout {
    /// A visual row, or the portion of it swept in one direction.
    struct Row: Equatable {
        /// The UTF-16 characters on the row, trailing whitespace excluded (Android's
        /// `getLineEnd(visibleEnd = true)`).
        var characters: Range<Int>
        /// Where the row was cut short for the ellipsis: the characters from here on aren't drawn.
        var truncatedFrom: Int? = nil
        /// The glyphs drawn for those characters.
        var glyphs: NSRange
        /// The row's inked extent and its band, in layout coordinates.
        var left: CGFloat
        var right: CGFloat
        var top: CGFloat
        var bottom: CGFloat
        var rightToLeft = false
        var boundaries: [CGFloat] = []
    }

    let text: String
    let typeface: LyricTypeface
    let side: LyricSide
    let rightToLeftLayout: Bool
    /// At most this many rows, the last one ending in "…" (0: no limit).
    let maxLines: Int
    /// Whether the words run right to left (Hebrew, Arabic…), which flips which end of a row the
    /// sweep starts from.
    let rightToLeftText: Bool
    private(set) var rows: [Row] = []
    private(set) var size: CGSize = .zero
    let length: Int

    let storage: NSTextStorage
    let layoutManager: NSLayoutManager
    let container: NSTextContainer

    init(text: String, typeface: LyricTypeface, width: CGFloat, side: LyricSide = .ownDirection, rightToLeftLayout: Bool = false, maxLines: Int = 0) {
        self.text = text
        self.maxLines = maxLines
        self.typeface = typeface
        self.side = side
        self.rightToLeftLayout = rightToLeftLayout
        length = (text as NSString).length
        rightToLeftText = Self.isRightToLeft(text)

        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = typeface.lineHeight
        paragraph.maximumLineHeight = typeface.lineHeight
        // A capped line ends on an ellipsis (Compose's TextOverflow.Ellipsis).
        paragraph.lineBreakMode = maxLines > 0 ? .byTruncatingTail : .byWordWrapping
        paragraph.alignment = side.isRight(text, rightToLeftLayout: rightToLeftLayout) ? .right : .left
        paragraph.baseWritingDirection = rightToLeftText ? .rightToLeft : .leftToRight
        let font = typeface.font
        // Centre the glyphs in the fixed line height, the way Compose does.
        let baselineShift = max(typeface.lineHeight - font.lineHeight, 0) / 2
        storage = NSTextStorage(string: text, attributes: [
            .font: font,
            .foregroundColor: UIColor.white,
            .paragraphStyle: paragraph,
            .baselineOffset: baselineShift,
        ])
        layoutManager = NSLayoutManager()
        layoutManager.usesFontLeading = false
        container = NSTextContainer(size: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = max(maxLines, 0)
        if maxLines > 0 { container.lineBreakMode = .byTruncatingTail }
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        measure()
    }

    private func measure() {
        var rows: [Row] = []
        let whitespace = CharacterSet.whitespacesAndNewlines
        let ns = text as NSString
        layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) { rect, used, _, glyphRange, _ in
            let chars = self.layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            var end = chars.location + chars.length
            while end > chars.location, let scalar = UnicodeScalar(ns.character(at: end - 1)), whitespace.contains(scalar) {
                end -= 1
            }
            let visible = NSRange(location: chars.location, length: end - chars.location)
            let glyphs = self.layoutManager.glyphRange(forCharacterRange: visible, actualCharacterRange: nil)
            var ink = glyphs.length > 0
                ? self.layoutManager.boundingRect(forGlyphRange: glyphs, in: self.container)
                : CGRect(x: used.minX, y: rect.minY, width: 0, height: rect.height)
            var truncatedFrom: Int?
            if self.maxLines > 0, glyphs.length > 0 {
                let cut = self.layoutManager.truncatedGlyphRange(inLineFragmentForGlyphAt: glyphs.location)
                if cut.location != NSNotFound {
                    truncatedFrom = self.layoutManager.characterIndexForGlyph(at: cut.location)
                    // The hidden glyphs keep their untruncated places; the row ends where the
                    // ellipsis does.
                    ink = ink.intersection(used).isNull ? used : CGRect(x: max(ink.minX, used.minX), y: ink.minY, width: min(ink.maxX, used.maxX) - max(ink.minX, used.minX), height: ink.height)
                }
            }
            rows.append(Row(
                characters: chars.location..<end,
                truncatedFrom: truncatedFrom,
                glyphs: glyphs,
                left: ink.minX,
                right: ink.maxX,
                top: rect.minY,
                bottom: rect.maxY
            ))
        }
        self.rows = rows
        let used = layoutManager.usedRect(for: container)
        let height = rows.last?.bottom ?? (length == 0 ? 0 : typeface.lineHeight)
        size = CGSize(width: ceil(used.width), height: ceil(max(height, used.height)))
    }

    /// The row a character sits on.
    func row(ofCharacter offset: Int) -> Int? {
        rows.firstIndex { $0.characters.contains(offset) }
    }

    // A logical prefix of mixed text can occupy disjoint screen intervals. Each embedding
    // level gets its own mask, including numbers inside an otherwise right-to-left line.
    private(set) lazy var sweepRuns: [Row] = rows.flatMap { row -> [Row] in
        guard row.glyphs.length > 0 else { return [] }
        var levels = [UInt8](repeating: 0, count: row.glyphs.length)
        _ = layoutManager.getGlyphs(in: row.glyphs, glyphs: nil, properties: nil,
                                    characterIndexes: nil, bidiLevels: &levels)
        func level(at offset: Int) -> UInt8 {
            let glyph = layoutManager.glyphIndexForCharacter(at: offset)
            let i = glyph - row.glyphs.location
            return levels.indices.contains(i) ? levels[i] : (rightToLeftText ? 1 : 0)
        }
        var starts = [row.characters.lowerBound]
        var previousLevel = level(at: row.characters.lowerBound)
        for offset in row.characters.dropFirst() {
            if let cut = row.truncatedFrom, offset >= cut { break }
            let current = level(at: offset)
            if current != previousLevel { starts.append(offset) }
            previousLevel = current
        }
        starts.append(row.characters.upperBound)
        return zip(starts, starts.dropFirst()).map { start, end in
            var run = row
            run.characters = start..<end
            if end < row.characters.upperBound { run.truncatedFrom = nil }
            run.glyphs = glyphs(for: run.characters)
            run.rightToLeft = level(at: start) % 2 == 1
            let visibleEnd = run.truncatedFrom ?? end
            // A glyph's drawing bounds can extend far into its neighbours (especially with
            // fallback fonts). Selection rectangles give the advance of the shaped cluster.
            var extent = CGRect.null
            for offset in start..<max(start, visibleEnd) {
                let glyph = layoutManager.glyphIndexForCharacter(at: offset)
                var box = CGRect.null
                layoutManager.enumerateEnclosingRects(forGlyphRange: NSRange(location: glyph, length: 1),
                    withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                    box = box.union(rect)
                }
                extent = extent.union(box)
                run.boundaries.append(box.isNull ? .nan : (run.rightToLeft ? box.maxX : box.minX))
            }
            if !extent.isNull {
                run.left = extent.minX
                run.right = extent.maxX
            }
            if run.truncatedFrom != nil {
                if rightToLeftText { run.left = row.left } else { run.right = row.right }
            }
            var previous = run.rightToLeft ? run.right : run.left
            for i in run.boundaries.indices {
                let x = run.boundaries[i]
                if x.isFinite { previous = run.rightToLeft ? min(previous, x) : max(previous, x) }
                run.boundaries[i] = previous
            }
            return run
        }
    }

    /// A boundary belongs to the particular sweep run on its side of a wrap or direction change.
    func x(ofBoundary offset: Int, row index: Int) -> CGFloat {
        let run = sweepRuns[index]
        let i = offset - run.characters.lowerBound
        if i <= 0 { return run.rightToLeft ? run.right : run.left }
        if i >= run.boundaries.count { return run.rightToLeft ? run.left : run.right }
        return run.boundaries[i]
    }

    /// The horizontal extent of `characters` on `row`, left to right on screen.
    func span(_ characters: Range<Int>, row index: Int) -> (from: CGFloat, to: CGFloat) {
        let a = x(ofBoundary: characters.lowerBound, row: index)
        let b = x(ofBoundary: characters.upperBound, row: index)
        return (min(a, b), max(a, b))
    }

    /// Where the sweep's edge is on `row` for a fractional character count (Android's
    /// `horizontalAt`). Inside one of `spans` (a timed word) that sits whole on the row, the count
    /// is read as a share of the word and laid across its width, so the edge crosses a word at one
    /// pace; letter by letter it crossed a "w" in the time of an "i", a wobble a held note made
    /// plain. A word broken over a wrap, or the space between two, goes letter by letter: between
    /// two character positions, so it glides instead of stepping.
    func sweepEdge(revealed: Float, row index: Int, spans: [Range<Int>] = []) -> CGFloat {
        let row = sweepRuns[index]
        if let word = spans.first(where: { Float($0.lowerBound) <= revealed && revealed < Float($0.upperBound) }),
           word.lowerBound >= row.characters.lowerBound, word.upperBound <= row.characters.upperBound {
            let from = x(ofBoundary: word.lowerBound, row: index)
            let to = x(ofBoundary: word.upperBound, row: index)
            return from + (to - from) * CGFloat(revealed - Float(word.lowerBound)) / CGFloat(word.count)
        }
        let whole = min(max(Int(revealed), row.characters.lowerBound), row.characters.upperBound)
        let here = x(ofBoundary: whole, row: index)
        let next = x(ofBoundary: min(whole + 1, row.characters.upperBound), row: index)
        return here + (next - here) * CGFloat(revealed - Float(whole))
    }

    /// The sweep's soft edge on `row` (Android's `sweepTo`): the lit copy fades out over `width`
    /// points, the share `ahead` (0...1) of it past `edge` and the rest behind it, so with `ahead` at a
    /// half the middle of the fade sits on the singing instead of showing it early. Fully lit up to
    /// `start`, gone `width` further on. The width is `feather`, grown in over the first `feather`
    /// points of the row rather than opened at full width, or the first letter of every row would pop
    /// in half lit the frame the sweep reached it. The part behind the edge shrinks to nothing over the
    /// row's last stretch, so the row is whole as its last letter is reached instead of running out of
    /// time with a faded tail still on it. `lead` is where the lit copy is cut: never past the row's
    /// end, so a row cut for an ellipsis is lit whole while the hidden words are sung. All measured
    /// along the reading direction.
    func featheredEdge(edge: CGFloat, row index: Int, feather: CGFloat, ahead: CGFloat) -> (start: CGFloat, lead: CGFloat, width: CGFloat) {
        let row = sweepRuns[index]
        if row.rightToLeft {
            let width = min(feather, max(row.right - edge, 0))
            let back = max(min((1 - ahead) * width, edge - row.left), 0)
            let start = edge + back
            return (start, max(start - width, row.left), width)
        }
        let width = min(feather, max(edge - row.left, 0))
        let back = max(min((1 - ahead) * width, row.right - edge), 0)
        let start = edge - back
        return (start, min(start + width, row.right), width)
    }

    private func separatesGlyphs(at offset: Int) -> Bool {
        let previous = glyphs(for: (offset - 1)..<offset)
        let next = glyphs(for: offset..<(offset + 1))
        return NSIntersectionRange(previous, next).length == 0
    }

    func canSeparateLetters(_ range: Range<Int>) -> Bool {
        range.dropFirst().allSatisfy { separatesGlyphs(at: $0) }
    }

    func canLiftWords(in run: Row, spans: [Range<Int>]) -> Bool {
        let ns = text as NSString
        for span in spans {
            for offset in [span.lowerBound, span.upperBound] where offset > run.characters.lowerBound && offset < run.characters.upperBound {
                guard ns.rangeOfComposedCharacterSequence(at: offset).location == offset,
                      separatesGlyphs(at: offset) else { return false }
                if run.rightToLeft {
                    let pair = ns.substring(with: NSRange(location: offset - 1, length: 2))
                    if !pair.contains(where: { $0.isWhitespace }) { return false }
                }
            }
        }
        return true
    }

    /// The glyphs that draw `characters`.
    func glyphs(for characters: Range<Int>) -> NSRange {
        layoutManager.glyphRange(forCharacterRange: NSRange(location: characters.lowerBound, length: characters.count), actualCharacterRange: nil)
    }

    /// Draws `glyphs` at their laid-out places, offset by `origin`, into the current context.
    func draw(_ glyphs: NSRange, at origin: CGPoint) {
        guard glyphs.length > 0 else { return }
        layoutManager.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }

    /// The box of one character, for the translation particles.
    func box(ofCharacter offset: Int) -> CGRect {
        let glyph = layoutManager.glyphIndexForCharacter(at: offset)
        return layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
    }

    /// Each line's direction, worked out once. Recognising the language costs about half a
    /// millisecond on a Mac and more on an iPad, and every row on the page asks again each time the
    /// playing line changes: asked fresh, the page stalled for frames as every line change began.
    private static let directions = NSCache<NSString, NSNumber>()

    fileprivate static func isRightToLeft(_ text: String) -> Bool {
        if let known = directions.object(forKey: text as NSString) { return known.boolValue }
        let rightToLeft = NLLanguageRecognizer.dominantLanguage(for: text)
            .map { Locale.Language(identifier: $0.rawValue).characterDirection == .rightToLeft } ?? false
        directions.setObject(NSNumber(value: rightToLeft), forKey: text as NSString)
        return rightToLeft
    }
}
