import ImageIO
import SwiftUI
import UIKit

/// What a profile picture keeps of a photo: a circle on it, in the photo's own pixels, and how far the photo is turned
/// under that circle.
nonisolated struct AvatarCrop: Equatable, Sendable {
    /// How far in you can zoom, from the circle filled by the photo's short side.
    static let maximumZoom: CGFloat = 5
    /// The longest side of a saved picture, in pixels: sharp at any size the app shows, and far under the server's 5 MB.
    static let pictureSide: CGFloat = 1024

    var center: CGPoint
    var diameter: CGFloat
    /// Clockwise.
    var angle: Angle = .zero

    /// The largest circle that fits, in the photo's middle.
    static func fitting(_ size: CGSize, angle: Angle = .zero) -> AvatarCrop {
        AvatarCrop(
            center: CGPoint(x: size.width / 2, y: size.height / 2),
            diameter: min(size.width, size.height),
            angle: angle
        )
    }

    /// The circle kept on the photo and within the zoom. A circle takes the same room however the photo is turned, so
    /// the angle never matters here.
    func clamped(to size: CGSize) -> AvatarCrop {
        let short = min(size.width, size.height)
        let diameter = min(max(diameter, short / Self.maximumZoom), short)
        let radius = diameter / 2
        return AvatarCrop(
            center: CGPoint(
                x: min(max(center.x, radius), size.width - radius),
                y: min(max(center.y, radius), size.height - radius)
            ),
            diameter: diameter,
            angle: angle
        )
    }

    /// The circle `factor` times closer in, with `point` of the photo staying where it is on screen.
    func zoomed(by factor: CGFloat, at point: CGPoint, in size: CGSize) -> AvatarCrop {
        AvatarCrop(
            center: CGPoint(
                x: point.x + (center.x - point.x) / factor,
                y: point.y + (center.y - point.y) / factor
            ),
            diameter: diameter / factor,
            angle: angle
        )
        .clamped(to: size)
    }

    /// Whether this is `other` to the eye: within a pixel or so, and a tenth of a degree.
    func isClose(to other: AvatarCrop) -> Bool {
        let slack = max(1, other.diameter * 0.004)
        return abs(center.x - other.center.x) <= slack
            && abs(center.y - other.center.y) <= slack
            && abs(diameter - other.diameter) <= slack
            && abs(angle.degrees - other.angle.degrees) < 0.1
    }

    /// The square around the circle, as the screen showed it, never drawn larger than the photo's own pixels. Turned, the
    /// square's corners can reach past the photo; they show it mirrored, for the places that use the square whole.
    func image(from photo: UIImage) -> UIImage {
        let crop = clamped(to: photo.size)
        let side = max(1, min(Self.pictureSide, crop.diameter.rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = !photo.hasAlpha
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            context.cgContext.interpolationQuality = .high
            context.cgContext.translateBy(x: side / 2, y: side / 2)
            context.cgContext.rotate(by: angle.radians)
            context.cgContext.scaleBy(x: side / crop.diameter, y: side / crop.diameter)
            context.cgContext.translateBy(x: -crop.center.x, y: -crop.center.y)
            if format.opaque { Self.drawMirrored(photo, around: context.cgContext) }
            photo.draw(at: .zero)
        }
    }

    /// The photo's mirror image past each edge and corner that shows, a pixel under the photo so no seam does.
    private static func drawMirrored(_ photo: UIImage, around context: CGContext) {
        let size = photo.size
        for column in -1...1 {
            for row in -1...1 where column != 0 || row != 0 {
                let place = CGRect(
                    origin: CGPoint(x: CGFloat(column) * (size.width - 1), y: CGFloat(row) * (size.height - 1)),
                    size: size
                )
                guard context.boundingBoxOfClipPath.intersects(place) else { continue }
                context.saveGState()
                context.translateBy(x: place.midX, y: place.midY)
                context.scaleBy(x: column == 0 ? 1 : -1, y: row == 0 ? 1 : -1)
                photo.draw(at: CGPoint(x: -size.width / 2, y: -size.height / 2))
                context.restoreGState()
            }
        }
    }

    /// The picture to save, drawn off the main thread.
    func picture(from photo: AvatarPhoto) async -> AvatarPicture? {
        await Task.detached(priority: .userInitiated) {
            AvatarPicture(image: image(from: photo.image))
        }.value
    }
}

/// A photo picked for a profile picture: upright, one point a pixel, with a light copy for the small preview.
nonisolated struct AvatarPhoto: Sendable {
    /// The most of a photo worth keeping, in pixels: a 12 MP photo whole. A panorama's long side can run further.
    private static let shortSide: CGFloat = 3072
    private static let longSide: CGFloat = 8192
    private static let previewShortSide: CGFloat = 512

    let id = UUID()
    let image: UIImage
    let preview: UIImage

    var size: CGSize { image.size }

    /// Reads the photo off the main thread; nil when it isn't a picture.
    static func load(from data: Data) async -> AvatarPhoto? {
        await Task.detached(priority: .userInitiated) { AvatarPhoto(data: data) }.value
    }

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
              width > 0, height > 0 else { return nil }
        let scale = min(1, Self.shortSide / min(width, height), Self.longSide / max(width, height))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: (max(width, height) * scale).rounded(),
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        image = UIImage(cgImage: decoded)

        let shrink = min(1, Self.previewShortSide / min(image.size.width, image.size.height))
        preview = image.preparingThumbnail(of: CGSize(
            width: image.size.width * shrink,
            height: image.size.height * shrink
        )) ?? image
    }
}

/// A cropped profile picture, ready to upload: a JPEG, or a PNG when the photo has see-through parts to keep.
nonisolated struct AvatarPicture: Sendable {
    let image: UIImage
    let data: Data
    let fileName: String
    let mimeType: String

    init?(image: UIImage) {
        let isPNG = image.hasAlpha
        guard let data = isPNG ? image.pngData() : image.jpegData(compressionQuality: 0.92) else { return nil }
        self.image = image
        self.data = data
        fileName = isPNG ? "avatar.png" : "avatar.jpg"
        mimeType = isPNG ? "image/png" : "image/jpeg"
    }
}

private extension UIImage {
    nonisolated var hasAlpha: Bool {
        switch cgImage?.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly: true
        default: false
        }
    }
}
