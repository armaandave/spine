import SwiftUI

/// The title page's bottom bar while AI is on: its rail of buttons, and Spine in a circle at the left, holding on to each
/// of them. A tap has Spine reel them in, and opens the chat about this title.
struct SpineDock<Rail: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0
    @State private var buttonCount = 0
    /// The arms grow out to the buttons once the page is up.
    @State private var hasReachedOut = false

    private let model: AskSpineModel
    private let refID: MediaRef.ID
    private let onOpen: () -> Void
    private let rail: Rail

    init(model: AskSpineModel, refID: MediaRef.ID, onOpen: @escaping () -> Void, @ViewBuilder rail: () -> Rail) {
        self.model = model
        self.refID = refID
        self.onOpen = onOpen
        self.rail = rail()
    }

    var body: some View {
        let isPulledIn = model.holdsRail(of: refID)
        ZStack(alignment: .bottomLeading) {
            rail
                .environment(\.railPull, RailPull(isIn: isPulledIn, travel: SpineDockLayout.centerX - width / 2))
                .frame(maxWidth: .infinity)

            Button(action: onOpen) {
                // Spine is drawn over the glass, not in here. The fill is too faint to see: it gives the button something
                // to take a tap on.
                Circle()
                    .fill(.white.opacity(0.002))
                    .frame(width: RailPull.circleSize, height: RailPull.circleSize)
            }
            .buttonStyle(.plain)
            .contentShape(Circle())
            .glassEffect(.clear.interactive(), in: .circle)
            .accessibilityLabel("Ask Spine")
            .accessibilityHint("Opens a chat about this title")
            .accessibilityIdentifier("media-detail.ask-spine")
            .padding(.leading, SpineDockLayout.margin)

            // Over both glasses, so nothing comes between Spine and its arms.
            SpineCreature(
                height: SpineRailHold.markHeight,
                arms: arms(isPulledIn: isPulledIn),
                reach: hasReachedOut ? 1 : 0
            )
            .animation(RailPull.animation(isIn: isPulledIn, reduceMotion: reduceMotion), value: isPulledIn)
            .rotationEffect(SpineRailHold.rotation)
            .opacity(model.isOut(of: refID) ? 0 : SpineRailHold.opacity)
            .frame(width: RailPull.circleSize, height: RailPull.circleSize)
            .padding(.leading, SpineDockLayout.margin)
            .allowsHitTesting(false)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onPreferenceChange(RailButtonCountKey.self) { buttonCount = $0 }
        .onChange(of: width > 0 && buttonCount > 0, initial: true) { _, canReach in
            guard canReach else { return }
            withAnimation(reduceMotion ? nil : .spring(duration: 0.8, bounce: 0.12).delay(0.3)) {
                hasReachedOut = true
            }
        }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: isPulledIn)
    }

    private func arms(isPulledIn: Bool) -> [SpineArm] {
        guard width > 0, buttonCount > 0 else { return [] }
        let firstButton = (width - CGFloat(buttonCount - 1) * ActionRail.buttonSize) / 2
        let arms = SpineRailHold.arms(buttonOffsets: (0 ..< buttonCount).map {
            firstButton + CGFloat($0) * ActionRail.buttonSize - SpineDockLayout.centerX
        })
        return isPulledIn ? arms.map { $0.pulledIn(markHeight: SpineRailHold.markHeight) } : arms
    }
}

/// Where Spine's circle is on the page, for the bar that draws it and the chat that takes Spine from there.
enum SpineDockLayout {
    static let margin: CGFloat = 16
    static let bottomPadding: CGFloat = 8
    static let centerX = margin + RailPull.circleSize / 2
    /// Up from the bottom of the page's safe area.
    static let centerY = bottomPadding + RailPull.circleSize / 2
}
