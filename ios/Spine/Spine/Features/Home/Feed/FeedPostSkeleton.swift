import SwiftUI

/// A post's place while the feed loads: a quiet glass rail with a few soft bars inside it, a poster's shape exactly as
/// tall as them (as a post's art is), and the post's own spacing under it. Still, so waiting costs nothing to draw. The
/// cord runs past it on the left (it is drawn over the page top, which holds the skeleton). Home shows four.
struct FeedPostSkeleton: View {
    private static let fill = Color.white.opacity(0.07)
    private static let bar = Color.white.opacity(0.09)

    /// The bars' column: an author line, a title line, a marks line and a line of words.
    private static let textHeight = HomeFeedSpec.authorHeight + HomeFeedSpec.titleTop + HomeFeedSpec.titleLine
        + HomeFeedSpec.marksTop + HomeFeedSpec.marksHeight + HomeFeedSpec.detailsTop + HomeFeedSpec.textLine

    var body: some View {
        let poster = CGSize(width: (Self.textHeight * HomeFeedSpec.posterAspect).rounded(), height: Self.textHeight)
        let pad = HomeFeedSpec.railPadding
        let padY = HomeFeedSpec.railPaddingY
        HStack(alignment: .top, spacing: HomeFeedSpec.textGap) {
            RoundedRectangle(cornerRadius: HomeFeedSpec.posterRadius, style: .continuous)
                .fill(Self.fill)
                .frame(width: poster.width, height: poster.height)
            VStack(alignment: .leading, spacing: 0) {
                skeletonBar(width: 84, height: 9)
                    .frame(height: HomeFeedSpec.authorHeight, alignment: .leading)
                skeletonBar(width: 150, height: 13)
                    .frame(height: HomeFeedSpec.titleLine, alignment: .leading)
                    .padding(.top, HomeFeedSpec.titleTop)
                skeletonBar(width: 96, height: 10)
                    .frame(height: HomeFeedSpec.marksHeight, alignment: .leading)
                    .padding(.top, HomeFeedSpec.marksTop)
                skeletonBar(width: 170, height: 9)
                    .frame(height: HomeFeedSpec.textLine, alignment: .leading)
                    .padding(.top, HomeFeedSpec.detailsTop)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, pad)
        .padding(.vertical, padY)
        .frame(height: poster.height + 2 * padY, alignment: .top)
        .background { GlassRailSurface() }
        .padding(.leading, HomeFeedSpec.railLeft)
        .padding(.trailing, HomeFeedSpec.railRightInset)
        .frame(height: poster.height + 2 * padY + HomeFeedSpec.postGap, alignment: .top)
        .accessibilityHidden(true)
    }

    private func skeletonBar(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(Self.bar)
            .frame(width: width, height: height)
    }
}
