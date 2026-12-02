import SketchedSpine
import XCTest
@testable import Spine

/// Home's main cord as a hand-sketched spine: how wide it is along the line, its bones (every one its own, the first at the
/// mark's tail), the fibres parting around the drops, and that the page top and the feed's rows draw one spine with no seam.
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
        // With a tile open it starts small again at the bend (the glass's bottom edge), then the same bend and feed.
        var open = envelope
        open.open = 1
        XCTAssertEqual(open.half(300), 2.2, accuracy: accuracy)
        XCTAssertEqual(open.half(400), 7.4, accuracy: accuracy)
        XCTAssertEqual(open.half(486), 5, accuracy: accuracy)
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

    func testTheFeedsLastRowEndsOnAWholeBone() {
        let open = HomeSpine.row(top: 233.5, height: 200.25, x: 28)
        let ending = HomeSpine.row(top: 233.5, height: 200.25, x: 28, ends: true)
        let lowest = { (drawing: HomeSpine.Drawing) in drawing.layers.flatMap { $0.lines.flatMap { $0 } }.map(\.y).max() ?? 0 }
        XCTAssertGreaterThan(lowest(open), 200.25, "a row's spine runs on past its end, into the next")
        XCTAssertLessThanOrEqual(lowest(ending), 200.25, "the feed's last stops inside it")
        XCTAssertGreaterThan(lowest(ending), 200.25 - HomeSpine.feedPitch * 1.3 - 2 * HomeSpine.endRoom)
    }
}
