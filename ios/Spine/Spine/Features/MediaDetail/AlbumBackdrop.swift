import Nuke
import SwiftUI
import UIKit

/// The color behind a title's page, taken from its picture the way Apple Music's album pages do it, but darker and
/// calmer than Apple's so the picture stays the brightest thing on the page.
/// `nonisolated` (the app module defaults to `@MainActor`) so the pixel work runs off the main thread.
nonisolated enum AlbumBackdropColor {
    nonisolated struct HSB: Equatable, Sendable {
        var hue: Double
        var saturation: Double
        var brightness: Double
    }

    private nonisolated struct Bucket {
        var red = 0.0
        var green = 0.0
        var blue = 0.0
        var weight = 0.0
    }

    /// The picture at the top of a title's page, and which of its colors the page takes.
    nonisolated struct Source: Equatable {
        let url: URL
        /// The shape the page crops the picture to when it carries on in what the picture ends in, or nil for the main
        /// color of all of it, an album's cover.
        var footAspect: CGFloat?
        /// Backdrops and stills load through `SpineImagePipeline.strips`; their bytes are fetched once.
        var usesStrips = false
    }

    private static let sampleSide = 32
    /// How much of the picture's height counts as its end.
    private static let footShare: CGFloat = 0.3

    /// The hero loads the same picture through the same pipeline, so its bytes are fetched once, and the
    /// thumbnail decodes straight to a few dozen pixels. `@concurrent` keeps it off the opening page's main thread.
    @concurrent
    static func load(_ source: Source) async -> Color? {
        var request = ImageRequest(url: source.url)
        request.thumbnail = ImageRequest.ThumbnailOptions(maxPixelSize: 64)
        let pipeline = source.usesStrips ? await SpineImagePipeline.strips : ImagePipeline.shared
        guard let image = try? await pipeline.image(for: request), let cgImage = image.cgImage else { return nil }
        let color = if let aspect = source.footAspect {
            foot(of: cgImage, aspect: aspect).map(tint(forFoot:))
        } else {
            dominant(in: cgImage).map(tint(for:))
        }
        return color.map { Color(hue: $0.hue, saturation: $0.saturation, brightness: $0.brightness) }
    }

    /// What the picture ends in on a page that crops it to `aspect` from its top: the average of the last rows that show,
    /// vivid pixels counting extra.
    static func foot(of image: CGImage, aspect: CGFloat) -> HSB? {
        let shown = TopStripProcessor.cropRect(width: CGFloat(image.width), height: CGFloat(image.height), aspect: aspect)
        let height = max(1, (shown.height * footShare).rounded())
        let rows = CGRect(x: shown.minX, y: shown.maxY - height, width: shown.width, height: height)
        guard let end = image.cropping(to: rows), let pixels = samples(of: end) else { return nil }
        var sum = Bucket()
        for offset in stride(from: 0, to: pixels.count, by: 4) where pixels[offset + 3] == 255 {
            let red = Double(pixels[offset]) / 255
            let green = Double(pixels[offset + 1]) / 255
            let blue = Double(pixels[offset + 2]) / 255
            let weight = 0.35 + max(red, green, blue) - min(red, green, blue)
            sum.red += red * weight
            sum.green += green * weight
            sum.blue += blue * weight
            sum.weight += weight
        }
        guard sum.weight > 0 else { return nil }
        return HSB(red: sum.red / sum.weight, green: sum.green / sum.weight, blue: sum.blue / sum.weight)
    }

    /// The cover's main color: the most common hue family among its vivid pixels, or the average of its grays
    /// when those outweigh every hue.
    static func dominant(in image: CGImage) -> HSB? {
        guard let pixels = samples(of: image) else { return nil }

        // Twelve 30° hue buckets centred on red, orange, yellow and so on (so reds either side of 0° land
        // together), plus one bucket for grays, blacks and whites.
        var buckets = [Bucket](repeating: Bucket(), count: 13)
        for offset in stride(from: 0, to: pixels.count, by: 4) where pixels[offset + 3] == 255 {
            let red = Double(pixels[offset]) / 255
            let green = Double(pixels[offset + 1]) / 255
            let blue = Double(pixels[offset + 2]) / 255
            let hsb = HSB(red: red, green: green, blue: blue)
            let isVivid = hsb.saturation >= 0.2 && hsb.brightness >= 0.2
            let index = isVivid ? Int((hsb.hue * 12).rounded()) % 12 : 12
            // Vivid pixels count a little extra, so a cover's color beats a similar area of black or white.
            let weight = isVivid ? 0.5 + hsb.saturation * hsb.brightness : 0.5
            buckets[index].red += red * weight
            buckets[index].green += green * weight
            buckets[index].blue += blue * weight
            buckets[index].weight += weight
        }
        // A cover whose blues run from azure to indigo is a blue cover, so each hue also counts half of its two
        // neighbours when picking the winner; the color itself comes from the winning hue's pixels alone.
        func score(_ index: Int) -> Double {
            guard index < 12 else { return buckets[index].weight }
            return buckets[index].weight + (buckets[(index + 11) % 12].weight + buckets[(index + 1) % 12].weight) / 2
        }
        guard let index = buckets.indices.max(by: { score($0) < score($1) }), buckets[index].weight > 0 else {
            return nil
        }
        let winner = buckets[index]
        return HSB(
            red: winner.red / winner.weight,
            green: winner.green / winner.weight,
            blue: winner.blue / winner.weight
        )
    }

    /// The image squeezed to a few hundred sRGB pixels, four bytes each.
    private static func samples(of image: CGImage) -> [UInt8]? {
        let side = sampleSide
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: buffer.baseAddress,
                    width: side,
                    height: side,
                    bitsPerComponent: 8,
                    bytesPerRow: side * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  )
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? pixels : nil
    }

    /// A foot's color as dark as a cover's, and a little stronger, as an average is paler than what it's made of. A gray
    /// one keeps its light: going near-black under a pale picture would show where the picture ends.
    static func tint(forFoot color: HSB) -> HSB {
        HSB(
            hue: easedHue(color.hue),
            saturation: min(color.saturation * 1.35, 0.62),
            brightness: min(0.24, max(color.brightness, 0.1))
        )
    }

    /// Apple Music darkens the cover color to about a third of full brightness and keeps it saturated. This
    /// goes darker and caps the saturation, so a vivid blue cover gives a muted navy rather than a royal blue.
    static func tint(for color: HSB) -> HSB {
        guard color.saturation >= 0.2 else {
            // Black, white and gray covers keep their faint cast on a near-black page.
            return HSB(hue: color.hue, saturation: min(color.saturation, 0.12), brightness: 0.12)
        }
        return HSB(
            hue: easedHue(color.hue),
            saturation: min(color.saturation, 0.62),
            // Never brighter than the cover's own color, so a very dark cover keeps a very dark page.
            brightness: min(0.24, max(color.brightness, 0.12))
        )
    }

    /// Darkened yellows turn olive; easing 30°–70° toward its orange end makes them brown, as Apple Music's
    /// are. The curve meets the unshifted hues at both ends, so neighbouring covers get neighbouring colors.
    private static func easedHue(_ hue: Double) -> Double {
        let degrees = hue * 360
        guard (30...70).contains(degrees) else { return hue }
        let position = (degrees - 30) / 40
        return (30 + 40 * position * position) / 360
    }
}

nonisolated extension AlbumBackdropColor.HSB {
    init(red: Double, green: Double, blue: Double) {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        UIColor(red: red, green: green, blue: blue, alpha: 1)
            .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        self.init(hue: Double(hue), saturation: Double(saturation), brightness: Double(brightness))
    }
}

/// The title's color behind its whole page: solid down through the details, then fading into the usual near-black
/// over the last stretch, so the page ends like every other page.
struct AlbumBackdrop: View {
    private static let fadeLength: CGFloat = 640

    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let fadeStart = max(0, 1 - Self.fadeLength / max(proxy.size.height, 1))
            LinearGradient(
                stops: [
                    .init(color: tint, location: 0),
                    .init(color: tint, location: fadeStart),
                    .init(color: tint.opacity(0.55), location: fadeStart + (1 - fadeStart) * 0.4),
                    .init(color: tint.opacity(0.15), location: fadeStart + (1 - fadeStart) * 0.75),
                    .init(color: tint.opacity(0), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .accessibilityHidden(true)
    }
}
