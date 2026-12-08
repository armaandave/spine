import SwiftUI

/// Draws the figure at one moment: the strands, the mark and the light in its eye, as a pure function of the rig's clock, dials
/// and gestures. Nothing in here animates itself.
enum GuideFigureDrawing {
    /// The warm light of the eye (a pale amber ivory) and the green of "saved".
    private static let warm = (r: 1.0, g: 0.86, b: 0.52)
    private static let green = (r: 0.35, g: 0.88, b: 0.50)
    /// The eye is the mark's own round opening, this many of the logo's units across from its middle.
    private static let eyeRadius: CGFloat = 125
    /// How far the light may travel inside the opening, as a share of its radius.
    private static let eyeTravel: CGFloat = 0.34
    /// The last stretch of a loose strand thins out to nothing over this many points.
    private static let thinning: CGFloat = 62

    private static func smooth(_ x: CGFloat) -> CGFloat {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// `origin` is where the canvas's top left is, in the stage's coordinates; `lift` is how far his float has raised him.
    static func draw(rig: GuideRig, mark: CGRect, lift: CGFloat, origin: CGPoint, in context: inout GraphicsContext) {
        var stage = context
        stage.translateBy(x: -origin.x, y: -origin.y)
        let body = rig.body()
        let frame = GuideFrame(body: body, mark: mark, lift: lift)
        let inside = HomeLineGeometry.insideMark * mark.height / HomeHeaderLayout.markHeight

        drawLoose(rig: rig, body: body, mark: mark, lift: lift, inside: inside, in: &stage)
        drawHeld(rig: rig, body: body, frame: frame, mark: mark, inside: inside, in: &stage)
        drawMark(rig: rig, body: body, frame: frame, mark: mark, in: &stage)
    }

    // MARK: Strands to what he holds

    private static func drawHeld(
        rig: GuideRig, body: GuideBody, frame: GuideFrame, mark: CGRect, inside: CGFloat, in context: inout GraphicsContext
    ) {
        for strand in rig.strands {
            var index = strand.phase
            let reach = min(max(strand.reach.x, 0), 1)
            let grip = strand.grip
            for part in strand.parts {
                defer { index += 1 }
                guard reach > 0.002 else { continue }
                let start = frame.apply(GuideFrame.markPoint(part.logo, in: mark))
                let angle = .pi / 2 - Double(part.share) * part.lean + Double(body.rot)
                var end = CGPoint(x: grip.rect.midX + part.along * grip.rect.width, y: grip.rect.minY)
                // A wing let go of while he reaches: it goes down past the thing and spreads around it, thinning as it goes.
                var free: CGFloat = 0
                let drop = rig.dropped
                if part.isWing, drop > 0.5 {
                    end.x += part.share * 38 * min(1, drop / 120)
                    end.y += drop
                    free = smooth(drop / 70)
                }
                var line = OpenPose.cubic(from: start, angle: angle, to: end, inside: inside)
                bow(&line, strand: index, extra: strand.tug.x, rig: rig, body: body)
                stroke(line, width: part.width, opacity: part.opacity, reach: reach, free: free, length: nil, in: &context)
            }
        }
    }

    // MARK: Strands of empty hands

    private static func drawLoose(
        rig: GuideRig, body: GuideBody, mark: CGRect, lift: CGFloat, inside: CGFloat, in context: inout GraphicsContext
    ) {
        let reach = min(max(rig.looseReach.x, 0), 1)
        // The ends are placed on the rig's first step; before that they are at the origin, so nothing is drawn.
        guard reach > 0.002, rig.looseIsPlaced else { return }
        let starts = rig.looseStarts(body: body, mark: mark, lift: lift)
        // The wings first, then the tail on top.
        for s in [0, 2, 1] {
            let rest = rig.looseEnd(s)
            let end = CGPoint(x: rest.x, y: rest.y + lift)
            var line = OpenPose.cubic(from: starts[s].point, angle: starts[s].angle, to: end, inside: inside)
            let isWing = s != 1
            line.width = isWing ? 0.9 : 1.05
            line.opacity = isWing ? 0.75 : 0.85
            bow(&line, strand: s, extra: 0, rig: rig, body: body)
            let length = hypot(end.x - line.start.x, end.y - line.start.y)
            stroke(line, width: line.width, opacity: line.opacity, reach: reach, free: 1, length: length, in: &context)
        }
    }

    /// The middle of a strand bows with its sway and trails the body; its ends never move.
    private static func bow(_ line: inout HomeLine, strand: Int, extra: CGFloat, rig: GuideRig, body: GuideBody) {
        let a = rig.sway(strand, body: body) + extra
        let trail = rig.trail(strand, body: body)
        line.control1.x += a * 0.7 + trail.x * 0.8
        line.control1.y += trail.y * 0.8
        line.control2.x -= a * 0.5 - trail.x * 0.4
        line.control2.y += trail.y * 0.4
    }

    /// One strand: white at the mark turning ivory a third of the way down, as Home's are. `free` is how much of its far end
    /// thins out to nothing (a loose end, or a wing that let go); `length` is the strand's, for how much that is.
    private static func stroke(
        _ line: HomeLine, width: CGFloat, opacity: Double, reach: CGFloat, free: CGFloat, length: CGFloat?,
        in context: inout GraphicsContext
    ) {
        let path = reach < 0.999 ? line.path.trimmedPath(from: 0, to: reach) : line.path
        let fadeTo = OpenPose.mix(line.start, line.end, HomeStrand.wingFadeShare)
        guard free > 0.001 else {
            HomeStrand.stroke(path, from: line.start, to: fadeTo, tint: .white, width: width, opacity: opacity, in: &context)
            return
        }
        let ivory = HomePlastinate.Ink.ivory
        let total = length ?? hypot(line.end.x - line.start.x, line.end.y - line.start.y)
        let tail = min(max(1 - thinning / max(total, 1), 0.55), 0.98)
        let stops: [Gradient.Stop] = [
            .init(color: .white.opacity(max(opacity, 0.9)), location: 0),
            .init(color: ivory.opacity(opacity), location: HomeStrand.wingFadeShare),
            .init(color: ivory.opacity(opacity), location: tail),
            .init(color: ivory.opacity(opacity * Double(1 - free)), location: 1),
        ]
        context.stroke(
            path,
            with: .linearGradient(Gradient(stops: stops), startPoint: line.start, endPoint: line.end),
            lineWidth: width
        )
    }

    // MARK: The mark and its eye

    private static func drawMark(
        rig: GuideRig, body: GuideBody, frame: GuideFrame, mark: CGRect, in context: inout GraphicsContext
    ) {
        var m = context
        m.concatenate(frame.transform)
        m.translateBy(x: mark.minX, y: mark.minY)
        let local = CGRect(origin: .zero, size: mark.size)
        let shape = HomeMarkShape().path(in: local)
        m.fill(shape, with: .color(.white.opacity(0.92)), style: FillStyle(eoFill: true))

        // The light, clipped to the round opening: a soft halo, a brighter core, and a lid that flattens it for a blink.
        let k = local.width / OpenPose.logoBox.width
        let radius = eyeRadius * k
        let center = GuideFrame.markPoint(GuideFrame.eyeLogo, in: local)
        var eye = m
        let socket = opening(of: shape)
        eye.clip(to: socket)
        // A dark socket, so the light reads as light and not as a tinted hole, whatever art is behind him.
        eye.fill(socket, with: .color(.black.opacity(0.62)))
        let travel = radius * eyeTravel
        let c = CGPoint(x: center.x + body.ex * travel, y: center.y + body.ey * travel)
        let level = max(0, min(1, body.glow))
        let mix = Double(body.spark)
        func light(_ alpha: Double) -> Color {
            Color(
                red: warm.r + (green.r - warm.r) * mix, green: warm.g + (green.g - warm.g) * mix,
                blue: warm.b + (green.b - warm.b) * mix, opacity: alpha
            )
        }
        var lit = eye
        lit.translateBy(x: c.x, y: c.y)
        lit.scaleBy(x: 1, y: max(0.06, 1 - 0.94 * body.lid))
        let halo = radius * (0.9 + 0.3 * level + 0.15 * body.spark)
        lit.fill(
            Path(ellipseIn: CGRect(x: -halo, y: -halo, width: 2 * halo, height: 2 * halo)),
            with: .radialGradient(
                Gradient(colors: [light(min(1, Double(level) * 1.2)), light(0)]), center: .zero, startRadius: 0, endRadius: halo
            )
        )
        let core = radius * 0.36
        lit.fill(
            Path(ellipseIn: CGRect(x: -core, y: -core, width: 2 * core, height: 2 * core)),
            with: .color(light(min(1, Double(level) * 2.0)))
        )

        // The green ping: a ring that opens inside the eye, and a thin four-point twinkle.
        let ping = (rig.t - rig.sparkTime) / 0.8
        guard ping >= 0, ping <= 1 else { return }
        let ring = radius * (0.2 + 0.85 * CGFloat(1 - pow(1 - ping, 2)))
        eye.stroke(
            Path(ellipseIn: CGRect(x: center.x - ring, y: center.y - ring, width: 2 * ring, height: 2 * ring)),
            with: .color(light(0.9 * (1 - ping))), lineWidth: 0.9
        )
        guard ping < 0.55 else { return }
        let arm = CGFloat(sin(.pi * min(1, ping / 0.55))) * radius * 0.95
        var star = Path()
        star.move(to: CGPoint(x: c.x - arm, y: c.y))
        star.addLine(to: CGPoint(x: c.x + arm, y: c.y))
        star.move(to: CGPoint(x: c.x, y: c.y - arm))
        star.addLine(to: CGPoint(x: c.x, y: c.y + arm))
        eye.stroke(
            star, with: .color(Color(red: 0.85, green: 1, blue: 0.9, opacity: 0.95)),
            style: StrokeStyle(lineWidth: 0.8, lineCap: .round)
        )
    }

    /// The mark's second subpath, its round opening, which is the eye's socket.
    private static func opening(of mark: Path) -> Path {
        var out = Path()
        var index = -1
        mark.forEach { element in
            switch element {
            case let .move(to): index += 1; if index == 1 { out.move(to: to) }
            case let .line(to): if index == 1 { out.addLine(to: to) }
            case let .quadCurve(to, control): if index == 1 { out.addQuadCurve(to: to, control: control) }
            case let .curve(to, control1, control2): if index == 1 { out.addCurve(to: to, control1: control1, control2: control2) }
            case .closeSubpath: if index == 1 { out.closeSubpath() }
            }
        }
        return out
    }
}
