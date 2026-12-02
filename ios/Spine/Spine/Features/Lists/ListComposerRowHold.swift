import SwiftUI
import UIKit

/// Hold anywhere on a list editor row to pick it up, then drag it: the row moves a place each time the finger passes
/// a row's height, and once it's moving the list scrolls by itself near its top and bottom edges, so a title can go
/// from the bottom of a long list to the top in one drag. Letting go before the row has moved a place reports a hold
/// instead (the row's actions).
///
/// A UIKit long press, as Hall of Fame's handle is a UIKit pan: a SwiftUI drag inside a list loses the touch to the
/// list's own scrolling. Moving before the press is recognized fails it, so a quick swipe still scrolls the list or
/// opens the row's swipe actions.
struct ListComposerRowHold: UIGestureRecognizerRepresentable {
    /// The row was picked up.
    let onLift: () -> Void
    /// How far the finger has travelled down the list since the lift, in points (negative is up), counting any
    /// scrolling the list did meanwhile.
    let onMove: (CGFloat) -> Void
    /// The row was let go; `moved` says whether it was dragged at all.
    let onDrop: (_ moved: Bool) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.3
        press.allowableMovement = 10
        press.delegate = context.coordinator
        return press
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        let coordinator = context.coordinator
        coordinator.onMove = onMove
        switch recognizer.state {
        case .began:
            coordinator.begin(recognizer)
            onLift()
        case .changed:
            coordinator.track()
        case .ended:
            let moved = coordinator.end()
            onDrop(moved)
        case .cancelled, .failed:
            _ = coordinator.end()
            onDrop(true)
        default:
            break
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onMove: (CGFloat) -> Void = { _ in }
        private weak var recognizer: UILongPressGestureRecognizer?
        private weak var scrollView: UIScrollView?
        private var startY: CGFloat = 0
        private var moved = false
        private var link: CADisplayLink?

        /// How close to the list's visible top or bottom the finger has to be to scroll it, and how fast it scrolls
        /// at the very edge, in points per frame.
        private static let edge: CGFloat = 72
        private static let fastest: CGFloat = 12

        func begin(_ recognizer: UILongPressGestureRecognizer) {
            self.recognizer = recognizer
            scrollView = Self.enclosingScrollView(of: recognizer.view)
            startY = contentY()
            moved = false
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func track() {
            report()
        }

        /// Whether the row was dragged, then stops scrolling.
        func end() -> Bool {
            link?.invalidate()
            link = nil
            return moved
        }

        /// The finger's place in the list's content, so the list's own scrolling counts as travel.
        private func contentY() -> CGFloat {
            guard let recognizer else { return 0 }
            if let scrollView {
                return recognizer.location(in: scrollView).y
            }
            return recognizer.location(in: nil).y
        }

        private func report() {
            let travel = contentY() - startY
            // Half a row is the travel that moves the row a place, so a wobble that moved nothing still opens the
            // row's actions.
            if abs(travel) >= ListComposerRowMetrics.height / 2 {
                moved = true
            }
            onMove(travel)
        }

        @objc private func tick() {
            guard let recognizer, recognizer.state == .began || recognizer.state == .changed else {
                // The press ended without telling us (its row left the screen mid-drag): stop, or the link, which
                // holds this coordinator, would run on.
                _ = end()
                return
            }
            // Only a row that's being dragged scrolls the list: holding still near an edge is for its actions.
            guard moved, let scrollView else { return }
            let finger = recognizer.location(in: scrollView.superview).y
            let frame = scrollView.frame
            let top = frame.minY + scrollView.adjustedContentInset.top
            let bottom = frame.maxY - scrollView.adjustedContentInset.bottom
            var speed: CGFloat = 0
            if finger < top + Self.edge {
                speed = -min(1, (top + Self.edge - finger) / Self.edge) * Self.fastest
            } else if finger > bottom - Self.edge {
                speed = min(1, (finger - (bottom - Self.edge)) / Self.edge) * Self.fastest
            }
            guard speed != 0 else { return }
            let lowest = -scrollView.adjustedContentInset.top
            let highest = max(
                lowest,
                scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
            )
            let offset = min(max(scrollView.contentOffset.y + speed, lowest), highest)
            guard offset != scrollView.contentOffset.y else { return }
            scrollView.contentOffset.y = offset
            report()
        }

        private static func enclosingScrollView(of view: UIView?) -> UIScrollView? {
            var current = view?.superview
            while let view = current {
                if let scrollView = view as? UIScrollView {
                    return scrollView
                }
                current = view.superview
            }
            return nil
        }
    }
}
