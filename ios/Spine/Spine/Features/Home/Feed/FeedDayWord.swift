import SwiftUI

/// A day's word ("Today", "Yesterday", "Monday", "Nov 18") in the display type, standing alone: no rule and no line to it,
/// only the cord running past on the left.
struct FeedDayWord: View {
    let label: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            FeedRowLines()
            Text(label)
                .font(HomePlastinate.Display.font(size: HomePlastinate.Text.dayWordSize))
                .tracking(HomePlastinate.Text.dayWordTracking)
                .foregroundStyle(HomePlastinate.Ink.bone)
                .lineLimit(1)
                .frame(height: HomePlastinate.Text.dayWordLine)
                .padding(.leading, HomeSectionSpec.contentLeft)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
