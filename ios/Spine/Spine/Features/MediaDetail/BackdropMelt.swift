import CoreImage
import Nuke
import NukeUI
import SwiftUI
import UIKit

/// What carries a backdrop on past its own bottom edge: the picture with its reflection under it, blurred until only
/// their colors are left, fading into the title's color (`AlbumBackdropColor.foot`). It lies under the sharp picture,
/// which fades out over it, so from the picture down the page nothing starts or stops.
struct BackdropMelt: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let url: URL?
    /// The sharp picture's; the melt is as wide as it's given.
    let pictureHeight: CGFloat

    var body: some View {
        GeometryReader { proxy in
            LazyImage(
                request: BackdropMeltProcessor.request(
                    url: url,
                    picture: CGSize(width: proxy.size.width, height: pictureHeight)
                ),
                transaction: Transaction(animation: SpineMotion.animation(reduceMotion: reduceMotion))
            ) { state in
                if let image = state.image {
                    image
                        .resizable()
                        .interpolation(.high)
                        .transition(.opacity)
                }
            }
            // The sharp picture's own pipeline, so the file is downloaded once.
            .pipeline(SpineImagePipeline.strips)
        }
        .frame(height: pictureHeight * (2 - BackdropMeltProcessor.start))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The melt in one small bitmap, from `start` down the picture to the end of its reflection. Baked off the main thread
/// and cached by Nuke, like Home's (`HomeMeltProcessor`), so the page applies no live blur.
nonisolated struct BackdropMeltProcessor: ImageProcessing, Hashable {
    /// How far down the picture the melt starts, as a share of its height: where `BackdropArtwork` starts to fade.
    static let start: CGFloat = 0.5
    /// The blur's Gaussian sigma as a share of the picture's width: 44 pt on a 14 Pro Max.
    static let sigma: CGFloat = 0.102
    static let strength = 0.8

    /// The shape the page crops the picture to, rounded so the same page always makes the same cache key.
    let aspect: CGFloat

    init(aspect: CGFloat) {
        self.aspect = (aspect * 1000).rounded() / 1000
    }

    static func request(url: URL?, picture: CGSize) -> ImageRequest? {
        guard picture.width > 0, picture.height > 0 else { return nil }
        return SpineImagePipeline.request(
            url: url,
            // Heavily blurred, so a few pixels hold all of it.
            thumbnailSize: CGSize(width: 64, height: 43),
            processors: [BackdropMeltProcessor(aspect: picture.width / picture.height)]
        )
    }

    var identifier: String {
        "com.armaan.spine.backdropmelt?v=1&aspect=\(aspect)&start=\(Self.start)&sigma=\(Self.sigma)&strength=\(Self.strength)"
    }

    /// How much of the melt shows at `t` (0 at its top, 1 at its bottom). It starts and ends level, so neither end shows.
    static func alpha(at t: Double) -> Double {
        strength * (1 - t * t * t * (t * (t * 6 - 15) + 10))
    }

    func process(_ image: PlatformImage) -> PlatformImage? {
        guard let source = image.cgImage, aspect > 0 else { return nil }
        let crop = TopStripProcessor.cropRect(width: CGFloat(source.width), height: CGFloat(source.height), aspect: aspect)
        guard let cropped = source.cropping(to: crop) else { return nil }
        // Core Image's y runs up: the picture stands on 0 and its reflection hangs below.
        let picture = CIImage(cgImage: cropped)
        let reflection = picture.transformed(by: CGAffineTransform(scaleX: 1, y: -1))
        let shown = (crop.height * (1 - Self.start)).rounded()
        let extent = CGRect(x: 0, y: -crop.height, width: crop.width, height: crop.height + shown)
        let blurred = picture
            .composited(over: reflection)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Self.sigma * crop.width)
            .cropped(to: extent)
        guard let flat = BlurredArt.context.createCGImage(
            blurred, from: extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        ), let output = homeEditedBitmap(flat, edit: { row, rows, pixels in
            let alpha = Self.alpha(at: (Double(row) + 0.5) / Double(rows))
            for index in stride(from: 0, to: pixels.count, by: 4) {
                for channel in 0 ..< 3 { pixels[index + channel] = UInt8(Double(pixels[index + channel]) * alpha) }
                pixels[index + 3] = UInt8(255 * alpha)
            }
        })
        else { return nil }
        return PlatformImage(cgImage: output, scale: image.scale, orientation: image.imageOrientation)
    }
}
