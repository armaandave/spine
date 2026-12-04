import CoreGraphics
import Foundation
import SketchedSpine

/// The ride of the keyboard: while it comes up or goes down, the box and what he holds are moved to where the layout now puts
/// them, on one spring (`period`). He is moved by the same spring, a frame at a time, from where his head and his hands' places
/// were to where the layout puts them: so what he holds never runs into his chin, nor away from his hands.
///
/// What he holds is told to him as moving by something else (`Guide.Hold.follows`): his hands go where it is drawn and nothing
/// is sprung back. His head leads a little, so he is never the last to arrive, and with the keyboard coming up his hands lead
/// a little too, for his arms to be at the edge of what he holds and not across it (`armLag`).
///
/// The ride keeps no time of its own. The room and the box (whose height is on the same `period`, in `GuideDialogueBox`) move on
/// a spring the system runs from the moment the layout changes, and the stage's view has that spring's value, a frame at a time,
/// from an animation of its own that starts with them (`GuideRideSpring`): the ride takes him as far as that value has come, so
/// the three are never a frame apart, whichever way the keyboard goes and however busy the phone is.
@MainActor
final class GuideRide {
    /// Where his head is, and where his hands hold what he holds.
    struct Pose {
        var head: CGPoint
        var height: CGFloat
        var holds: [Guide.Hold]
    }

    /// How long the spring the box, what he holds and the ride move on takes, as `Animation.smooth(duration:)` has it: it
    /// never passes where it is going.
    nonisolated static let period = 0.25
    /// How long the ride waits for the spring to say it has come to its end: by then it has, whatever else happened.
    private nonisolated static let patience = 0.5
    /// How much faster his head goes than the rest of the ride.
    private nonisolated static let headLead = 1.2

    /// How far on his head is when the rest of the ride is `along` the way, 0...1.
    nonisolated static func head(along: Double) -> Double {
        1 - pow(1 - along, headLead)
    }

    /// How late his arms are behind the places of his hands while those move: an arm follows its end on a spring, so with the
    /// keyboard coming up the arms would still be down, sweeping across what he holds. His hands are taken this much of their
    /// speed ahead (up to `along` of the way, never past it), and the arms are where it is. Going down the arms trail on the
    /// empty side, and need nothing.
    private nonisolated static let armLag = 0.045

    /// How far on his hands' places are when the rest of the ride is `along` the way, 0...1, with the keyboard coming up.
    nonisolated static func hands(along: Double) -> Double {
        guard along > 0, along < 1 else { return along }
        // The spring is `1 - (1 + x) e^-x` of the way at `x`, so how fast it goes there is `x e^-x` times its rate: x is found
        // by halving.
        var low = 0.0, high = 40.0
        for _ in 0 ..< 40 {
            let middle = (low + high) / 2
            if 1 - (1 + middle) * exp(-middle) < along { low = middle } else { high = middle }
        }
        let x = (low + high) / 2
        let rate = 2 * Double.pi / period
        return min(along + armLag * rate * x * exp(-x), 1)
    }

    /// Where he is going to: the stage sets it, as the layout and the places of what he holds come in.
    var to: Pose
    /// Where he is now.
    private(set) var current: Pose

    private let guide: Guide
    private let from: Pose
    /// The spring's value where the ride began and where it goes: 0 is the keyboard down, 1 up.
    private let start: Double
    private let target: Double
    private let onEnd: () -> Void
    private var waiting: Task<Void, Never>?

    init(guide: Guide, from: Pose, spring start: Double, target: Double, onEnd: @escaping () -> Void) {
        self.guide = guide
        self.from = from
        self.start = start
        self.target = target
        to = from
        current = from
        self.onEnd = onEnd
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.patience))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    /// Lets go of the ride where it is.
    func stop() {
        waiting?.cancel()
        waiting = nil
    }

    /// The ride is over: he is where the layout puts him, and his hands hold what he holds where it is.
    func finish() {
        stop()
        guide.place(head: to.head, height: to.height, animated: false)
        if movesHolds { guide.hold(to.holds) }
        onEnd()
    }

    /// Takes him on to where he is when the spring is at `value`.
    func advance(spring value: Double) {
        let along = target == start ? 1 : (value - start) / (target - start)
        guard along < 1 else { return finish() }
        let rest = max(along, 0)
        let head = Self.head(along: rest)
        let hands = target > start ? Self.hands(along: rest) : rest
        current = Pose(
            head: from.head.mixed(with: to.head, by: head),
            height: from.height + (to.height - from.height) * head,
            holds: Self.holds(from: from.holds, to: to.holds, by: hands)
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
