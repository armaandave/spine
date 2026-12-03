import SwiftUI

/// The Spine mark with arms that grow out of its own three tips and take hold of things: the title page's buttons, or the
/// poster in its chat. An arm starts as wide as the tip it leaves, along the way that tip already points, and everything
/// is one flat color, so there is no seam between the mark and an arm.
struct SpineCreature: View {
    let height: CGFloat
    let arms: [SpineArm]
    /// How much of each arm is out: 0 is the plain mark.
    var reach: CGFloat = 1
    /// How far the arms sway, in points, and where in the sway they are. Apart, so a sway that is growing keeps growing
    /// while the clock moves it.
    var sway: CGFloat = 0
    var swayPhase: Double = 0

    var body: some View {
        ZStack {
            ForEach(Array(arms.enumerated()), id: \.offset) { index, arm in
                SpineArmShape(
                    arm: arm,
                    markHeight: height,
                    reach: reach,
                    sway: sway,
                    swayPhase: swayPhase + Double(index) * 1.9
                )
                .fill(.white)
            }
            SpineOutlineShape()
                .fill(.white, style: FillStyle(eoFill: true))
        }
        .frame(width: height * SpineOutline.aspectRatio, height: height)
        // One picture before any opacity, so an arm and the tip under it never show through each other.
        .compositingGroup()
        .accessibilityHidden(true)
    }
}

/// One arm: which tip it leaves, and what it holds. Points are from the mark's center with the mark upright.
struct SpineArm: Equatable {
    let tip: SpineOutline.Tip
    var target: CGPoint
    /// Where it comes in from, as a part of the arm's length: (-0.3, 0) comes in from the left.
    let approach: CGVector
    /// How far it keeps going the way the tip points before it turns, as a part of its length.
    var launch: CGFloat = 0.3

    /// The arm pulled all the way back into its tip.
    func pulledIn(markHeight: CGFloat) -> SpineArm {
        var arm = self
        arm.target = tip.center(markHeight: markHeight)
        return arm
    }
}

/// The logo's drawing, in its own units.
enum SpineOutline {
    static let bounds = CGRect(x: -355, y: 72, width: 710, height: 803)
    static let aspectRatio = bounds.width / bounds.height

    /// The ends of the mark: its two arms and its tail, each a round cap.
    enum Tip {
        case left, right, tail

        private var cap: (center: CGPoint, radius: CGFloat) {
            switch self {
            case .left: (CGPoint(x: -314.9, y: 635.7), 43)
            case .right: (CGPoint(x: 314.9, y: 635.7), 43)
            case .tail: (CGPoint(x: 0, y: 842), 33)
            }
        }

        /// The way the tip points, with the mark upright: midway between the two edges that run into its cap.
        var direction: CGVector {
            switch self {
            case .left: CGVector(dx: -0.951, dy: 0.309)
            case .right: CGVector(dx: 0.951, dy: 0.309)
            case .tail: CGVector(dx: 0, dy: 1)
            }
        }

        func center(markHeight: CGFloat) -> CGPoint {
            let scale = markHeight / SpineOutline.bounds.height
            return CGPoint(x: (cap.center.x - bounds.midX) * scale, y: (cap.center.y - bounds.midY) * scale)
        }

        func radius(markHeight: CGFloat) -> CGFloat {
            cap.radius * markHeight / SpineOutline.bounds.height
        }
    }
}

struct SpineOutlineShape: Shape {
    func path(in rect: CGRect) -> Path {
        let bounds = SpineOutline.bounds
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        return Self.mark.applying(
            CGAffineTransform(translationX: rect.midX, y: rect.midY)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -bounds.midX, y: -bounds.midY)
        )
    }

    /// The right half of the brand's outline, run up the left half mirrored, then the opening in the middle.
    private static let mark: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: 72))
        func curve(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
        }
        func cap(_ center: CGPoint, _ radius: CGFloat, from start: CGPoint, to end: CGPoint) {
            path.addArc(
                center: center,
                radius: radius,
                startAngle: .radians(atan2(start.y - center.y, start.x - center.x)),
                endAngle: .radians(atan2(end.y - center.y, end.x - center.x)),
                clockwise: false
            )
        }
        curve(163.5, 72, 296, 154, 296, 255)
        curve(296, 320, 205, 380, 181, 430)
        path.addLine(to: CGPoint(x: 181, y: 486))
        curve(181, 516, 262, 566, 336, 598.4)
        cap(CGPoint(x: 314.9, y: 635.7), 43, from: CGPoint(x: 336, y: 598.4), to: CGPoint(x: 293.8, y: 673))
        curve(262, 670, 215, 655, 170, 642)
        curve(128, 640, 58, 659, 40, 745)
        curve(34, 785, 30, 782, 33, 842)
        cap(CGPoint(x: 0, y: 842), 33, from: CGPoint(x: 33, y: 842), to: CGPoint(x: -33, y: 842))
        curve(-30, 782, -34, 785, -40, 745)
        curve(-58, 659, -128, 640, -170, 642)
        curve(-215, 655, -262, 670, -293.8, 673)
        cap(CGPoint(x: -314.9, y: 635.7), 43, from: CGPoint(x: -293.8, y: 673), to: CGPoint(x: -336, y: 598.4))
        curve(-262, 566, -181, 516, -181, 486)
        path.addLine(to: CGPoint(x: -181, y: 430))
        curve(-205, 380, -296, 320, -296, 255)
        curve(-296, 154, -163.5, 72, 0, 72)
        path.closeSubpath()
        path.move(to: CGPoint(x: 0, y: 396))
        curve(88, 398, 125, 425, 125, 497)
        curve(125, 555, 88, 598, 58, 628)
        curve(44, 642, 20, 660, 0, 660)
        curve(-20, 660, -44, 642, -58, 628)
        curve(-88, 598, -125, 555, -125, 497)
        curve(-125, 425, -88, 398, 0, 396)
        path.closeSubpath()
        return path
    }()
}

/// One arm as a filled ribbon: the tip's width where it leaves the mark, thinning to a fingertip where it holds on.
private struct SpineArmShape: Shape {
    private static let steps = 36
    private static let endRadius: CGFloat = 0.65
    private static let fingertipRadius: CGFloat = 1.5

    var arm: SpineArm
    let markHeight: CGFloat
    var reach: CGFloat
    var sway: CGFloat
    let swayPhase: Double

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(arm.target.x, arm.target.y), AnimatablePair(reach, sway)) }
        set {
            arm.target = CGPoint(x: newValue.first.first, y: newValue.first.second)
            reach = newValue.second.first
            sway = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let start = arm.tip.center(markHeight: markHeight)
        let length = hypot(arm.target.x - start.x, arm.target.y - start.y)
        // Pulled in, or a spring passing through zero: the tip's own cap is all there is to see.
        guard reach > 0.01, length > 0.5 else { return Path() }

        // The sway bends the middle of the arm, across its length; both ends stay where they are.
        let bend = sway * CGFloat(sin(swayPhase))
        let across = CGVector(dx: -(arm.target.y - start.y) / length, dy: (arm.target.x - start.x) / length)
        let leaving = CGPoint(
            x: start.x + arm.tip.direction.dx * length * arm.launch,
            y: start.y + arm.tip.direction.dy * length * arm.launch
        )
        let arriving = CGPoint(
            x: arm.target.x + arm.approach.dx * length + across.dx * bend,
            y: arm.target.y + arm.approach.dy * length + across.dy * bend
        )
        let startRadius = arm.tip.radius(markHeight: markHeight)
        // A short arm has no room to thin out without a notch, so it stays nearer the tip's width.
        let endRadius = max(Self.endRadius, startRadius * (1 - length / 40))

        var left: [CGPoint] = []
        var right: [CGPoint] = []
        for step in 0 ... Self.steps {
            let along = CGFloat(step) / CGFloat(Self.steps)
            let t = along * reach
            let point = Self.point(start, leaving, arriving, arm.target, t)
            let slope = Self.slope(start, leaving, arriving, arm.target, t)
            let size = max(hypot(slope.dx, slope.dy), 0.001)
            // Level where it leaves the tip, so the arm's sides run on from the mark's.
            let thinning = min(along / 0.7, 1)
            let radius = startRadius + (endRadius - startRadius) * thinning * thinning * (3 - 2 * thinning)
            let side = CGVector(dx: -slope.dy / size * radius, dy: slope.dx / size * radius)
            left.append(CGPoint(x: rect.midX + point.x + side.dx, y: rect.midY + point.y + side.dy))
            right.append(CGPoint(x: rect.midX + point.x - side.dx, y: rect.midY + point.y - side.dy))
        }

        var path = Path()
        path.addLines(left + right.reversed())
        path.closeSubpath()
        let end = Self.point(start, leaving, arriving, arm.target, reach)
        let fingertip = min(max(Self.fingertipRadius, endRadius), startRadius)
        // Wound the same way as the ribbon, so where they overlap stays filled.
        path.addLines((0 ..< 14).map { corner in
            let angle = -CGFloat(corner) / 14 * 2 * .pi
            return CGPoint(
                x: rect.midX + end.x + cos(angle) * fingertip,
                y: rect.midY + end.y + sin(angle) * fingertip
            )
        })
        path.closeSubpath()
        return path
    }

    private static func point(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, _ t: CGFloat) -> CGPoint {
        let s = 1 - t
        let (wa, wb, wc, wd) = (s * s * s, 3 * s * s * t, 3 * s * t * t, t * t * t)
        return CGPoint(
            x: a.x * wa + b.x * wb + c.x * wc + d.x * wd,
            y: a.y * wa + b.y * wb + c.y * wc + d.y * wd
        )
    }

    private static func slope(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, _ t: CGFloat) -> CGVector {
        let s = 1 - t
        let (wa, wb, wc) = (3 * s * s, 6 * s * t, 3 * t * t)
        return CGVector(
            dx: (b.x - a.x) * wa + (c.x - b.x) * wb + (d.x - c.x) * wc,
            dy: (b.y - a.y) * wa + (c.y - b.y) * wb + (d.y - c.y) * wc
        )
    }
}

/// How the creature holds the title page's rail: it lies on its side in its circle, its tail on the first button, one
/// arm over the rail and one under it.
enum SpineRailHold {
    static let markHeight: CGFloat = 30
    /// The mark is turned a quarter left: its tail points at the rail.
    static let rotation = Angle.degrees(-90)
    static let opacity = 0.9

    /// The arms for buttons whose centers are `buttonOffsets` points right of the creature's own.
    static func arms(buttonOffsets: [CGFloat]) -> [SpineArm] {
        buttonOffsets.enumerated().map { index, x in
            switch index {
            case 0:
                arm(.tail, to: CGPoint(x: x - 12.5, y: 0), from: CGVector(dx: -0.35, dy: 0))
            case 1:
                arm(.right, to: CGPoint(x: x, y: -11.5), from: CGVector(dx: -0.3, dy: -0.06), launch: 0.12)
            case 2:
                arm(.left, to: CGPoint(x: x, y: 12), from: CGVector(dx: -0.34, dy: 0.07), launch: 0.1)
            default:
                arm(.right, to: CGPoint(x: x, y: -11), from: CGVector(dx: -0.3, dy: -0.07), launch: 0.11)
            }
        }
    }

    /// Points as they look on the page, turned to the mark's own upright ones.
    private static func arm(
        _ tip: SpineOutline.Tip,
        to target: CGPoint,
        from approach: CGVector,
        launch: CGFloat = 0.3
    ) -> SpineArm {
        SpineArm(
            tip: tip,
            target: CGPoint(x: -target.y, y: target.x),
            approach: CGVector(dx: -approach.dy, dy: approach.dx),
            launch: launch
        )
    }
}

/// How the creature holds the poster in its chat: it sits on top, an arm around each side.
enum SpinePosterHold {
    static let markHeight: CGFloat = 64
    /// Between the mark's tail and the poster.
    static let gap: CGFloat = 7

    static func arms(poster: CGSize) -> [SpineArm] {
        let top = markHeight / 2 + gap
        let hand = top + min(poster.height * 0.42, 74)
        let side = poster.width / 2
        return [
            SpineArm(tip: .tail, target: CGPoint(x: 0, y: top), approach: CGVector(dx: 0, dy: -0.3)),
            SpineArm(tip: .right, target: CGPoint(x: side, y: hand), approach: CGVector(dx: 0.34, dy: -0.12), launch: 0.42),
            SpineArm(tip: .left, target: CGPoint(x: -side, y: hand), approach: CGVector(dx: -0.34, dy: -0.12), launch: 0.42),
        ]
    }
}
