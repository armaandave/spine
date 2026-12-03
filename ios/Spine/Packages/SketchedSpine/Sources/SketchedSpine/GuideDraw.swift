import CoreGraphics
import Foundation
import SwiftUI

/// Draws a `GuideFrame`. Only draw calls live here: every number was worked out before, so a frame's cost is in the
/// simulation and the geometry.
enum GuideDraw {
    /// `HomePlastinate.Ink.ivory`: every line that grows out of the mark.
    static let ivory = Color(red: 0xED / 255, green: 0xE3 / 255, blue: 0xD1 / 255)

    /// A light's colour: `tint` scaled by `k` (never past white) at `alpha`.
    static func colours(_ tint: V3) -> (_ k: Double, _ alpha: Double) -> Color {
        { k, alpha in Color(red: min(1, tint.x * k), green: min(1, tint.y * k), blue: min(1, tint.z * k), opacity: max(0, min(1, alpha))) }
    }

    // MARK: Back

    static func back(_ f: GuideFrame, mark: GuideMark, size: CGSize, _ ctx: inout GraphicsContext) {
        guard f.head.alpha > 0.003 else { return }
        if let far = f.far { farBody(far, size: size, &ctx) }
        spine(f.spine, &ctx)
        strands(f.strands, &ctx)
        glints(f.glints, &ctx)
        head(f, mark: mark, &ctx)
        if let light = f.light { Self.light(light, eye: f.eye, mark: mark, &ctx) }
    }

    static func front(_ f: GuideFrame, _ ctx: inout GraphicsContext) {
        guard f.head.alpha > 0.003 else { return }
        strands(f.tips, &ctx)
        glints(f.tipGlints, &ctx)
        if let flight = f.flight { Self.flight(flight, &ctx) }
    }

    // MARK: Lights

    /// Soft lights: a glow with a bright centre, in the light's own colour.
    static func glints(_ list: [GlintDraw], _ ctx: inout GraphicsContext) {
        for g in list where g.strength > 0.004 {
            let colour = colours(g.tint)
            let glow = Gradient(stops: [
                .init(color: colour(1.2, 0.75 * min(1, g.strength)), location: 0),
                .init(color: colour(1.0, 0.3 * min(1, g.strength)), location: 0.4),
                .init(color: colour(0.9, 0), location: 1),
            ])
            ctx.fill(
                Path(ellipseIn: CGRect(x: g.point.x - g.radius, y: g.point.y - g.radius, width: 2 * g.radius, height: 2 * g.radius)),
                with: .radialGradient(glow, center: g.point, startRadius: 0, endRadius: g.radius)
            )
        }
    }

    /// A light flying: a short trail with a soft body, and a bright head with a white core.
    static func flight(_ l: FlightDraw, _ ctx: inout GraphicsContext) {
        let colour = colours(l.tint)
        let a = l.strength
        let soft = Gradient(colors: [colour(1, 0), colour(1, 0.34 * a)])
        ctx.stroke(
            l.trail, with: .linearGradient(soft, startPoint: l.from, endPoint: l.to),
            style: StrokeStyle(lineWidth: 7 * l.size, lineCap: .round)
        )
        let thread = Gradient(colors: [colour(1.1, 0), Color(red: 0.92, green: 1, blue: 0.95, opacity: min(1, a))])
        ctx.stroke(
            l.trail, with: .linearGradient(thread, startPoint: l.from, endPoint: l.to),
            style: StrokeStyle(lineWidth: 2.2 * l.size, lineCap: .round)
        )
        let r = 13 * l.size
        let glow = Gradient(stops: [
            .init(color: colour(1.2, 0.85 * a), location: 0),
            .init(color: colour(1.0, 0.32 * a), location: 0.4),
            .init(color: colour(0.9, 0), location: 1),
        ])
        ctx.fill(
            Path(ellipseIn: CGRect(x: l.to.x - r, y: l.to.y - r, width: 2 * r, height: 2 * r)),
            with: .radialGradient(glow, center: l.to, startRadius: 0, endRadius: r)
        )
        let core = 2.6 * l.size
        ctx.fill(
            Path(ellipseIn: CGRect(x: l.to.x - core, y: l.to.y - core, width: 2 * core, height: 2 * core)),
            with: .color(Color(red: 0.94, green: 1, blue: 0.96, opacity: min(1, a)))
        )
    }

    // MARK: The far body

    /// The far body: each bone's soft image, turned and set where the body runs, in ivory at the strength the whole has. The
    /// images are made already of ivory light, brightest along their top edges.
    static func farBody(_ far: FarDraw, size: CGSize, _ ctx: inout GraphicsContext) {
        let u = Double(size.width) / 402
        for b in far.bones where b.alpha > 0.003 {
            var c = ctx
            c.opacity = far.strength * b.alpha
            c.translateBy(x: b.center.x * u, y: b.center.y * u)
            c.rotate(by: .radians(b.rotation))
            c.scaleBy(x: u * b.widthScale, y: u)
            let image = Image(decorative: b.piece.image, scale: GuideFarBody.pixelsPerUnit).interpolation(.high)
            c.draw(image, in: CGRect(x: -b.piece.anchor.x, y: -b.piece.anchor.y, width: b.piece.size.width, height: b.piece.size.height))
        }
    }

    // MARK: Spine

    static func spine(_ s: SpineDraw, _ ctx: inout GraphicsContext) {
        let fade = Gradient(stops: [
            .init(color: ivory.opacity(s.topStrength), location: 0), .init(color: ivory.opacity(1), location: 1),
        ])
        let shading = GraphicsContext.Shading.linearGradient(
            fade, startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: s.crown)
        )
        // The bones in line, and over them the fibres: the brightest thing in the spine.
        for b in s.bones {
            bone(b, alpha: s.alpha, near: clamp01((b.alpha - s.topStrength) / max(1 - s.topStrength, 0.01)), &ctx)
        }
        for f in s.fibres {
            var c = ctx
            c.opacity = f.opacity * s.alpha
            c.fill(f.path, with: shading)
        }
        pulses(s, &ctx)
    }

    /// Thinking's lights: a short bright thread with a soft body, brightest at the end that leads, with a glint on it.
    static func pulses(_ s: SpineDraw, _ ctx: inout GraphicsContext) {
        guard !s.pulses.isEmpty else { return }
        let colour = colours(s.pulseTint)
        for p in s.pulses {
            let a = p.strength * s.alpha
            let soft = Gradient(colors: [colour(1, 0), colour(1, 0.34 * a)])
            ctx.stroke(
                p.path, with: .linearGradient(soft, startPoint: p.from, endPoint: p.to),
                style: StrokeStyle(lineWidth: 4.2 * p.scale, lineCap: .round, lineJoin: .round)
            )
            let thread = Gradient(colors: [colour(1.1, 0), colour(1.1, 0.7 * a), Color(red: 1, green: 0.97, blue: 0.9, opacity: min(1, a))])
            ctx.stroke(
                p.path, with: .linearGradient(thread, startPoint: p.from, endPoint: p.to),
                style: StrokeStyle(lineWidth: 1.3 * p.scale, lineCap: .round, lineJoin: .round)
            )
            let glint = Gradient(colors: [colour(1.15, 0.8 * a), colour(1, 0)])
            let r = 5 * p.scale
            ctx.fill(
                Path(ellipseIn: CGRect(x: p.to.x - r, y: p.to.y - r, width: 2 * r, height: 2 * r)),
                with: .radialGradient(glint, center: p.to, startRadius: 0, endRadius: r)
            )
        }
    }

    /// One vertebra: dark inside (the fibres run over it), with a little of the head's ivory in it near the neck (`near`, 1 at
    /// the crown to 0 at the top of the screen), and its pencil, placed, turned and scaled.
    static func bone(_ b: BoneDraw, alpha: Double, near: Double = 0, _ ctx: inout GraphicsContext) {
        var c = ctx
        c.translateBy(x: b.center.x, y: b.center.y)
        c.rotate(by: .radians(b.rotation))
        c.scaleBy(x: b.scale * b.widthScale, y: b.scale)
        let a = b.alpha * alpha
        c.fill(b.art.body, with: .color(.black.opacity(0.45 * a)))
        if near > 0.001 { c.fill(b.art.body, with: .color(ivory.opacity(0.2 * near * near * a))) }
        for layer in b.art.layers { c.fill(layer.path, with: .color(ivory.opacity(layer.opacity * a))) }
    }

    // MARK: Strands

    static func strands(_ list: [StrandDraw], _ ctx: inout GraphicsContext) {
        for s in list {
            if let tint = s.tint {
                // A light, not ivory: the strand in its colour, with a soft body round it.
                let colour = colours(tint)
                if s.filled {
                    let gradient = Gradient(colors: [colour(1.15, s.startAlpha), colour(1.05, s.endAlpha)])
                    ctx.fill(s.path, with: .linearGradient(gradient, startPoint: s.from, endPoint: s.to))
                    continue
                }
                if s.bloom > 0 {
                    let soft = Gradient(colors: [colour(1, 0), colour(1, s.bloom)])
                    ctx.stroke(
                        s.path, with: .linearGradient(soft, startPoint: s.from, endPoint: s.to),
                        style: StrokeStyle(lineWidth: s.width * 2.6 + 2.5, lineCap: .round, lineJoin: .round)
                    )
                }
                let gradient = Gradient(colors: [colour(1.1, s.startAlpha), Color(red: 0.9, green: 1, blue: 0.94, opacity: min(1, s.endAlpha))])
                ctx.stroke(
                    s.path, with: .linearGradient(gradient, startPoint: s.from, endPoint: s.to),
                    style: StrokeStyle(lineWidth: s.width, lineCap: .round, lineJoin: .round)
                )
                continue
            }
            if s.filled {
                if s.halo > 0 {
                    let under = s.shade ?? s.path
                    var shade = ctx
                    shade.translateBy(x: 0.5, y: 1.0)
                    shade.fill(under, with: .color(.black.opacity(s.halo)))
                    ctx.stroke(under, with: .color(.black.opacity(0.4 * s.halo)), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                }
                let gradient = Gradient(colors: [ivory.opacity(s.startAlpha), ivory.opacity(s.endAlpha)])
                ctx.fill(s.path, with: .linearGradient(gradient, startPoint: s.from, endPoint: s.to))
                continue
            }
            let style = StrokeStyle(lineWidth: s.width, lineCap: .round, lineJoin: .round)
            if s.halo > 0 {
                ctx.stroke(
                    s.path, with: .color(.black.opacity(s.halo)),
                    style: StrokeStyle(lineWidth: s.width + 1.5, lineCap: .round, lineJoin: .round)
                )
            }
            let gradient = Gradient(colors: [ivory.opacity(s.startAlpha), ivory.opacity(s.endAlpha)])
            ctx.stroke(s.path, with: .linearGradient(gradient, startPoint: s.from, endPoint: s.to), style: style)
        }
    }

    // MARK: Head and eye

    static func head(_ f: GuideFrame, mark: GuideMark, _ ctx: inout GraphicsContext) {
        let h = f.head
        let H = h.height
        let scale = CGAffineTransform(scaleX: H, y: H)
        let whole = mark.whole.applying(scale)
        let opening = mark.opening.applying(scale)
        var c = ctx
        c.translateBy(x: h.pivot.x, y: h.pivot.y)
        c.rotate(by: .radians(h.roll))
        c.translateBy(x: 0, y: (0.5 - HeadFrame.inset) * H)
        let e = f.eye
        let oc = CGPoint(x: mark.openingCenter.x * H, y: mark.openingCenter.y * H)
        let ohx = mark.openingHalf.width * H
        let ohy = mark.openingHalf.height * H
        let ex = oc.x + e.gaze.x * 0.40 * ohx
        let ey = oc.y + e.gaze.y * 0.32 * ohy
        let eye = CGPoint(x: ex, y: ey)
        let eo = FillStyle(eoFill: true)

        // The bone: ivory, a little deeper toward its edges the farther they are from the eye, so it is lit by what is in it
        // and not a flat cutout. At the entrance only what the eye's light has reached shows.
        let lightOn = e.intensity * (0.65 + 0.35 * e.open) + 0.9 * e.flare
        if h.reveal >= 0.999 {
            let edge = 0.88 + 0.05 * min(lightOn, 1.5)
            let body = Gradient(stops: [
                .init(color: ivory.opacity(h.alpha), location: 0),
                .init(color: Color(red: 0.929 * edge, green: 0.890 * edge, blue: 0.820 * edge).opacity(h.alpha), location: 1),
            ])
            c.fill(whole, with: .radialGradient(body, center: eye, startRadius: 0.1 * H, endRadius: 0.78 * H), style: eo)
        } else {
            // Only what the light has reached: it stands where his opening will be (below the opening while he is still
            // being lowered to it) and lights what comes near; the rest comes up evenly as he arrives, so there is no pop.
            // Black under it all, so the bones behind him do not show through.
            c.fill(whole, with: .color(.black.opacity(h.alpha)), style: eo)
            let lit = Gradient(stops: [
                .init(color: ivory.opacity(h.alpha), location: 0), .init(color: ivory.opacity(h.alpha * 0.55), location: 0.35),
                .init(color: ivory.opacity(0), location: 1),
            ])
            if h.reveal > 0 { c.fill(whole, with: .color(ivory.opacity(h.alpha * h.reveal)), style: eo) }
            c.fill(
                whole,
                with: .radialGradient(lit, center: CGPoint(x: ex, y: ey + h.lift), startRadius: 0, endRadius: 1.7 * H),
                style: eo
            )
        }
        guard e.intensity > 0.004 || e.flare > 0.004 else { return }

        // The light on the bone around the opening: warm, never brighter than the bone.
        let colour = colours(e.tint)
        let power = e.intensity * (0.65 + 0.35 * e.open) + 0.9 * e.flare
        let glowR = 0.23 * H * e.size * (0.75 + 0.45 * min(power, 1.6))
        var spill = c
        spill.clip(to: whole, style: eo)
        let spillGradient = Gradient(stops: [
            .init(color: colour(0.95, 0.6 * min(power, 1.3) * h.alpha), location: 0),
            .init(color: colour(0.9, 0.42 * min(power, 1.3) * h.alpha), location: 0.28),
            .init(color: colour(0.85, 0.16 * power * h.alpha), location: 0.6),
            .init(color: colour(0.8, 0), location: 1),
        ])
        spill.fill(
            Path(ellipseIn: CGRect(x: ex - 2.1 * glowR, y: ey - 2.1 * glowR, width: 4.2 * glowR, height: 4.2 * glowR)),
            with: .radialGradient(spillGradient, center: eye, startRadius: 0, endRadius: 2.1 * glowR)
        )
        // A light that has come down the spine goes on through the bone to the eye, as a warm blush (it fades in at the top of
        // the head and is gone as the eye takes it).
        for carried in e.carried {
            let neck = CGPoint(x: 0, y: -(0.5 - HeadFrame.inset) * H)
            let px = neck.x + (ex - neck.x) * carried.x, py = neck.y + (ey - neck.y) * carried.x
            let r = 0.11 * H * e.size
            let a = 0.7 * carried.y * smooth(carried.x / 0.2) * (1 - 0.5 * smooth((carried.x - 0.8) / 0.2)) * h.alpha
            let g = Gradient(stops: [
                .init(color: colour(1.0, a), location: 0), .init(color: colour(0.9, 0.45 * a), location: 0.45), .init(color: colour(0.8, 0), location: 1),
            ])
            spill.fill(
                Path(ellipseIn: CGRect(x: px - r, y: py - r, width: 2 * r, height: 2 * r)),
                with: .radialGradient(g, center: CGPoint(x: px, y: py), startRadius: 0, endRadius: r)
            )
        }
        if e.ripple > 0.001 && e.ripple < 1 {
            // A soft band of light running out over the bone (no edge to read as a ring).
            let r = (0.1 + 0.85 * e.ripple) * H
            let width = 0.12 * H
            let a = 0.2 * pow(1 - e.ripple, 1.6) * h.alpha
            let lo = max(0, (r - width) / (r + width))
            let band = Gradient(stops: [
                .init(color: colour(1, 0), location: 0),
                .init(color: colour(1, 0), location: lo),
                .init(color: colour(1, a), location: (lo + 1) / 2),
                .init(color: colour(1, 0), location: 1),
            ])
            spill.fill(
                Path(ellipseIn: CGRect(x: ex - r - width, y: ey - r - width, width: 2 * (r + width), height: 2 * (r + width))),
                with: .radialGradient(band, center: eye, startRadius: 0, endRadius: r + width)
            )
        }

        // Inside the opening: a hole through the bone, dark, and the light hanging in it. No floor and no bezel: depth comes
        // from the light warming the hole around it, a soft shade down the upper-left wall and a faint lip of light on the
        // lower right, so it is a socket and not a screen.
        let holeDark = Color(red: 0.034, green: 0.029, blue: 0.024)
        let reach = 0.26 * H * e.size * (0.8 + 0.3 * power)
        let holeGradient = Gradient(stops: [
            .init(color: colour(0.55, 0.62 * min(power, 1.2) * h.alpha), location: 0),
            .init(color: colour(0.42, 0.26 * power * h.alpha), location: 0.4),
            .init(color: holeDark.opacity(h.alpha), location: 1),
        ])
        c.fill(opening, with: .radialGradient(holeGradient, center: eye, startRadius: 0, endRadius: 0.85 * reach))
        var cavity = c
        cavity.clip(to: opening)
        let shade = Gradient(colors: [Color.black.opacity(0.55 * h.alpha), Color.black.opacity(0)])
        cavity.fill(
            opening,
            with: .linearGradient(shade, startPoint: CGPoint(x: oc.x - ohx, y: oc.y - ohy), endPoint: CGPoint(x: oc.x - 0.15 * ohx, y: oc.y - 0.1 * ohy))
        )
        let lip = Gradient(colors: [colour(1, 0), colour(1, 0.30 * power * h.alpha)])
        cavity.fill(
            opening,
            with: .linearGradient(lip, startPoint: CGPoint(x: oc.x + 0.35 * ohx, y: oc.y + 0.35 * ohy), endPoint: CGPoint(x: oc.x + ohx, y: oc.y + 1.05 * ohy))
        )
        // The glow in the hole, and the core in it.
        glowAndCore(
            &cavity, at: eye, H: H, e: e, power: power, alpha: h.alpha,
            sweep: V2(e.sweep.x * 0.40 * ohx, e.sweep.y * 0.32 * ohy)
        )
    }

    /// The light itself: the glow, and the small core in it, drawn into `ctx` (clipped to the opening, or free). A light that
    /// is moving (`sweep`, points a second) is stretched along its way by what a shutter would catch, and is always one light:
    /// nothing is left behind where it was.
    static func glowAndCore(
        _ ctx: inout GraphicsContext, at eye: CGPoint, H: Double, e: EyeFrame, power: Double, alpha: Double, sweep: V2 = .zero
    ) {
        let t = e.tint
        let colour = colours(t)
        let glowR = 0.23 * H * e.size * (0.75 + 0.45 * min(power, 1.6))
        let glow = Gradient(stops: [
            .init(color: colour(1.15, 0.85 * min(power, 1.2) * alpha), location: 0),
            .init(color: colour(1, 0.38 * power * alpha), location: 0.22),
            .init(color: colour(0.85, 0.2 * power * alpha), location: 0.55),
            .init(color: colour(0.62, 0.05 * power * alpha), location: 0.85),
            .init(color: colour(0.5, 0), location: 1),
        ])
        ctx.fill(
            Path(ellipseIn: CGRect(x: eye.x - glowR, y: eye.y - glowR, width: 2 * glowR, height: 2 * glowR)),
            with: .radialGradient(glow, center: eye, startRadius: 0, endRadius: glowR)
        )
        // The core.
        let coreR = 0.021 * H * e.size * (1 + 0.8 * e.flare)
        let squash = max(0.05, e.open) * (1 - 0.5 * e.narrow)
        var core = ctx
        core.translateBy(x: eye.x, y: eye.y)
        let along = 1 + min(1.2, sweep.length / 60 / (2 * coreR))
        if along > 1.02 {
            let way = atan2(sweep.y, sweep.x)
            core.rotate(by: .radians(way))
            core.scaleBy(x: along, y: 1 / along.squareRoot())
            core.rotate(by: .radians(-way))
        }
        core.scaleBy(x: 1 + 1.1 * e.narrow + 0.9 * (1 - e.open), y: squash)
        let white = Color(red: min(1, 0.42 + 0.58 * t.x), green: min(1, 0.42 + 0.58 * t.y), blue: min(1, 0.42 + 0.58 * t.z))
        let coreGradient = Gradient(stops: [
            .init(color: white.opacity(min(1, 0.4 + power) * alpha), location: 0),
            .init(color: colour(1.1, 0.85 * min(power, 1) * alpha), location: 0.45),
            .init(color: colour(0.9, 0), location: 1),
        ])
        core.fill(
            Path(ellipseIn: CGRect(x: -2.2 * coreR, y: -2.2 * coreR, width: 4.4 * coreR, height: 4.4 * coreR)),
            with: .radialGradient(coreGradient, center: .zero, startRadius: 0, endRadius: 2.2 * coreR)
        )
    }

    /// The light as it is before he has come down to it: the glow and core at the place his opening will be, with nothing
    /// round it.
    static func light(_ l: LightFrame, eye e: EyeFrame, mark: GuideMark, _ ctx: inout GraphicsContext) {
        let H = l.height
        var c = ctx
        c.translateBy(x: l.pivot.x, y: l.pivot.y)
        c.translateBy(x: 0, y: (0.5 - HeadFrame.inset) * H)
        let oc = CGPoint(x: mark.openingCenter.x * H, y: mark.openingCenter.y * H)
        let at = CGPoint(x: oc.x + e.gaze.x * 0.40 * mark.openingHalf.width * H, y: oc.y + e.gaze.y * 0.32 * mark.openingHalf.height * H)
        let power = l.strength * (0.65 + 0.35 * e.open) + 0.9 * e.flare
        glowAndCore(&c, at: at, H: H, e: e, power: power, alpha: 1)
    }
}

extension HeadFrame {
    /// The neck joint sits this far (in heights) inside the crown.
    static let inset = 0.03
}
