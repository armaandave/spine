import CoreGraphics
import SwiftUI
import UIKit

/// Where the figure and what he holds go on the stage, worked out from one number, `small`: 0 with the keyboard down, 1 with it
/// up, and between while it moves. The stage's space starts at the top of the screen, where the status bar is.
///
/// The figure floats under the status bar. What he holds hangs under him on strands, in the room that is left once his words
/// have theirs. With the keyboard up the figure comes down to a small mark and what he holds to a small row of posters.
struct GuideStageGeometry: Equatable {
    /// The stage, including the safe area at its top.
    let size: CGSize
    /// The height of the status bar and the island.
    let safeTop: CGFloat
    let small: CGFloat

    /// The mark as big as Ask Spine's, and as small as Ask Spine's once the keyboard is up.
    static let bigMarkHeight: CGFloat = HomeHeaderLayout.markHeight * OpenPose.markScale
    static let smallMarkHeight: CGFloat = 27
    /// What the words under what he holds take at most: what they said, his line at its usual size on three lines, and the gaps.
    static let wordsReserve: CGFloat = {
        let said = UIFont.preferredFont(forTextStyle: .subheadline).lineHeight
        let line = UIFontMetrics(forTextStyle: .title3).scaledValue(for: 20) * 1.2 + 3
        // Three lines at the usual size, or four of the smaller one a long line is set in.
        let small = UIFontMetrics(forTextStyle: .title3).scaledValue(for: 17) * 1.2 + 3
        return said + 8 + max(3 * line.rounded(.up), 4 * small.rounded(.up)) + 20
    }()

    private var clamped: CGFloat { min(max(small, 0), 1) }

    var markHeight: CGFloat {
        Self.bigMarkHeight + (Self.smallMarkHeight - Self.bigMarkHeight) * clamped
    }

    /// The logo's box: centred, a little under the status bar.
    var mark: CGRect {
        let width = markHeight * OpenPose.logoBox.width / OpenPose.logoBox.height
        return CGRect(x: (size.width - width) / 2, y: safeTop + 10 - 6 * clamped, width: width, height: markHeight)
    }

    /// From the mark's foot to the top of what he holds: room for the strands to bow, which is more as he is bigger.
    var strandDrop: CGFloat { markHeight * 0.5 + 14 }

    var heldTop: CGFloat { mark.maxY + strandDrop }

    /// The middle of the free stage, between the foot of the mark and the bottom of the stage. What he holds is centred on it,
    /// so the strands grow long through the top half and his words land nearer the thumb.
    var freeMiddle: CGFloat { mark.maxY + (size.height - mark.maxY) / 2 }

    /// What he holds, centred on `freeMiddle`: the room goes as far as the strands' top above the middle, and as far as his
    /// words need below it, and the thing takes no more than the smaller side twice over.
    var heldRoom: CGSize {
        let above = freeMiddle - heldTop
        let below = size.height - Self.wordsReserve - 8 - freeMiddle
        return CGSize(width: size.width, height: max(2 * min(above, below), 0))
    }
}

/// One number on its way, for views worked out from it on every frame it moves.
struct GuideSmall<Content: View>: View, Animatable {
    var value: CGFloat
    @ViewBuilder let content: (CGFloat) -> Content

    var animatableData: CGFloat {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        content(value)
    }
}
