import CoreGraphics
import Foundation
import SketchedSpine

/// The ride of the keyboard: while it comes up or goes down, the box and what he holds are moved to where the layout now puts
/// them, on one spring (`period`). He is moved by the same spring, a frame at a time, from where his head and his hands' places
/// were to where the layout puts them: so what he holds never runs into his chin, nor away from his hands.
///
/// He is carried (`Guide.carry`): his hands and his arms go with what he holds, and nothing is sprung back. His head leads a
/// little, so he is never the last to arrive.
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

    /// Where he is going to: the stage sets it, as the layout and the places of what he holds come in.
    var to: Pose
    /// Where he is now.
    var current: Pose { pose(along: along) }

    private let guide: Guide
    private let from: Pose
    /// The spring's value where the ride began and where it goes: 0 is the keyboard down, 1 up.
    private let start: Double
    private let target: Double
    /// How much of the way the spring has come.
    private var along = 0.0
    private let onEnd: () -> Void
    private var waiting: Task<Void, Never>?

    init(guide: Guide, from: Pose, spring start: Double, target: Double, onEnd: @escaping () -> Void) {
        self.guide = guide
        self.from = from
        self.start = start
        self.target = target
        to = from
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
        carry(to: pose(along: 1))
        if movesHolds { guide.hold(to.holds) }
        onEnd()
    }

    /// Takes him on to where he is when the spring is at `value`. The last thousandth of the way, a tenth of a point, takes the
    /// spring a quarter of a second, and the ride doesn't wait for it.
    func advance(spring value: Double) {
        along = target == start ? 1 : (value - start) / (target - start)
        if along < 0.999 { carry(to: current) } else { finish() }
    }

    /// With nothing to move, his hands are left to whatever else holds them (a poster he kept in his hand, say).
    private func carry(to pose: Pose) {
        guide.carry(head: pose.head, height: pose.height, holds: movesHolds ? pose.holds : nil)
    }

    private func pose(along: Double) -> Pose {
        let head = Self.head(along: along)
        return Pose(
            head: from.head.mixed(with: to.head, by: head),
            height: from.height + (to.height - from.height) * head,
            holds: Self.holds(from: from.holds, to: to.holds, by: along)
        )
    }

    /// He holds something that moves with the ride.
    private var movesHolds: Bool {
        !(from.holds.isEmpty && to.holds.isEmpty)
    }

    /// The holds `along` the way from where they were to where they are going: each by its name, the ones that were not held
    /// before as they are. One more for a stack he holds (there was no room for it with the keyboard up) comes as the stack
    /// arrives.
    nonisolated static func holds(from: [Guide.Hold], to: [Guide.Hold], by along: Double) -> [Guide.Hold] {
        to.compactMap { hold in
            guard let before = from.first(where: { $0.id == hold.id }) else {
                return from.isEmpty || hold.hangsFrom == nil || along > 0.9 ? hold : nil
            }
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
