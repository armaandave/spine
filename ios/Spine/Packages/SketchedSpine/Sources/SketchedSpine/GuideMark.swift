import CoreGraphics
import Foundation
import SwiftUI

/// The mark as the Guide knows it. The app owns the logo's drawing and hands it in as a closure from a rectangle to a path
/// (`HomeMarkShape.path(in:)`); this works out, once, from that one path where its crown, its opening, its two wings and
/// its tail are, so nothing in the package repeats the logo's numbers. Everything is in mark units: the mark's box is 1
/// tall, centred on the origin, y down.
struct GuideMark: @unchecked Sendable {
    /// The logo's box is 710 x 803 in its own units.
    static let aspect: CGFloat = 710.0 / 803.0

    /// The whole drawing (body and opening, filled even-odd) and the opening alone.
    let whole: Path
    let opening: Path

    /// The opening's middle and its half extents.
    let openingCenter: CGPoint
    let openingHalf: CGSize
    /// Where an arm starts inside each wing, and where the tail's strands come out.
    let leftPort: CGPoint
    let rightPort: CGPoint
    let tailPort: CGPoint
    /// Where the arms that start from the tail start: well up inside it, where it is as wide as it gets, so that every
    /// strand leaves the bone under the head and none starts in the air beside it.
    let tailRoot: CGPoint

    init(shape: @Sendable (CGRect) -> Path) {
        let reference: CGFloat = 1000
        let rect = CGRect(x: -reference * Self.aspect / 2, y: -reference / 2, width: reference * Self.aspect, height: reference)
        let raw = shape(rect).applying(CGAffineTransform(scaleX: 1 / reference, y: 1 / reference))
        var subpaths: [[CGPoint]] = []
        var current: [CGPoint] = []
        var last = CGPoint.zero
        func cubic(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, _ t: CGFloat) -> CGPoint {
            bezier(V2(a), V2(b), V2(c), V2(d), Double(t)).cg
        }
        raw.forEach { element in
            switch element {
            case let .move(to: p):
                if current.count > 2 { subpaths.append(current) }
                current = [p]
                last = p
            case let .line(to: p):
                current.append(p)
                last = p
            case let .quadCurve(to: p, control: c):
                let c1 = CGPoint(x: last.x + (c.x - last.x) * 2 / 3, y: last.y + (c.y - last.y) * 2 / 3)
                let c2 = CGPoint(x: p.x + (c.x - p.x) * 2 / 3, y: p.y + (c.y - p.y) * 2 / 3)
                for i in 1 ... 12 { current.append(cubic(last, c1, c2, p, CGFloat(i) / 12)) }
                last = p
            case let .curve(to: p, control1: c1, control2: c2):
                for i in 1 ... 12 { current.append(cubic(last, c1, c2, p, CGFloat(i) / 12)) }
                last = p
            case .closeSubpath:
                if current.count > 2 { subpaths.append(current) }
                current = []
            }
        }
        if current.count > 2 { subpaths.append(current) }
        func area(_ poly: [CGPoint]) -> CGFloat {
            var sum: CGFloat = 0
            for i in poly.indices {
                let a = poly[i], b = poly[(i + 1) % poly.count]
                sum += a.x * b.y - b.x * a.y
            }
            return abs(sum) / 2
        }
        let sorted = subpaths.sorted { area($0) > area($1) }
        let outer = sorted.first ?? []
        let inner = sorted.count > 1 ? sorted[1] : []
        func path(_ poly: [CGPoint]) -> Path {
            var p = Path()
            if let first = poly.first {
                p.move(to: first)
                for q in poly.dropFirst() { p.addLine(to: q) }
                p.closeSubpath()
            }
            return p
        }
        whole = raw
        opening = path(inner)

        var minX = CGFloat.infinity, maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        var left = CGPoint.zero, right = CGPoint.zero, bottom = CGPoint.zero
        for p in outer {
            if p.x < minX { minX = p.x; left = p }
            if p.x > maxX { maxX = p.x; right = p }
            if p.y > maxY { maxY = p.y; bottom = p }
        }
        var oMinX = CGFloat.infinity, oMaxX = -CGFloat.infinity, oMinY = CGFloat.infinity, oMaxY = -CGFloat.infinity
        for p in inner {
            oMinX = min(oMinX, p.x); oMaxX = max(oMaxX, p.x); oMinY = min(oMinY, p.y); oMaxY = max(oMaxY, p.y)
        }
        if inner.isEmpty { oMinX = -0.1; oMaxX = 0.1; oMinY = 0.1; oMaxY = 0.35 }
        openingCenter = CGPoint(x: (oMinX + oMaxX) / 2, y: (oMinY + oMaxY) / 2)
        openingHalf = CGSize(width: (oMaxX - oMinX) / 2, height: (oMaxY - oMinY) / 2)

        // A wing's port: the middle of the outline near its tip, drawn a little in so a strand starts inside the bone.
        func inside(_ q: CGPoint, _ poly: [CGPoint]) -> Bool {
            var hit = false
            var j = poly.count - 1
            for i in poly.indices {
                let a = poly[i], b = poly[j]
                if (a.y > q.y) != (b.y > q.y), q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { hit.toggle() }
                j = i
            }
            return hit
        }
        func port(near tip: CGPoint, toward sign: CGFloat) -> CGPoint {
            let near = outer.filter { abs($0.x - tip.x) < 0.07 }
            var p = near.isEmpty ? tip : CGPoint(
                x: near.reduce(0) { $0 + $1.x } / CGFloat(near.count), y: near.reduce(0) { $0 + $1.y } / CGFloat(near.count)
            )
            var guardCount = 0
            while !inside(p, outer), guardCount < 40 {
                p.x -= sign * 0.004
                guardCount += 1
            }
            return p
        }
        leftPort = port(near: left, toward: -1)
        rightPort = port(near: right, toward: 1)
        tailPort = CGPoint(x: bottom.x, y: bottom.y - 0.03)
        tailRoot = CGPoint(x: bottom.x, y: bottom.y - 0.12)
    }
}
