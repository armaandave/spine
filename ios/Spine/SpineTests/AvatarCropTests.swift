import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Spine

/// The profile picture's crop: the circle never leaves the photo, and the saved picture is what the circle held.
final class AvatarCropTests: XCTestCase {
    private let size = CGSize(width: 400, height: 200)

    // MARK: The circle on the photo

    func testTheCircleStaysOnThePhotoAndWithinTheZoom() {
        let past = AvatarCrop(center: CGPoint(x: -50, y: 900), diameter: 100, angle: .degrees(30)).clamped(to: size)
        XCTAssertEqual(past, AvatarCrop(center: CGPoint(x: 50, y: 150), diameter: 100, angle: .degrees(30)))

        let tooFarOut = AvatarCrop(center: CGPoint(x: 0, y: 0), diameter: 900).clamped(to: size)
        XCTAssertEqual(tooFarOut, AvatarCrop(center: CGPoint(x: 100, y: 100), diameter: 200))

        let tooFarIn = AvatarCrop(center: CGPoint(x: 200, y: 100), diameter: 1).clamped(to: size)
        XCTAssertEqual(tooFarIn.diameter, 200 / AvatarCrop.maximumZoom)
    }

    func testZoomingKeepsThePointUnderTheFinger() {
        let start = AvatarCrop.fitting(size)
        let finger = CGPoint(x: 230, y: 80)
        let closer = start.zoomed(by: 2, at: finger, in: size)

        XCTAssertEqual(closer.diameter, 100)
        // How far the finger is from the circle's middle, in circles, is the same before and after.
        XCTAssertEqual((finger.x - closer.center.x) / closer.diameter, (finger.x - start.center.x) / start.diameter, accuracy: 0.0001)
        XCTAssertEqual((finger.y - closer.center.y) / closer.diameter, (finger.y - start.center.y) / start.diameter, accuracy: 0.0001)
    }

    // MARK: The saved picture

    func testThePictureIsWhatTheCircleHeld() throws {
        let photo = quarters()
        // The middle of the bottom right quarter.
        let crop = AvatarCrop(center: CGPoint(x: 300, y: 150), diameter: 80)
        let picture = crop.image(from: photo)

        XCTAssertEqual(picture.size, CGSize(width: 80, height: 80))
        for point in [CGPoint(x: 40, y: 2), CGPoint(x: 2, y: 40), CGPoint(x: 40, y: 40), CGPoint(x: 77, y: 40)] {
            XCTAssertEqual(try color(of: picture, at: point), .yellow)
        }
    }

    func testThePictureTurnsWithThePhoto() throws {
        let photo = quarters()
        // On the corner where all four meet, a quarter turn clockwise: the left side comes to the top.
        let crop = AvatarCrop(center: CGPoint(x: 200, y: 100), diameter: 100, angle: .degrees(90))
        let picture = crop.image(from: photo)

        XCTAssertEqual(try color(of: picture, at: CGPoint(x: 25, y: 25)), .blue)
        XCTAssertEqual(try color(of: picture, at: CGPoint(x: 75, y: 25)), .red)
        XCTAssertEqual(try color(of: picture, at: CGPoint(x: 25, y: 75)), .yellow)
        XCTAssertEqual(try color(of: picture, at: CGPoint(x: 75, y: 75)), .green)
    }

    func testTurnedCornersPastThePhotoMirrorIt() throws {
        // Turned an eighth, the square's top right and bottom left corners are off the photo, above and below it.
        let crop = AvatarCrop(center: CGPoint(x: 100, y: 100), diameter: 200, angle: .degrees(45))
        let picture = crop.image(from: quarters())

        XCTAssertEqual(try color(of: picture, at: CGPoint(x: 199, y: 0)), .red)
        XCTAssertEqual(try color(of: picture, at: CGPoint(x: 0, y: 199)), .blue)
    }

    func testThePictureIsSharpButNeverEnlarged() {
        let large = CGSize(width: 3000, height: 2400)
        let photo = drawn(large, opaque: true) { $0.fill(CGRect(origin: .zero, size: large)) }

        XCTAssertEqual(AvatarCrop.fitting(large).image(from: photo).size.width, AvatarCrop.pictureSide)
        let close = AvatarCrop(center: CGPoint(x: 1000, y: 1000), diameter: 600)
        XCTAssertEqual(close.image(from: photo).size.width, 600)
    }

    func testAPictureIsAJPEGUnlessThePhotoIsSeeThrough() throws {
        let opaque = try XCTUnwrap(AvatarPicture(image: AvatarCrop.fitting(size).image(from: quarters())))
        XCTAssertEqual(opaque.fileName, "avatar.jpg")
        XCTAssertEqual(opaque.mimeType, "image/jpeg")
        XCTAssertEqual(try type(of: opaque.data), .jpeg)

        let sticker = drawn(size, opaque: false) { $0.cgContext.fillEllipse(in: CGRect(x: 150, y: 50, width: 100, height: 100)) }
        let seeThrough = try XCTUnwrap(AvatarPicture(image: AvatarCrop.fitting(size).image(from: sticker)))
        XCTAssertEqual(seeThrough.fileName, "avatar.png")
        XCTAssertEqual(seeThrough.mimeType, "image/png")
        XCTAssertEqual(try type(of: seeThrough.data), .png)
    }

    // MARK: Reading a photo

    func testAPhotoIsReadUprightAndAtASensibleSize() throws {
        // Taken with the phone on its side: stored 400 × 200, shown 200 × 400, its stored left side at the top.
        let sideways = try XCTUnwrap(AvatarPhoto(data: jpeg(quarters(), orientation: .right)))
        XCTAssertEqual(sideways.size, CGSize(width: 200, height: 400))
        XCTAssertEqual(try color(of: sideways.image, at: CGPoint(x: 150, y: 100)), .red)

        let huge = CGSize(width: 4400, height: 3300)
        let shrunk = try XCTUnwrap(AvatarPhoto(data: jpeg(drawn(huge, opaque: true) { $0.fill(CGRect(origin: .zero, size: huge)) })))
        XCTAssertEqual(shrunk.size, CGSize(width: 4096, height: 3072))
        XCTAssertLessThanOrEqual(min(shrunk.preview.size.width, shrunk.preview.size.height), 512)

        XCTAssertNil(AvatarPhoto(data: Data("not a picture".utf8)))
    }

    // MARK: The canvas

    @MainActor
    func testTheCanvasKeepsTheCropWhenTurnedAndResized() throws {
        let photo = try XCTUnwrap(AvatarPhoto(data: jpeg(quarters())))
        let live = AvatarCropLive()
        let canvas = AvatarCropCanvasView(photo: photo, live: live)
        canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 800)

        canvas.place(CGRect(x: 20, y: 200, width: 360, height: 360))
        let whole = try XCTUnwrap(live.settle())
        XCTAssertTrue(whole.isClose(to: .fitting(photo.size)))

        let scrollView = try XCTUnwrap(canvas.subviews.first as? UIScrollView)
        scrollView.zoomScale = scrollView.minimumZoomScale * 2
        scrollView.contentOffset = CGPoint(x: 40, y: 60)
        let before = try XCTUnwrap(live.settle())
        XCTAssertEqual(before.diameter, 100, accuracy: 0.5)

        canvas.angle = .degrees(-37)
        canvas.place(CGRect(x: 30, y: 100, width: 300, height: 300))

        let after = try XCTUnwrap(live.settle())
        XCTAssertEqual(after.angle.degrees, -37, accuracy: 0.001)
        XCTAssertTrue(after.isClose(to: AvatarCrop(center: before.center, diameter: before.diameter, angle: .degrees(-37))))
    }

    @MainActor
    func testAPhotoAsWideAsTheCircleCanBeMoved() throws {
        let tall = CGSize(width: 300, height: 500)
        let photo = try XCTUnwrap(AvatarPhoto(data: jpeg(drawn(tall, opaque: true) { $0.fill(CGRect(origin: .zero, size: tall)) })))
        let canvas = AvatarCropCanvasView(photo: photo, live: AvatarCropLive())
        canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 800)

        canvas.place(CGRect(x: 50, y: 200, width: 300, height: 300))

        XCTAssertEqual(try XCTUnwrap(canvas.subviews.first as? UIScrollView).contentSize, tall)
    }

    func testTheDialHoldsLevelAndStopsAtItsEnds() {
        XCTAssertEqual(AvatarStraightenDial.settled(0.5), 0)
        XCTAssertEqual(AvatarStraightenDial.settled(-3), -3)
        XCTAssertEqual(AvatarStraightenDial.settled(80), 45)
        XCTAssertEqual(AvatarStraightenDial.settled(-80), -45)
    }

    // MARK: Photos

    private enum Quarter: Equatable { case red, green, blue, yellow, other }

    /// 400 × 200: red and green on top, blue and yellow under them.
    private func quarters() -> UIImage {
        drawn(size, opaque: true) { context in
            for (color, x, y) in [(UIColor.red, 0.0, 0.0), (.green, 200, 0), (.blue, 0, 100), (.yellow, 200, 100)] {
                color.setFill()
                context.fill(CGRect(x: x, y: y, width: 200, height: 100))
            }
        }
    }

    private func drawn(_ size: CGSize, opaque: Bool, _ draw: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image(actions: draw)
    }

    private func jpeg(_ image: UIImage, orientation: CGImagePropertyOrientation = .up) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let properties = [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), properties)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func type(of data: Data) throws -> UTType? {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return CGImageSourceGetType(source).flatMap { UTType($0 as String) }
    }

    private func color(of image: UIImage, at point: CGPoint) throws -> Quarter {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let cgImage = try XCTUnwrap(image.cgImage)
        context.draw(cgImage, in: CGRect(
            x: -point.x, y: point.y + 1 - CGFloat(cgImage.height),
            width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)
        ))
        switch (pixel[0] > 128, pixel[1] > 128, pixel[2] > 128) {
        case (true, false, false): return .red
        case (false, true, false): return .green
        case (false, false, true): return .blue
        case (true, true, false): return .yellow
        default: return .other
        }
    }
}
