import SwiftUI

/// The Spine mark (the logo, 710 x 803 in its own units) as a shape, filled even-odd so its opening is a plain cut-out.
/// Its body is units 72 to 600 and its three prongs, the two wings and the tail, hang below to 875.
struct HomeMarkShape: Shape {
    /// The logo's own box.
    private static let box = CGRect(x: -355, y: 72, width: 710, height: 803)

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width / Self.box.width, rect.height / Self.box.height)
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + x * scale, y: rect.minY + (y - Self.box.minY) * scale)
        }
        var p = Path()
        p.move(to: pt(0, 72))
        p.addCurve(to: pt(296, 255), control1: pt(163.5, 72), control2: pt(296, 154))
        p.addCurve(to: pt(181, 430), control1: pt(296, 320), control2: pt(205, 380))
        p.addLine(to: pt(181, 486))
        p.addCurve(to: pt(336, 598.4), control1: pt(181, 516), control2: pt(262, 566))
        p.addCurve(to: pt(349.25, 655.13), control1: pt(354.51, 610.98), control2: pt(360.27, 635.65))
        p.addCurve(to: pt(293.8, 673), control1: pt(338.23, 674.61), control2: pt(314.12, 682.38))
        p.addCurve(to: pt(170, 642), control1: pt(262, 670), control2: pt(215, 655))
        p.addCurve(to: pt(40, 745), control1: pt(128, 640), control2: pt(58, 659))
        p.addCurve(to: pt(33, 842), control1: pt(34, 785), control2: pt(30, 782))
        p.addCurve(to: pt(0, 875), control1: pt(33, 860.23), control2: pt(18.23, 875))
        p.addCurve(to: pt(-33, 842), control1: pt(-18.23, 875), control2: pt(-33, 860.23))
        p.addCurve(to: pt(-40, 745), control1: pt(-30, 782), control2: pt(-34, 785))
        p.addCurve(to: pt(-170, 642), control1: pt(-58, 659), control2: pt(-128, 640))
        p.addCurve(to: pt(-293.8, 673), control1: pt(-215, 655), control2: pt(-262, 670))
        p.addCurve(to: pt(-349.25, 655.13), control1: pt(-314.12, 682.38), control2: pt(-338.23, 674.61))
        p.addCurve(to: pt(-336, 598.4), control1: pt(-360.27, 635.65), control2: pt(-354.51, 610.98))
        p.addCurve(to: pt(-181, 486), control1: pt(-262, 566), control2: pt(-181, 516))
        p.addLine(to: pt(-181, 430))
        p.addCurve(to: pt(-296, 255), control1: pt(-205, 380), control2: pt(-296, 320))
        p.addCurve(to: pt(0, 72), control1: pt(-296, 154), control2: pt(-163.5, 72))
        p.closeSubpath()
        p.move(to: pt(0, 396))
        p.addCurve(to: pt(125, 497), control1: pt(88, 398), control2: pt(125, 425))
        p.addCurve(to: pt(58, 628), control1: pt(125, 555), control2: pt(88, 598))
        p.addCurve(to: pt(0, 660), control1: pt(44, 642), control2: pt(20, 660))
        p.addCurve(to: pt(-58, 628), control1: pt(-20, 660), control2: pt(-44, 642))
        p.addCurve(to: pt(-125, 497), control1: pt(-88, 598), control2: pt(-125, 555))
        p.addCurve(to: pt(0, 396), control1: pt(-125, 425), control2: pt(-88, 398))
        p.closeSubpath()
        return p
    }
}

/// The lower contour of the Spine mark, read from the mark's own path (`HomeMarkShape`): from the left wing's tip along the
/// wing's underside, round the body into the tail and out to its tip, back up the other side to the right wing's tip, as a
/// share of its length from 0 to 1 (the tail's tip is at one half). A strand that leaves the mark leaves from a point of it,
/// along the outline's outward normal. Everything here is in the logo's own units (the box -355 ... 355 by 72 ... 875).
nonisolated enum MarkContour {
    /// The logo's own box.
    static let box = CGRect(x: -355, y: 72, width: 710, height: 803)

    private struct Sample {
        var point: CGPoint
        /// The outward normal's direction.
        var normal: CGPoint
        /// The share of the contour's length that has gone by.
        var share: CGFloat
    }

    /// A cubic in the path's own order.
    private struct Cubic {
        var from: CGPoint, control1: CGPoint, control2: CGPoint, to: CGPoint

        func point(_ t: CGFloat) -> CGPoint {
            let u = 1 - t
            return CGPoint(
                x: u * u * u * from.x + 3 * u * u * t * control1.x + 3 * u * t * t * control2.x + t * t * t * to.x,
                y: u * u * u * from.y + 3 * u * u * t * control1.y + 3 * u * t * t * control2.y + t * t * t * to.y
            )
        }

        var reversed: Cubic { Cubic(from: to, control1: control2, control2: control1, to: from) }
    }

    /// The contour: the outline's cubics between the two wing tips (the outline's farthest points left and right) that
    /// pass under the body and the tail, ordered from the left tip to the right one.
    private static let samples: [Sample] = {
        var cubics: [Cubic] = []
        var current = CGPoint.zero
        var finished = false
        HomeMarkShape().path(in: box).forEach { element in
            guard !finished else { return }
            switch element {
            case let .move(to):
                current = to
            case let .line(to):
                let third = CGPoint(x: (to.x - current.x) / 3, y: (to.y - current.y) / 3)
                cubics.append(Cubic(
                    from: current,
                    control1: CGPoint(x: current.x + third.x, y: current.y + third.y),
                    control2: CGPoint(x: current.x + 2 * third.x, y: current.y + 2 * third.y),
                    to: to
                ))
                current = to
            case let .curve(to, control1, control2):
                cubics.append(Cubic(from: current, control1: control1, control2: control2, to: to))
                current = to
            case .quadCurve:
                break
            case .closeSubpath:
                finished = true
            }
        }
        // The path runs clockwise (in y down): past the right wing's tip, under the tail, to the left wing's tip.
        guard let right = cubics.indices.max(by: { cubics[$0].to.x < cubics[$1].to.x }),
              let left = cubics.indices.min(by: { cubics[$0].to.x < cubics[$1].to.x }), right < left else { return [] }
        let underside = cubics[(right + 1) ... left].reversed().map(\.reversed)
        let steps = 48
        var points: [CGPoint] = []
        for cubic in underside {
            for step in 0 ... steps {
                if step == 0, !points.isEmpty { continue }
                points.append(cubic.point(CGFloat(step) / CGFloat(steps)))
            }
        }
        var lengths: [CGFloat] = [0]
        for index in 1 ..< points.count {
            lengths.append(lengths[index - 1] + hypot(points[index].x - points[index - 1].x, points[index].y - points[index - 1].y))
        }
        let total = max(lengths.last ?? 1, 1)
        return points.indices.map { index in
            let before = points[max(index - 1, 0)], after = points[min(index + 1, points.count - 1)]
            let length = max(hypot(after.x - before.x, after.y - before.y), 0.0001)
            // The path runs left to right under the body, so the normal that points away from the body is the tangent
            // turned a quarter (y down): (x, y) becomes (-y, x).
            let normal = CGPoint(x: -(after.y - before.y) / length, y: (after.x - before.x) / length)
            return Sample(point: points[index], normal: normal, share: lengths[index] / total)
        }
    }()

    /// The point of the contour `share` of the way from the left tip to the right one, and the direction (radians, y down) of
    /// the outline's normal there pointing away from the mark.
    static func at(_ share: CGFloat) -> (point: CGPoint, angle: Double) {
        guard let first = samples.first, let last = samples.last else { return (.zero, Double.pi / 2) }
        let share = min(max(share, 0), 1)
        var low = 0, high = samples.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if samples[mid].share <= share { low = mid } else { high = mid }
        }
        let a = share <= first.share ? first : samples[low]
        let b = share >= last.share ? last : samples[high]
        let span = b.share - a.share
        let t = span > 0 ? (share - a.share) / span : 0
        let normal = CGPoint(x: a.normal.x + (b.normal.x - a.normal.x) * t, y: a.normal.y + (b.normal.y - a.normal.y) * t)
        return (
            CGPoint(x: a.point.x + (b.point.x - a.point.x) * t, y: a.point.y + (b.point.y - a.point.y) * t),
            Double(atan2(normal.y, normal.x))
        )
    }
}
