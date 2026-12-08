import CoreGraphics
import Foundation
import SwiftUI

/// "Word rises" (round 6, then the logo alone): how Home's top looks at every moment of a tile opening, as pure functions of
/// one open progress `p` (0 closed, 1 open) and, for the carousel, one continuous position `c` (an integer is a title
/// centered). The header, the posters, the strands and the spine are all drawn from these, so they cannot drift apart. The
/// spine's flight off the screen has a progress of its own, `q`.
///
/// The header is only the mark while a tile is open: "H", "me", the date and the profile picture fade out in place and the
/// mark rises, grows and centers (it never fades), with Close alone at the right, level with it. The posters ride from their
/// closed-row places into a carousel that hangs on strands from the mark's prongs, the other tile's posters are reeled
/// into their own wing prong, and everything runs backwards on close.
///
/// Every place is in the page's coordinates (x across the screen, y down from the top of Home's content). The design's
/// own numbers are screen coordinates at 430 pt, so they are turned into page y by the status bar's height (`topInset`).
nonisolated enum OpenPose {
    // MARK: Numbers of the design

    /// The mark's size when open, as a share of its size in the word (about 62 pt tall at 430 pt, where it is 66 in the
    /// word), and where its top sits on screen: well under the status bar and the Dynamic Island.
    static let markScale: CGFloat = 0.95
    static let markTopScreen: CGFloat = 80
    /// The top of the Close button, on screen: level with the middle of the open mark.
    static var chromeTopScreen: CGFloat {
        markTopScreen + (HomeHeaderLayout.markHeight * markScale - TileGeometry.closeSize) / 2
    }
    /// Where the open tile starts on screen: its posters are 70 pt below it, so the centered one's top is at 218 and its foot
    /// at 398, with room for the strands between the mark and the posters.
    static let sectionTopScreen: CGFloat = 148
    /// The Close button sits this far above the open tile's own top (the section's local y).
    static var chromeTopLocal: CGFloat { chromeTopScreen - sectionTopScreen }

    /// The carousel: the neighbors are 128 pt from the center, each further one 82 more, up to 3.4 places out; a poster
    /// is 1 / (1 + 0.26 * its distance) of its size, darkened up to half, and gone by 3.4 places out.
    static let neighborStep: CGFloat = 128
    static let farStep: CGFloat = 82
    static let farSpan: CGFloat = 3.4
    static let sizePerPlace: CGFloat = 0.26
    static let maxDim: Double = 0.5
    static let dimPerPlace: Double = 0.38
    static let fadeFrom: CGFloat = 2.5
    static let fadeSpan: CGFloat = 0.9
    /// Poses are worked out for at most this far from the center.
    static let reach: CGFloat = 3.6

    /// How far from the center (in places) a strand has slid all the way to a wing prong, and how far its first stretch
    /// leans out from straight down at that point (radians).
    static let originReach: CGFloat = 0.8
    static let lean: Double = 0.78

    /// A poster of the other tile, reeled into its wing prong, shrinks to this.
    static let reeledScale: CGFloat = 0.1
    static let posterFrame = CGSize(width: 120, height: 180)

    // MARK: Helpers

    static func clamp(_ v: CGFloat, _ lo: CGFloat = 0, _ hi: CGFloat = 1) -> CGFloat {
        min(max(v, lo), hi)
    }

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    static func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: lerp(a.x, b.x, t), y: lerp(a.y, b.y, t))
    }

    /// Cubic in-out.
    static func ease(_ t: CGFloat) -> CGFloat {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    // MARK: Sub-progress

    /// The header's (word, date, picture, the room it takes).
    static func headerProgress(_ p: CGFloat) -> CGFloat { ease(clamp(p / 0.8)) }
    /// How much of the open tile's own title, the Close button and the panel has come in.
    static func chromeOpacity(_ p: CGFloat) -> Double { Double(clamp((p - 0.5) / 0.4)) }
    /// The closed row's headings and counts leave fast.
    static func headingOpacity(_ p: CGFloat) -> Double { Double(1 - clamp(headerProgress(p) * 3)) }
    /// A poster's own progress, `delay` after the start.
    static func posterProgress(_ p: CGFloat, delay: CGFloat) -> CGFloat { ease(clamp((p - delay) / 0.73)) }
    /// How long a poster waits to set out: the centered one first, then one more 0.09 for each place away, up to three.
    static func delay(distance: CGFloat) -> CGFloat { 0.09 * min(abs(distance), 3) }
    /// The other tile's posters all set out at once, a little after the start.
    static let reelDelay: CGFloat = 0.04

    // MARK: The header

    /// The header at progress `p`: where the mark is (the word and the date only fade, in place), and how tall the header is.
    struct Header: Equatable {
        /// The mark's box (its logo's own 710 x 803 units, scaled).
        var markRect: CGRect
        /// The mark's size as a share of its size in the word.
        var scale: CGFloat
        /// The header's height, which is the room above the tile.
        var height: CGFloat
    }

    /// `lock` is where the mark is held as the page scrolls (`MarkLock`), if it is: the closed header's mark is there.
    static func header(p: CGFloat, layout: HomeHeaderLayout, lock: MarkLock.Pose? = nil) -> Header {
        let e = headerProgress(p)
        let rest = lock?.markRect(layout: layout) ?? layout.markRect
        let restScale = lock?.scale ?? 1
        let scale = lerp(restScale, markScale, e)
        let size = CGSize(width: layout.markRect.width * scale, height: layout.markRect.height * scale)
        let top = lerp(rest.minY, markTopScreen - layout.topInset, e)
        let left = lerp(rest.minX, layout.centerX - layout.markRect.width * markScale / 2, e)
        return Header(
            markRect: CGRect(origin: CGPoint(x: left, y: top), size: size),
            scale: scale,
            height: lerp(layout.restHeight, layout.openHeight, e)
        )
    }

    /// A point of the word's mark (a prong's tip) where the header has taken it.
    static func mapped(_ point: CGPoint, header: Header, layout: HomeHeaderLayout) -> CGPoint {
        CGPoint(
            x: header.markRect.minX + (point.x - layout.markRect.minX) * header.scale,
            y: header.markRect.minY + (point.y - layout.markRect.minY) * header.scale
        )
    }

    /// The section's height as the tile opens: 140 closed, 410 open.
    static func sectionHeight(p: CGFloat) -> CGFloat {
        lerp(TileGeometry.closedHeight, HomeDesign.Metric.tileOpenHeight, headerProgress(p))
    }

    /// How far everything under the section has moved from where it is with the tile closed: the header's room and the
    /// section's, together.
    static func pageShift(p: CGFloat, layout: HomeHeaderLayout) -> CGFloat {
        header(p: p, layout: layout).height + sectionHeight(p: p) - layout.restHeight - TileGeometry.closedHeight
    }

    // MARK: The carousel when open

    static func sign(_ d: CGFloat) -> CGFloat { d < 0 ? -1 : 1 }

    /// A poster `d` places from the center: its center's x.
    static func x(d: CGFloat, centerX: CGFloat) -> CGFloat {
        let a = min(abs(d), farSpan)
        return centerX + sign(d) * (a <= 1 ? neighborStep * a : neighborStep + farStep * (a - 1))
    }

    static func scale(d: CGFloat) -> CGFloat { 1 / (1 + sizePerPlace * abs(d)) }

    static func dim(d: CGFloat) -> Double { min(maxDim, dimPerPlace * Double(min(abs(d), 1.4))) }

    static func opacity(d: CGFloat) -> Double { Double(clamp(1 - (abs(d) - fadeFrom) / fadeSpan)) }

    /// The top center of a poster `d` places from the center, with the carousel open: its foot is 378 on screen.
    static func openTop(d: CGFloat, layout: HomeHeaderLayout) -> CGPoint {
        let d = clamp(d, -reach, reach)
        let foot = sectionTopScreen + TileGeometry.top + posterFrame.height - layout.topInset
        return CGPoint(x: x(d: d, centerX: layout.centerX), y: foot - posterFrame.height * scale(d: d))
    }

    /// Where a poster of the closed row is.
    struct Closed: Equatable {
        /// The poster's top center, and its scale (of its 120 x 180 frame), opacity and the black laid over it (the closed
        /// row's outer places are darker).
        var top: CGPoint
        var scale: CGFloat
        var opacity: Double
        var dim: Double = 0
    }

    /// A poster of a tile at progress `p`.
    struct Poster: Equatable {
        /// Its own progress, 0 to 1.
        var along: CGFloat
        var top: CGPoint
        var scale: CGFloat
        var opacity: Double
        var dim: Double
    }

    /// A poster `d` places from the carousel's center (`active`: its tile is the open one) at progress `p`. The open tile's
    /// posters go from the closed row to their places in the carousel, each after its own delay; the other tile's posters
    /// go to its wing prong (`wing`, where the header has taken it), shrinking and fading as they go.
    static func poster(
        p: CGFloat, d: CGFloat, active: Bool, closed: Closed, wing: CGPoint, layout: HomeHeaderLayout
    ) -> Poster {
        if active {
            let e = posterProgress(p, delay: delay(distance: d))
            let open = openTop(d: d, layout: layout)
            let clamped = clamp(d, -reach, reach)
            return Poster(
                along: e,
                top: mix(closed.top, open, e),
                scale: lerp(closed.scale, scale(d: clamped), e),
                opacity: closed.opacity + (opacity(d: clamped) - closed.opacity) * Double(e),
                dim: closed.dim + (dim(d: clamped) - closed.dim) * Double(e)
            )
        }
        let e = posterProgress(p, delay: reelDelay)
        return Poster(
            along: e,
            top: mix(closed.top, wing, e),
            scale: lerp(closed.scale, reeledScale, e),
            opacity: closed.opacity * Double(1 - clamp(e * 1.6)),
            dim: closed.dim * Double(1 - e)
        )
    }

    // MARK: Strands

    /// The path a strand's start travels, inside the mark's fill (in the logo's own units, the right half; the left is its
    /// mirror): up the tail from its tip, across the body under the opening, and out along the wing to the prong. The strands
    /// are drawn behind the mark, so a start on this path is always under it and the line comes out of the mark's edge, never
    /// out of the empty space between the tail and a wing.
    /// It starts where the tail's strands start (3 pt above its tip) and ends where the wings' do (2 pt above theirs).
    static let originPath: [CGPoint] = [
        CGPoint(x: 0, y: HomeHeaderLayout.logoBottom - 3 / HomeHeaderLayout.unit),
        CGPoint(x: 0, y: 760),
        CGPoint(x: 100, y: 610),
        CGPoint(x: 318, y: 640 - 2 / HomeHeaderLayout.unit),
    ]

    /// The mark's own box in its logo's units, for mapping a point of it onto the page.
    static let logoBox = CGRect(x: -355, y: 72, width: 710, height: 803)

    /// The start of the strand for a poster `share` (-1 to 1, left to right) of the way from the tail to a wing, in the logo's
    /// units: that share of the path's length from the tail along `originPath`, to the left or the right.
    static func originLogo(share: CGFloat) -> CGPoint {
        let side: CGFloat = share < 0 ? -1 : 1
        let points = originPath
        let lengths = zip(points, points.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
        var along = min(abs(share), 1) * lengths.reduce(0, +)
        for (index, length) in lengths.enumerated() {
            if along <= length || index == lengths.count - 1 {
                let t = length > 0 ? min(along / length, 1) : 0
                let a = points[index], b = points[index + 1]
                return CGPoint(x: side * (a.x + (b.x - a.x) * t), y: a.y + (b.y - a.y) * t)
            }
            along -= length
        }
        return points[0]
    }

    /// A point of the mark in its logo's own units, on the page.
    static func markPoint(_ logo: CGPoint, header: Header) -> CGPoint {
        let k = header.markRect.width / logoBox.width
        return CGPoint(x: header.markRect.midX + logo.x * k, y: header.markRect.minY + (logo.y - logoBox.minY) * k)
    }

    /// Where a strand leaves the mark for a poster `d` places from the center: from the tail for the centered one, sliding
    /// toward the left or right wing as the poster goes to one side (always under the mark's fill, along `originPath`), and
    /// the direction it leaves in: straight down for the centered one, leaning out as it goes.
    static func origin(d: CGFloat, header: Header) -> (point: CGPoint, angle: Double) {
        let t = clamp(d / originReach, -1, 1)
        return (markPoint(originLogo(share: t), header: header), Double.pi / 2 - Double(t) * lean)
    }

    /// The cubic from `from`, leaving at `angle`, to `to`, arriving straight down; control lengths 0.42 of the distance. The
    /// curve starts `inside` points back along its own direction, under the prong.
    static func cubic(from: CGPoint, angle: Double, to: CGPoint, inside: CGFloat) -> HomeLine {
        let length = hypot(to.x - from.x, to.y - from.y) * HomeLineGeometry.controlShare
        let direction = CGPoint(x: CGFloat(cos(angle)), y: CGFloat(sin(angle)))
        return HomeLine(
            start: CGPoint(x: from.x - direction.x * inside, y: from.y - direction.y * inside),
            control1: CGPoint(x: from.x + direction.x * length, y: from.y + direction.y * length),
            control2: CGPoint(x: to.x, y: to.y - length),
            end: to,
            width: 0.75,
            opacity: 0
        )
    }

    /// The strand of an open-tile poster `d` places from the center, when the poster has gone `along` of its way from
    /// `closed` (the strand it hangs on in the closed row, drawn with its own look) to the open one, which ends at `end`.
    static func carouselStrand(
        d: CGFloat, along e: CGFloat, closed: HomeLine, closedOpacity: Double, end: CGPoint,
        header: Header, inside: CGFloat
    ) -> HomeLine {
        let clamped = clamp(d, -reach, reach)
        let origin = origin(d: clamped, header: header)
        let open = cubic(from: origin.point, angle: origin.angle, to: end, inside: inside)
        let centered = max(0, 1 - abs(clamped)) * e
        let openOpacity = (0.4 + 0.45 * Double(max(0, 1 - abs(clamped) / 1.6))) * opacity(d: clamped)
        return HomeLine(
            start: mix(closed.start, open.start, e),
            control1: mix(closed.control1, open.control1, e),
            control2: mix(closed.control2, open.control2, e),
            end: mix(closed.end, end, e),
            width: lerp(closed.width, 0.75 + 0.3 * centered, e),
            opacity: closedOpacity + (openOpacity - closedOpacity) * Double(e)
        )
    }

    /// The strand of a poster of the other tile: its closed strand shortens into the wing prong as the poster is reeled in.
    static func reeledStrand(along e: CGFloat, closed: HomeLine, wing: CGPoint) -> HomeLine {
        HomeLine(
            start: mix(closed.start, wing, e),
            control1: mix(closed.control1, wing, e),
            control2: mix(closed.control2, wing, e),
            end: mix(closed.end, wing, e),
            width: closed.width,
            opacity: closed.opacity * Double(1 - e)
        )
    }

    // MARK: The spine

    // As a tile opens the spine is pulled off the left of the screen by the end of its bend, where its straight down the left
    // edge starts. All above it lets go of the mark, slides down its own line and shoots off after it. The straight part stays
    // beside Up next and the feed, and runs off the screen there in one wide curve. It is one spine all the way, and a close
    // plays it backwards. All of it is worked out from its own progress `q` (0 whole, 1 gone), because it leaves faster than it
    // comes back (`TileMotion.spineFlight`).

    /// How far (points) the end of its bend has been pulled out of its place: off the screen, and then up, as the closed row's
    /// headings above it get out of the way.
    static func spinePull(_ q: CGFloat) -> CGVector {
        CGVector(dx: -100 * ease(clamp(q / 0.75)), dy: -50 * ease(q * q))
    }

    /// How much of all above it (a share of its length) has been wound up out there by now, faster and faster: the pull alone
    /// doesn't bring its free end off the screen.
    static func spineReel(_ q: CGFloat) -> CGFloat { 0.85 * pow(clamp((q - 0.4) / 0.6), 1.75) }

    /// How far (points) its free end swings out on the way.
    static func spineWhip(_ q: CGFloat) -> CGFloat { 24 * 16 * q * q * (1 - q) * (1 - q) }
}

/// How long an open or a close takes, and its curve: one linear sweep of `p`, whose parts (`OpenPose`) ease themselves. The
/// header, the posters and the strands all run on this one animation, so they always agree.
extension TileMotion {
    static let openDuration = 0.75

    /// A swipe's open (`swiped`) sweeps `swipeOpenSpeed` times as fast.
    static func openProgress(swiped: Bool = false, reduceMotion: Bool) -> Animation {
        guard !reduceMotion else { return HomeDesign.Motion.reduced }
        return .linear(duration: swiped ? openDuration / swipeOpenSpeed : openDuration)
    }

    /// The part of the spine that leaves is off the screen this long after a tile starts to open, as the tile's words come in,
    /// and takes this long to come back.
    static let spineLeaves = 0.3
    static let spineReturns = 0.65

    /// One linear sweep of the spine's own progress (`OpenPose.spinePull` and the others): out from the moment a tile opens,
    /// and back so that it reaches the mark as the close ends.
    static func spineFlight(opening: Bool, swiped: Bool, reduceMotion: Bool) -> Animation {
        guard !reduceMotion else { return HomeDesign.Motion.reduced }
        guard opening else { return .linear(duration: spineReturns).delay(openDuration - spineReturns) }
        return .linear(duration: swiped ? spineLeaves / swipeOpenSpeed : spineLeaves)
    }
}
