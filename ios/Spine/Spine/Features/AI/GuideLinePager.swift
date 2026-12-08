import CoreText
import UIKit

/// Measures a line the way the text itself wraps in a width, broken at words.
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
}
