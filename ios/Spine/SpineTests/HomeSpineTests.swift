import SketchedSpine
import XCTest
@testable import Spine

/// Home's main cord as a hand-sketched spine: how wide it is along the line, its bones (every one its own, the first where
/// the spine starts), the fibres parting around the drops, that it runs straight down the left edge, and that the page top
/// and the feed's rows draw one spine with no seam.
final class HomeSpineTests: XCTestCase {
    private let accuracy: CGFloat = 0.000_1

    /// A page top like Home's at 430 pt: the spine starts under In progress's heading, its first bone `endRoom` down, and
    /// runs 182 pt to the page top's bottom edge.
    private let pageTop = HomeSpine.Envelope(tip: HomeSpine.endRoom, end: 182)

    // MARK: Width

    func testTheSpineStartsSmallAndGrowsToTheFeedsWidth() {
        let envelope = HomeSpine.Envelope(tip: 6, end: 400)
        XCTAssertEqual(envelope.half(6), 2.2, accuracy: accuracy, "small bones where it starts")
        XCTAssertEqual(envelope.half(46), 5, accuracy: accuracy, "the feed's width 40 pt on")
        var last: CGFloat = 0
        for s in stride(from: CGFloat(6), through: 46, by: 1) {
            XCTAssertGreaterThanOrEqual(envelope.half(s), last - accuracy, "it only grows")
            last = envelope.half(s)
        }
        for s in stride(from: CGFloat(46), through: 5000, by: 7) {
            XCTAssertEqual(envelope.half(s), 5, accuracy: accuracy)
        }
        // A short page top still has the feed's width 30 pt before its bottom edge, so the bones there are the feed's.
        XCTAssertEqual(HomeSpine.Envelope(tip: 6, end: 60).half(30), 5, accuracy: accuracy)
    }

    // MARK: Bones

    func testThePageTopsBonesRunFromWhereTheSpineStartsToItsBottomEdgeOneAfterAnother() {
        let envelope = pageTop
        let bones = HomeSpine.topBones(envelope: envelope)
        XCTAssertEqual(bones.first?.a ?? 0, HomeSpine.endRoom, accuracy: accuracy, "the first starts right where it should")
        for (a, b) in zip(bones, bones.dropFirst()) {
            XCTAssertEqual(a.a + a.p, b.a, accuracy: accuracy, "each starts where the one before ends")
            XCTAssertEqual(b.index, a.index + 1)
        }
        // Each is about as long as its width asks: 10 pt all the way down.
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

    // MARK: Straight

    func testThePageTopsSpineRunsStraightDownTheLeftEdgeAsWideAsTheFeeds() {
        let x = HomeSectionSpec.cordX
        let feed = (0 ..< 5).flatMap { k in
            HomeSpine.row(top: CGFloat(k) * 97.5, height: 97.5, x: x).layers.flatMap { $0.lines.flatMap { $0 } }
        }.map(\.x)
        let left = feed.min() ?? 0
        let right = feed.max() ?? 0
        for length in [CGFloat(60), 182, 400] {
            let points = HomeSpine.top(length: length, x: x).layers.flatMap { $0.lines.flatMap { $0 } }
            XCTAssertGreaterThanOrEqual(points.map(\.y).min() ?? -1, -accuracy, "nothing above where it starts")
            XCTAssertGreaterThan(points.map(\.y).max() ?? 0, length, "on to the feed's first row")
            for p in points {
                XCTAssertGreaterThan(p.x, left - 1, "\(length): \(p)")
                XCTAssertLessThan(p.x, right + 1, "\(length): \(p)")
            }
        }
    }

    // MARK: Seams

    func testThePageTopsLastBonesAreTheFeedsOwn() {
        let bones = HomeSpine.topBones(envelope: pageTop)
        let end = pageTop.end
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

    func testTheFeedsLastRowEndsOnAWholeBone() {
        let open = HomeSpine.row(top: 233.5, height: 200.25, x: 28)
        let ending = HomeSpine.row(top: 233.5, height: 200.25, x: 28, ends: true)
        let lowest = { (drawing: HomeSpine.Drawing) in drawing.layers.flatMap { $0.lines.flatMap { $0 } }.map(\.y).max() ?? 0 }
        XCTAssertGreaterThan(lowest(open), 200.25, "a row's spine runs on past its end, into the next")
        XCTAssertLessThanOrEqual(lowest(ending), 200.25, "the feed's last stops inside it")
        XCTAssertGreaterThan(lowest(ending), 200.25 - HomeSpine.feedPitch * 1.3 - 2 * HomeSpine.endRoom)
    }
}
