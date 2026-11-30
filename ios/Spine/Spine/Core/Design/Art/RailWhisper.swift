import CoreImage
import Foundation
import Nuke
import UIKit

/// A post's poster, blurred to a whisper of its colours, inside its glass rail on Home: the "art whisper" of the round 6
/// board. It is baked once off the main thread and cached by Nuke, so no row applies a live blur, and it fades out toward
/// the right in the bake itself, so no row needs a mask: fully there at the rail's left edge, 0.6 at 38 % of a 370 pt
/// rail, nothing by 78 %. A colourless poster shows at half strength, so grey art doesn't read as a smudge.
nonisolated enum RailWhisper {
    /// The thumbnail Nuke decodes, a poster's shape, in points.
    static let thumbnailSize = CGSize(width: 40, height: 60)
    /// Where the bake is drawn in the rail (from the rail's top-left corner) and how big: past the rail's top and left
    /// edges (the rail clips it), its right edge 290 pt in, where it has faded to nothing.
    static let frame = CGRect(x: -30, y: -50, width: 320, height: 260)
    /// How strongly it shows over a coloured poster, and over a colourless one.
    static let opacity: Double = 0.3
    static let greyOpacity: Double = 0.14
    /// A poster whose accent's saturation (HSV) is under this is colourless.
    static let greySaturation: Double = 0.18
    static let saturation: Double = 1.5
    /// The blur's sigma as a share of the bake's width: the design's 20 pt blur over a 320 pt wide image.
    static let blurShare: Double = 20.0 / 320.0

    /// Along the bake's width (0 its left edge, 1 its right), its fade: 1 until the rail's edge (30 of 320 pt), 0.6 at
    /// 38 % of a 370 pt rail (170.6 pt in), 0 at its right edge.
    static let railEdge: Double = 30.0 / 320.0
    static let knee: Double = (30.0 + 0.38 * 370.0) / 320.0
    static let kneeAlpha: Double = 0.6

    static func alpha(at u: Double) -> Double {
        if u <= railEdge { return 1 }
        if u >= 1 { return 0 }
        if u <= knee { return 1 - (1 - kneeAlpha) * (u - railEdge) / (knee - railEdge) }
        return kneeAlpha * (1 - (u - knee) / (1 - knee))
    }

    /// How strongly a poster with this accent shows; no accent counts as colourless.
    static func opacity(accentHex: String?) -> Double {
        guard let rgb = ArtHex.rgb(accentHex) else { return greyOpacity }
        let high = max(rgb.red, rgb.green, rgb.blue)
        let low = min(rgb.red, rgb.green, rgb.blue)
        let saturation = high > 0 ? (high - low) / high : 0
        return saturation < greySaturation ? greyOpacity : opacity
    }

    /// The request the rail and the prefetcher share.
    static func request(url: URL?) -> ImageRequest? {
        SpineImagePipeline.request(url: url, thumbnailSize: thumbnailSize, processors: [RailWhisperProcessor()])
    }
}

/// The poster's middle band at the bake's shape (as aspect-fill shows it), blurred and saturated in one Core Image pass,
/// then faded toward the right in its own pixels.
nonisolated struct RailWhisperProcessor: ImageProcessing, Hashable {
    var identifier: String {
        "com.armaan.spine.railwhisper?blur=\(RailWhisper.blurShare)&sat=\(RailWhisper.saturation)"
            + "&frame=\(RailWhisper.frame.width)x\(RailWhisper.frame.height)&knee=\(RailWhisper.knee)"
    }

    func process(_ image: PlatformImage) -> PlatformImage? {
        guard let source = image.cgImage else { return nil }
        let width = source.width
        let shapeHeight = Int((Double(width) * RailWhisper.frame.height / RailWhisper.frame.width).rounded())
        let height = max(1, min(shapeHeight, source.height))
        // Core Image's origin is the bottom left; the middle band is the same distance from either edge.
        let bottom = CGFloat((source.height - height) / 2)
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let baked = CIImage(cgImage: source)
            .transformed(by: CGAffineTransform(translationX: 0, y: -bottom))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: max(RailWhisper.blurShare * Double(width), 0.01))
            .cropped(to: extent)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: RailWhisper.saturation])
            .cropped(to: extent)
        guard let blurred = BlurredArt.context.createCGImage(
            baked, from: extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        ), let faded = Self.fadedRight(blurred) else { return nil }
        return PlatformImage(cgImage: faded, scale: image.scale, orientation: image.imageOrientation)
    }

    /// The image with every column scaled by `RailWhisper.alpha` (premultiplied, so all four channels scale).
    static func fadedRight(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.bindMemory(to: UInt8.self, capacity: width * height * 4) else { return nil }
        for x in 0 ..< width {
            let alpha = RailWhisper.alpha(at: (Double(x) + 0.5) / Double(width))
            for y in 0 ..< height {
                let index = (y * width + x) * 4
                for channel in 0 ..< 4 {
                    pixels[index + channel] = UInt8((Double(pixels[index + channel]) * alpha).rounded())
                }
            }
        }
        return context.makeImage()
    }
}
