import CoreImage
import Nuke
import SwiftUI
import UIKit

/// The glass a poster's name is in (`NamedPoster`), made from the poster itself: its bottom edge carried on below it and
/// blurred until only its colors are left, in the poster's shadow at the top, with light gathered along the inside of
/// its lower edge. It's one small bitmap, as the system's own glass creases in corners this small and square, and a rail
/// of it holds the page up as it opens.
nonisolated struct PosterGlass: Hashable {
    /// The poster it hangs from and its own height, in points.
    let poster: CGSize
    let height: CGFloat

    static let cornerRadius = PosterSlot.carousel.cornerRadius
    private static let scale: CGFloat = 3
    /// The blur's, in points.
    private static let sigma = 10.0

    /// The glass, and whether it's pale, so that the words on it are dark.
    func bake(_ source: CGImage) -> (image: UIImage, isPale: Bool)? {
        guard var strip = strip(of: source) else { return nil }
        let isPale = strip.tone()
        return draw(strip, isPale: isPale).map { ($0, isPale) }
    }

    // MARK: Its colors

    /// The poster's reflection just under it, a pixel to the point.
    private func strip(of source: CGImage) -> Strip? {
        // The poster as it's shown: filled and centered.
        let size = CGSize(width: source.width, height: source.height)
        let fill = min(size.width / poster.width, size.height / poster.height)
        let shown = CGSize(width: poster.width * fill, height: poster.height * fill)
        guard let cropped = source.cropping(to: CGRect(
            origin: CGPoint(x: (size.width - shown.width) / 2, y: (size.height - shown.height) / 2), size: shown
        )), let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        // Core Image's y runs up: the poster stands on 0 and its reflection hangs below.
        let picture = CIImage(cgImage: cropped).transformed(by: CGAffineTransform(
            scaleX: poster.width / CGFloat(cropped.width), y: poster.height / CGFloat(cropped.height)
        ))
        let blurred = picture
            .composited(over: picture.transformed(by: CGAffineTransform(scaleX: 1, y: -1)))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Self.sigma)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.15])
        var strip = Strip(
            width: Int(poster.width), height: Int(height), pixels: Array(repeating: 255, count: Int(poster.width * height) * 4)
        )
        BlurredArt.context.render(
            blurred, toBitmap: &strip.pixels, rowBytes: strip.width * 4,
            bounds: CGRect(x: 0, y: -height, width: poster.width, height: height), format: .RGBA8, colorSpace: space
        )
        return strip
    }

    private struct Strip {
        let width: Int
        let height: Int
        var pixels: [UInt8]

        var image: CGImage? {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let data = CGDataProvider(data: Data(pixels) as CFData)
            else { return nil }
            return CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data, decode: nil,
                shouldInterpolate: true, intent: .defaultIntent
            )
        }

        /// Brings it to a brightness words can be read on: dark glass for white ones, or pale glass for dark ones.
        mutating func tone() -> Bool {
            var total = 0.0
            for index in stride(from: 0, to: pixels.count, by: 4) {
                total += 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1]) + 0.0722 * Double(pixels[index + 2])
            }
            let light = total / Double(width * height) / 255
            let isPale = light >= 0.5
            let aim = isPale ? min(max(light, 0.72), 0.84) : min(max(light, 0.25), 0.36)
            // Brighter is more of its own color as far as that goes, as a black edge has none, and then white. Pale colors
            // are as bright as they get, so theirs is all white.
            let gain = aim < light ? aim / light : isPale ? 1 : min(1.8, 1 + (aim / max(light, 0.01) - 1) * 0.6)
            let haze = isPale ? 0 : 0.1
            let white = 1 - (1 - max(0, (aim - light * gain) / (1 - light * gain))) * (1 - haze)
            let toned = (0 ... 255).map { UInt8(min(255, Double($0) * gain * (1 - white) + 255 * white)) }
            for index in stride(from: 0, to: pixels.count, by: 4) {
                for channel in index ..< index + 3 { pixels[channel] = toned[Int(pixels[channel])] }
            }
            return isPale
        }
    }

    // MARK: Its light

    private func draw(_ strip: Strip, isPale: Bool) -> UIImage? {
        guard let colors = strip.image else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: poster.width, height: height)
        // The card's own outline, whose top is far above.
        let outline = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
            .path(in: CGRect(x: 0, y: -100, width: bounds.width, height: height + 100)).cgPath
        let format = UIGraphicsImageRendererFormat()
        format.scale = Self.scale
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { renderer in
            let context = renderer.cgContext
            context.interpolationQuality = .high
            UIImage(cgImage: colors).draw(in: bounds)

            /// From the top down.
            func fade(_ color: UIColor, _ stops: [(at: CGFloat, strength: CGFloat)]) {
                context.drawLinearGradient(
                    gradient(color, stops), start: .zero, end: CGPoint(x: 0, y: height), options: []
                )
            }

            // The poster's shadow, then the light that swells up from the bottom.
            let depth = isPale ? 0.6 : 1
            fade(.black, [(0, 0.32 * depth), (0.16, 0.11 * depth), (0.46, 0)])
            context.saveGState()
            context.translateBy(x: bounds.midX, y: height * 0.88)
            context.scaleBy(x: bounds.width, y: height)
            context.drawRadialGradient(
                gradient(.white, [(0, 0.36 * depth), (1, 0)]),
                startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 0.62, options: []
            )
            context.restoreGState()

            // How thick it is: a soft light along the inside of its edge and a fine one on the edge itself, stronger the
            // lower they are.
            context.setBlendMode(.plusLighter)
            func light(width: CGFloat, _ stops: [(at: CGFloat, strength: CGFloat)]) {
                context.saveGState()
                context.addPath(outline)
                context.setLineWidth(width)
                context.replacePathWithStrokedPath()
                context.clip()
                fade(.white, stops)
                context.restoreGState()
            }
            let steps = 10
            for step in 1 ... steps {
                // Weaker the wider, so together they fade out smoothly.
                let share = CGFloat(2 * (steps - step) + 1) / CGFloat(steps * steps)
                light(width: 16 * CGFloat(step) / CGFloat(steps), [(0.1, 0), (1, 0.28 * share)])
            }
            light(width: 1.4, [(0, 0.05), (1, 0.36)])
        }
    }

    private func gradient(_ color: UIColor, _ stops: [(at: CGFloat, strength: CGFloat)]) -> CGGradient {
        CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: stops.map { color.withAlphaComponent($0.strength).cgColor } as CFArray,
            locations: stops.map(\.at)
        )!
    }
}

/// A poster's glass as Nuke makes it: off the main thread, once, and kept with the pictures.
nonisolated struct PosterGlassProcessor: ImageProcessing, Hashable {
    let glass: PosterGlass

    static let isPale = ImageContainer.UserInfoKey("com.armaan.spine.posterglass.pale")

    var identifier: String {
        "com.armaan.spine.posterglass?v=1&poster=\(glass.poster.width)x\(glass.poster.height)&height=\(glass.height)"
    }

    func process(_ image: PlatformImage) -> PlatformImage? {
        image.cgImage.flatMap(glass.bake)?.image
    }

    func process(_ container: ImageContainer, context: ImageProcessingContext) throws -> ImageContainer {
        guard let baked = container.image.cgImage.flatMap(glass.bake) else { throw ImageProcessingError.unknown }
        return ImageContainer(image: baked.image, userInfo: [Self.isPale: baked.isPale])
    }
}
