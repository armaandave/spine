import CoreGraphics
import Foundation
import SwiftUI

/// The rest of him: far behind the scene, the same body of the same bones as the spine over his head (the bones in line and
/// the nine fibres through them) comes back round, much bigger and out of focus. It enters at the top right, passes behind
/// him and leaves on the left, a bone at a time, so five or six whole bones, wings and all, are on the stage at once, and it
/// slides slowly along its own curve.
///
/// Each bone is drawn once into a small soft image (the bone's own drawing with its fibres, blurred a few points, with a hair
/// of light along its top edge) on a background thread the first time it is wanted, never in the middle of a frame; until it
/// is there the far body is simply not shown. A frame then only places and draws about seven images.
@MainActor
final class GuideFarBody {
    /// Where the body runs and how big its bones are. Everything is in stage units: a point on a stage 402 wide, from the
    /// top edge (the stage's own width scales it).
    struct Shape: Sendable {
        /// The body's centre line from where it enters (off the top right) to where it leaves (off the left).
        var path: [V2]
        /// The size of its bones, as a multiple of his largest visible bone on the usual stage.
        var times: Double
        /// The pitch, as a multiple of a bone's own: above 1 leaves a gap between neighbours.
        var gap: Double
        /// The blur's standard deviation, in units.
        var blur: Double
        /// How strong the lit edges are, as a share of ivory (the body of a bone is about half of it).
        var strength: Double
        /// How much light runs along each bone's top edge, 0...1.
        var rim: Double
        /// How wide the bones are as drawn (1 square on; less is as if the body were turned a little).
        var narrow = 1.0
        /// How much brighter the body of a bone is than its wings, 0...1.
        var centre = 0.5
        /// How much of its own light the inside of a bone has (the lines and fibres are what shows), 0...1.
        var mass = 0.12
        /// How much dimmer it is right behind him, 0...1.
        var shy = 0.4
    }

    /// His largest visible bone's drawing scale on the usual stage (head 78 pt, crown 105 pt).
    nonisolated static let reference = 0.91
    /// How many different bones the body is made of (so the pattern repeats only every `count` bones), and which of the
    /// bones' numbers they are (any that the spine over his head does not use up close).
    nonisolated static let count = 9
    nonisolated static let firstBone = 31
    /// The bones' own pitch at the size they are drawn at (they are all the biggest size).
    nonisolated static var ownPitch: Double { GuideSpineLayout.pitchPerHalf * GuideSpineLayout.artHalf(firstBone) }
    /// The seconds a bone takes to move one pitch while he idles.
    nonisolated static let idleSeconds = 12.0
    /// It shows only while he thinks: it comes up over `riseSeconds` once he has been thinking for `thinkingDelay` seconds,
    /// and is gone in `fallSeconds` from the moment he stops.
    nonisolated static let thinkingDelay = 0.4
    nonisolated static let riseSeconds = 0.7
    nonisolated static let fallSeconds = 0.35
    /// Pixels to a unit in the images.
    nonisolated static let pixelsPerUnit = 1.0

    let shape: Shape
    let curve: GuideCurve
    let pitch: Double
    /// The whole pattern repeats after this many units of sliding.
    let period: Double
    private var started = false
    private(set) var pieces: [Piece] = []

    init(shape: Shape = .chosen) {
        self.shape = shape
        // The curve's arc grows toward where the body comes from, so a bone's top (away from its drop) faces the light.
        curve = GuideCurve(nodes: shape.path.reversed())
        pitch = Self.ownPitch * shape.times * Self.reference * shape.gap
        period = pitch * Double(Self.count)
    }

    /// How fast the bones move while he idles (units a second).
    var idleRate: Double { pitch / Self.idleSeconds }

    /// One bone's soft image: white-ish light on clear, in the bone's own turn, and where its centre is in it.
    struct Piece: @unchecked Sendable {
        var image: CGImage
        var anchor: CGPoint
        var size: CGSize
    }

    private struct Made: @unchecked Sendable {
        var pieces: [Piece]
    }

    /// The bones' images, once they have been made. The first call starts making them (at once for the tests, which
    /// need the same picture every time; on a background thread when he is live).
    func prepare(now: Bool) -> [Piece] {
        if started { return pieces }
        started = true
        let shape = shape
        if now {
            pieces = Self.render(shape)
        } else {
            Task.detached(priority: .utility) { [weak self] in
                let made = Made(pieces: Self.render(shape))
                await MainActor.run { self?.pieces = made.pieces }
            }
        }
        return pieces
    }

    // MARK: Placing

    /// The bones on the stage, `slide` units along: the body as one frame draws it.
    func place(slide: Double, time: Double, strength: Double, around head: V2) -> FarDraw? {
        guard pieces.count == Self.count, strength > 0.0005 else { return nil }
        let length = curve.length
        let s = slide.truncatingRemainder(dividingBy: period)
        let margin = pitch
        var bones: [FarDraw.Bone] = []
        var j = Int(((-margin - s) / pitch).rounded(.up))
        while true {
            let d = Double(j) * pitch + s
            if d > length + margin || bones.count > 40 { break }
            defer { j += 1 }
            let arc = length - d
            let c = curve.point(arc)
            let t = curve.tangent(arc)
            // The bone's own y points toward its drop, away from where the body comes from: against the tangent.
            let down = V2(-t.x, -t.y)
            let index = ((j % Self.count) + Self.count) % Self.count
            // It turns a little about its own axis, slowly, each its own way.
            let turn = 0.5 + 0.5 * sin(0.31 * time + 2.17 * Double(j))
            let ends = ramp(d, -margin, 0) * (1 - ramp(d, length, length + margin))
            // Dimmer toward the words, and where it passes behind him, so he stays the one clear thing.
            let low = (1 - 0.85 * ramp(c.y, 130, 520)) * (1 - shape.shy * exp(-pow((c - head).length / 140, 2)))
            bones.append(FarDraw.Bone(
                piece: pieces[index], center: c.cg, rotation: atan2(-down.x, down.y), widthScale: shape.narrow * (1 - 0.1 * turn),
                alpha: ends * low
            ))
        }
        return FarDraw(bones: bones, slide: slide, strength: strength * shape.strength)
    }


    // MARK: Drawing the bones

    nonisolated static func render(_ shape: Shape) -> [Piece] {
        (0 ..< count).compactMap { piece(GuideBoneArt(index: firstBone + $0), shape) }
    }

    /// One bone: its own drawing (the pencil and the fibres through it, with a little light in its body, lit from the top),
    /// blurred, with a hair of light along the edge that faces up.
    nonisolated static func piece(_ art: GuideBoneArt, _ shape: Shape) -> Piece? {
        let s = shape.times * reference
        let fibres = art.fibres(beyond: 0.3, width: CGFloat(GuideSpineLayout.fibreWidth * 1.3))
        var box = art.body.boundingRect
        for layer in art.layers { box = box.union(layer.path.boundingRect) }
        for fibre in fibres { box = box.union(fibre.path.boundingRect) }
        let ppu = pixelsPerUnit
        let pad = 3.4 * shape.blur + 4
        let w = Int(((box.width * s + 2 * pad) * ppu).rounded(.up)), h = Int(((box.height * s + 2 * pad) * ppu).rounded(.up))
        guard w > 8, h > 8, w < 2000, h < 2000 else { return nil }
        let ox = (pad - box.minX * s) * ppu, oy = (pad - box.minY * s) * ppu

        func plane(_ draw: (CGContext) -> Void) -> [Float]? {
            guard let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ), let data = ctx.data else { return nil }
            ctx.setAllowsAntialiasing(true)
            // The paths are in a y-down space, as the views draw them.
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.translateBy(x: CGFloat(ox), y: CGFloat(oy))
            ctx.scaleBy(x: CGFloat(s * ppu), y: CGFloat(s * ppu))
            draw(ctx)
            let bytes = data.assumingMemoryBound(to: UInt8.self)
            return (0 ..< w * h).map { Float(bytes[$0]) / 255 }
        }
        guard let body = plane({ ctx in
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.addPath(art.body.cgPath)
            ctx.fillPath()
        }), let lines = plane({ ctx in
            ctx.setBlendMode(.lighten)
            for layer in art.layers {
                ctx.setFillColor(gray: CGFloat(min(1, layer.opacity)), alpha: 1)
                ctx.addPath(layer.path.cgPath)
                ctx.fillPath()
            }
            for fibre in fibres {
                ctx.setFillColor(gray: CGFloat(fibre.opacity), alpha: 1)
                ctx.addPath(fibre.path.cgPath)
                ctx.fillPath()
            }
        }) else { return nil }

        // The light on it: strongest along its top (the bone's own up), a little less below.
        let top = Double(box.minY), tall = max(Double(box.height), 1)
        let bodyW = Double(art.bone.W) * 1.15, bodyH = Double(art.bone.h) * 1.25
        var lit = [Float](repeating: 0, count: w * h)
        for y in 0 ..< h {
            let local = (Double(y) - oy) / (s * ppu)
            let up = Float(clamp01(1 - (local - top) / tall))
            let k: Float = 0.5 + 0.5 * up
            for x in 0 ..< w {
                let i = y * w + x
                let across = (Double(x) - ox) / (s * ppu) / bodyW, along = local / bodyH
                let core = Float(1 - ramp((across * across + along * along).squareRoot(), 0.85, 1.6))
                let heart = 1 - Float(shape.centre) * (1 - core)
                lit[i] = min(1, k * (body[i] * Float(shape.mass) * heart + lines[i] * 0.9))
            }
        }
        let soft = blur(lit, w, h, sigma: shape.blur * ppu)
        // The edge that faces up: how much more bone there is just below a point than just above it.
        let near = blur(body, w, h, sigma: 0.7 * shape.blur * ppu)
        let d = max(1, Int((1.6 * ppu).rounded()))
        let norm = Float(erf(Double(d) / (0.7 * shape.blur * ppu * 2.0.squareRoot())))
        var out = [UInt8](repeating: 0, count: w * h * 4)
        let red = Float(0xED) / 255, green = Float(0xE3) / 255, blue = Float(0xD1) / 255
        for y in 0 ..< h {
            for x in 0 ..< w {
                let i = y * w + x
                let below = near[min(y + d, h - 1) * w + x], above = near[max(y - d, 0) * w + x]
                let rim = max(0, below - above) / max(norm, 0.05)
                let v = min(1, soft[i] + Float(shape.rim) * min(1, rim))
                out[4 * i] = UInt8((v * red * 255).rounded())
                out[4 * i + 1] = UInt8((v * green * 255).rounded())
                out[4 * i + 2] = UInt8((v * blue * 255).rounded())
                out[4 * i + 3] = UInt8((v * 255).rounded())
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: Data(out) as CFData),
              let image = CGImage(
                  width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * w, space: space,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                  decode: nil, shouldInterpolate: true, intent: .defaultIntent
              )
        else { return nil }
        return Piece(
            image: image, anchor: CGPoint(x: ox / ppu, y: oy / ppu), size: CGSize(width: Double(w) / ppu, height: Double(h) / ppu)
        )
    }

    /// A separable gaussian blur of a plane, with clear beyond its edges.
    nonisolated static func blur(_ plane: [Float], _ w: Int, _ h: Int, sigma: Double) -> [Float] {
        guard sigma > 0.25 else { return plane }
        let r = max(1, Int((3 * sigma).rounded(.up)))
        var kernel = (-r ... r).map { Float(exp(-Double($0 * $0) / (2 * sigma * sigma))) }
        let sum = kernel.reduce(0, +)
        kernel = kernel.map { $0 / sum }
        var across = [Float](repeating: 0, count: w * h)
        var out = [Float](repeating: 0, count: w * h)
        for y in 0 ..< h {
            let row = y * w
            for x in 0 ..< w {
                var acc: Float = 0
                for k in max(0, x - r) ... min(w - 1, x + r) { acc += plane[row + k] * kernel[k - x + r] }
                across[row + x] = acc
            }
        }
        for y in 0 ..< h {
            for x in 0 ..< w {
                var acc: Float = 0
                for k in max(0, y - r) ... min(h - 1, y + r) { acc += across[k * w + x] * kernel[k - y + r] }
                out[y * w + x] = acc
            }
        }
        return out
    }
}

extension GuideFarBody.Shape {
    /// An S that enters steeply at the top right, runs across behind him and drops away off the left a third of the way down.
    static let chosen = Self(
        path: [V2(430, -120), V2(410, -30), V2(355, 40), V2(270, 90), V2(190, 125), V2(110, 160), V2(50, 225), V2(10, 310), V2(-20, 400)],
        times: 2.2, gap: 1.1, blur: 3, strength: 0.30, rim: 0.4, narrow: 0.85, centre: 0.5, shy: 0.4
    )
}

/// The far body, ready to draw: each bone's image where it goes this frame, and how strong the whole is.
struct FarDraw: @unchecked Sendable {
    struct Bone: @unchecked Sendable {
        var piece: GuideFarBody.Piece
        /// Where its centre is (stage units), how it is turned, how much narrower it is for turning about its axis, and how
        /// much of the whole strength it has.
        var center: CGPoint
        var rotation: Double
        var widthScale: Double
        var alpha: Double
    }

    var bones: [Bone]
    /// How far the body has slid along its curve.
    var slide: Double
    var strength: Double
}
