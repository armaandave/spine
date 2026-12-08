import CoreGraphics

/// Where the creature and what he holds go on the stage, worked out from the room there is and from how tall what he
/// holds is. The stage is the screen above the dialogue box, its top edge included: his spine hangs from it.
///
/// What he holds sits just above the box, and he comes down to meet it: his arms are never stretched. A tall thing leaves
/// him high and small; a low one lets him come lower and bigger, with more spine showing above him; with only words he
/// comes close, in the middle of the room over the box.
struct GuideSceneLayout: Equatable {
    /// His head's centre and height in the stage's space.
    let head: CGPoint
    let headHeight: CGFloat
    /// The room what he holds is drawn in: as high as a thing may be and still leave him a head and arms, down to a short
    /// way above the box. What is drawn there sits at the bottom of it.
    let held: CGRect
    /// The keyboard is up and the layout is the short one.
    let isCompact: Bool

    /// How far above the box what he holds ends.
    static let boxGap: CGFloat = 28
    /// His head is this share of the stage's height, kept between a size that is still a creature on a small phone and
    /// one that is not a monument on a big one.
    static let headShare: CGFloat = 0.17
    static let headRange: ClosedRange<CGFloat> = 60 ... 104
    /// With only words he is bigger and comes close.
    static let closeShare: CGFloat = 0.2
    static let closeRange: ClosedRange<CGFloat> = 80 ... 120

    /// The logo's width against its height.
    private static let markAspect: CGFloat = 710.0 / 803.0
    /// The narrowest he is to a finger.
    private static let narrowestTouch: CGFloat = 44

    /// A touch at `point` is on him: his head, or the spine from the top of the screen down to it.
    func touchesHim(at point: CGPoint) -> Bool {
        let halfWidth = max(headHeight * Self.markAspect, Self.narrowestTouch) / 2
        return abs(point.x - head.x) <= halfWidth && point.y <= head.y + headHeight / 2
    }

    /// Where the top of what he holds is taken to be until it has said: about the height of a row of posters.
    static func typicalHeldTop(for size: CGSize) -> CGFloat {
        size.height - boxGap - 150
    }

    /// `size` is the stage's and `safeTop` the height of the status bar and the island. `isCompact` is the keyboard being
    /// up: he is pulled up to a short length of spine and what he holds gets what is left. `heldTop` is where the top of
    /// what he holds is, in the stage's space; nil means he holds nothing and has only words.
    init(size: CGSize, safeTop: CGFloat, isCompact: Bool, heldTop: CGFloat?) {
        self.isCompact = isCompact
        let spineShare: CGFloat = isCompact ? 0.2 : 0.5
        let minArm: CGFloat = isCompact ? 56 : 80
        let idealArm: CGFloat = isCompact ? 72 : 104
        let natural = min(max(size.height * Self.headShare, Self.headRange.lowerBound), Self.headRange.upperBound)

        // As high as the held room goes: the smallest head he is still a creature at, on its spine, with arms.
        let smallest = max(Self.headRange.lowerBound, natural * 0.72)
        let areaTop = safeTop + smallest * (1 + spineShare) + minArm
        let bottom = size.height - Self.boxGap
        held = CGRect(x: 0, y: areaTop, width: size.width, height: max(bottom - areaTop, 0))

        guard let heldTop else {
            let close = min(max(size.height * Self.closeShare, Self.closeRange.lowerBound), Self.closeRange.upperBound)
            // The middle of the room over the box, a little high: the eye reads the middle of an empty room low.
            let centerY = safeTop + (size.height - safeTop) / 2 - 8
            head = CGPoint(x: size.width / 2, y: max(centerY, safeTop + close / 2 + close * spineShare * 0.5))
            headHeight = close
            return
        }

        // From the island to the top of what he holds: his spine, his head and his arms have to fit in it.
        let room = max(heldTop - safeTop, 0)
        var height = natural
        var arm = room - height * (1 + spineShare)
        if arm >= idealArm {
            // Plenty of room: his arms are their ideal length and the rest of it is spine above him.
            arm = idealArm
        } else if arm < minArm {
            // Not enough: he is smaller, down to the smallest head, and then his arms come in.
            height = max(Self.headRange.lowerBound, min(natural, (room - minArm) / (1 + spineShare)))
            arm = max(room - height * (1 + spineShare), 36)
        }
        let spine = max(room - height - arm, 0)
        head = CGPoint(x: size.width / 2, y: safeTop + spine + height / 2)
        headHeight = height
    }
}
