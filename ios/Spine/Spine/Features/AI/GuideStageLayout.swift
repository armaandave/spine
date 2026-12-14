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

/// How the free stage is split between what he holds and his words, worked out in one place: the size his line is set in, how
/// many of its lines show, and the room what he holds is left. The words take what the whole line needs, measured up front, so
/// nothing moves as it types. What he holds is kept at a least size; when the words would push it below that, the line is set
/// smaller, and only when even the smallest size can't fit are its last lines faded out, to be opened with a tap.
struct GuideWordsPlan: Equatable {
    /// The sizes a line is set in, biggest first, and the most lines each takes before the next size is tried. The smallest has
    /// no limit but the room.
    static let steps: [(size: CGFloat, maxLines: Int)] = [(20, 3), (17, 5), (15, .max)]
    /// What a poster of a single title is at least, and of a row, as tall as the poster itself.
    static let titlePoster: CGFloat = 150
    static let rowPoster: CGFloat = 90

    /// The size the line is set in, before Dynamic Type scales it.
    let size: CGFloat
    /// How many lines show; fewer than the line has when it is cut.
    let lines: Int
    /// The last line fades out: the line is cut to fit.
    let isCut: Bool
    /// A tap on the line opens or closes it: it is cut, or it was and has been opened.
    let canExpand: Bool
    /// What he holds is given this much height, centred on `heldCenter`.
    let heldHeight: CGFloat
    let heldCenter: CGFloat
    /// With nothing held, where the words start.
    let wordsTop: CGFloat

    /// - Parameters:
    ///   - minimumHeld: the least room what he holds is given, or nil when he holds nothing.
    ///   - saidHeight: what they said, with its gap, or 0 when nothing was said.
    ///   - lineCount: how many lines the whole line takes at a size.
    ///   - lineHeight: how tall one line is at a size, with the space between lines.
    ///   - expanded: the line has been opened to show all of it, and what he holds gives up the room.
    static func make(
        geometry: GuideStageGeometry, minimumHeld: CGFloat?, saidHeight: CGFloat, expanded: Bool,
        lineCount: (CGFloat) -> Int, lineHeight: (CGFloat) -> CGFloat
    ) -> GuideWordsPlan {
        let small = min(max(geometry.small, 0), 1)
        let bottom = geometry.size.height - 8
        let isHolding = minimumHeld != nil
        let gap: CGFloat = isHolding ? 20 - 8 * small : 0
        let top = geometry.heldTop
        // What the words took before they were measured: the usual look is kept wherever it leaves the least room.
        let usual = GuideStageGeometry.wordsReserve - 20
        let least = minimumHeld ?? 0

        /// What he holds is centred on the middle of the free stage while that leaves the least; under it he moves up.
        func room(words: CGFloat) -> (height: CGFloat, center: CGFloat) {
            let centred = 2 * min(geometry.freeMiddle - top, bottom - gap - words - geometry.freeMiddle)
            if centred >= least, isHolding { return (max(centred, 0), geometry.freeMiddle) }
            let height = bottom - gap - words - top
            // Words taller than the whole free stage (a line opened to read) end at the bottom and go up over what he holds.
            return height >= 0 ? (height, top + height / 2) : (0, bottom - gap - words)
        }
        func plan(
            _ step: (size: CGFloat, maxLines: Int), lines: Int, cut: Bool, words: CGFloat, held: (height: CGFloat, center: CGFloat)
        ) -> GuideWordsPlan {
            GuideWordsPlan(
                size: step.size, lines: lines, isCut: cut && !expanded, canExpand: cut, heldHeight: held.height,
                heldCenter: held.center, wordsTop: min(top + geometry.heldRoom.height * 0.12, bottom - words)
            )
        }

        for (index, step) in steps.enumerated() {
            let total = lineCount(step.size)
            let height = saidHeight + CGFloat(total) * lineHeight(step.size)
            if index < steps.count - 1, total > step.maxLines { continue }
            if isHolding {
                let usually = room(words: max(height, usual))
                if usually.height >= least { return plan(step, lines: total, cut: false, words: height, held: usually) }
                let exactly = room(words: height)
                if exactly.height >= least { return plan(step, lines: total, cut: false, words: height, held: exactly) }
            } else if height <= bottom - top {
                return plan(step, lines: total, cut: false, words: height, held: room(words: height))
            }
            guard index == steps.count - 1 else { continue }
            // Even the smallest does not fit: the lines that do show, the last of them fading out, and the rest when opened.
            let free = bottom - top - gap - least - saidHeight
            let fit = min(max(Int(free / lineHeight(step.size)), 1), total)
            let shown = saidHeight + CGFloat(fit) * lineHeight(step.size)
            let cut = fit < total
            let opened = expanded && cut
            let words = opened ? height : shown
            return plan(step, lines: opened ? total : fit, cut: cut, words: words, held: room(words: words))
        }
        return plan(steps[0], lines: 0, cut: false, words: 0, held: room(words: 0))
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
