import SketchedSpine
import SwiftUI
import XCTest
@testable import Spine

/// Home's main cord as a hand-sketched spine: how wide it is along the line, its bones (every one its own, the first at the
/// mark's tail), the fibres parting around the drops, that the page top and the feed's rows draw one spine with no seam, and
/// how it leaves the screen as a tile opens.
final class HomeSpineTests: XCTestCase {
    private let accuracy: CGFloat = 0.000_1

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
        XCTAssertEqual(envelope.half(2.5), 2.2, accuracy: accuracy, "small bones out of the tail")
        XCTAssertEqual(envelope.half(48.5), 7.4, accuracy: accuracy, "full width 43 pt under the tail's tip")
        for s in stride(from: CGFloat(48.5), through: 442, by: 7) {
            XCTAssertEqual(envelope.half(s), 7.4, accuracy: accuracy, "between the posters and through the bend")
        }
        XCTAssertEqual(envelope.half(486), 5, accuracy: accuracy, "the feed's width a little past the bend")
        XCTAssertEqual(envelope.half(5000), 5, accuracy: accuracy)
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
        // Each is about as long as its width asks: 10 pt at the tail and down the feed, 14.4 between the posters.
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
            XCTAssertEqual(b.W, 5, accuracy: 5 * 0.166, "the feed's width, give or take")
            XCTAssertEqual(b.p, 10, accuracy: 10 * 0.28, "one bone per 10 pt, give or take")
        }
        // And each is drawn in its own strokes.
        let sketches = bones.prefix(20).map(HomeSpine.sketch)
        for (a, b) in zip(sketches, sketches.dropFirst()) {
            XCTAssertNotEqual(a, b)
        }
        XCTAssertEqual(HomeSpine.sketch(bones[7]), HomeSpine.sketch(HomeSpine.feedBone(7)), "the same on every launch")
    }

    // MARK: Fibres

    func testTheFibresPartAroundEachDrop() {
        let bones = (-2 ..< 40).map(HomeSpine.feedBone)
        var cursor = 0
        var parted = 0
        for s in stride(from: CGFloat(0), through: 380, by: 0.5) {
            let spread = HomeSpine.spread(at: s, bones: bones, cursor: &cursor)
            guard spread.tw > 0 else { continue }
            parted += 1
            for index in HomeSpine.fibres.indices {
                let v = HomeSpine.offset(fibre: index, spread: spread, phase: HomeSpine.anchor + s) - spread.c
                XCTAssertGreaterThanOrEqual(abs(v), spread.tw + 0.45 - accuracy, "fibre \(index) at \(s)")
            }
        }
        XCTAssertGreaterThan(parted, 100, "every bone has its drop")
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
        // So the fibres spread the same on both sides of the bottom edge.
        let feedBones = (-6 ..< 6).map(HomeSpine.feedBone)
        var top = 0
        var feed = 0
        for y in stride(from: CGFloat(-20), through: 8, by: 1) {
            let a = HomeSpine.spread(at: end + y, bones: bones, cursor: &top)
            let b = HomeSpine.spread(at: y, bones: feedBones, cursor: &feed)
            XCTAssertEqual(a.w, b.w, accuracy: accuracy, "at \(y)")
            XCTAssertEqual(a.c, b.c, accuracy: accuracy)
            XCTAssertEqual(a.tw, b.tw, accuracy: accuracy)
        }
    }

    func testTheFeedsRowsMeetWithNoSeam() {
        let rows: [(top: CGFloat, height: CGFloat)] = [(0, 137.5), (137.5, 96), (233.5, 200.25)]
        let drawings = rows.map { HomeSpine.row(top: $0.top, height: $0.height, x: HomeSectionSpec.cordX) }
        // Each fibre is its own layer, by its stroke: the same page y gives the same x in both rows.
        func fibrePoints(_ drawing: HomeSpine.Drawing, _ index: Int) -> [CGPoint] {
            let fibre = HomeSpine.fibres[index]
            return drawing.layers.first { $0.width == fibre.width && $0.opacity == fibre.opacity }?.lines.first ?? []
        }
        for index in HomeSpine.fibres.indices {
            for (row, next) in zip(rows.indices, rows.indices.dropFirst()) {
                let a = fibrePoints(drawings[row], index)
                let b = fibrePoints(drawings[next], index)
                XCTAssertFalse(a.isEmpty)
                var shared = 0
                for p in a {
                    let y = p.y + rows[row].top
                    if let q = b.first(where: { abs($0.y + rows[next].top - y) < accuracy }) {
                        XCTAssertEqual(p.x, q.x, accuracy: accuracy, "fibre \(index), y \(y)")
                        shared += 1
                    }
                }
                XCTAssertGreaterThan(shared, 1, "they overlap at the seam")
            }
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

    /// The points of one fibre, as the page top or a row draws it.
    private func points(ofFibre index: Int, in layers: [HomeSpineTop.Layer]) -> [CGPoint] {
        let fibre = HomeSpine.fibres[index]
        return layers.first { $0.width == fibre.width && $0.opacity == Double(fibre.opacity) }.map(points) ?? []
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
                let seen = top.flatMap(points).filter { $0.x > 0 }
                let bendEnd = HomeSectionSpec.bendEnd(rowTop: layout.rowTop) + shift
                XCTAssertLessThan(seen.map(\.x).max() ?? 0, HomeSectionSpec.cordX + 14, "\(width) pt wide, \(p) open")
                XCTAssertGreaterThan(seen.map(\.y).min() ?? 0, bendEnd - 50, "\(width) pt wide, \(p) open")
                // It starts outside and crosses the edge once, so it has no end on the screen.
                for index in HomeSpine.fibres.indices {
                    let fibre = points(ofFibre: index, in: top)
                    let onScreen = fibre.drop { $0.x < 0 }
                    XCTAssertLessThan(onScreen.count, fibre.count)
                    XCTAssertEqual(onScreen.first?.x ?? 100, 0, accuracy: 2, "fibre \(index), \(width) pt wide, \(p) open")
                    XCTAssertGreaterThan(onScreen.map(\.x).min() ?? -100, -2, "fibre \(index), \(width) pt wide, \(p) open")
                    XCTAssertGreaterThanOrEqual(onScreen.last?.y ?? 0, 720 + shift)
                }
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
        let feed = HomeSpine.row(top: 0, height: 200, x: HomeSectionSpec.cordX).layers.map {
            HomeSpineTop.Layer(path: Path($0.path), width: $0.width, opacity: Double($0.opacity))
        }
        // With Up next, and without it, where the feed starts 45 pt under the bend.
        for height in [720, HomeSectionSpec.bendEnd(rowTop: layout.rowTop) + 45] {
            for q in stride(from: CGFloat(0), through: 1, by: 0.125) {
                for p in openProgress(q: q) {
                    let top = spine(p: p, q: q, height: height)
                    let bottom = height + OpenPose.pageShift(p: p, layout: layout)
                    for index in HomeSpine.fibres.indices {
                        let row = points(ofFibre: index, in: feed)
                        var shared = 0
                        for a in points(ofFibre: index, in: top) where a.x > 0 && a.y > bottom - 0.5 {
                            guard let b = row.first(where: { abs($0.y + bottom - a.y) < 0.01 }) else { continue }
                            XCTAssertEqual(a.x, b.x, accuracy: 0.01, "fibre \(index) at \(q)")
                            shared += 1
                        }
                        XCTAssertGreaterThan(shared, 0, "they overlap at the seam")
                    }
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
        // Without an intake the same line would carry the spine's full width up to the tip, and its end above it.
        let carried = HomeSpine.top(line: line, envelope: envelope)
        XCTAssertGreaterThan(width(carried, from: 160, to: 168), full * 0.6)
    }

    /// Docked over the feed, the mark's own drawing (`edge`) takes the spine in at its tail's tip, and under the stretch where
    /// the bones get smaller it is the page top's and the feed's rows' spine exactly, so the hand-over at the cut has no seam:
    /// with the tip still on the page top's straight stretch, and with it well down the feed.
    func testTheDockedMarksSpineIsTheRowsOwnUnderItsIntake() {
        let (_, envelope) = pageTop()
        let zone: CGFloat = 20
        let cut: CGFloat = 30
        for tip in [envelope.end - 12, envelope.end + 300] {
            let edge = HomeSpine.edge(envelope: envelope, tip: tip, zone: zone, cut: cut)
            let all = edge.layers.flatMap { $0.lines.flatMap { $0 } }
            XCTAssertGreaterThanOrEqual(all.map(\.y).min() ?? -1, 0, "nothing above the tip")
            XCTAssertGreaterThan(all.map(\.y).max() ?? 0, cut, "it runs past the cut")
            // A row from the page top's bottom edge down, in the page top's arcs past it.
            let row = HomeSpine.row(top: 0, height: 600, x: 0)
            func fibre(_ drawing: HomeSpine.Drawing, _ index: Int) -> [CGPoint] {
                let fibre = HomeSpine.fibres[index]
                return drawing.layers.first { $0.width == fibre.width && $0.opacity == fibre.opacity }?.lines.first ?? []
            }
            for index in HomeSpine.fibres.indices {
                var shared = 0
                for p in fibre(edge, index) where p.y >= zone && p.y + tip >= envelope.end {
                    let y = p.y + tip - envelope.end
                    guard let q = fibre(row, index).first(where: { abs($0.y - y) < 0.01 }) else { continue }
                    XCTAssertEqual(p.x, q.x, accuracy: 0.01, "fibre \(index), \(p.y) under the tip at \(tip)")
                    shared += 1
                }
                XCTAssertGreaterThan(shared, 5, "fibre \(index), tip at \(tip)")
            }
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
