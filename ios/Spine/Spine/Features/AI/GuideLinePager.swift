import CoreText
import UIKit

/// Splits a long line into the pages of a game's dialogue box: as many whole lines as fit, broken at words, the way
/// the text itself will wrap in that width.
enum GuideLinePager {
    /// The characters each page covers, in order. A line that fits in `maxLines` is one page.
    static func pages(of text: String, font: UIFont, width: CGFloat, maxLines: Int) -> [Range<Int>] {
        let characters = Array(text)
        guard !characters.isEmpty else { return [0 ..< 0] }
        guard maxLines > 0, width > 0 else { return [0 ..< characters.count] }

        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let length = attributed.length

        // Where each line starts, in UTF-16 units.
        var starts: [Int] = []
        var start = 0
        while start < length {
            starts.append(start)
            let count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            start += max(count, 1)
        }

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
