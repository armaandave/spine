import SwiftUI

/// The title page's bottom bar while AI is on: its rail of buttons, and Spine in a circle at the left. A tap draws the
/// buttons into Spine, and opens the chat about this title.
struct SpineDock<Rail: View>: View {
    @State private var width: CGFloat = 0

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
                SpineOutlineShape()
                    .fill(.white, style: FillStyle(eoFill: true))
                    .frame(width: SpineDockLayout.markHeight * SpineOutline.aspectRatio, height: SpineDockLayout.markHeight)
                    .opacity(model.isOut(of: refID) ? 0 : SpineDockLayout.markOpacity)
                    .frame(width: RailPull.circleSize, height: RailPull.circleSize)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.clear.interactive(), in: .circle)
            .accessibilityLabel("Ask Spine")
            .accessibilityHint("Opens a chat about this title")
            .accessibilityIdentifier("media-detail.ask-spine")
            .padding(.leading, SpineDockLayout.margin)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: isPulledIn)
    }
}

/// Where Spine's circle is on the page, for the bar that draws it and the chat that takes Spine from there.
enum SpineDockLayout {
    static let margin: CGFloat = 16
    static let bottomPadding: CGFloat = 8
    static let markHeight: CGFloat = 30
    static let markOpacity = 0.9
    static let centerX = margin + RailPull.circleSize / 2
    /// Up from the bottom of the page's safe area.
    static let centerY = bottomPadding + RailPull.circleSize / 2
}
