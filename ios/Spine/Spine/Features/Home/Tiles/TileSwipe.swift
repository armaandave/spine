import QuartzCore
import SwiftUI
import UIKit

/// A sideways swipe that began on Home's closed row. It opens that half's tile, as a tap does, and moves the tile's row
/// with the finger from the start, the way any carousel scrolls: a finger moving left brings the next title in, moving
/// right the one before. When the finger lifts, the row glides on at its speed and settles on a title
/// (`TileGeometry.SwipeGlide`).
struct TileSwipe: Equatable {
    let tile: HomeTileID
    /// The title the tile rested on when the swipe began: where the row starts.
    let rest: Int
    /// Where the finger has taken the row, in titles from the first (1.5 is halfway from the second to the third).
    var position: Double
    /// Once the finger has lifted: how the row settles.
    var glide: TileGeometry.SwipeGlide?
}

/// A sideways drag on the closed row. A UIKit pan, so the page's scrolling waits for it: it starts only on a drag more
/// sideways than up or down, and an up or down drag fails it at once and scrolls the page. (A SwiftUI drag here would
/// take the page's own scrolling with it.)
struct TileSidewaysPan: UIGestureRecognizerRepresentable {
    let onBegan: () -> Void
    /// The finger's sideways travel on screen since the swipe was recognized, in points.
    let onChanged: (CGFloat) -> Void
    /// The finger's sideways speed on screen as it lifted, in points a second; 0 when the system cancelled the drag.
    let onEnded: (CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            // The row moves from here, as a scroll view's does: the few points it took to tell a swipe from a tap
            // don't jump it.
            recognizer.setTranslation(.zero, in: nil)
            onBegan()
        case .changed:
            onChanged(recognizer.translation(in: nil).x)
        case .ended:
            onEnded(recognizer.velocity(in: nil).x)
        case .cancelled, .failed:
            onEnded(0)
        default:
            break
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Only a drag more sideways than up or down.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            return abs(velocity.x) > abs(velocity.y)
        }

        /// The page's scrolling waits until this pan has failed, so a sideways swipe never moves the page as well.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer.view is UIScrollView
        }
    }
}

/// Moves a tile's carousel with a swipe from the closed row (`HomeTilesState.swipe`): with the finger while it is down,
/// then a frame at a time along its glide onto the title it lands on. The tile opens a frame or two after the swipe
/// begins (its posters mount first), and the row waits for it. A modifier of its own, so a frame of the swipe redraws
/// this and never the carousel or its posters.
///
/// Meanwhile the carousel's scroll target layout is off (`TileCarousel`): with it on, every move would snap to a poster.
struct TileSwipeFollower: ViewModifier {
    let tile: HomeTileID
    let count: Int
    let state: HomeTilesState

    @State private var position = ScrollPosition()
    @State private var glider = TileSwipeGlider()

    private struct Step: Equatable {
        var isOpen: Bool
        var swipe: TileSwipe?
    }

    func body(content: Content) -> some View {
        // Read here, so each move of the glide (which changes nothing else) runs this again.
        let position = position
        content
            // Only this sets the position. The scroll view writes back where it is a frame or two late, and a write
            // that landed after a newer move put the row back a step for a frame.
            .scrollPosition(Binding(get: { position }, set: { _ in }))
            .onChange(of: Step(isOpen: state.open == tile, swipe: state.swipe)) { _, step in
                follow(step)
            }
            .onDisappear { glider.stop() }
    }

    private func follow(_ step: Step) {
        guard step.isOpen, let swipe = step.swipe, swipe.tile == tile, count > 0 else {
            // The swipe is over: it settled, the tile closed, or the person took hold of the row.
            glider.stop()
            return
        }
        guard let glide = swipe.glide else { return scroll(to: swipe.position) }
        guard !glider.isRunning else { return }
        glider.run(glide, onFrame: { scroll(to: $0) }, onDone: { [state] in state.finishSwipe() })
    }

    private func scroll(to place: Double) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        // The scroll distance from the first title in the middle, not from the content's edge.
        withTransaction(transaction) {
            position.scrollTo(x: CGFloat(place) * TileGeometry.step)
        }
    }
}

/// Plays a `TileGeometry.SwipeGlide` on the screen's own frames, handing each frame's place to `onFrame`, and the landing
/// title's exact place on the last.
final class TileSwipeGlider: NSObject {
    private var link: CADisplayLink?
    private var glide: TileGeometry.SwipeGlide?
    private var start: CFTimeInterval?
    private var onFrame: ((Double) -> Void)?
    private var onDone: (() -> Void)?

    var isRunning: Bool { link != nil }

    func run(_ glide: TileGeometry.SwipeGlide, onFrame: @escaping (Double) -> Void, onDone: @escaping () -> Void) {
        stop()
        self.glide = glide
        self.onFrame = onFrame
        self.onDone = onDone
        start = nil
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Ends the glide where it is. The display link holds this object until then.
    func stop() {
        link?.invalidate()
        link = nil
        glide = nil
        onFrame = nil
        onDone = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let glide else { return stop() }
        // Time from the first frame, at the moment this frame will be on screen.
        let start = start ?? link.timestamp
        self.start = start
        let time = link.targetTimestamp - start
        guard !glide.isDone(at: time) else {
            let done = onDone
            onFrame?(Double(glide.landing))
            stop()
            done?()
            return
        }
        onFrame?(glide.position(at: time))
    }
}
