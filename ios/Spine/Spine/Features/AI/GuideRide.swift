import CoreGraphics
import Foundation
import QuartzCore
import SketchedSpine

/// The ride of the keyboard: while it comes up or goes down, the system moves the box, the field and what he holds along with
/// it, on its own curve. He is moved by this, a frame at a time on the same curve, from where his head and his hands' places
/// were to where the layout puts them: so what he holds never runs into his chin, nor away from his hands.
///
/// What he holds is told to him as moving by something else (`Guide.Hold.follows`): his hands go where it is drawn and nothing
/// is sprung back. His head leads a little, so he is never the last to arrive.
///
/// The layout changes a moment before the system's animation starts, and what he holds is drawn by that animation, so the ride
/// waits for the keyboard to say it is on its way (`begin()`) and counts its time from there.
@MainActor
final class GuideRide: NSObject {
    /// Where his head is, and where his hands hold what he holds.
    struct Pose {
        var head: CGPoint
        var height: CGFloat
        var holds: [Guide.Hold]
    }

    /// How much of the keyboard's way has been gone at `elapsed` seconds of a ride of `duration`, 0...1: it is a critically
    /// damped rise, which is how the box was seen to come (half of it by a seventh of the time, nearly all by half of it).
    nonisolated static func progress(elapsed: TimeInterval, duration: TimeInterval) -> Double {
        guard duration > 0 else { return 1 }
        let time = max(elapsed, 0) / duration
        guard time < 1 else { return 1 }
        let x = rate * time
        return 1 - (1 + x) * exp(-x)
    }

    /// The rate of that rise, for a ride taken as one unit of time.
    private nonisolated static let rate = 9.6
    /// How much faster his head goes than the rest of the ride.
    private nonisolated static let headLead = 1.2
    /// How long after the keyboard says it is on its way the system's animation is first on screen: it starts with the next
    /// frame, which is up to a frame away (seen from -2 to 17 ms), so this is the middle of that.
    private nonisolated static let commitDelay = 0.008
    /// How long the ride waits for the keyboard to say it is on its way; after that it goes on as if it had.
    private nonisolated static let patience = 0.05

    /// Whether the keyboard is coming up.
    let isOpening: Bool
    var duration: TimeInterval
    /// Where he is going to: the stage sets it, as the layout and the places of what he holds come in.
    var to: Pose
    /// Where he is now.
    private(set) var current: Pose
    /// How long ago the layout changed.
    var age: TimeInterval { CACurrentMediaTime() - created }
    /// The ride has not started counting: the keyboard has not said yet that it is on its way.
    private(set) var isPending = true

    private let guide: Guide
    private let from: Pose
    private let created = CACurrentMediaTime()
    /// When the system's animation is first on screen, which is when the ride's time starts.
    private var start: CFTimeInterval
    private var link: CADisplayLink?
    private let onEnd: () -> Void

    init(guide: Guide, from: Pose, duration: TimeInterval, isOpening: Bool, onEnd: @escaping () -> Void) {
        self.guide = guide
        self.from = from
        start = created + Self.commitDelay
        to = from
        current = from
        self.duration = duration
        self.isOpening = isOpening
        self.onEnd = onEnd
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// The keyboard says it is on its way: the system's animation is on screen from the next frame, and the ride's time with it.
    func begin() {
        guard isPending else { return }
        isPending = false
        start = CACurrentMediaTime() + Self.commitDelay
    }

    /// Lets go of the ride where it is.
    func stop() {
        link?.invalidate()
        link = nil
    }

    /// The ride is over: he is where the layout puts him, and his hands hold what he holds where it is.
    func finish() {
        stop()
        guide.place(head: to.head, height: to.height, animated: false)
        if movesHolds { guide.hold(to.holds) }
        onEnd()
    }

    /// Takes him on to where he is `elapsed` seconds into the ride.
    func advance(to elapsed: TimeInterval) {
        guard elapsed < duration else { return finish() }
        let along = Self.progress(elapsed: elapsed, duration: duration)
        let headAlong = Self.progress(elapsed: elapsed * Self.headLead, duration: duration)
        current = Pose(
            head: from.head.mixed(with: to.head, by: headAlong),
            height: from.height + (to.height - from.height) * headAlong,
            holds: Self.holds(from: from.holds, to: to.holds, by: along)
        )
        guide.place(head: current.head, height: current.height, animated: false)
        if movesHolds { guide.hold(current.holds) }
    }

    /// He holds something that moves with the ride. With nothing to move, his hands are left to whatever else holds them (a
    /// poster he kept in his hand, say).
    private var movesHolds: Bool {
        !(from.holds.isEmpty && to.holds.isEmpty)
    }

    /// The holds `along` the way from where they were to where they are going: each by its name, the ones that were not held
    /// before as they are.
    nonisolated static func holds(from: [Guide.Hold], to: [Guide.Hold], by along: Double) -> [Guide.Hold] {
        to.map { hold in
            guard let before = from.first(where: { $0.id == hold.id }) else { return hold }
            var moved = hold
            moved.rest = before.rest.mixed(with: hold.rest, by: along)
            moved.follows = true
            return moved
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        if isPending {
            // He stays where he is until the keyboard says its animation starts, but not for long.
            guard link.targetTimestamp - created > Self.patience else { return }
            isPending = false
        }
        // At the moment the frame will be on screen, as the system's own animation is.
        advance(to: link.targetTimestamp - start)
    }
}

extension CGPoint {
    fileprivate func mixed(with other: CGPoint, by along: Double) -> CGPoint {
        CGPoint(x: x + (other.x - x) * along, y: y + (other.y - y) * along)
    }
}

extension CGRect {
    fileprivate func mixed(with other: CGRect, by along: Double) -> CGRect {
        CGRect(
            x: minX + (other.minX - minX) * along, y: minY + (other.minY - minY) * along,
            width: width + (other.width - width) * along, height: height + (other.height - height) * along
        )
    }
}
