import SketchedSpine
import SwiftUI

/// The list he holds: the app's own glass list card, with the posters that just changed wearing a plain white ring (one
/// about to leave is dimmed too) and the strip brought to the first of them when it would stand off the card's end. A tap
/// opens the list.
struct GuideListView: View {
    let held: GuideList
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open
    /// The card's own size, before it is made to fit the room it is given.
    @State private var natural = CGSize.zero

    var body: some View {
        let width = context.area.width
        let scale = GuideHeldLayout.scale(toFit: natural, in: context.area)
        let id = "\(context.turnID)-list"
        GuideHeld(guide: context.guide, id: id) {
            Button { open(.route(.list(id: held.list.id))) } label: {
                CustomListRail(list: held.list, marks: marks(width: width))
                    // A change that waits for the green check is pale until it is saved.
                    .modifier(PaleLook(isPale: context.state == .waiting, delay: 0))
                    .frame(width: width)
                    // The strip would take all the height it is offered; the card is as tall as what it says.
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { natural = $0 }
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(
                        width: width * scale, height: natural.height > 0 ? natural.height * scale : nil,
                        alignment: .topLeading
                    )
            }
            .buttonStyle(CustomListRailButtonStyle())
            .accessibilityLabel(spokenLabel)
            .accessibilityHint("Opens list")
        }
        .guideHold(id, grips: GuideHeldLayout.cornerGrips)
        .frame(width: context.area.width, height: context.area.height, alignment: .bottom)
    }

    /// The ring on what changed, the dimming on what leaves, and the strip's start when the change is off its end.
    private func marks(width: CGFloat) -> CustomListRailMarks {
        let changed = Set(held.ringed).union(held.removed)
        let items = held.list.previewItems ?? []
        let positions = items.indices.filter { items[$0].ref.itemId.map(changed.contains) ?? false }
        return CustomListRailMarks(
            ringed: changed,
            dimmed: Set(held.removed),
            scrollTo: GuideListPlan.scrollTarget(changed: positions, width: width),
            isHeld: true
        )
    }

    /// What VoiceOver says: the list as its own rail says it, then which titles on it are marked.
    private var spokenLabel: String {
        let items = held.list.previewItems ?? []
        func names(_ ids: [Int]) -> String? {
            let found = items.filter { $0.ref.itemId.map(ids.contains) ?? false }.map(\.displayTitle)
            return found.isEmpty ? nil : found.formatted(.list(type: .and))
        }
        return [
            held.list.railAccessibilityLabel,
            names(held.ringed.filter { !held.removed.contains($0) }).map { "\($0) marked" },
            names(held.removed).map { "\($0) going off the list" },
        ].compactMap { $0 }.joined(separator: ", ")
    }
}
