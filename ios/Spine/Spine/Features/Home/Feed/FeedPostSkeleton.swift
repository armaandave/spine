import SwiftUI

/// A post's place while the feed loads: a poster-sized quiet shape and a few soft bars where its words will be, with the
/// post's own spacing under it. Still, so waiting costs nothing to draw. The cord runs past it on the left (it is drawn
/// over the page top, which holds the skeleton). Home shows four.
struct FeedPostSkeleton: View {
    private static let fill = Color.white.opacity(0.07)
    private static let bar = Color.white.opacity(0.09)

    var body: some View {
        let poster = HomeFeedSpec.posterSize
        HStack(alignment: .top, spacing: HomeFeedSpec.textGap) {
            RoundedRectangle(cornerRadius: HomeFeedSpec.posterRadius, style: .continuous)
                .fill(Self.fill)
                .frame(width: poster.width, height: poster.height)
            VStack(alignment: .leading, spacing: 0) {
                Rectangle()
                    .fill(HomePlastinate.Ink.rule.opacity(0.5))
                    .frame(height: HomeFeedSpec.ruleHeight)
                skeletonBar(width: 84, height: 9)
                    .frame(height: HomeFeedSpec.authorHeight, alignment: .leading)
                    .padding(.top, HomeFeedSpec.authorTop)
                skeletonBar(width: 150, height: 13)
                    .frame(height: HomeFeedSpec.titleLine, alignment: .leading)
                    .padding(.top, HomeFeedSpec.titleTop)
                skeletonBar(width: 96, height: 10)
                    .frame(height: HomeFeedSpec.marksHeight, alignment: .leading)
                    .padding(.top, HomeFeedSpec.marksTop)
                skeletonBar(width: 190, height: 9)
                    .frame(height: HomeFeedSpec.textLine, alignment: .leading)
                    .padding(.top, HomeFeedSpec.detailsTop)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .padding(.leading, HomeSectionSpec.contentLeft)
        .padding(.trailing, HomeSectionSpec.rightInset)
        .frame(height: poster.height + HomeFeedSpec.postGap, alignment: .top)
        .accessibilityHidden(true)
    }

    private func skeletonBar(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(Self.bar)
            .frame(width: width, height: height)
    }
}
