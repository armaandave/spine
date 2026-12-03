import CoreGraphics
import Foundation
import SwiftUI

/// Everything one frame draws, worked out ahead of drawing: the views only issue draw calls from this. It holds plain
/// values (and paths, which are values), so a `Canvas` can draw it from any thread.
struct GuideFrame: @unchecked Sendable {
    var size = CGSize(width: 402, height: 874)
    /// Seconds of simulated time, for the few things that shimmer.
    var time = 0.0
    var head = HeadFrame()
    var eye = EyeFrame()
    var light: LightFrame?
    var spine = SpineDraw()
    /// The rest of his body, far behind (nil: not shown).
    var far: FarDraw?
    /// The arms' strands, behind the head, and the fingertips that lap over what he holds, in front of it.
    var strands: [StrandDraw] = []
    var tips: [StrandDraw] = []
}

struct HeadFrame: Sendable {
    /// The neck joint, a little inside the crown, and how far the head is turned about it.
    var pivot = CGPoint(x: 201, y: 125)
    var roll = 0.0
    /// The mark's height in points.
    var height = 90.0
    /// 0...1: how much of the head the eye's light has found (the entrance), and the whole figure's opacity.
    var reveal = 1.0
    var alpha = 1.0
    /// How far above its place the head is while he is being lowered in (points), so the light that waits at that place is
    /// that far below his opening.
    var lift = 0.0
}

/// The light that waits at the place he is being lowered to, before his own opening is there: where his neck joint will
/// be, how big he is, and how bright it is.
struct LightFrame: Sendable {
    var pivot: CGPoint
    var height: Double
    var strength: Double
}

/// The light in the opening (see `GuideDraw.eye`).
struct EyeFrame: Sendable {
    /// Where the light sits in the opening, -1...1 each way.
    var gaze = V2.zero
    /// 1 wide open, 0 shut.
    var open = 1.0
    /// 0...1 squint: the light flattens and widens.
    var narrow = 0.0
    var intensity = 0.8
    var size = 1.0
    /// The glow's colour (the core is this, brightened toward white).
    var tint = SIMD3<Double>(1.0, 0.80, 0.42)
    /// 0...1: a burst of light that is dying away.
    var flare = 0.0
    /// 0...1: how far a ripple of light has run out over the bone (0: none).
    var ripple = 0.0
    /// How fast the light is moving in the opening, in opening units a second: it stretches along its way, as a fast thing
    /// does to an eye, and is never two lights.
    var sweep = V2.zero
    /// Lights on their way through the bone from the top of his head to the eye: how far (0...1) and how strong.
    var carried: [V2] = []
}

/// One vertebra to draw: where, how it is turned and how big.
struct BoneDraw: Sendable {
    var art: GuideBoneArt
    var center: CGPoint
    var rotation: Double
    var scale: Double
    /// How foreshortened it is by turning about the spine's axis, 1 square on.
    var widthScale: Double
    var alpha: Double
    /// How much of the eye's warm light falls on it, 0...1.
    var warm: Double
}

struct RibbonDraw: Sendable {
    var path: Path
    var opacity: Double
}

/// A light running along the spine (thinking): its path from the dim tail to the bright head, and how strong it is.
struct PulseDraw: Sendable {
    var path: Path
    var from: CGPoint
    var to: CGPoint
    var strength: Double
}

struct SpineDraw: Sendable {
    var fibres: [RibbonDraw] = []
    var bones: [BoneDraw] = []
    var pulses: [PulseDraw] = []
    var pulseTint = SIMD3<Double>(1.0, 0.80, 0.42)
    /// The spine is at full strength from the crown down and eases to `topStrength` of it at the screen's top edge (y 0), and
    /// runs on off the screen at that strength.
    var crown = 120.0
    var topStrength = 0.5
    var alpha = 1.0
}

/// One strand of an arm, ready to stroke: its path, its width, and the points its brightness runs between.
struct StrandDraw: Sendable {
    var path: Path
    var width: Double
    var from: CGPoint
    var to: CGPoint
    var startAlpha: Double
    var endAlpha: Double
    /// A soft shade under it, so it reads over a bright poster (the fingertips).
    var halo: Double = 0
    /// The path is a tapered shape to fill (a fingertip), not a line to stroke.
    var filled = false
    /// What the soft shade under a fingertip is drawn from, when that is not all of it (it begins a little way along).
    var shade: Path?
}
