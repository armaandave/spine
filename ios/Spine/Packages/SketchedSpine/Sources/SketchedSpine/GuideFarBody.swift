import CoreGraphics
import Foundation
import SwiftUI

/// The rest of him: far behind the scene, a huge body of the same bones as the spine above his head winds slowly across
/// the dark. It is a strip, drawn once into an image (small, so it is soft, and blown up on the stage, so it is out of
/// focus) that joins up with itself top to bottom, so sliding it along its length never ends. `GuideDraw` lays a faint
/// wash of ivory through the strip as a mask, strongest at the top of the stage and gone before the words.
///
/// The strip is drawn on a background thread the first time it is wanted (never in the middle of a frame); until it is
/// there the far body is simply not shown.
@MainActor
final class GuideFarBody {
    /// The strip, in its own units (one unit is a point on a 402 pt stage): its width, and its length, which is one turn of
    /// the body's slow bend, `count` bones of `pitch` each.
    nonisolated static let width = 640.0
    nonisolated static let count = 12
    nonisolated static let pitch = 100.0
    nonisolated static let length = Double(count) * pitch
    /// How far the body bends to either side of the strip's middle, over one turn.
    nonisolated static let bend = 90.0
    /// Image pixels to a unit: well below 1, so the bones are drawn small and come up soft.
    nonisolated static let pixelScale = 0.3
    /// Where on the stage the strip's middle is, as a share of the stage's width.
    nonisolated static let middle = 0.72
    /// How strong the wash is at its brightest, as a share of ivory.
    nonisolated static let strength = 0.10
    /// How fast the strip slides while he idles: a bone's length in 12 seconds (units a second).
    nonisolated static let idleRate = pitch / 12
    /// The bones' numbers (any that the spine above his head does not use, so no two alike).
    nonisolated static let firstBone = 31

    private var started = false
    private(set) var image: CGImage?

    /// The strip's image, once it has been made. The first call starts making it (at once, in the lab and tests, which need
    /// the same picture every time; on a background thread when he is live).
    func prepare(now: Bool) -> CGImage? {
        if started { return image }
        started = true
        if now {
            image = Self.render()
        } else {
            Task.detached(priority: .utility) { [weak self] in
                let made = Self.render().map(SendableImage.init)
                await MainActor.run { self?.image = made?.image }
            }
        }
        return image
    }

    private struct SendableImage: @unchecked Sendable {
        let image: CGImage
    }

    /// The strip as an image, two turns long: white where there is ink, clear elsewhere.
    nonisolated static func render() -> CGImage? {
        // Two turns of the bend one above the other, so a window of the stage never meets an edge of the image.
        let total = 2 * length
        let pw = Int((width * pixelScale).rounded(.up)), ph = Int((total * pixelScale).rounded(.up))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        // The paths are in a y-down space, as the views draw them.
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: CGFloat(pixelScale), y: -CGFloat(pixelScale))
        for i in 0 ..< count {
            let art = GuideBoneArt(index: firstBone + i)
            let y = (Double(i) + 0.5) * pitch
            // The bone's own y points toward the head: down the strip, along the bend.
            let slope = bend * 2 * Double.pi / length * cos(2 * Double.pi * y / length)
            let down = V2(slope, 1) / max(V2(slope, 1).length, 1e-9)
            let scale = pitch / art.bone.p
            for shift in [-length, 0, length, 2 * length] {
                let x = width / 2 + bend * sin(2 * Double.pi * y / length)
                let top = y + shift
                // Only the copies that reach into the image are drawn, so the turns join up.
                guard top > -0.9 * pitch, top < total + 0.9 * pitch else { continue }
                ctx.saveGState()
                ctx.translateBy(x: x, y: top)
                ctx.rotate(by: atan2(-down.x, down.y))
                ctx.scaleBy(x: scale, y: scale)
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.8))
                ctx.addPath(art.body.cgPath)
                ctx.fillPath()
                for layer in art.layers {
                    ctx.setFillColor(CGColor(gray: 1, alpha: 0.6 * layer.opacity))
                    ctx.addPath(layer.path.cgPath)
                    ctx.fillPath()
                }
                ctx.restoreGState()
            }
        }
        return ctx.makeImage()
    }
}

/// The far body, ready to draw: the strip's image (two turns long), how far it has slid (in the strip's units) and how
/// strong it is.
struct FarDraw: @unchecked Sendable {
    var image: CGImage
    var slide: Double
    var strength: Double
}
