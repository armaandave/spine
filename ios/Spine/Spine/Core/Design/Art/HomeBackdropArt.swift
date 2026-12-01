import CoreImage
import Foundation
import Nuke
import UIKit

/// The picture at the top of Home and the colors that carry on under it down the whole page ("Plastinate"):
///
/// - the strip: the title's backdrop cropped to the media page's 3:2, sharp, with its lower part shaded and then fading
///   to nothing, baked into one bitmap (`HomeStripProcessor`), so no view applies a mask or a gradient to it;
/// - the melt: the same picture blurred until only its colors are left (`HomeMeltProcessor`), laid down the page in
///   overlapping copies that are flipped one after another, so every join mirrors and no seam shows.
///
/// Both are baked off the main thread and cached by Nuke; no view applies a live blur.
nonisolated enum HomeBackdropArt {
    /// The media page's strip: width over height.
    static let stripAspect: CGFloat = BackdropLayout.stripCropAspectRatio
    /// The size Nuke decodes the strip at, in points (3:2, about 1,350 x 900 pixels at 3x).
    static let thumbnailSize = CGSize(width: 450, height: 300)
    /// Where the strip's own fade starts, as a share of its height: it is solid above and fades to nothing below.
    static let stripFadeStart: CGFloat = 0.4
    /// The black shade over the strip's lower part: nothing at `stripShadeStart`, `stripShadeStrength` at the bottom.
    static let stripShadeStart: CGFloat = 0.55
    static let stripShadeStrength: CGFloat = 0.4

    /// A melt copy: 900 x 700 pt at the design's 430 pt phone, one every 440 pt starting 220 pt above the page, so each
    /// copy overlaps the next by 260 pt (the share its top edge fades in over).
    static let meltSize = CGSize(width: 900, height: 700)
    static let meltStep: CGFloat = 440
    static let meltStart: CGFloat = -220
    /// How many points the copies reach past each side of the page at 430 pt (they are 900 wide there).
    static let meltOverhang: CGFloat = 235
    /// The decoded size of a melt copy, in points: heavily blurred, so a few pixels hold all of it.
    static let meltThumbnailSize = CGSize(width: 64, height: 50)
    /// The blur's Gaussian sigma as a share of the copy's width (the design's 120 pt on 900).
    static let meltSigma: Double = 120.0 / 900.0
    static let meltSaturation: Double = 0.95
    /// The melt's brightness, from the first copy down the page: 0.55 easing to 0.28 over `meltDarkenSpan` points, and
    /// 0.28 from there on (a long, paginated feed keeps alternating at that).
    static let meltBrightnessFirst: Double = 0.55
    static let meltBrightnessLast: Double = 0.28
    static let meltDarkenSpan: CGFloat = 2600

    /// The brightness of the copy whose top is `y` points down the page.
    static func meltBrightness(top y: CGFloat) -> Double {
        let t = Double(min(max(y / meltDarkenSpan, 0), 1))
        return meltBrightnessFirst + (meltBrightnessLast - meltBrightnessFirst) * t
    }

    /// How many copies cover a page `height` points tall (the first starts above the top and the last reaches past
    /// the bottom).
    static func meltCopies(pageHeight height: CGFloat) -> Int {
        guard height > 0 else { return 0 }
        return Int(((height - meltStart) / meltStep).rounded(.up)) + 1
    }

    /// The top of copy `index`, in page points.
    static func meltTop(_ index: Int) -> CGFloat {
        meltStart + CGFloat(index) * meltStep
    }

    /// The first copy is solid (it starts above the page); every later one fades in over the copy before it, and every
    /// other copy is flipped.
    static func meltVariant(_ index: Int) -> HomeMeltProcessor.Variant {
        index == 0 ? .solid : (index.isMultiple(of: 2) ? .fadedIn : .fadedInFlipped)
    }

    /// The request the strip loads and the prefetcher warms, so both share one cache entry.
    static func request(url: URL?) -> ImageRequest? {
        SpineImagePipeline.request(url: url, thumbnailSize: thumbnailSize, processors: [HomeStripProcessor()])
    }

    static func meltRequest(url: URL?, variant: HomeMeltProcessor.Variant) -> ImageRequest? {
        SpineImagePipeline.request(
            url: url, thumbnailSize: meltThumbnailSize, processors: [HomeMeltProcessor(variant: variant)]
        )
    }

    /// Every request the page makes for one picture.
    static func requests(url: URL?) -> [ImageRequest] {
        ([request(url: url)] + HomeMeltProcessor.Variant.allCases.map { meltRequest(url: url, variant: $0) })
            .compactMap { $0 }
    }
}

/// The part of `width` x `height` with the shape `aspect` (width over height), centered, in whole pixels.
nonisolated func homeCenteredCrop(width: CGFloat, height: CGFloat, aspect: CGFloat) -> CGRect {
    var cropWidth = width
    var cropHeight = width / aspect
    if cropHeight > height {
        cropHeight = height
        cropWidth = height * aspect
    }
    cropWidth = max(1, cropWidth.rounded())
    cropHeight = max(1, cropHeight.rounded())
    return CGRect(
        x: ((width - cropWidth) / 2).rounded(),
        y: ((height - cropHeight) / 2).rounded(),
        width: cropWidth,
        height: cropHeight
    )
}

/// Draws `image` into an RGBA bitmap, lets `edit` change its premultiplied pixels row by row (row 0 is the top), and
/// returns it.
nonisolated func homeEditedBitmap(
    _ image: CGImage, edit: (_ row: Int, _ rows: Int, _ pixels: UnsafeMutableBufferPointer<UInt8>) -> Void
) -> CGImage? {
    let width = image.width
    let height = image.height
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
              data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ),
          let data = context.data
    else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    for row in 0 ..< height {
        edit(row, height, UnsafeMutableBufferPointer(start: bytes + row * width * 4, count: width * 4))
    }
    return context.makeImage()
}

/// Crops the image to the media page's 3:2 strip around its center, shades its lower part (nothing at 55 %, 40 % black
/// at the bottom) and fades it out from 40 % of its height to nothing at the bottom. One premultiplied bitmap, so the
/// strip melts into the page behind it with no mask and no edge.
nonisolated struct HomeStripProcessor: ImageProcessing, Hashable {
    var identifier: String {
        "com.armaan.spine.homestrip?v=1&aspect=\(HomeBackdropArt.stripAspect)&fade=\(HomeBackdropArt.stripFadeStart)"
            + "&shade=\(HomeBackdropArt.stripShadeStart)-\(HomeBackdropArt.stripShadeStrength)"
    }

    /// The strip's pixel at `t` (0 at the top, 1 at the bottom): how much of the picture stays (its alpha) and how
    /// much of its light the shade leaves.
    static func alpha(at t: Double) -> Double {
        let start = Double(HomeBackdropArt.stripFadeStart)
        return t <= start ? 1 : max(0, 1 - (t - start) / (1 - start))
    }

    static func light(at t: Double) -> Double {
        let start = Double(HomeBackdropArt.stripShadeStart)
        guard t > start else { return 1 }
        return 1 - Double(HomeBackdropArt.stripShadeStrength) * (t - start) / (1 - start)
    }

    /// `strip` with its picture, from row `pictureTop` down, shaded and faded out at its foot; the rows above it (what
    /// `HomeBackdropBand` grows above the picture) stay as they are.
    static func faded(_ strip: CGImage, pictureTop: Int = 0) -> CGImage? {
        homeEditedBitmap(strip) { row, rows, pixels in
            guard row >= pictureTop else { return }
            let t = (Double(row - pictureTop) + 0.5) / Double(rows - pictureTop)
            let alpha = Self.alpha(at: t)
            let scale = alpha * Self.light(at: t)
            for index in stride(from: 0, to: pixels.count, by: 4) {
                for channel in 0 ..< 3 { pixels[index + channel] = UInt8(Double(pixels[index + channel]) * scale) }
                pixels[index + 3] = UInt8(255 * alpha)
            }
        }
    }

    func process(_ image: PlatformImage) -> PlatformImage? {
        guard let source = image.cgImage else { return nil }
        let crop = homeCenteredCrop(
            width: CGFloat(source.width), height: CGFloat(source.height), aspect: HomeBackdropArt.stripAspect
        )
        guard let cropped = source.cropping(to: crop), let output = Self.faded(cropped) else { return nil }
        return PlatformImage(cgImage: output, scale: image.scale, orientation: image.imageOrientation)
    }
}

/// One copy of the melt: the picture cropped to 900 x 700's shape, blurred until only its colors are left, a little
/// less colorful. A later copy fades in over its top 260 pt (`fadedIn`), so laid over the copy before it that is a
/// cross-fade and not an edge; every other copy is flipped (`fadedInFlipped`) so the copies mirror where they join.
nonisolated struct HomeMeltProcessor: ImageProcessing, Hashable {
    enum Variant: String, CaseIterable, Hashable {
        case solid
        case fadedIn
        case fadedInFlipped
    }

    let variant: Variant

    var identifier: String {
        "com.armaan.spine.homemelt?v=1&sigma=\(HomeBackdropArt.meltSigma)&sat=\(HomeBackdropArt.meltSaturation)"
            + "&variant=\(variant.rawValue)"
    }

    /// How much of the copy shows at `t` (0 at its top, 1 at its bottom): all of it, or for a copy that fades in, a
    /// smooth rise over the overlap.
    static func alpha(variant: Variant, at t: Double) -> Double {
        guard variant != .solid else { return 1 }
        let span = Double((HomeBackdropArt.meltSize.height - HomeBackdropArt.meltStep) / HomeBackdropArt.meltSize.height)
        let x = min(max(t / span, 0), 1)
        return x * x * (3 - 2 * x)
    }

    func process(_ image: PlatformImage) -> PlatformImage? {
        guard let source = image.cgImage else { return nil }
        let aspect = HomeBackdropArt.meltSize.width / HomeBackdropArt.meltSize.height
        let crop = homeCenteredCrop(width: CGFloat(source.width), height: CGFloat(source.height), aspect: aspect)
        let extent = CGRect(x: 0, y: 0, width: crop.width, height: crop.height)
        // Core Image's y runs up, so a flip about the middle needs no translation of its own.
        var input = CIImage(cgImage: source)
            .cropped(to: CGRect(x: crop.minX, y: CGFloat(source.height) - crop.maxY, width: crop.width, height: crop.height))
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -(CGFloat(source.height) - crop.maxY)))
        if variant == .fadedInFlipped {
            input = input.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: crop.height))
        }
        let blurred = input
            .clampedToExtent()
            .applyingGaussianBlur(sigma: max(HomeBackdropArt.meltSigma * Double(crop.width), 0.01))
            .cropped(to: extent)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: HomeBackdropArt.meltSaturation])
        guard let flat = BlurredArt.context.createCGImage(
            blurred, from: extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        ), let output = homeEditedBitmap(flat, edit: { [variant] row, rows, pixels in
            guard variant != .solid else { return }
            let alpha = Self.alpha(variant: variant, at: (Double(row) + 0.5) / Double(rows))
            for index in stride(from: 0, to: pixels.count, by: 4) {
                for channel in 0 ..< 3 { pixels[index + channel] = UInt8(Double(pixels[index + channel]) * alpha) }
                pixels[index + 3] = UInt8(255 * alpha)
            }
        })
        else { return nil }
        return PlatformImage(cgImage: output, scale: image.scale, orientation: image.imageOrientation)
    }
}
