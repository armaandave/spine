import CoreGraphics
import Foundation
import SwiftUI

/// What he draws is a handful of kinds of drawing: strokes and fills with gradients, glows, tinted lines, soft images, clips.
/// The first time each kind is drawn in a process the system makes what it needs for it, and that costs a frame or ten at the
/// moment it first shows: his spine, his arms and his fingertips each come in at a different moment of the arrival, so the
/// descent stopped for each of them. Drawing every kind once, small, off screen, before he has appeared moves those costs to
/// the dark before he does. It is done in slices a frame apart, so the screen keeps moving between them, and his entrance
/// waits for the last of them (never for long).
@MainActor
enum GuideWarmup {
    /// Every kind has been drawn once in this process (the tests set it, to stand for either state).
    static var isWarm = false
    private static var started = false

    /// How long his entrance waits for the warm-up, at most (seconds of his own time).
    nonisolated static let longestWait = 1.0

    /// Start the warm-up (once per process, whoever asks first). The app can ask early (`Guide.prewarm`); a guide that is
    /// placed asks for itself.
    static func begin(mark: GuideMark) {
        guard !started else { return }
        started = true
        Task { @MainActor in
            let scratch = Scratch(mark: mark)
            for slice in 0 ..< Scratch.slices {
                scratch.draw(slice)
                // A frame between slices.
                try? await Task.sleep(for: .milliseconds(12))
            }
            isWarm = true
        }
    }

    /// All of it now, on this thread: for the lab, which measures what it costs. Returns the milliseconds it took.
    @discardableResult
    static func runNow(mark: GuideMark) -> Double {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let scratch = Scratch(mark: mark)
        for slice in 0 ..< Scratch.slices { scratch.draw(slice) }
        started = true
        isWarm = true
        return Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
    }

    /// A throwaway him, run to the states that draw each kind of thing, and drawn small into pictures that are thrown away.
    @MainActor
    final class Scratch {
        static let slices = 6
        private let mark: GuideMark
        private let engine: GuideEngine
        private let card = Guide.Hold(
            id: "warm-card", rest: CGRect(x: 36, y: 330, width: 330, height: 190),
            grips: [CGPoint(x: 0.12, y: 0), CGPoint(x: 0.88, y: 0)]
        )

        init(mark: GuideMark) {
            self.mark = mark
            engine = GuideEngine(mark: mark)
            engine.manual = true
            engine.showsFarBody = false
            engine.place(centre: V2(201, 170), height: 90, animated: false)
            // He is simply there: the first arrival of the session is the real one's.
            engine.hasAppeared = true
            engine.advance(by: 0.3)
        }

        func draw(_ slice: Int) {
            switch slice {
            case 0:
                // The entrance: the light alone, and the head as the light finds it.
                var f = engine.currentFrame()
                f.head.reveal = 0.5
                f.light = LightFrame(pivot: f.head.pivot, height: f.head.height, strength: 0.8)
                render(f)
                render(engine.currentFrame())
            case 1:
                // The spine, its fibres, and the lights that run down it.
                engine.mood = .thinking
                engine.advance(by: 1.2)
                engine.hear(deleted: false)
                engine.hear(deleted: true)
                engine.advance(by: 0.1)
                render(engine.currentFrame())
            case 2:
                // Arms, strands and fingertips on something he holds.
                engine.mood = .offering
                engine.hold([card])
                engine.advance(by: 1.2)
                render(engine.currentFrame())
            case 3:
                // A check's light: its flight, then its thread and glow.
                engine.accept(from: V2(330, 760))
                engine.advance(by: 0.1)
                render(engine.currentFrame())
                engine.advance(by: 0.35)
                render(engine.currentFrame())
            case 4:
                // Strands that hang one thing from another.
                engine.hold([
                    Guide.Hold(id: "warm-top", rest: CGRect(x: 36, y: 330, width: 330, height: 100)),
                    Guide.Hold(id: "warm-under", rest: CGRect(x: 36, y: 444, width: 330, height: 100), hangsFrom: "warm-top"),
                ])
                engine.advance(by: 1.0)
                render(engine.currentFrame())
            default:
                // A soft image, as the far body's bones are drawn.
                renderImage()
            }
        }

        private func render(_ frame: GuideFrame) {
            let mark = mark
            let view = Canvas { ctx, size in
                var c = ctx
                c.scaleBy(x: size.width / 402, y: size.width / 402)
                GuideDraw.back(frame, mark: mark, size: CGSize(width: 402, height: 874), &c)
                GuideDraw.front(frame, &c)
            }
            .frame(width: 134, height: 291)
            .background(Color.black)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            _ = renderer.cgImage
        }

        private func renderImage() {
            let side = 16
            var bytes = [UInt8](repeating: 0, count: side * side * 4)
            for i in 0 ..< side * side {
                bytes[4 * i] = 120; bytes[4 * i + 1] = 118; bytes[4 * i + 2] = 110; bytes[4 * i + 3] = 160
            }
            guard let provider = CGDataProvider(data: Data(bytes) as CFData),
                  let image = CGImage(
                      width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
                  )
            else { return }
            let view = Canvas { ctx, size in
                var c = ctx
                c.opacity = 0.6
                c.translateBy(x: 40, y: 40)
                c.rotate(by: .radians(0.2))
                c.draw(Image(decorative: image, scale: 1).interpolation(.high), in: CGRect(x: -20, y: -20, width: 40, height: 40))
            }
            .frame(width: 80, height: 80)
            .background(Color.black)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            _ = renderer.cgImage
        }
    }
}
