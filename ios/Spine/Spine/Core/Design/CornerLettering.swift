import CoreGraphics
import CoreText
import Foundation

/// A line parallel to the edge of the screen round its top right corner, `inset` points inside it, with places on it
/// measured along its own length from the crease (the point at 45 degrees): negative back along the top, positive down the
/// right side. The edge is iOS's continuous corner, the curve the display itself is cut to, so the line is the same distance
/// from the glass all the way round. The screen's own corner is at 0, 0, so everything on the screen has a negative x.
nonisolated struct CornerRail {
    private var points: [CGPoint] = []
    private var lengths: [CGFloat] = []
    /// Out of the screen, at each point.
    private var normals: [CGVector] = []
    private var crease: CGFloat = 0

    /// The continuous corner of radius 1, from the top to the right side: three curves, each from where the last ended.
    private static let start = CGPoint(x: -1.528665, y: 0)
    private static let curves: [(CGPoint, CGPoint, CGPoint)] = [
        (CGPoint(x: -1.08849296, y: 0), CGPoint(x: -0.86840694, y: 0), CGPoint(x: -0.63149379, y: 0.07491139)),
        (CGPoint(x: -0.37282383, y: 0.16905956), CGPoint(x: -0.16905956, y: 0.37282383), CGPoint(x: -0.07491139, y: 0.63149379)),
        (CGPoint(x: 0, y: 0.86840694), CGPoint(x: 0, y: 1.08849296), CGPoint(x: 0, y: 1.528665)),
    ]
    private static let stepsPerCurve = 160

    init(radius: CGFloat, inset: CGFloat) {
        // The straight sides at both ends give the line its direction past the corner.
        var from = Self.start
        var edge = [CGPoint(x: from.x * radius - 1, y: 0), CGPoint(x: from.x * radius, y: 0)]
        for (first, second, to) in Self.curves {
            for step in 1 ... Self.stepsPerCurve {
                let point = CornerLettering.cubic(from, first, second, to, at: CGFloat(step) / CGFloat(Self.stepsPerCurve))
                edge.append(CGPoint(x: point.x * radius, y: point.y * radius))
            }
            from = to
        }
        edge.append(CGPoint(x: 0, y: from.y * radius + 1))

        for index in edge.indices {
            let before = edge[max(0, index - 1)]
            let after = edge[min(edge.count - 1, index + 1)]
            let length = hypot(after.x - before.x, after.y - before.y)
            let normal = CGVector(dx: (after.y - before.y) / length, dy: (before.x - after.x) / length)
            normals.append(normal)
            let point = CGPoint(x: edge[index].x - normal.dx * inset, y: edge[index].y - normal.dy * inset)
            lengths.append(points.last.map { lengths[index - 1] + hypot(point.x - $0.x, point.y - $0.y) } ?? 0)
            points.append(point)
        }
        // The corner is its own mirror image, so the crease is halfway.
        crease = lengths[lengths.count - 1] / 2
    }

    /// The point `distance` from the crease, and the direction out of the screen there. Past either end it runs straight on.
    func place(at distance: CGFloat) -> (point: CGPoint, normal: CGVector) {
        let target = distance + crease
        var low = 0
        var high = lengths.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if lengths[middle] <= target { low = middle } else { high = middle }
        }
        let share = (target - lengths[low]) / (lengths[high] - lengths[low])
        let turn = min(max(share, 0), 1)
        let normal = CGVector(
            dx: normals[low].dx + (normals[high].dx - normals[low].dx) * turn,
            dy: normals[low].dy + (normals[high].dy - normals[low].dy) * turn
        )
        let size = hypot(normal.dx, normal.dy)
        return (
            CGPoint(
                x: points[low].x + (points[high].x - points[low].x) * share,
                y: points[low].y + (points[high].y - points[low].y) * share
            ),
            CGVector(dx: normal.dx / size, dy: normal.dy / size)
        )
    }

    /// How long the line is from the crease back along the top to `x` points from the screen's side. `x` is past the corner,
    /// where the line runs straight.
    func length(alongTopTo x: CGFloat) -> CGFloat {
        crease + x + points[0].x
    }
}

/// How the letters in the corner are set. The tops of the letters keep one distance from the screen's edge; toward the
/// crease the letters grow taller and their feet reach into the corner.
nonisolated struct CornerLetteringStyle {
    /// From the screen's edge to the letters' tops.
    var edgeGap: CGFloat
    /// The capitals' height away from the crease.
    var capHeight: CGFloat
    /// How much taller a letter at the crease is, and how far from the crease that has worn off.
    var swell: CGFloat
    var swellSpan: CGFloat
    var tracking: CGFloat
    /// How small a long title may be set, as a share of the sizes above, before it's shortened.
    var smallestScale: CGFloat
    var font: (CGFloat) -> CTFont

    func scaled(_ scale: CGFloat) -> CornerLetteringStyle {
        var style = self
        style.capHeight *= scale
        style.swell *= scale
        style.tracking *= scale
        return style
    }
}

/// A title bent round the top right corner of the screen: its middle letter sits exactly on the crease, what comes before runs
/// along the top and what comes after down the side, and the letters' own outlines are curved (not only turned), so their tops follow the glass.
nonisolated enum CornerLettering {
    /// The title's outline, the screen's top right corner at 0, 0, or nil when there is nothing to draw. Along the top it
    /// stays within `room` points of the screen's side, and the half down the side is no longer than that: a long title is
    /// set smaller, then loses its subtitle, then its last words.
    static func path(_ title: String, radius: CGFloat, room: CGFloat, style: CornerLetteringStyle) -> CGPath? {
        let reach = CornerRail(radius: radius, inset: style.edgeGap + style.capHeight / 2).length(alongTopTo: room)
        var shortest: (SetLine, CGFloat)?
        for text in candidates(title.uppercased()) {
            guard let line = SetLine(text, style: style) else { continue }
            let scale = min(1, reach / line.longerHalf)
            if scale >= style.smallestScale {
                return bent(text, radius: radius, style: style.scaled(scale))
            }
            shortest = (line, scale)
        }
        return shortest.flatMap { bent($0.0.text, radius: radius, style: style.scaled($0.1)) }
    }

    /// The title, then shorter ways to say it: without what follows a colon or a dash, then one word fewer each time.
    static func candidates(_ title: String) -> [String] {
        var result = [title]
        for separator in [": ", " – ", " — ", " - "] {
            if let cut = title.range(of: separator), cut.lowerBound > title.startIndex {
                result.append(String(title[..<cut.lowerBound]))
            }
        }
        var words = result[result.count - 1].split(separator: " ")
        while words.count > 1 {
            words.removeLast()
            result.append(words.joined(separator: " ") + "…")
        }
        return result
    }

    /// The letters that share the middle of `text`, spaces not counted: the same one twice when their number is odd.
    static func middleLetters(of text: String) -> (NSRange, NSRange)? {
        var letters: [NSRange] = []
        let string = text as NSString
        string.enumerateSubstrings(
            in: NSRange(location: 0, length: string.length), options: .byComposedCharacterSequences
        ) { letter, range, _, _ in
            if let letter, !letter.allSatisfy(\.isWhitespace) { letters.append(range) }
        }
        guard !letters.isEmpty else { return nil }
        return (letters[(letters.count - 1) / 2], letters[letters.count / 2])
    }

    /// `text` set on a straight line: each letter's outline in its place, and where the middle is.
    private struct SetLine {
        let text: String
        let outlines: [CGPath]
        /// The middle letter's center, or, with an even number of letters, the middle of the gap between the two: of their
        /// ink, so the font's own room round a letter doesn't pull it off the crease.
        let middle: CGFloat
        let longerHalf: CGFloat

        init?(_ text: String, style: CornerLetteringStyle) {
            guard let (left, right) = CornerLettering.middleLetters(of: text) else { return nil }
            let sample: CGFloat = 100
            let size = style.capHeight * sample / CTFontGetCapHeight(style.font(sample))
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): style.font(size),
                NSAttributedString.Key(kCTKernAttributeName as String): style.tracking,
            ]))
            var outlines: [CGPath] = []
            var ink = CGRect.null
            var leftInk = CGRect.null
            var rightInk = CGRect.null
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                var indices = [CFIndex](repeating: 0, count: count)
                CTRunGetGlyphs(run, CFRange(), &glyphs)
                CTRunGetPositions(run, CFRange(), &positions)
                CTRunGetStringIndices(run, CFRange(), &indices)
                // The run's own font: a script the display font lacks falls back to another.
                guard let value = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] else { continue }
                let font = value as! CTFont
                for index in 0 ..< count {
                    var place = CGAffineTransform(translationX: positions[index].x, y: positions[index].y)
                    guard let outline = CTFontCreatePathForGlyph(font, glyphs[index], &place), !outline.isEmpty else { continue }
                    let box = outline.boundingBoxOfPath
                    outlines.append(outline)
                    ink = ink.union(box)
                    if NSLocationInRange(indices[index], left) { leftInk = leftInk.union(box) }
                    if NSLocationInRange(indices[index], right) { rightInk = rightInk.union(box) }
                }
            }
            guard !leftInk.isNull, !rightInk.isNull else { return nil }
            self.text = text
            self.outlines = outlines
            middle = left == right ? leftInk.midX : (leftInk.maxX + rightInk.minX) / 2
            longerHalf = max(middle - ink.minX, ink.maxX - middle)
        }
    }

    private static func bent(_ text: String, radius: CGFloat, style: CornerLetteringStyle) -> CGPath? {
        guard let set = SetLine(text, style: style) else { return nil }
        // Lengths are the letters' own at half their height, so a letter is as wide as it was set.
        let rail = CornerRail(radius: radius, inset: style.edgeGap + style.capHeight / 2)
        let result = CGMutablePath()
        for outline in set.outlines {
            // From a point on the straight line (y up from the baseline) to its place on the screen.
            bend(outline, into: result) { point in
                let distance = point.x - set.middle
                let (on, normal) = rail.place(at: distance)
                let away = min(abs(distance) / style.swellSpan, 1)
                let height = style.capHeight + style.swell * (1 - away * away * (3 - 2 * away))
                let out = style.capHeight / 2 - (style.capHeight - point.y) * height / style.capHeight
                return CGPoint(x: on.x + normal.dx * out, y: on.y + normal.dy * out)
            }
        }
        return result
    }

    /// How long the straight pieces of a bent outline are, at most: far under a pixel off the true curve.
    private static let pieceLength: CGFloat = 0.5

    /// Adds `outline` to `result` in short pieces, each end put in its place.
    private static func bend(_ outline: CGPath, into result: CGMutablePath, place: (CGPoint) -> CGPoint) {
        var current = CGPoint.zero
        var start = CGPoint.zero
        func curve(_ first: CGPoint, _ second: CGPoint, _ end: CGPoint) {
            let from = current
            let length = hypot(first.x - from.x, first.y - from.y) + hypot(second.x - first.x, second.y - first.y)
                + hypot(end.x - second.x, end.y - second.y)
            let pieces = max(1, Int((length / pieceLength).rounded(.up)))
            for piece in 1 ... pieces {
                result.addLine(to: place(cubic(from, first, second, end, at: CGFloat(piece) / CGFloat(pieces))))
            }
            current = end
        }
        func between(_ a: CGPoint, _ b: CGPoint, _ share: CGFloat) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * share, y: a.y + (b.y - a.y) * share)
        }
        func line(to end: CGPoint) {
            curve(between(current, end, 1 / 3), between(current, end, 2 / 3), end)
        }
        outline.applyWithBlock { element in
            let points = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint:
                current = points[0]
                start = current
                result.move(to: place(current))
            case .addLineToPoint:
                line(to: points[0])
            case .addQuadCurveToPoint:
                curve(between(current, points[0], 2 / 3), between(points[1], points[0], 2 / 3), points[1])
            case .addCurveToPoint:
                curve(points[0], points[1], points[2])
            case .closeSubpath:
                line(to: start)
                result.closeSubpath()
            @unknown default:
                break
            }
        }
    }

    static func cubic(_ from: CGPoint, _ first: CGPoint, _ second: CGPoint, _ to: CGPoint, at t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = u * u * u
        let b = 3 * u * u * t
        let c = 3 * u * t * t
        let d = t * t * t
        return CGPoint(
            x: a * from.x + b * first.x + c * second.x + d * to.x,
            y: a * from.y + b * first.y + c * second.y + d * to.y
        )
    }
}
