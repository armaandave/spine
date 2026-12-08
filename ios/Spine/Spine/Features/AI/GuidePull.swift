import CoreGraphics

/// How the page follows a finger that pulls it down or up, and when letting go turns it. Plain arithmetic, so it can be
/// tried without a screen.
enum GuidePull {
    /// What he holds and his words go this much of the finger's way.
    static let follow: CGFloat = 0.55
    /// Letting go after the finger has gone this far turns the page.
    static let commit: CGFloat = 56
    /// A throw that would carry the finger this far turns it too, however little it has gone.
    static let throwDistance: CGFloat = 160
    /// However far the finger goes, the page is never further than this from where it rests.
    static let limit: CGFloat = 140
    /// Where there is no page to go to, the page gives this far and no more.
    static let rubberLimit: CGFloat = 44
    /// The spine climbs this many points for each the page moves, so that it has gone about half a step when letting go
    /// turns the page.
    static let climbPerPoint: CGFloat = 1.56
    /// A finger has to go this far before it is known whether it is pulling up and down.
    static let slop: CGFloat = 10

    /// Where the page is while the finger is `finger` points down (negative: up) from where it began. Toward a page that is
    /// there it follows; where there is none it starts the same and is held back more and more, so it gives but never goes.
    static func offset(forFinger finger: CGFloat, hasPage: Bool) -> CGFloat {
        let moved = finger * follow
        if hasPage { return min(max(moved, -limit), limit) }
        let sign: CGFloat = moved < 0 ? -1 : 1
        return sign * rubberLimit * (1 - exp(-abs(moved) / rubberLimit))
    }

    /// Whether letting go here goes to the page: the finger went far enough, or was thrown. `predicted` is where the finger
    /// would have come to rest.
    static func turns(finger: CGFloat, predicted: CGFloat, hasPage: Bool) -> Bool {
        guard hasPage, finger != 0 else { return false }
        let sign: CGFloat = finger < 0 ? -1 : 1
        return abs(finger) > commit || predicted * sign > throwDistance
    }

    /// How far the spine has climbed for a page that is `offset` points from where it rests, never more than a step.
    static func climb(forOffset offset: CGFloat, step: CGFloat) -> CGFloat {
        min(abs(offset) * climbPerPoint, step)
    }

    /// Whether a finger that has moved by `translation` is pulling up or down rather than across.
    static func isVertical(_ translation: CGSize) -> Bool {
        abs(translation.height) > abs(translation.width) * 1.4
    }
}
