import SwiftUI

/// A day's label ("Today", "Yesterday", "Monday", "Nov 18") in small caps like the counts under the headings, standing
/// alone: no rule and no line to it, only the cord running past on the left.
struct FeedDayWord: View {
    let label: String
    /// Where the row starts under the page top's bottom edge (the cord's fibres run on from it).
    var cordTop: CGFloat = 0

    var body: some View {
        ZStack(alignment: .topLeading) {
            FeedRowLines(top: cordTop)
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
