import CoreGraphics
import CoreImage
import CoreML
import Nuke
import NukeUI
import PictureStrip
import SwiftUI
import UIKit
import Vision

/// A picture at the top of a page that starts under the status bar instead of behind it, with the strip behind the
/// status bar grown from the picture's own top (the PictureStrip package): the media page's and a list's backdrop, a
/// profile's backdrop and an episode's still. Home's picture does the same in its own bake (`HomeBackdropBand`).
/// A busy top gets a frosted strip instead (`frostedStrip`): its own top mirrored upward and blurred.
nonisolated enum TopStrip {
    /// The strip's height as a share of the picture's width: taller than any iPhone's status bar plus the 6 pt these
    /// pictures reach above the screen (65 of 430 pt on a 14 Pro Max, 68 of 402 on a 17 Pro).
    static let share: CGFloat = 0.18

    /// The picture as a page shows it under the strip, `size` in points (decoded at that size), with the strip grown
    /// above it. Goes through `SpineImagePipeline.strips`, so it is made once and kept on disk.
    static func request(url: URL?, size: CGSize) -> ImageRequest? {
        guard size.width > 0, size.height > 0 else { return nil }
        return SpineImagePipeline.request(
            url: url,
            thumbnailSize: size,
            processors: [TopStripProcessor(aspect: size.width / size.height)]
        )
    }

    /// What a strip processor returns when there is no strip (a busy top): one pixel, cached like a strip, so the
    /// check isn't run again and the page knows at once to show the picture as it always has.
    static func noStrip(scale: CGFloat) -> PlatformImage? {
        guard let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let pixel = context.makeImage() else { return nil }
        return PlatformImage(cgImage: pixel, scale: scale, orientation: .up)
    }

    static func isNoStrip(_ image: PlatformImage) -> Bool {
        (image.cgImage?.width ?? 0) <= 1
    }

    private static let frostContext = CIContext(options: [.cacheIntermediates: false])

    /// The strip for a top too busy to grow one from: the picture's top `band` rows mirrored above it and blurred, so
    /// the colors carry on from its edge. The blur stays inside the strip (behind the status bar and the island) and
    /// sharpens over the strip's last sixth into the picture's own top row; the picture itself is never blurred.
    /// Opaque, the picture's width, `band` rows taller than it.
    static func frostedStrip(_ picture: CGImage, band: Int) -> CGImage? {
        let width = CGFloat(picture.width), height = CGFloat(picture.height), band = CGFloat(min(band, picture.height))
        let picture = CIImage(cgImage: picture)
        // Core Image counts rows from the bottom: the top rows are the ones under `height`, mirrored to sit above it.
        let mirrored = picture
            .cropped(to: CGRect(x: 0, y: height - band, width: width, height: band))
            .transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 2 * height))
        let extent = CGRect(x: 0, y: 0, width: width, height: height + band)
        let sharp = mirrored.composited(over: picture)
        let frosted = sharp.clampedToExtent().applyingGaussianBlur(sigma: band * 0.16).cropped(to: extent)
        let melt = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: height),
            "inputColor0": CIColor.white,
            "inputPoint1": CIVector(x: 0, y: height + band / 6),
            "inputColor1": CIColor.black,
        ])?.outputImage
        let output = sharp.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: frosted,
            kCIInputMaskImageKey: melt ?? CIImage(color: .white),
        ]).cropped(to: extent)
        return frostContext.createCGImage(
            output, from: extent, format: .RGBA8,
            colorSpace: picture.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)
        )
    }

    /// The faces in `picture` as areas the strip takes no patches from (`avoidArea`): a piece of a face copied into the
    /// strip reads as a pasted face. Nil when Vision couldn't look, so no strip is made (and kept) without the check.
    static func faceAreas(in picture: CGImage) -> [CGRect]? {
        let request = VNDetectFaceRectanglesRequest()
        #if targetEnvironment(simulator)
        // The simulator can't make Vision's usual inference context ("Could not create inference context") and would
        // find no faces at all; the CPU works there.
        if let cpu = MLComputeDevice.allComputeDevices.first(where: { if case .cpu = $0 { true } else { false } }) {
            request.setComputeDevice(cpu, for: .main)
        }
        #endif
        guard (try? VNImageRequestHandler(cgImage: picture, options: [:]).perform([request])) != nil else { return nil }
        let size = CGSize(width: picture.width, height: picture.height)
        return (request.results ?? []).map { avoidArea(forFace: $0.boundingBox, in: size) }
    }

    /// A face Vision found (`box`: a share of the picture, origin at the bottom left), widened by a quarter on both sides
    /// and raised by half its height for the hair above it, in the picture's pixels with the origin at the top left.
    static func avoidArea(forFace box: CGRect, in size: CGSize) -> CGRect {
        CGRect(
            x: (box.minX - box.width * 0.25) * size.width,
            y: (1 - box.maxY - box.height * 0.5) * size.height,
            width: box.width * 1.5 * size.width,
            height: box.height * 1.5 * size.height
        )
    }
}

/// Crops the image to the page's shape (`aspect`, width over height) and grows `TopStrip.share` of its width above it:
/// the strip, then the picture, in one opaque bitmap. A busy top gets a frosted strip (`TopStrip.frostedStrip`).
nonisolated struct TopStripProcessor: ImageProcessing, Hashable {
    /// Rounded, so the same page on the same phone always makes the same cache key.
    let aspect: CGFloat

    init(aspect: CGFloat) {
        self.aspect = (aspect * 1000).rounded() / 1000
    }

    var identifier: String {
        "com.armaan.spine.topstrip?aspect=\(aspect)&share=\(TopStrip.share)&quilt=\(PictureStrip.version)&frost=2"
    }

    /// The part of a `width` x `height` image with `aspect`'s shape: centered across, and from the very top down, so the
    /// strip grows from the picture's own top edge. Cutting into the top instead puts heads and hats right where the
    /// strip starts; the bottom fades out under the page anyway.
    static func cropRect(width: CGFloat, height: CGFloat, aspect: CGFloat) -> CGRect {
        var cropWidth = width
        var cropHeight = width / aspect
        if cropHeight > height {
            cropHeight = height
            cropWidth = height * aspect
        }
        cropWidth = max(1, cropWidth.rounded())
        cropHeight = max(1, cropHeight.rounded())
        return CGRect(x: ((width - cropWidth) / 2).rounded(), y: 0, width: cropWidth, height: cropHeight)
    }

    func process(_ image: PlatformImage) -> PlatformImage? {
        guard let source = image.cgImage, aspect > 0 else { return nil }
        let crop = Self.cropRect(width: CGFloat(source.width), height: CGFloat(source.height), aspect: aspect)
        guard let picture = source.cropping(to: crop) else { return nil }
        let band = max(1, Int((CGFloat(picture.width) * TopStrip.share).rounded()))
        // Vision couldn't look for faces: no picture this time (a failure isn't kept), so the page shows it the way it
        // always has and tries again on the next visit.
        guard let faces = TopStrip.faceAreas(in: picture) else { return nil }
        guard let grown = PictureStrip.grow(picture, band: band, sharpRows: picture.height, avoiding: faces)
            ?? TopStrip.frostedStrip(picture, band: band) else {
            return TopStrip.noStrip(scale: image.scale)
        }
        return PlatformImage(cgImage: grown, scale: image.scale, orientation: image.imageOrientation)
    }
}

/// What a page's top picture has: still loading, a strip grown above it, or no strip (a busy top, or the strip
/// couldn't be made), in which case the page shows the picture the way it always has.
enum TopStripResult {
    case loading
    case strip(Image)
    case none
}

/// Loads a picture with its strip (through `SpineImagePipeline.strips`) and hands the page what it got.
struct TopStripLoader<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let request: ImageRequest?
    @ViewBuilder let content: (TopStripResult) -> Content

    var body: some View {
        LazyImage(
            request: request,
            transaction: Transaction(animation: SpineMotion.animation(reduceMotion: reduceMotion))
        ) { state in
            content(Self.result(image: state.image, container: state.imageContainer, failed: state.error != nil))
        }
        .pipeline(SpineImagePipeline.strips)
        // A new picture gets a fresh view, so the old and new pictures crossfade (as `SpineAsyncImage` does).
        .id(request?.url)
        .transition(.opacity)
        .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: request?.url)
    }

    static func result(image: Image?, container: ImageContainer?, failed: Bool) -> TopStripResult {
        if let container {
            if TopStrip.isNoStrip(container.image) { return .none }
            if let image { return .strip(image) }
        }
        return failed ? .none : .loading
    }
}

/// A picture with its strip in a frame of `size`: the picture from `pictureTop` to the frame's bottom, the strip above
/// it. The page passes the size it measured, so nothing here reads geometry.
struct TopStripImage: View {
    let image: Image
    let pictureTop: CGFloat
    let size: CGSize

    var body: some View {
        let band = size.width * TopStrip.share
        image
            .resizable()
            .frame(width: size.width, height: max(0, size.height - pictureTop) + band)
            .offset(y: pictureTop - band)
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipped()
    }
}
