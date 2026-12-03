import CoreGraphics

/// Where the creature and what he holds go on the stage, worked out from the room there is. The stage is the screen
/// above the dialogue, its top edge included: his spine hangs from it.
struct GuideSceneLayout: Equatable {
    /// His head's centre and height in the stage's space.
    let head: CGPoint
    let headHeight: CGFloat
    /// The room between his arms and the dialogue, where what he holds is drawn.
    let held: CGRect

    /// His head is this share of the room above the dialogue, kept between a size that is still a creature on a small
    /// phone and one that is not a monument on a big one.
    static let headShare: CGFloat = 0.17
    static let headRange: ClosedRange<CGFloat> = 60 ... 104

    /// `size` is the stage's, `safeTop` the height of the status bar and the island, and `isCompact` is the keyboard
    /// being up: he is pulled up to a short length of spine and what he holds gets what is left.
    init(size: CGSize, safeTop: CGFloat, isCompact: Bool) {
        let height = min(max(size.height * Self.headShare, Self.headRange.lowerBound), Self.headRange.upperBound)
        // How much of his spine shows between the island and his head: half a head, and a hand's width with the keyboard up.
        let spine = height * (isCompact ? 0.2 : 0.5)
        let centerY = safeTop + spine + height / 2
        head = CGPoint(x: size.width / 2, y: centerY)
        headHeight = height
        // His arms reach a little under half a head below him before they hold anything.
        let top = centerY + height / 2 + height * 0.4
        let bottom = size.height - 6
        held = CGRect(x: 0, y: top, width: size.width, height: max(bottom - top, 0))
    }
}
