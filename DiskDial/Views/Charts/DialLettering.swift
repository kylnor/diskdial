import AppKit
import CoreText
import SwiftUI

/// Letters as outlines. Text drawn at an angle makes the system render and cache a bitmap of every
/// letter for every new angle. A turning dial fills that cache within seconds, and emptying it stalls
/// the main thread for several frames. Outlines turn for free.
@MainActor
enum DialLettering {
    struct Letter {
        /// Centred on the origin, y down. Nil when the font has only a picture, as for emoji.
        let outline: CGPath?
        let width: CGFloat
        let height: CGFloat
    }

    private static let font = NSFont.preferredFont(forTextStyle: .caption2)
    private static var letters: [Character: Letter] = [:]

    static func letter(_ character: Character) -> Letter {
        if let known = letters[character] { return known }
        let letter = make(character)
        letters[character] = letter
        return letter
    }

    private static func make(_ character: Character) -> Letter {
        let text = NSAttributedString(string: String(character), attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(text)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let height = (ascent + descent).rounded(.up)

        let outline = CGMutablePath()
        var hasEveryGlyph = true
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard count > 0, let runFont = attributes[kCTFontAttributeName] as? NSFont else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            for (glyph, position) in zip(glyphs, positions) {
                let place = CGAffineTransform(
                    a: 1, b: 0, c: 0, d: -1,
                    tx: position.x - width / 2, ty: (ascent - descent) / 2 - position.y
                )
                if let path = CTFontCreatePathForGlyph(runFont, glyph, nil) {
                    outline.addPath(path, transform: place)
                } else if !character.isWhitespace {
                    hasEveryGlyph = false
                }
            }
        }
        return Letter(outline: hasEveryGlyph ? outline.copy() : nil, width: width, height: height)
    }
}
