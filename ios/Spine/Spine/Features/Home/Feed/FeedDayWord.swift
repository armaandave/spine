import SwiftUI

/// A day's label ("Today", "Yesterday", "Monday", "Nov 18") in small caps like the counts under the headings, standing
/// alone: no rule and no line to it, only the cord running past on the left.
struct FeedDayWord: View {
    let label: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            FeedRowLines()
            Text(label)
                .font(HomePlastinate.Text.caps)
                .tracking(HomePlastinate.Text.capsTracking)
                .textCase(.uppercase)
                .foregroundStyle(HomePlastinate.Ink.ink2)
                .lineLimit(1)
                .frame(height: HomePlastinate.Text.dayLabelLine)
                .padding(.leading, HomeSectionSpec.contentLeft)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
