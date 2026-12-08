import SwiftUI

/// What the stage tells the figure each time something changes (not every frame).
struct GuideFigurePose: Equatable {
    /// Where the mark sits, in the stage's coordinates: a box with the logo's own proportions.
    var mark: CGRect
    /// What the strands hold, empty when his hands are free.
    var grips: [GuideGrip]
    var mood: GuideMood
}

/// One thing held: a poster (one strand, from the slot the row index gives) or a card (three strands).
struct GuideGrip: Equatable {
    enum Shape: Equatable {
        /// -1 is the leftmost poster of a row, 0 the middle one, 1 the rightmost.
        case poster(slot: CGFloat)
        case card
    }

    /// Stable per held thing, so a regrip is a move, not a swap.
    var id: String
    /// Its top edge is where the strands end.
    var rect: CGRect
    var shape: Shape
}

enum GuideMood: Equatable { case resting, listening, thinking, working, presenting, pleased, puzzled }

/// The whole character, drawn in one place from scalars: the plain upright mark, the strands to what he holds, and the soft
/// light of his eye. The stage gives it a pose and never asks it about layout.
struct GuideFigure: View {
    let pose: GuideFigurePose

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The strands that are drawn: the ones in the pose, and the ones that were, until they have been drawn back in.
    @State private var strands: [Strand] = []
    @State private var isFloating = false

    /// How far he rises and falls, and how long one way takes: Ask Spine's float.
    private static let floatDistance: CGFloat = 4
    private static let floatPeriod = 2.4
    /// How long a strand takes to be drawn out of the mark, and back into it.
    private static let growDuration = 0.4
    private static let trimDuration = 0.25

    var body: some View {
        GuideFloat(lift: isFloating ? -Self.floatDistance : 0) { lift in
            ZStack(alignment: .topLeading) {
                ForEach(strands) { strand in
                    // The place the pose gives now, which moves on every frame of a keyboard or a page: the strand's own copy is
                    // the one it was last given and only says which thing it holds.
                    GuideStrandView(strand: placed(strand), mark: pose.mark, lift: lift)
                }
                GuideMarkView(mood: pose.mood, mark: pose.mark)
                    .offset(y: lift)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .animation(
            reduceMotion ? nil : .easeInOut(duration: Self.floatPeriod).repeatForever(autoreverses: true),
            value: isFloating
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            isFloating = true
        }
        .onChange(of: pose.grips, initial: true) { _, grips in regrip(grips) }
    }

    /// The strand with the place the pose gives its thing now, which moves on every frame of a keyboard or a page.
    private func placed(_ strand: Strand) -> Strand {
        guard !strand.isLeaving, let place = pose.grips.first(where: { $0.id == strand.grip.id }) else { return strand }
        var current = strand
        current.grip = place
        return current
    }

    /// New things get strands that grow out of the mark; things let go of keep theirs for as long as it takes to trim them back.
    private func regrip(_ grips: [GuideGrip]) {
        let ids = Set(grips.map(\.id))
        var next: [Strand] = []
        for grip in grips {
            if let old = strands.first(where: { $0.grip.id == grip.id && !$0.isLeaving }) {
                next.append(Strand(id: old.id, grip: grip, isLeaving: false))
            } else {
                next.append(Strand(id: UUID(), grip: grip, isLeaving: false))
            }
        }
        for old in strands where old.isLeaving || !ids.contains(old.grip.id) {
            next.append(Strand(id: old.id, grip: old.grip, isLeaving: true))
        }
        strands = next
        let leaving = next.filter(\.isLeaving).map(\.id)
        guard !leaving.isEmpty else { return }
        Task {
            try? await Task.sleep(for: .seconds(Self.trimDuration + 0.1))
            strands.removeAll { leaving.contains($0.id) && $0.isLeaving }
        }
    }
}

/// How far he is lifted by his float, handed to everything that moves with him on every frame of it.
private struct GuideFloat<Content: View>: View, Animatable {
    var lift: CGFloat
    @ViewBuilder let content: (CGFloat) -> Content

    var animatableData: CGFloat {
        get { lift }
        set { lift = newValue }
    }

    var body: some View {
        content(lift)
    }
}

/// One thing's strands while they are drawn: its own, so a thing let go of can go on drawing in while its replacement draws
/// out.
struct Strand: Identifiable, Equatable {
    let id: UUID
    var grip: GuideGrip
    var isLeaving: Bool
}

/// The strands of one thing, from the mark's own outline to the top of what is held: Home's, as Ask Spine draws them. The
/// reach is what moves: they are trimmed out of the mark and back into it, never faded.
private struct GuideStrandView: View {
    let strand: Strand
    let mark: CGRect
    /// How far the mark is lifted by its float, which the strands start from.
    let lift: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOut = false

    var body: some View {
        let reached: CGFloat = isOut && !strand.isLeaving ? 1 : 0
        GuideReach(reach: reached, grip: strand.grip, mark: mark, lift: lift)
            .animation(
                reduceMotion ? .easeOut(duration: 0.1)
                    : reached == 1 ? .easeInOut(duration: 0.4).delay(0.12) : .easeIn(duration: 0.25),
                value: reached
            )
            .onAppear { isOut = true }
    }
}

/// Draws a thing's strands trimmed to `reach`, on a canvas only as big as they can reach: it is drawn again on every frame of
/// the float and of a growing strand.
private struct GuideReach: View, Animatable {
    var reach: CGFloat
    let grip: GuideGrip
    let mark: CGRect
    let lift: CGFloat

    var animatableData: CGFloat {
        get { reach }
        set { reach = newValue }
    }

    var body: some View {
        let reachable = mark.union(grip.rect).insetBy(dx: -60, dy: -30)
        let from = mark.offsetBy(dx: 0, dy: lift)
        Canvas { context, _ in
            guard reach > 0.001 else { return }
            context.translateBy(x: -reachable.minX, y: -reachable.minY)
            GuideStrands.draw(grip: grip, from: from, reach: reach, in: &context)
        }
        .frame(width: reachable.width, height: reachable.height)
        .position(x: reachable.midX, y: reachable.midY)
        .transaction { $0.animation = nil }
    }
}

enum GuideStrands {
    private static let lean = 1.15

    static func draw(grip: GuideGrip, from mark: CGRect, reach: CGFloat, in context: inout GraphicsContext) {
        let header = OpenPose.Header(markRect: mark, scale: mark.height / HomeHeaderLayout.markHeight, height: 0)
        let inside = HomeLineGeometry.insideMark * header.scale
        switch grip.shape {
        case let .poster(slot):
            let origin = OpenPose.origin(d: slot * OpenPose.originReach, header: header)
            let arm = OpenPose.cubic(
                from: origin.point, angle: origin.angle, to: CGPoint(x: grip.rect.midX, y: grip.rect.minY), inside: inside
            )
            stroke(arm, width: 0.8, opacity: 0.7, reach: reach, in: &context)
        case .card:
            // The wings', then the tail's on top.
            for side: CGFloat in [-1, 1, 0] {
                let arm = OpenPose.cubic(
                    from: OpenPose.origin(d: side, header: header).point,
                    angle: .pi / 2 - Double(side) * lean,
                    to: CGPoint(x: grip.rect.midX + side * grip.rect.width * 0.43, y: grip.rect.minY),
                    inside: inside
                )
                stroke(arm, width: side == 0 ? 1.05 : 0.9, opacity: side == 0 ? 0.85 : 0.75, reach: reach, in: &context)
            }
        }
    }

    private static func stroke(
        _ arm: HomeLine, width: CGFloat, opacity: Double, reach: CGFloat, in context: inout GraphicsContext
    ) {
        HomeStrand.stroke(
            arm.path.trimmedPath(from: 0, to: reach),
            from: arm.start,
            to: OpenPose.mix(arm.start, arm.end, HomeStrand.wingFadeShare),
            tint: .white,
            width: width,
            opacity: opacity,
            in: &context
        )
    }
}

/// The mark itself, flat white, and the light in its opening.
private struct GuideMarkView: View {
    let mood: GuideMood
    let mark: CGRect

    /// The opening's middle and half width, in the logo's own units.
    private static let eyeCenter = CGPoint(x: 0, y: 528)
    private static let eyeRadius: CGFloat = 112
    private static let warm = Color(red: 1, green: 0.78, blue: 0.42)

    var body: some View {
        let k = mark.width / OpenPose.logoBox.width
        let radius = Self.eyeRadius * k
        let center = CGPoint(x: mark.midX, y: mark.minY + (Self.eyeCenter.y - OpenPose.logoBox.minY) * k)
        ZStack(alignment: .topLeading) {
            // Under the mark, so it shows only through the opening.
            Circle()
                .fill(RadialGradient(
                    colors: [Self.warm, Self.warm.opacity(0.55), Self.warm.opacity(0)],
                    center: .center, startRadius: 0, endRadius: radius
                ))
                .frame(width: radius * 2, height: radius * 2)
                .opacity(mood == .resting ? 0.8 : 1)
                .position(center)
                .animation(.easeInOut(duration: 0.4), value: mood)
            HomeMarkShape()
                .fill(.white, style: FillStyle(eoFill: true))
                .opacity(0.9)
                .frame(width: mark.width, height: mark.height)
                .position(x: mark.midX, y: mark.midY)
        }
    }
}
