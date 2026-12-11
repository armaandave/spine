import SketchedSpine
import SwiftUI
import XCTest
@testable import Spine

/// Home's main cord as a fibre spine: how wide it is along the line (no more than three quarters of the old spine), its
/// bones (every one its own, the first at the mark's tail), that the page top and the feed's rows draw one spine with no
/// seam, and how it leaves the screen as a tile opens.
final class HomeSpineTests: XCTestCase {
    private let accuracy: CGFloat = 0.000_1

    /// A stroke a drawing draws: one segment of a line, with its layer's width and opacity.
    private struct Ink {
        var width: Double
        var opacity: Double
        var from: CGPoint
        var to: CGPoint

        func matches(_ other: Ink) -> Bool {
            func near(_ p: CGPoint, _ q: CGPoint) -> Bool { abs(p.x - q.x) < 0.01 && abs(p.y - q.y) < 0.01 }
            return width == other.width && opacity == other.opacity
                && (near(from, other.from) && near(to, other.to) || near(from, other.to) && near(to, other.from))
        }
    }

    /// Every segment of `drawing`, `down` further down.
    private func ink(_ drawing: HomeSpine.Drawing, down: CGFloat = 0) -> [Ink] {
        drawing.layers.flatMap { layer in
            layer.lines.flatMap { line in
                zip(line, line.dropFirst()).map {
                    Ink(
                        width: Double(layer.width), opacity: Double(layer.opacity),
                        from: CGPoint(x: $0.x, y: $0.y + down), to: CGPoint(x: $1.x, y: $1.y + down)
                    )
                }
            }
        }
    }

    private func ink(_ layers: [HomeSpineTop.Layer]) -> [Ink] {
        layers.flatMap { layer in
            let ends = points(in: layer)
            return stride(from: 0, to: ends.count - 1, by: 2).map {
                Ink(width: Double(layer.width), opacity: layer.opacity, from: ends[$0], to: ends[$0 + 1])
            }
        }
    }

    /// Checks that every segment of `a` with both ends within `ys` (and `including`) is one `b` draws too, in the same
    /// stroke, and says how many there were.
    @discardableResult
    private func assertDrawn(
        _ a: [Ink], by b: [Ink], ys: ClosedRange<CGFloat>, including: (CGPoint) -> Bool = { _ in true }, _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) -> Int {
        var count = 0
        for s in a where ys.contains(s.from.y) && ys.contains(s.to.y) && including(s.from) && including(s.to) {
            let drawn = b.contains { $0.matches(s) }
            XCTAssertTrue(drawn, "\(message): \(s.from) to \(s.to) drawn by one and not the other", file: file, line: line)
            count += 1
        }
        return count
    }

    /// A page top like Home's at 430 pt: the tail's tip 5.5 pt down the line, the bend from 300 to 400, the bottom edge at 700.
    private func pageTop() -> (line: HomeSpine.Line, envelope: HomeSpine.Envelope) {
        let line = HomeSpine.line(
            start: CGPoint(x: 200, y: 100), tailY: 102.5, centerX: 215, edgeX: HomeSectionSpec.cordX,
            bendStart: 300, bendEnd: 400, endY: 700
        )
        let envelope = HomeSpine.Envelope(tip: 5.5, bendStart: line.bendStart, bendEnd: line.bendEnd, end: line.end)
        return (line, envelope)
    }

    // MARK: Width

    func testTheSpineIsAsWideAsTheDesignSaysAlongTheLine() {
        let envelope = HomeSpine.Envelope(tip: 5.5, bendStart: 300, bendEnd: 450, end: 700)
        XCTAssertEqual(envelope.half(2.5), 2, accuracy: accuracy, "fine out of the tail")
        XCTAssertEqual(envelope.half(105.5), 9, accuracy: accuracy, "full width 100 pt under the tail's tip")
        for s in stride(from: CGFloat(105.5), through: 286, by: 7) {
            XCTAssertEqual(envelope.half(s), 9, accuracy: accuracy, "between the posters")
        }
        for s in stride(from: CGFloat(312), through: 438, by: 7) {
            XCTAssertEqual(envelope.half(s), 6.8, accuracy: accuracy, "a little slimmer through the bend")
        }
        XCTAssertEqual(envelope.half(506), 4.1, accuracy: accuracy, "the feed's width a little past the bend")
        XCTAssertEqual(envelope.half(5000), 4.1, accuracy: accuracy)
    }

    /// The old spine reached 15.5 pt from its line between the posters, 16.5 in the bend and 11.9 down the feed: this one
    /// reaches no more than three quarters of that, the strokes' own width included.
    func testTheSpineIsNoMoreThanThreeQuartersAsWideAsTheOldOne() {
        let (line, envelope) = pageTop()
        let drawing = HomeSpine.top(line: line, envelope: envelope)
        /// How far it reaches from the line where its nearest place on the line is within `arcs`.
        func reach(_ arcs: ClosedRange<CGFloat>) -> CGFloat {
            var farthest: CGFloat = 0
            for layer in drawing.layers {
                for p in layer.lines.joined() {
                    let nearest = line.points.indices.min {
                        hypot(line.points[$0].x - p.x, line.points[$0].y - p.y)
                            < hypot(line.points[$1].x - p.x, line.points[$1].y - p.y)
                    } ?? 0
                    guard arcs.contains(CGFloat(nearest) * HomeSpine.step) else { continue }
                    let distance = hypot(line.points[nearest].x - p.x, line.points[nearest].y - p.y)
                    farthest = max(farthest, distance + layer.width / 2)
                }
            }
            return farthest
        }
        let gap = line.arc(atY: 182.5) ... line.arc(atY: 290)
        XCTAssertGreaterThan(reach(gap), 6)
        XCTAssertLessThanOrEqual(reach(gap), 15.5 * 0.75, "between the posters")
        XCTAssertLessThanOrEqual(reach(line.bendStart ... line.bendEnd), 16.5 * 0.75, "in the bend")
        let feed = HomeSpine.row(top: 0, height: 2000, x: 0)
        let feedReach = feed.layers.flatMap { layer in layer.lines.joined().map { abs($0.x) + layer.width / 2 } }.max() ?? 0
        XCTAssertGreaterThan(feedReach, 3)
        XCTAssertLessThanOrEqual(feedReach, 11.9 * 0.75, "down the feed")
    }

    // MARK: Bones

    func testThePageTopsBonesRunFromTheTailsTipToItsBottomEdgeOneAfterAnother() {
        let (_, envelope) = pageTop()
        let bones = HomeSpine.topBones(envelope: envelope)
        XCTAssertEqual(bones.first?.a ?? 0, 5.5, accuracy: accuracy, "the first starts right at the tail's tip")
        for (a, b) in zip(bones, bones.dropFirst()) {
            XCTAssertEqual(a.a + a.p, b.a, accuracy: accuracy, "each starts where the one before ends")
            XCTAssertEqual(b.index, a.index + 1)
        }
        // Each is about as long as its width asks: 10 pt at the tail and down the feed, about 17.5 between the posters.
        for b in bones {
            let pitch = HomeSpine.pitch(half: envelope.half(b.c))
            XCTAssertGreaterThan(b.p, pitch * 0.6)
            XCTAssertLessThan(b.p, pitch * 1.4)
            XCTAssertEqual(b.h + b.g, b.p, accuracy: accuracy)
        }
        let last = bones[bones.count - 2]
        XCTAssertLessThan(last.a, envelope.end + HomeSpine.reach, "it reaches the bottom edge")
        XCTAssertGreaterThan(last.a + last.p, envelope.end)
    }

    func testNoTwoBonesAreAlike() {
        let bones = (0 ..< 300).map(HomeSpine.feedBone)
        XCTAssertEqual(Set(bones.map(\.seed)).count, bones.count)
        XCTAssertEqual(Set(bones.map(\.W)).count, bones.count)
        XCTAssertEqual(Set(bones.map(\.tilt)).count, bones.count)
        for b in bones {
            XCTAssertEqual(b.W, 4.1, accuracy: 4.1 * 0.166, "the feed's width, give or take")
            XCTAssertEqual(b.p, 10, accuracy: 10 * 0.28, "one bone per 10 pt, give or take")
        }
    }

    // MARK: Seams

    func testThePageTopsLastBonesAreTheFeedsOwn() {
        let (line, envelope) = pageTop()
        let bones = HomeSpine.topBones(envelope: envelope)
        let end = line.end
        for b in bones where b.a > end - 40 {
            let feed = HomeSpine.feedBone(b.index)
            XCTAssertEqual(b.a - end, feed.a, accuracy: accuracy, "bone \(b.index)")
            XCTAssertEqual(b.p, feed.p, accuracy: accuracy)
            XCTAssertEqual(b.W, feed.W, accuracy: accuracy)
            XCTAssertEqual(b.seed, feed.seed)
        }
    }

    func testTheFeedsRowsMeetWithNoSeam() {
        let rows: [(top: CGFloat, height: CGFloat)] = [(0, 137.5), (137.5, 96), (233.5, 200.25)]
        // In the page's y.
        let drawn = rows.map { ink(HomeSpine.row(top: $0.top, height: $0.height, x: HomeSectionSpec.cordX), down: $0.top) }
        for (row, next) in zip(rows.indices, rows.indices.dropFirst()) {
            // Both draw from a point above the seam to a point past it: there, all one draws the other does too.
            let seam = rows[next].top
            let ys = (seam - 1).rounded(.down) ... (seam + 1).rounded(.up)
            let shared = assertDrawn(drawn[row], by: drawn[next], ys: ys, "the seam at \(seam)")
            // Each of the six strands crosses it, in more than one piece.
            XCTAssertGreaterThanOrEqual(shared, 12, "they overlap at the seam")
        }
    }

    // MARK: Leaving as a tile opens

    /// Both ends of every line of a layer, in the order they are drawn.
    private func points(in layer: HomeSpineTop.Layer) -> [CGPoint] {
        var points: [CGPoint] = []
        var start = CGPoint.zero
        layer.path.forEach { element in
            switch element {
            case let .move(to): start = to
            case let .line(to):
                points += [start, to]
                start = to
            default: break
            }
        }
        return points
    }

    /// The page top's spine in a page top `height` tall with the tile closed; the header and the tile have made it taller or
    /// shorter by now.
    private func spine(p: CGFloat, q: CGFloat, width: CGFloat = 430, height: CGFloat = 720) -> [HomeSpineTop.Layer] {
        let layout = HomeHeaderLayout(width: width, topInset: 62)
        return HomeSpineTop.layers(
            HomeSpineTop.Key(p: p, q: q, layout: layout, height: height + OpenPose.pageShift(p: p, layout: layout))
        )
    }

    /// How far open the tile is when the spine is `q` of its way off the screen: on the way out, and on the way back.
    private func openProgress(q: CGFloat) -> [CGFloat] {
        [TileMotion.spineLeaves, TileMotion.spineReturns].map { q * $0 / TileMotion.openDuration }
    }

    func testItRunsOffTheScreensEdgeWhileATileIsOpen() {
        for width: CGFloat in [375, 390, 402, 430, 440] {
            let layout = HomeHeaderLayout(width: width, topInset: 62)
            for p in openProgress(q: 1) + [1] {
                let top = spine(p: p, q: 1, width: width)
                let shift = OpenPose.pageShift(p: p, layout: layout)
                // All there is of it on the screen is down the left edge, from a little above what follows the closed row.
                let all = top.flatMap(points)
                let seen = all.filter { $0.x > 0 }
                let bendEnd = HomeSectionSpec.bendEnd(rowTop: layout.rowTop) + shift
                XCTAssertLessThan(seen.map(\.x).max() ?? 0, HomeSectionSpec.cordX + 14, "\(width) pt wide, \(p) open")
                XCTAssertGreaterThan(seen.map(\.y).min() ?? 0, bendEnd - 50, "\(width) pt wide, \(p) open")
                // It comes in across the screen's edge, so its end is off the screen, and runs on to the page top's bottom.
                XCTAssertTrue(all.contains { $0.x < 0 }, "\(width) pt wide, \(p) open")
                let highest = seen.min { $0.y < $1.y }
                XCTAssertLessThan(highest?.x ?? 100, 3, "\(width) pt wide, \(p) open")
                XCTAssertGreaterThanOrEqual(seen.map(\.y).max() ?? 0, 720 + shift)
            }
        }
    }

    /// A tile opened while another is still closing: the spine is on its way back and leaves again, and SwiftUI adds the two
    /// animations up, so `q` runs past 1.
    func testItGoesNoFurtherWhenATileOpensWhileAnotherIsClosing() {
        let layout = HomeHeaderLayout(width: 430, topInset: 62)
        let away = HomeSpineTop.Key(p: 1, q: 1, layout: layout, height: 700)
        XCTAssertEqual(HomeSpineTop.Key(p: 1, q: 1.6, layout: layout, height: 700), away)
    }

    func testItsLastFrameBackIsAlreadyInPlace() {
        // A 120th of a second before it is whole again, as a tile closes.
        let q: CGFloat = 1 / (120 * TileMotion.spineReturns)
        let whole = spine(p: 0, q: 0)
        let almost = spine(p: openProgress(q: q)[1], q: q)
        XCTAssertEqual(whole.count, almost.count)
        for (a, b) in zip(whole, almost) {
            let pairs = zip(points(in: a), points(in: b))
            XCTAssertEqual(points(in: a).count, points(in: b).count)
            XCTAssertLessThan(pairs.map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? 0, 0.2)
        }
    }

    func testItsStraightPartStaysOneSpineWithTheFeeds() {
        let layout = HomeHeaderLayout(width: 430, topInset: 62)
        let feed = HomeSpine.row(top: 0, height: 200, x: HomeSectionSpec.cordX)
        // With Up next, and without it, where the feed starts 45 pt under the bend.
        for height in [720, HomeSectionSpec.bendEnd(rowTop: layout.rowTop) + 45] {
            for q in stride(from: CGFloat(0), through: 1, by: 0.125) {
                for p in openProgress(q: q) {
                    let top = ink(spine(p: p, q: q, height: height))
                    let bottom = height + OpenPose.pageShift(p: p, layout: layout)
                    // Past its bottom edge, all the page top draws on the screen is what the feed's first row draws there.
                    let shared = assertDrawn(
                        top, by: ink(feed, down: bottom), ys: bottom - 0.5 ... .greatestFiniteMagnitude,
                        including: { $0.x > 0 }, "\(height) pt tall, \(q) of the way off"
                    )
                    // Each of the six strands crosses it.
                    XCTAssertGreaterThanOrEqual(shared, 6, "they overlap at the seam")
                }
            }
        }
    }

    // MARK: Taken in by the mark held at the top of the screen

    /// The intake of a mark held at 0.72 of its size in the word (`MarkLock`).
    private let intake = HomeSpine.Intake(tip: 5.5 * 0.72, zone: 40 * 0.72)

    func testALineAsLongAsTheSpineDrawsItAsAtRestWhateverItsIntake() {
        let (line, envelope) = pageTop()
        let rest = HomeSpine.top(line: line, envelope: envelope)
        let held = HomeSpine.top(line: line, envelope: envelope, intake: intake)
        XCTAssertEqual(rest.layers.map(\.lines), held.layers.map(\.lines))
        XCTAssertEqual(rest.layers.map(\.opacity), held.layers.map(\.opacity))
        XCTAssertEqual(rest.layers.map(\.width), held.layers.map(\.width))
    }

    /// The page has come 60 pt up to the held mark, so its line is that much shorter than the spine: what the line would carry
    /// up past the tail's tip is drawn into it, smaller the nearer the tip, and nothing of it is above the tip.
    func testAShorterLineTakesTheSpineInAtTheTailGettingSmaller() {
        let (_, envelope) = pageTop()
        let line = HomeSpine.line(
            start: CGPoint(x: 215, y: 160), tailY: 162.5, centerX: 215, edgeX: HomeSectionSpec.cordX,
            bendStart: 300, bendEnd: 400, endY: 700
        )
        XCTAssertLessThan(line.end, envelope.end - 50)
        /// How far from the line's middle anything of the spine is drawn between `top` and `bottom`.
        func width(_ drawing: HomeSpine.Drawing, from top: CGFloat, to bottom: CGFloat) -> CGFloat {
            drawing.layers.flatMap { $0.lines.flatMap { $0 } }.filter { $0.y >= top && $0.y <= bottom }
                .map { abs($0.x - 215) }.max() ?? 0
        }
        let taken = HomeSpine.top(line: line, envelope: envelope, intake: intake)
        let points = taken.layers.flatMap { $0.lines.flatMap { $0 } }
        XCTAssertGreaterThanOrEqual(points.map(\.y).min() ?? 0, 160 + intake.tip - 0.5, "nothing above the tail's tip")
        let full = width(taken, from: 230, to: 290)
        XCTAssertGreaterThan(full, 6, "full width a little lower down")
        XCTAssertLessThan(width(taken, from: 160, to: 168), full * 0.35, "small at the tip")
        XCTAssertLessThan(width(taken, from: 160, to: 168), width(taken, from: 172, to: 180))
        // Without an intake the same line would carry the spine as it is further down up to the line's start, above the
        // tail's tip, and wider there.
        let carried = HomeSpine.top(line: line, envelope: envelope)
        let carriedTop = carried.layers.flatMap { $0.lines.flatMap { $0 } }.map(\.y).min() ?? 0
        XCTAssertLessThan(carriedTop, 160 + intake.tip - 0.5)
        XCTAssertGreaterThan(width(carried, from: 160, to: 168), 2 * width(taken, from: 160, to: 168))
    }

    /// Docked over the feed, the mark's own drawing (`edge`) takes the spine in at its tail's tip, and under the stretch where
    /// the bones get smaller it is the page top's and the feed's rows' spine exactly, so the hand-over at the cut has no seam:
    /// with the tip still on the page top's straight stretch, and with it well down the feed.
    func testTheDockedMarksSpineIsTheRowsOwnUnderItsIntake() {
        let (_, envelope) = pageTop()
        let zone: CGFloat = 20
        let cut: CGFloat = 60
        for tip in [envelope.end - 12, envelope.end + 300] {
            let edge = HomeSpine.edge(envelope: envelope, tip: tip, zone: zone, cut: cut)
            let all = edge.layers.flatMap { $0.lines.flatMap { $0 } }
            XCTAssertGreaterThanOrEqual(all.map(\.y).min() ?? -1, 0, "nothing above the tip")
            XCTAssertGreaterThan(all.map(\.y).max() ?? 0, cut, "it runs past the cut")
            // A row from the page top's bottom edge down, in the tip's coordinates. A bone's reach under the zone, all the
            // edge draws is the row's own.
            let row = ink(HomeSpine.row(top: 0, height: 600, x: 0), down: envelope.end - tip)
            let shared = assertDrawn(
                ink(edge), by: row, ys: zone + 2 * HomeSpine.reach ... .greatestFiniteMagnitude, "tip at \(tip)"
            )
            XCTAssertGreaterThan(shared, 100, "tip at \(tip)")
            // Small at the tip, full width under the zone.
            func width(from top: CGFloat, to bottom: CGFloat) -> CGFloat {
                all.filter { $0.y >= top && $0.y <= bottom }.map { abs($0.x) }.max() ?? 0
            }
            XCTAssertLessThan(width(from: 0, to: 3), width(from: zone + 2, to: cut) * 0.35, "tip at \(tip)")
        }
    }

    func testTheFeedsLastRowEndsOnAWholeBone() {
        let open = HomeSpine.row(top: 233.5, height: 200.25, x: 28)
        let ending = HomeSpine.row(top: 233.5, height: 200.25, x: 28, ends: true)
        let lowest = { (drawing: HomeSpine.Drawing) in drawing.layers.flatMap { $0.lines.flatMap { $0 } }.map(\.y).max() ?? 0 }
        XCTAssertGreaterThan(lowest(open), 200.25, "a row's spine runs on past its end, into the next")
        XCTAssertLessThanOrEqual(lowest(ending), 200.25, "the feed's last stops inside it")
        XCTAssertGreaterThan(lowest(ending), 200.25 - HomeSpine.feedPitch * 1.3 - 2 * HomeSpine.endRoom)
    }
}
