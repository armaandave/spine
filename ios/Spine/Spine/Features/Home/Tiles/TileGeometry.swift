import CoreGraphics
import Foundation
import SwiftUI

/// How one poster of a tile looks and where it sits, relative to its natural place in the carousel's scroll content.
/// The same poster view serves the fan on a closed tile and the carousel on an open one: only this pose changes.
nonisolated struct PosterPose: Equatable {
    /// Moves the poster's center from its natural center (scroll offset at rest).
    var offsetX: CGFloat
    var offsetY: CGFloat
    /// Of the poster's fixed 120 x 180 frame.
    var scale: CGFloat
    var degrees: Double
    /// 1 is untouched. The poster is dimmed by a black overlay of `dim`, not by a filter.
    var brightness: Double
    var opacity: Double
    var z: Double
    /// The corner radius it reads as on screen, whatever its scale.
    var radius: CGFloat = HomeDesign.Metric.posterRadius

    var dim: Double { 1 - brightness }
}

/// A tile's height inside the section, and how it leaves when its sibling opens. Both tiles are as wide as the section
/// and start at its left: the closed row is one strip across the page, split at the seam.
nonisolated struct TileFrame: Equatable {
    var height: CGFloat
    /// The slide-out of the tile that is not open: a shift away from the seam.
    var slide: CGFloat
    var opacity: Double
    var z: Double
    var isOpen: Bool
    var hitTestable: Bool
}

/// The Home tiles' numbers as pure functions of the content width, so they can be tested without a screen. The
/// mock's script is the spec: `fanPose` and `openPose` are its closed and open poses turned into transforms of one
/// natural frame per poster. Coordinates are the section's: the page's content width wide, the 16 pt margins left out,
/// so the screen's middle (where the seam is) is half the content width.
nonisolated enum TileGeometry {
    /// The width the mock is drawn at (a 390 pt phone less two 16 pt margins), used until the section has measured.
    static let referenceContentWidth: CGFloat = 358

    static let posterSize = HomeDesign.Metric.carouselPoster
    /// From one poster's leading edge to the next: the poster and a 14 pt gap.
    static let step = HomeDesign.Metric.carouselStep
    static let spacing = HomeDesign.Metric.carouselStep - HomeDesign.Metric.carouselPoster.width
    static let top = HomeDesign.Metric.carouselTop

    /// Posters mounted while a tile is closed: the three the strip shows.
    static let fanMountedCount = 3
    /// The most posters a tile holds.
    static let maxPosters = 10

    // MARK: Section

    /// The closed row's height: the labels and the strip of posters.
    static let closedHeight = HomeDesign.Metric.tileClosedHeight

    /// The section's height: the row closed, 410 open.
    static func containerHeight(isOpen: Bool) -> CGFloat {
        isOpen ? HomeDesign.Metric.tileOpenHeight : closedHeight
    }

    /// Which side of the seam tile `tile` (0 In progress, 1 Trending) sits on: -1 left, 1 right.
    static func side(tile: Int) -> CGFloat {
        tile == 0 ? -1 : 1
    }

    /// Tile `tile` (0 left, 1 right) while tile `open` is open (nil when none is). The open tile is 410 tall; the
    /// other keeps its place and takes no touches: its posters are reeled into its wing prong by themselves
    /// (`OpenPose.poster`) and its headings fade (`OpenPose.headingOpacity`).
    static func frame(tile: Int, open: Int?) -> TileFrame {
        guard let open else {
            return TileFrame(height: closedHeight, slide: 0, opacity: 1, z: 1, isOpen: false, hitTestable: true)
        }
        if open == tile {
            return TileFrame(
                height: HomeDesign.Metric.tileOpenHeight, slide: 0, opacity: 1, z: 3, isOpen: true, hitTestable: true
            )
        }
        return TileFrame(height: closedHeight, slide: 0, opacity: 1, z: 1, isOpen: false, hitTestable: false)
    }

    // MARK: Carousel layout

    /// The scroll content's leading and trailing margin: the first poster starts here, so it is centered.
    static func carouselPadding(contentWidth: CGFloat) -> CGFloat {
        (contentWidth - posterSize.width) / 2
    }

    /// The center of poster `index` in the tile's coordinates when the carousel rests on the first poster.
    static func naturalCenter(index: Int, contentWidth: CGFloat) -> CGPoint {
        CGPoint(
            x: carouselPadding(contentWidth: contentWidth) + posterSize.width / 2 + CGFloat(index) * step,
            y: top + posterSize.height / 2
        )
    }

    // MARK: Mirror

    /// In progress's row runs right to left: its closed row's later titles run off the left edge, away from the seam, so
    /// its open row holds its list backwards (the first title at the right end) and a finger moving right brings the next
    /// title in. Trending's run left to right, off the right edge, as any carousel's do.
    static func isMirrored(tile: Int) -> Bool {
        tile == 0
    }

    /// The place in tile `tile`'s row, counted from the left, of the title at `position` in its list of `count` (1.5 is
    /// halfway from the second title to the third). The same function turns a place back into a position. An empty row
    /// is at its first place, as the scroll helpers say.
    static func place(tile: Int, position: Double, count: Int) -> Double {
        isMirrored(tile: tile) && count > 0 ? Double(count - 1) - position : position
    }

    /// `place` for a whole title.
    static func place(tile: Int, index: Int, count: Int) -> Int {
        isMirrored(tile: tile) && count > 0 ? count - 1 - index : index
    }

    /// How many places to the right of the title at list position `from` the one at `to` sits in tile `tile`'s row:
    /// negative to the left.
    static func places(tile: Int, from: Double, to: Double) -> CGFloat {
        CGFloat(isMirrored(tile: tile) ? from - to : to - from)
    }

    // MARK: Fan

    /// Which place of the closed row a poster has, counted from the middle outward.
    nonisolated enum FanRole: Equatable {
        /// The place beside the middle.
        case front
        case second
        case third
        /// Waiting at the third place, invisible.
        case hidden

        /// The place in `HomeDesign.Metric.fan`.
        var slot: Int {
            switch self {
            case .front: 0
            case .second: 1
            case .third: 2
            case .hidden: 3
            }
        }
    }

    /// The posters a closed tile shows when it rests on `rest`, from the middle outward: that title beside the middle,
    /// then the one before it, then the one after it (production's order). At the first title the other two are the second
    /// and third; at the last, the two before it (the mirror image).
    static func fanSlots(rest: Int, count: Int) -> (front: Int, second: Int?, third: Int?) {
        guard count > 0 else { return (0, nil, nil) }
        let front = min(max(rest, 0), count - 1)
        let back: [Int]
        if front == 0 {
            back = [1, 2].filter { $0 < count }
        } else if front == count - 1 {
            back = [count - 3, count - 2].filter { $0 >= 0 }
        } else {
            back = [front - 1, front + 1]
        }
        return (front, back.first, back.count > 1 ? back[1] : nil)
    }

    static func fanRole(index: Int, rest: Int, count: Int) -> FanRole {
        let slots = fanSlots(rest: rest, count: count)
        if index == slots.front { return .front }
        if index == slots.second { return .second }
        if index == slots.third { return .third }
        return .hidden
    }

    /// Poster `index` in the strip of tile `tile` resting on `rest`: the `HomeDesign.Metric.fan` frame as a scale, a
    /// rotation and an offset from the natural frame. A closed carousel sits scrolled to `rest`, so the natural frame
    /// is that far to the left.
    static func fanPose(tile: Int, index: Int, rest: Int, count: Int, contentWidth: CGFloat) -> PosterPose {
        let role = fanRole(index: index, rest: rest, count: count)
        let fan = HomeDesign.Metric.fan(index: role.slot, side: side(tile: tile), contentWidth: contentWidth)
        let natural = naturalCenter(index: index, contentWidth: contentWidth)
        return PosterPose(
            offsetX: fan.x + fan.width / 2 - natural.x + scrollX(forIndex: rest),
            offsetY: fan.y + fan.height / 2 - natural.y,
            scale: fan.width / posterSize.width,
            degrees: fan.degrees,
            brightness: fan.brightness,
            opacity: fan.opacity,
            z: fan.z,
            radius: HomeDesign.Metric.stripCorner
        )
    }

    /// The strip resting on the first title.
    static func fanPose(tile: Int, index: Int, contentWidth: CGFloat) -> PosterPose {
        fanPose(tile: tile, index: index, rest: 0, count: maxPosters, contentWidth: contentWidth)
    }

    /// The places from the seam outward that no title fills, which hold a hairline outline: the second and third of
    /// a tile with fewer than three titles (and, with none, the front place holds the offer's glyph).
    static func emptyRoles(count: Int) -> [Int] {
        (1 ... 2).filter { $0 >= count }
    }

    // MARK: Poses

    /// Poster `index` in the open carousel with poster `focus` in the middle: no offset, full size and light for the
    /// focused one, 0.84 and half dark for the rest, the focused one on top.
    static func openPose(index: Int, focus: Int) -> PosterPose {
        let focused = index == focus
        return PosterPose(
            offsetX: 0,
            offsetY: 0,
            scale: focused ? 1 : HomeDesign.Metric.carouselRestScale,
            degrees: 0,
            brightness: focused ? 1 : HomeDesign.Metric.carouselRestBrightness,
            opacity: 1,
            z: 20 - Double(abs(index - focus))
        )
    }

    static func pose(
        tile: Int, index: Int, focus: Int, isOpen: Bool, rest: Int = 0, count: Int = maxPosters, contentWidth: CGFloat
    ) -> PosterPose {
        isOpen
            ? openPose(index: index, focus: focus)
            : fanPose(tile: tile, index: index, rest: rest, count: count, contentWidth: contentWidth)
    }

    /// The radius that reads as `radius` pt once the poster is drawn at `scale`: the mock keeps it while it resizes.
    static func cornerRadius(_ radius: CGFloat, forScale scale: CGFloat) -> CGFloat {
        radius / max(scale, 0.01)
    }

    /// Which poster the carousel is on for a horizontal scroll distance from rest (0 on the first poster, 134 on
    /// the second): the nearest one, kept inside the list.
    static func focusIndex(scrollX: CGFloat, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let nearest = Int((scrollX / step).rounded())
        return min(max(nearest, 0), count - 1)
    }

    /// The same distance in poster units and not rounded: 1.5 is halfway from the second poster to the third. Kept
    /// inside the list, so a rubber-banding scroll reads as the first or last poster.
    static func scrollPosition(scrollX: CGFloat, count: Int) -> Double {
        guard count > 0 else { return 0 }
        return min(max(Double(scrollX / step), 0), Double(count - 1))
    }

    /// The scroll distance that puts poster `index` in the middle.
    static func scrollX(forIndex index: Int) -> CGFloat {
        CGFloat(index) * step
    }

    // MARK: Mounting

    /// A closed tile mounts only the fan's three posters; a tile that is opening, open or closing mounts all.
    static func isMounted(index: Int, rest: Int, count: Int, allMounted: Bool) -> Bool {
        allMounted || fanRole(index: index, rest: rest, count: count) != .hidden
    }

    /// The posters whose images to warm when a tile starts to open: the three nearest to the one it rests on that the
    /// fan does not show, in list order.
    static func openPrefetchIndexes(rest: Int, count: Int) -> [Int] {
        let hidden = (0 ..< max(count, 0)).filter { fanRole(index: $0, rest: rest, count: count) == .hidden }
        let nearest = hidden.sorted { (abs($0 - rest), $0) < (abs($1 - rest), $1) }
        return Array(nearest.prefix(3)).sorted()
    }

    // MARK: Swipe

    /// Where a swipe that began on tile `tile`'s closed row has taken its row, in titles from the first (1.5 is halfway
    /// from the second to the third): the title the tile rests on, moved by the finger's sideways travel on screen and
    /// kept inside the list. The row moves with the finger, so a finger moving left brings Trending's later titles in and
    /// a finger moving right In progress's (`isMirrored`).
    static func swipePosition(tile: Int, rest: Int, travel: CGFloat, count: Int) -> Double {
        guard count > 0 else { return 0 }
        return min(max(Double(rest) + titlesForward(tile: tile, travel), 0), Double(count - 1))
    }

    /// The finger's sideways speed on screen as tile `tile`'s row's, in titles a second (positive toward the later
    /// titles).
    static func swipeSpeed(tile: Int, velocity: CGFloat) -> Double {
        titlesForward(tile: tile, velocity)
    }

    /// A sideways distance (or speed) of the finger on screen, in titles toward tile `tile`'s later ones: the row moves
    /// with the finger, and its later titles are to the right (to the left on a mirrored row).
    private static func titlesForward(tile: Int, _ points: CGFloat) -> Double {
        let titles = Double(points / step)
        return isMirrored(tile: tile) ? titles : -titles
    }

    /// The title the row settles on when the finger lifts at `position` with the row moving at `speed`: the nearest to
    /// where a scroll view's own deceleration would carry it (as the open row's own scrolling does), kept inside the list.
    static func swipeLanding(position: Double, speed: Double, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let reach = position + speed * decelerationReach
        return min(max(Int(reach.rounded()), 0), count - 1)
    }

    /// How far a fling carries a scroll view, in seconds of its speed at the lift: at UIKit's normal deceleration a scroll
    /// keeps 0.998 of its speed each millisecond, which adds up to 0.998 / 0.002 milliseconds of it.
    static let decelerationReach = 0.998 / (1 - 0.998) / 1000

    /// The row's glide from where the finger lifted onto the title it lands on: a critically damped spring that starts at
    /// the finger's speed, so the row never stops and starts again, and never passes the title. A fling decays as a scroll
    /// view's own deceleration does, at the rate that covers the distance at the speed it was let go at, so it never
    /// speeds up; a finger lifted nearly still settles in about a third of a second, as a tap on a side poster brings it
    /// to the middle. Speeds in between blend the two.
    nonisolated struct SwipeGlide: Equatable {
        /// Where the row was let go, and the title it settles on.
        let from: Double
        let landing: Int
        /// The row's speed as the finger lifted, in titles a second (positive toward the later titles).
        let speed: Double
        /// The spring's rate, a second.
        let rate: Double

        /// The rate that settles a row let go still in about a third of a second.
        static let snapRate = 12.0
        /// A fling's decay is never slower than this.
        static let slowestDecay = 1.5
        /// Finger speeds on screen, in points a second, from a lift nearly still to a fling.
        static let flingSpeeds: ClosedRange<Double> = 100 ... 400
        /// The glide is over within a quarter of a point of the title, moving under 10 points a second, or after 5 s.
        static let closeEnough = 0.25 / Double(TileGeometry.step)
        static let slowEnough = 10 / Double(TileGeometry.step)
        static let longest = 5.0

        init(from: Double, speed: Double, landing: Int) {
            self.from = from
            self.speed = speed
            self.landing = landing
            let distance = Double(landing) - from
            // The rate at which the row's speed covers the distance; negative when it moves away from the title.
            let covering = distance == 0 ? 0 : speed / distance
            let span = Self.flingSpeeds.upperBound - Self.flingSpeeds.lowerBound
            let t = min(max((abs(speed) * Double(TileGeometry.step) - Self.flingSpeeds.lowerBound) / span, 0), 1)
            let fling = covering > 0 ? t * t * (3 - 2 * t) : 0
            let decay = max(covering, Self.slowestDecay)
            // Never slower than the speed covers the distance: a slower spring would carry the row past the title.
            rate = max(Self.snapRate + (decay - Self.snapRate) * fling, covering)
        }

        /// Where the row is `time` seconds after the lift, in titles.
        func position(at time: Double) -> Double {
            Double(landing) - remaining(at: time)
        }

        /// The row's speed `time` seconds after the lift, in titles a second.
        func velocity(at time: Double) -> Double {
            let distance = Double(landing) - from
            return (speed + rate * (rate * distance - speed) * time) * exp(-rate * time)
        }

        func isDone(at time: Double) -> Bool {
            time >= Self.longest
                || abs(remaining(at: time)) < Self.closeEnough && abs(velocity(at: time)) < Self.slowEnough
        }

        /// How far the row still has to go: the critically damped spring's distance from the title.
        private func remaining(at time: Double) -> Double {
            let distance = Double(landing) - from
            return (distance + (rate * distance - speed) * time) * exp(-rate * time)
        }
    }

    // MARK: Fold

    /// How far the two back posters of a closed tile have folded behind the front one: 0 with the page at rest, 1
    /// once the tile has left the top of the screen, one to one with the scroll in between.
    static func foldProgress(scroll: CGFloat, tilesBottom: CGFloat?) -> CGFloat {
        let end = tilesBottom ?? GlowSpec.estimatedTilesBottom
        guard end > 0 else { return 0 }
        return min(max(scroll / end, 0), 1)
    }

    /// How far the open carousel's posters have folded behind the focused one: 0 with the page at rest, 1 once the
    /// poster row's bottom edge (`rowBottom`, on screen with the page at rest) has reached the top of the screen.
    static func openFoldProgress(scroll: CGFloat, rowBottom: CGFloat) -> CGFloat {
        foldProgress(scroll: scroll, tilesBottom: rowBottom)
    }

    /// How much of the fold a poster takes, by how far it sits from the focused one in poster steps (fractional while
    /// a swipe is under way): none for the focused poster, all of it from one step out.
    static func openFoldWeight(slotsFromFocus: CGFloat) -> CGFloat {
        min(abs(slotsFromFocus), 1)
    }

    /// The horizontal move, in points, that takes a poster `slotsFromFocus` steps from the focused one toward it:
    /// back by its whole distance at progress 1. Zero for the focused poster, and for a side with no posters.
    static func openFoldOffset(slotsFromFocus: CGFloat, progress: CGFloat) -> CGFloat {
        -slotsFromFocus * step * progress
    }

    /// How much of a poster still shows as the open carousel folds: the focused poster and its two neighbors stay, as
    /// the closed fan has one poster and two behind it; one more step out it fades with the fold, so the posters that
    /// sat off screen don't fly in and crowd behind the focused one.
    static func openFoldOpacity(slotsFromFocus: CGFloat, progress: CGFloat) -> Double {
        let beyondNeighbor = min(max(abs(slotsFromFocus) - 1, 0), 1)
        return Double(1 - beyondNeighbor * progress)
    }

    /// A folded back poster is this much of its size, and this much darker.
    static let foldScale: CGFloat = 0.82
    static let foldDim: CGFloat = 0.45

    // MARK: Label

    /// The width of the box each closed label is laid out in.
    static let labelWidth: CGFloat = 200
    /// The closed headings sit under their group of posters: 137 pt below the row's top (the 126 pt posters end at 128), the
    /// small caps 2 pt under the heading's 30 pt line.
    static let titleClosedTop: CGFloat = 137
    static let subtitleClosedTop: CGFloat = titleClosedTop + HomePlastinate.Text.sectionLine + 2

    /// The left of a closed label's box: In progress's heading starts at the left margin and Trending's is right-aligned
    /// in a box that ends at the right one.
    static func labelLeft(tile: Int, contentWidth: CGFloat) -> CGFloat {
        tile == 0 ? 0 : contentWidth - labelWidth
    }

    // MARK: Panel

    static let panelTop: CGFloat = 268
    static let panelInset: CGFloat = 16
    /// Height of the block under the panel's title row, whether it holds ticks, a bar or the friends line: the
    /// buttons stay put as you swipe between titles.
    static let panelMeterBlock: CGFloat = 34
    static let buttonHeight: CGFloat = 44
    /// The open tile's Close: drawn at the profile picture's size, tappable 4 pt past it all round (44 pt).
    static let closeSize: CGFloat = 36
    static let closeTapOutset: CGFloat = 4

    /// A long series' window sits as on the tile panel (15 episodes behind the current one), not as on a feed card.
    static func panelMeter(_ model: ProgressMeterModel?) -> ProgressMeterModel? {
        guard let model, case .window = model.kind else { return model }
        return ProgressMeterModel.make(
            unit: model.unit,
            from: model.from,
            to: model.to,
            total: model.total,
            windowFirst: EpisodeWindow.panelFirst(value: model.to, total: model.total)
        )
    }

    /// How much of tick `index` of `count` shows when the left of a window fades in: the mock's mask runs from
    /// clear at the left edge to solid at 24 percent of the width, sampled at each tick's center.
    static func windowFade(index: Int, count: Int) -> Double {
        guard count > 0 else { return 1 }
        let center = (Double(index) + 0.5) / Double(count)
        return min(max(center / Double(ProgressMeterMetrics.fadeFraction), 0), 1)
    }
}

/// Where a closed tile's three posters stand.
nonisolated enum TileClosedRow: Equatable {
    /// Home's rows: each tile on its side of the seam, the middle poster beside it and the others outward and darker.
    case seam
    /// A row that stands on its own, as the guide's suggestions do: centered, in the order of the titles, none darker than
    /// another. `top` is the posters' top in the tile's coordinates, `poster` and `step` the size of each and the way from one
    /// to the next; with `peeks`, the title after the last of the three stands in the next place, so the edge of the room cuts
    /// it, as Home's rows run off the screen.
    case centered(top: CGFloat, poster: CGSize, step: CGFloat, peeks: Bool)

    /// Where poster `index` of `count` stands while the tile rests on `rest`, in the tile's coordinates.
    func fan(index: Int, rest: Int, count: Int, side: CGFloat, contentWidth: CGFloat) -> HomeDesign.Metric.Fan {
        let role = TileGeometry.fanRole(index: index, rest: rest, count: count)
        switch self {
        case .seam:
            return HomeDesign.Metric.fan(index: role.slot, side: side, contentWidth: contentWidth)
        case let .centered(top, poster, step, peeks):
            let slots = TileGeometry.fanSlots(rest: rest, count: count)
            let shown = [slots.front, slots.second, slots.third].compactMap { $0 }.sorted()
            let isShown = role != .hidden
            let isPeeking = peeks && !isShown && index == (shown.last ?? -1) + 1 && index < count
            // A poster that is not in the row waits invisible at the row's last place; the one that peeks stands in the next.
            let place = isPeeking ? shown.count : min(shown.firstIndex(of: index) ?? shown.count, max(shown.count - 1, 0))
            let center = contentWidth / 2 + (CGFloat(place) - CGFloat(max(shown.count - 1, 0)) / 2) * step
            return HomeDesign.Metric.Fan(
                x: center - poster.width / 2,
                y: top,
                width: poster.width,
                height: poster.height,
                degrees: 0,
                brightness: 1,
                z: isShown ? Double(5 - role.slot) : 1,
                opacity: isShown || isPeeking ? 1 : 0
            )
        }
    }
}

/// The colors and strokes of a tile that the mock draws and `HomeDesign` has no token for. Everything else a tile
/// uses comes from `HomeDesign`.
nonisolated enum TileStyle {
    /// The border of Up next's tile (the ring and the top line, `TileOutline`) at this share of the mock's: half, so
    /// the edges are quiet.
    static let outlineStrength = 0.5
    /// rgba(18, 18, 18, 0.3) under the baked art.
    static let veil = Color(red: 18.0 / 255, green: 18.0 / 255, blue: 18.0 / 255).opacity(0.3)
    /// What shows while a tile's art loads.
    static let artBase = Color(white: 0.12)
    static let stroke = Color.white.opacity(0.26)
    static let strokeWidth: CGFloat = 0.5
    static let highlight = Color.white.opacity(0.20)
    static let highlightWidth: CGFloat = 1
    /// The poster's hairline: 0 0 0 0.5px rgba(255, 255, 255, 0.16).
    static let posterHairline = Color.white.opacity(0.16)

    /// The hairline of a poster that is `closedShare` (0 to 1) of the way to its place in the closed row, where the
    /// ring is bone at 34 %: the carousel's white one at 0.
    static func posterRing(closedShare: Double) -> Color {
        let bone = (red: 0xF6 / 255.0, green: 0xEF / 255.0, blue: 0xE0 / 255.0)
        func mix(_ open: Double, _ closed: Double) -> Double { open + (closed - open) * closedShare }
        return Color(red: mix(1, bone.red), green: mix(1, bone.green), blue: mix(1, bone.blue), opacity: mix(0.16, 0.34))
    }
    static let subtitle = Color.white.opacity(0.84)
    /// The hairline that holds an empty place in the closed row.
    static let emptySlot = Color.white.opacity(0.15)
    static let panelSecondary = Color.white.opacity(0.88)

    // The tile panel's meter: the mock's own greys, not the card's.
    static let meterBefore = Color.white.opacity(0.55)
    static let meterRest = Color.white.opacity(0.16)
    static let tickHeight: CGFloat = 10
    static let tickRadius: CGFloat = 3
    static let tickGap: CGFloat = 3

    static let primaryFill = Color.white
    static let primaryInk = Color.black
    static let secondaryFill = Color.white.opacity(0.16)
    static let secondaryInk = Color.white
    static let buttonFont = Font.system(size: 15, weight: .bold)

    static let panelAside = Font.system(size: 13, weight: .bold)

    static func meterPalette(accent: Color) -> MeterPalette {
        MeterPalette(before: meterBefore, rest: meterRest, accent: accent)
    }
}

/// Every animation a tile uses, with Reduce Motion turning each into the short fade.
enum TileMotion {
    /// The mock's plain `ease`.
    private static func ease(_ duration: Double) -> Animation {
        .timingCurve(0.25, 0.1, 0.25, 1.0, duration: duration)
    }

    /// A tile opened by a swipe on the closed row (`HomeTilesState.swipeOpenedTile`) opens this many times as fast as a
    /// tapped one, every part of it: the finger is already moving the row, so the section comes in at once (0.3 s for
    /// the open's sweep, not 0.75). Its close keeps the usual pace.
    static let swipeOpenSpeed = 2.5

    /// `animation`, at a swipe's pace when the tile was opened by one.
    private static func paced(_ animation: Animation, swiped: Bool, reduceMotion: Bool) -> Animation {
        swiped && !reduceMotion ? animation.speed(swipeOpenSpeed) : animation
    }

    /// The section's height, the tile's frame and its art: 0.62 s.
    static func frame(reduceMotion: Bool) -> Animation {
        HomeDesign.Motion.tileHeight(reduceMotion: reduceMotion)
    }

    /// The tile's frame opening or closing: the same length and curve both ways, so the open is the close played
    /// backwards.
    static func frame(closing _: Bool, swiped: Bool = false, reduceMotion: Bool) -> Animation {
        paced(
            HomeDesign.Motion.closing(duration: HomeDesign.Motion.closeFrameDuration, reduceMotion: reduceMotion),
            swiped: swiped, reduceMotion: reduceMotion
        )
    }

    /// The other tile's slide and shrink: 0.5 s.
    static func slide(reduceMotion: Bool) -> Animation {
        HomeDesign.Motion.soft(duration: 0.5, reduceMotion: reduceMotion)
    }

    /// The other tile's slide and shrink, opening or closing: at the pace of the tile, the same both ways.
    static func slide(closing _: Bool, swiped: Bool = false, reduceMotion: Bool) -> Animation {
        paced(
            HomeDesign.Motion.closing(duration: HomeDesign.Motion.closeSlideDuration, reduceMotion: reduceMotion),
            swiped: swiped, reduceMotion: reduceMotion
        )
    }

    /// The other tile's fade: 0.32 s.
    static func fade(reduceMotion: Bool) -> Animation {
        reduceMotion ? HomeDesign.Motion.reduced : ease(0.32)
    }

    /// The other tile's fade, opening or closing: the same both ways.
    static func fade(closing _: Bool, swiped: Bool = false, reduceMotion: Bool) -> Animation {
        paced(
            reduceMotion ? HomeDesign.Motion.reduced : ease(HomeDesign.Motion.closeTileFadeDuration),
            swiped: swiped, reduceMotion: reduceMotion
        )
    }

    /// The baked art's fade: 0.5 s.
    static func art(reduceMotion: Bool) -> Animation {
        reduceMotion ? HomeDesign.Motion.reduced : ease(0.5)
    }

    /// A tile's first posters and art fading in together, and Up next's place opening or closing: 0.4 s.
    static func reveal(reduceMotion: Bool) -> Animation {
        reduceMotion ? HomeDesign.Motion.reduced : ease(0.4)
    }

    /// A poster growing or shrinking as the focus passes: 0.45 s.
    static func focus(reduceMotion: Bool) -> Animation {
        HomeDesign.Motion.transform(reduceMotion: reduceMotion)
    }

    /// A poster's dim: 0.35 s.
    static func dim(reduceMotion: Bool) -> Animation {
        reduceMotion ? HomeDesign.Motion.reduced : ease(0.35)
    }

    /// The detail panel rising in: 0.319 s, after 0.191 s.
    static func panelRise(swiped: Bool = false, reduceMotion: Bool) -> Animation {
        guard !reduceMotion else { return HomeDesign.Motion.reduced }
        return paced(HomeDesign.Motion.panelRise(reduceMotion: false).delay(0.191), swiped: swiped, reduceMotion: false)
    }

    /// The Close button popping in, after 0.191 s.
    static func closePop(swiped: Bool = false, reduceMotion: Bool) -> Animation {
        guard !reduceMotion else { return HomeDesign.Motion.reduced }
        return paced(HomeDesign.Motion.pop(reduceMotion: false).delay(0.191), swiped: swiped, reduceMotion: false)
    }

    /// How long a closed tile keeps all its posters mounted so the flight home can finish: the close's whole sweep
    /// (`openDuration`) and some slack, since the sweep can start a frame or more after the state changes.
    static let unmountDelay: Duration = .milliseconds(Int((openDuration * 1000).rounded()) + 280)
    /// One frame or two, so posters mounted at the start of an open are on screen in the fan before they fly.
    static let mountLead: Duration = .milliseconds(24)
}
