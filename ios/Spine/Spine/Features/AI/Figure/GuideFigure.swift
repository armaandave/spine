import SwiftUI

/// What the stage tells the figure each time something changes (not every frame).
struct GuideFigurePose: Equatable {
    /// Where the mark sits, in the stage's coordinates: a box with the logo's own proportions.
    var mark: CGRect
    /// What the strands hold, empty when his hands are free.
    var grips: [GuideGrip]
    var mood: GuideMood
    /// Whether he has come in yet. False until the first time the tab is up in a session: he is lowered in from above the top
    /// edge and his light comes up. True from the start when there is nothing to wait for.
    var hasArrived: Bool = true
    /// How many times he has been tapped: each new number is a startled hop and a blink.
    var pokes: Int = 0
    /// How many times the stage has asked him to do his mood's beat again (a second answer while he is still presenting).
    var beats: Int = 0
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

/// The whole character, drawn in one place from scalars: the plain upright mark, the strands to what he holds (or hanging loose
/// when his hands are empty), and the light of his eye. The stage gives it a pose and never asks it about layout.
///
/// One canvas, only as big as the strands can reach. His body language runs on a rig (`GuideRig`) whose clock is only running
/// while something moves: at rest the only thing animating is the float.
struct GuideFigure: View {
    let pose: GuideFigurePose

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rig = GuideRig()
    /// The rig's clock is running: something is moving, or about to.
    @State private var isRunning = false
    @State private var isFloating = false
    @State private var isHere: Bool
    @State private var isSetUp = false

    /// How far he rises and falls, and how long one way takes: Ask Spine's float.
    private static let floatDistance: CGFloat = 4
    private static let floatPeriod = 2.4

    init(pose: GuideFigurePose) {
        self.pose = pose
        _isHere = State(initialValue: pose.hasArrived)
    }

    var body: some View {
        GeometryReader { proxy in
            GuideFloat(lift: isFloating ? -Self.floatDistance : 0) { lift in
                figure(lift: lift, bounds: proxy.size)
            }
            .animation(
                reduceMotion ? nil : .easeInOut(duration: Self.floatPeriod).repeatForever(autoreverses: true),
                value: isFloating
            )
        }
        .offset(y: isHere ? 0 : -(pose.mark.maxY + 40))
        .opacity(isHere ? 1 : 0)
        .animation(reduceMotion ? nil : .spring(duration: 0.6, bounce: 0.1), value: isHere)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { setUp() }
        .onChange(of: reduceMotion) { _, reduce in
            rig.reduce = reduce
            isFloating = !reduce
            wake()
        }
        .onChange(of: pose.grips.map(\.id)) { _, _ in regrip() }
        .onChange(of: pose.mood) { _, _ in setMood() }
        .onChange(of: pose.pokes) { _, _ in
            rig.poke()
            wake()
        }
        .onChange(of: pose.beats) { _, _ in
            rig.replay()
            wake()
        }
        .onChange(of: pose.hasArrived) { _, arrived in
            if arrived { arrive() }
        }
        .task(id: isRunning) { await settle() }
        .task(id: pose.mood == .resting) { await idle() }
    }

    // MARK: Drawing

    /// The canvas: everything the strands can reach, and nothing else.
    private func figure(lift: CGFloat, bounds: CGSize) -> some View {
        let box = region(bounds: bounds)
        return TimelineView(.animation(paused: !isRunning)) { timeline in
            Canvas { context, _ in
                // Read so the canvas is drawn again on every tick of the clock.
                _ = timeline.date
                if isRunning {
                    rig.place(pose.grips, mark: pose.mark)
                    rig.advance()
                } else {
                    rig.place(pose.grips, mark: pose.mark)
                    rig.pause()
                }
                GuideFigureDrawing.draw(rig: rig, mark: pose.mark, lift: lift, origin: box.origin, in: &context)
            }
            .frame(width: box.width, height: box.height)
            .position(x: box.midX, y: box.midY)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The mark, what he holds, where empty hands hang, and (while he reaches) the way down to the foot of the stage; with room
    /// for a hop, a tilt and a strand's bow.
    private func region(bounds: CGSize) -> CGRect {
        let mark = pose.mark
        var box = mark.union(CGRect(x: mark.midX - 40, y: mark.minY, width: 80, height: mark.height + 130))
        for grip in pose.grips { box = box.union(grip.rect) }
        for strand in rig.strands where strand.isLeaving { box = box.union(strand.grip.rect) }
        box = box.insetBy(dx: -70, dy: -34)
        if pose.mood == .working || rig.isReaching { box.size.height = max(box.height, bounds.height - box.minY) }
        return box
    }

    // MARK: What happens

    private func setUp() {
        guard !isSetUp else { return }
        isSetUp = true
        rig.reduce = reduceMotion
        isFloating = !reduceMotion
        if !pose.hasArrived {
            isHere = reduceMotion
            rig.setAwake(false, delay: 0)
        }
        rig.regrip(pose.grips)
        if pose.grips.isEmpty { rig.startLoose() }
        rig.setMood(pose.mood, hold: hold)
        wake()
    }

    private var hold: GuideHold {
        switch pose.grips.first?.shape {
        case .card?: .card
        case .poster?: .row
        case nil: .empty
        }
    }

    private func regrip() {
        rig.regrip(pose.grips)
        wake()
    }

    private func setMood() {
        rig.setMood(pose.mood, hold: hold)
        wake()
    }

    /// He comes in from above the top edge, and his light comes up as he lands.
    private func arrive() {
        isHere = true
        rig.setAwake(true, delay: reduceMotion ? 0 : 0.25)
        wake()
    }

    private func wake() {
        isRunning = true
    }

    /// Stops the clock once nothing moves, so at rest only the float is running.
    private func settle() async {
        guard isRunning else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            if rig.isSettled {
                isRunning = false
                return
            }
        }
    }

    /// His resting life: a blink, a glance to the right, a double blink, once every 4.8 s. The clock only runs for each.
    private func idle() async {
        guard pose.mood == .resting, !reduceMotion else { return }
        let steps: [(Double, () -> Void)] = [
            (1.7, { rig.blink() }),
            (0.7, { rig.glance(0.7, 0, hold: 0.9) }),
            (1.2, { rig.blink() }),
            (0.25, { rig.blink() }),
            (0.95, {}),
        ]
        while !Task.isCancelled {
            for (wait, action) in steps {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                action()
                wake()
            }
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
