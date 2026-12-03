import Observation
import SwiftUI

// STAND-IN for the creature, with his real interface, so the screen can be built before he is ready.
// The real one replaces this file (the lead does that). Don't improve it.

@MainActor
@Observable
public final class Guide {
    public enum Mood: Equatable, Sendable { case resting, listening, thinking, speaking, offering, waiting, pleased, puzzled }

    /// One thing he holds: a poster, a card, a grid's plate.
    public struct Hold: Identifiable, Equatable, Sendable {
        public var id: String
        /// Where it hangs when settled, in the stage's space.
        public var rest: CGRect
        /// Unit points on it his strands hold.
        public var grips: [CGPoint]

        public init(id: String, rest: CGRect, grips: [CGPoint] = [CGPoint(x: 0.5, y: 0)]) {
            self.id = id
            self.rest = rest
            self.grips = grips
        }
    }

    public struct Pose: Equatable, Sendable {
        public var offset: CGSize = .zero
        public var angle: Angle = .zero
        public var scale: CGFloat = 1
        public var opacity: Double = 1
        public static let rest = Pose()
    }

    public var mood: Mood = .resting
    public private(set) var head = CGPoint(x: 201, y: 170)
    public private(set) var height: CGFloat = 92
    public private(set) var holds: [Hold] = []
    public var climb: CGFloat = 0
    public var isActive = true
    public var reduceMotion = false
    let mark: @Sendable (CGRect) -> Path
    private var out: Set<String> = []

    public init(mark: @escaping @Sendable (CGRect) -> Path) {
        self.mark = mark
    }

    /// The mark's centre and height in the stage's space.
    public func place(head: CGPoint, height: CGFloat, animated: Bool) {
        withAnimation(animated && !reduceMotion ? .spring(duration: 0.6, bounce: 0.2) : nil) {
            self.head = head
            self.height = height
        }
    }

    public func hold(_ holds: [Hold]) {
        self.holds = holds
        let ids = Set(holds.map(\.id))
        out.formIntersection(ids)
        for (index, id) in holds.map(\.id).enumerated() where !out.contains(id) {
            withAnimation(.spring(duration: 0.6, bounce: 0.22).delay(Double(index) * 0.05)) { _ = out.insert(id) }
        }
    }

    public func pose(_ id: String) -> Pose {
        guard !out.contains(id), let hold = holds.first(where: { $0.id == id }) else { return .rest }
        return Pose(offset: CGSize(width: head.x - hold.rest.midX, height: head.y - hold.rest.midY), scale: 0.2, opacity: 0)
    }

    public func look(at point: CGPoint?) {}
    /// Their words just rose into his opening.
    public func take(from point: CGPoint) {}
    public func nod() {}
    public func shake() {}
    /// A burst in his eye: saved.
    public func spark(_ color: Color) {}
}

private let ivory = Color(red: 0.93, green: 0.89, blue: 0.82)

/// Spine, arms, head and eye: behind the things he holds.
public struct GuideBack: View {
    let guide: Guide
    public init(guide: Guide) { self.guide = guide }

    public var body: some View {
        let h = guide.height
        let w = h * 710 / 803
        ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: guide.head.x, y: -20))
                path.addLine(to: CGPoint(x: guide.head.x, y: guide.head.y - h / 2))
            }
            .stroke(ivory.opacity(0.5), style: StrokeStyle(lineWidth: 14, dash: [10, 4]))
            ForEach(guide.holds) { hold in
                Path { path in
                    for grip in hold.grips {
                        let end = CGPoint(x: hold.rest.minX + grip.x * hold.rest.width, y: hold.rest.minY + grip.y * hold.rest.height)
                        let side: CGFloat = end.x < guide.head.x ? -1 : 1
                        let start = CGPoint(x: guide.head.x + side * w * 0.46, y: guide.head.y + h * 0.2)
                        path.move(to: start)
                        path.addCurve(
                            to: end, control1: CGPoint(x: start.x + side * 30, y: start.y + 40),
                            control2: CGPoint(x: end.x, y: end.y - 70)
                        )
                    }
                }
                .stroke(ivory.opacity(0.7), lineWidth: 1.2)
            }
            guide.mark(CGRect(x: 0, y: 0, width: w, height: h))
                .fill(ivory, style: FillStyle(eoFill: true))
                .frame(width: w, height: h)
                .position(guide.head)
                .opacity(guide.mood == .thinking ? 0.6 : 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The fingertips that lap over the top edge of what he holds.
public struct GuideFront: View {
    let guide: Guide
    public init(guide: Guide) { self.guide = guide }
    public var body: some View { Color.clear.allowsHitTesting(false).accessibilityHidden(true) }
}

/// Draws one thing where he has it right now.
public struct GuideHeld<Content: View>: View {
    let guide: Guide
    let id: String
    let content: Content

    public init(guide: Guide, id: String, @ViewBuilder content: () -> Content) {
        self.guide = guide
        self.id = id
        self.content = content()
    }

    public var body: some View {
        let pose = guide.pose(id)
        content.rotationEffect(pose.angle, anchor: .top).scaleEffect(pose.scale).offset(pose.offset).opacity(pose.opacity)
    }
}
