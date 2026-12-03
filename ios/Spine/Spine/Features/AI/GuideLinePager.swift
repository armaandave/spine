import CoreText
import UIKit

/// Splits a long line into the pages of a game's dialogue box: as many whole lines as fit, broken at words, the way
/// the text itself will wrap in that width.
enum GuideLinePager {
    /// Where each line of `text` starts, in UTF-16 units, wrapped the way the text itself wraps in `width`.
    private static func lineStarts(of text: NSAttributedString, width: CGFloat) -> [Int] {
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        var starts: [Int] = []
        var start = 0
        while start < text.length {
            starts.append(start)
            let count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            start += max(count, 1)
        }
        return starts
    }

    /// How many lines `text` takes in `width`: none for no words.
    static func lineCount(of text: String, font: UIFont, width: CGFloat) -> Int {
        guard !text.isEmpty else { return 0 }
        guard width > 0 else { return 1 }
        return lineStarts(of: NSAttributedString(string: text, attributes: [.font: font]), width: width).count
    }

    /// How far along its last line the end of `text` is, wrapped in `width`: where a caret would stand.
    static func end(of text: String, font: UIFont, width: CGFloat) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let start = lineStarts(of: attributed, width: width).last ?? 0
        let last = attributed.attributedSubstring(from: NSRange(location: start, length: attributed.length - start))
        return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(last), nil, nil, nil))
    }

    /// The characters each page covers, in order. A line that fits in `maxLines` is one page.
    static func pages(of text: String, font: UIFont, width: CGFloat, maxLines: Int) -> [Range<Int>] {
        let characters = Array(text)
        guard !characters.isEmpty else { return [0 ..< 0] }
        guard maxLines > 0, width > 0 else { return [0 ..< characters.count] }

        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let length = attributed.length
        let starts = lineStarts(of: attributed, width: width)

        // A page is `maxLines` lines. Map each page's start back to a character count.
        let utf16 = text.utf16
        func characterOffset(ofUTF16 offset: Int) -> Int {
            let index = utf16.index(utf16.startIndex, offsetBy: min(offset, length))
            return text.distance(from: text.startIndex, to: index)
        }
        var pages: [Range<Int>] = []
        var line = 0
        while line < starts.count {
            let first = characterOffset(ofUTF16: starts[line])
            let next = line + maxLines
            let end = next < starts.count ? characterOffset(ofUTF16: starts[next]) : characters.count
            pages.append(first ..< end)
            line = next
        }
        return pages
    }
}
