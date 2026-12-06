import QuartzCore
import SwiftUI
import UIKit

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

/// Moves a tile's carousel for a swipe that began on Home's closed row, with the finger: Trending's next title comes in
/// from the right, In progress's from the left (`TileGeometry.isMirrored`). It follows the finger while it is down, then
/// glides on at the finger's speed and settles on a title (`TileGeometry.SwipeGlide`). The tile opens a frame or two
/// after the swipe begins (its posters mount first), and the row waits for it.
///
/// It moves the carousel's scroll view itself (`TileScrollViewProbe` finds it), once a frame on the screen's own frames.
/// So a swipe costs what a finger scrolling the open row does: the posters and the strands follow the scroll as they do
/// then, no view's body runs for the swipe itself, and the tile's open keeps every frame of its animation. (Moving it
/// through SwiftUI state redrew views on every touch, and the open stuttered at a few frames a second.)
///
/// One per tile, kept by the tile; the state says which tile a swipe is moving (`HomeTilesState.swipeDrivenTile`), and the
/// drive lets go as soon as that is no longer its tile: the row settled, the person took hold of it, or the tile closed.
final class TileSwipeDrive: NSObject {
    /// The carousel's scroll view.
    weak var scrollView: UIScrollView?

    private var tile: HomeTileID?
    private weak var state: HomeTilesState?
    private var count = 0
    private var rest = 0
    /// Where the finger has taken the row, in titles from the first (1.5 is halfway from the second to the third).
    private var position: Double = 0
    /// Once the finger has lifted: how the row settles, and when its first frame was.
    private var glide: TileGeometry.SwipeGlide?
    private var glideStart: CFTimeInterval?
    /// The first frame that found the tile not open yet.
    private var waitStart: CFTimeInterval?
    private var link: CADisplayLink?

    /// How long the drive waits for its tile to open (its posters mount first, a frame or two) before it drops the swipe.
    private static let openWait: CFTimeInterval = 1

    /// A swipe on `tile`'s closed row has begun. The row starts on `rest`, the title the tile rests on, of `count`.
    func begin(_ tile: HomeTileID, rest: Int, count: Int, state: HomeTilesState) {
        stop()
        self.tile = tile
        self.state = state
        self.rest = rest
        self.count = count
        position = Double(rest)
        let link = CADisplayLink(target: self, selector: #selector(advance))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// The finger has moved `travel` points sideways since the swipe began. The row takes it on the next frame.
    func move(travel: CGFloat) {
        guard link != nil, glide == nil, let tile else { return }
        position = TileGeometry.swipePosition(tile: tile.index, rest: rest, travel: travel, count: count)
    }

    /// The finger has lifted with the row moving at `speed` titles a second: it glides onto the title a scroll view's own
    /// deceleration would bring it to.
    func release(speed: Double) {
        guard link != nil, glide == nil else { return }
        let landing = TileGeometry.swipeLanding(position: position, speed: speed, count: count)
        glide = TileGeometry.SwipeGlide(from: position, speed: speed, landing: landing)
    }

    /// Lets go of the row where it is. The display link holds this object until then.
    func stop() {
        link?.invalidate()
        link = nil
        glide = nil
        glideStart = nil
        waitStart = nil
    }

    @objc private func advance(_ link: CADisplayLink) {
        guard let tile, let state, state.swipeDrivenTile == tile else { return stop() }
        // Its posters mount a frame or two before the tile opens. If another tile opened meanwhile (a tap on the other
        // half), or this one hasn't opened in `openWait` (its titles went away), it never will: the swipe is dropped.
        guard state.open == tile else {
            let start = waitStart ?? link.timestamp
            waitStart = start
            if state.open != nil || link.timestamp - start > Self.openWait {
                stop()
                state.cancelSwipe()
            }
            return
        }
        guard let glide else { return place(position) }
        // Time from the glide's first frame, at the moment this frame will be on screen.
        let start = glideStart ?? link.timestamp
        glideStart = start
        let time = link.targetTimestamp - start
        guard glide.isDone(at: time) else { return place(glide.position(at: time)) }
        place(Double(glide.landing))
        stop()
        state.finishSwipe()
    }

    /// Puts title `place` (fractional, in the list) in the middle of the carousel. The scroll distance counts from the
    /// row's leftmost title in the middle (the last of a mirrored row), so the room the content leaves before it (its
    /// inset) comes off.
    private func place(_ place: Double) {
        guard let scrollView, let tile else { return }
        let left = TileGeometry.place(tile: tile.index, position: place, count: count)
        let x = CGFloat(left) * TileGeometry.step - scrollView.adjustedContentInset.left
        if scrollView.contentOffset.x != x { scrollView.contentOffset.x = x }
    }
}

/// Finds the UIKit scroll view behind the SwiftUI scroll view it is placed in (in its content) and hands it to `drive`.
/// Nothing of it is drawn or touched.
struct TileScrollViewProbe: UIViewRepresentable {
    let drive: TileSwipeDrive

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.drive = drive
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.drive = drive
    }

    final class Probe: UIView {
        weak var drive: TileSwipeDrive?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isHidden = true
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var view = superview
            while let current = view {
                if let scrollView = current as? UIScrollView {
                    drive?.scrollView = scrollView
                    return
                }
                view = current.superview
            }
        }
    }
}
