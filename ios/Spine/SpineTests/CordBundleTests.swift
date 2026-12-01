import XCTest
@testable import Spine

/// The main cord as a fibre bundle: its width along the cord, its fibres' places, and that the feed's rows carry it on.
final class CordBundleTests: XCTestCase {
    private let accuracy: CGFloat = 0.0001

    // MARK: Width

    func testTheBandIsAsWideAsTheDesignSaysAtEveryKeyframe() {
        let band = CordBundle.Band(bendStart: 300, bendEnd: 420)
        XCTAssertEqual(band.half(0), 2.2, accuracy: accuracy)
        XCTAssertEqual(band.half(46), 7.4, accuracy: accuracy, "wide between the inner posters")
        XCTAssertEqual(band.half(300 - 6), 7.4, accuracy: accuracy)
        XCTAssertEqual(band.half(300 + 120 * 0.55), 4.6, accuracy: accuracy, "narrowing through the bend")
        XCTAssertEqual(band.half(420 + 34), 3.3, accuracy: accuracy)
        XCTAssertEqual(band.half(5000), 3.3, accuracy: accuracy, "a calm strand down the feed")
        XCTAssertEqual(band.half(-10), 2.2, accuracy: accuracy)
        // Between keyframes it eases, never leaving the keys' own range.
        for s in stride(from: CGFloat(0), through: 600, by: 3) {
            XCTAssertGreaterThanOrEqual(band.half(s), 2.2 - accuracy)
            XCTAssertLessThanOrEqual(band.half(s), 7.4 + accuracy)
        }
        // About 14 to 15 pt across between the inner posters, which are 24 pt apart.
        XCTAssertEqual(band.half(120) * 2, 14.8, accuracy: 0.001)
        XCTAssertLessThan(band.half(120) * 2, 24)
    }

    func testAnOpenBundleStartsNarrowAtTheGlassAndOpensOut() {
        let open = CordBundle.Band(bendStart: 300, bendEnd: 520, open: 1)
        XCTAssertEqual(open.half(300), 2, accuracy: accuracy)
        XCTAssertGreaterThan(open.half(340), 6)
        XCTAssertEqual(open.half(520 + 34), 3.3, accuracy: accuracy)
        // And it is the closed one's at 0, blending in between.
        let closed = CordBundle.Band(bendStart: 300, bendEnd: 520)
        let half = CordBundle.Band(bendStart: 300, bendEnd: 520, open: 0.5)
        XCTAssertEqual(half.half(300), (closed.half(300) + open.half(300)) / 2, accuracy: accuracy)
    }

    // MARK: Fibres

    func testTheFibresAreSeededSoTheyAreTheSameEveryLaunch() {
        let fibres = CordBundle.fibres
        XCTAssertEqual(fibres.count, 9)
        for fibre in fibres {
            XCTAssertTrue((0.38 ... 0.8).contains(fibre.width), "\(fibre.width)")
            XCTAssertTrue((0.34 ... 0.8).contains(fibre.opacity), "\(fibre.opacity)")
        }
        XCTAssertEqual(CordBundle.offset(fibre: 4, phase: 1234, half: 5), CordBundle.offset(fibre: 4, phase: 1234, half: 5))
        // Wider band, proportionally wider offsets.
        XCTAssertEqual(
            CordBundle.offset(fibre: 4, phase: 1234, half: 6), 2 * CordBundle.offset(fibre: 4, phase: 1234, half: 3),
            accuracy: accuracy
        )
    }

    func testThePairsTradePlacesAndNoOtherFibreEverCrossesThem() {
        let bases = (0 ..< CordBundle.count).map { CordBundle.fibres[$0].base }
        XCTAssertEqual(bases, bases.sorted(), "the fibres start side by side in order")
        for pair in CordBundle.pairs {
            XCTAssertEqual(pair.b, pair.a + 1, "a pair is two neighbors, so nothing sits between them")
        }
        var swapped = Set<Int>()
        for phase in stride(from: CGFloat(0), through: 6000, by: 2) {
            let places = (0 ..< CordBundle.count).map { CordBundle.place(fibre: $0, phase: phase) }
            for index in 0 ..< CordBundle.count {
                let pair = CordBundle.pairs.first { $0.a == index || $0.b == index }
                if let pair {
                    // A pair member stays between the pair's two bases.
                    let low = min(bases[pair.a], bases[pair.b]), high = max(bases[pair.a], bases[pair.b])
                    XCTAssertGreaterThanOrEqual(places[index], low - accuracy, "phase \(phase)")
                    XCTAssertLessThanOrEqual(places[index], high + accuracy, "phase \(phase)")
                    // The two of a pair are always on opposite halves of their span or at its ends: they swap, never pass others.
                    if places[pair.a] > places[pair.b] { swapped.insert(pair.a) }
                } else {
                    XCTAssertEqual(places[index], bases[index], accuracy: accuracy, "a fibre with no partner keeps its place")
                }
            }
            // The order of the groups never changes: every fibre of one group stays below every fibre of the next.
            for index in 0 ..< CordBundle.count - 1 {
                let samePair = CordBundle.pairs.contains { $0.a == index && $0.b == index + 1 }
                if !samePair { XCTAssertLessThan(places[index], places[index + 1], "phase \(phase), fibres \(index) and \(index + 1)") }
            }
        }
        XCTAssertEqual(swapped, Set(CordBundle.pairs.map(\.a)), "each pair trades places in the first 6000 points")
    }

    func testASwapRunsOverSeventyPointsAndLeavesThePairInTheOtherOrder() {
        let pair = CordBundle.pairs[0]
        let before = (CordBundle.place(fibre: pair.a, phase: 0), CordBundle.place(fibre: pair.b, phase: 0))
        // Far past the first swap and before the second: the two have traded.
        var phase: CGFloat = 0
        var places: [CGFloat] = []
        while phase < 700 {
            places.append(CordBundle.place(fibre: pair.a, phase: phase))
            phase += 1
        }
        XCTAssertEqual(places.first ?? 0, before.0, accuracy: accuracy)
        let traded = places.first { abs($0 - before.1) < 0.0001 }
        XCTAssertNotNil(traded, "the first fibre reaches the other's place")
        // It moves in one smooth sweep (no jump of more than a sixth of the span in a point).
        for (a, b) in zip(places, places.dropFirst()) { XCTAssertLessThan(abs(b - a), 0.06) }
    }

    // MARK: Down the feed

    func testTheFibresInTwoRowsMeetWithNoSeamAndTheTopRunsOnIntoTheFirstRow() {
        let rows: [(top: CGFloat, height: CGFloat)] = [(0, 137.5), (137.5, 96), (233.5, 200.25)]
        let points = rows.map { CordBundle.rowPoints(top: $0.top, height: $0.height) }
        for index in 0 ..< CordBundle.count {
            for (row, next) in zip(rows.indices, rows.indices.dropFirst()) {
                // The same page y gives the same x in both rows.
                let a = points[row][index], b = points[next][index]
                for p in a {
                    let y = p.y + rows[row].top
                    if let q = b.first(where: { abs($0.y + rows[next].top - y) < 0.0001 }) {
                        XCTAssertEqual(p.x, q.x, accuracy: accuracy, "fibre \(index), y \(y)")
                    }
                }
            }
            // It is within the bundle's rest width, always.
            for p in points[2][index] { XCTAssertLessThanOrEqual(abs(p.x - HomeSectionSpec.cordX), 3.3 * 1.01) }
        }
        // The page top's bundle, ending at its bottom edge, is in phase with the first row there.
        let line = CordBundle.line(
            start: CGPoint(x: 200, y: 100), tailY: 102, centerX: 215, edgeX: HomeSectionSpec.cordX,
            bendStart: 300, bendEnd: 400, endY: 700
        )
        let band = CordBundle.Band(bendStart: line.bendStart, bendEnd: line.bendEnd)
        for index in line.points.indices where line.points[index].y >= 500 && line.points[index].y <= 700 {
            let y = line.points[index].y
            let phase = line.arcs[index] + line.phaseShift
            XCTAssertEqual(phase, CordBundle.anchor + (y - 700), accuracy: 0.001, "the top's phase counts up the feed's y")
            XCTAssertEqual(
                CordBundle.offset(fibre: 3, phase: phase, half: band.half(line.arcs[index])),
                CordBundle.offset(fibre: 3, phase: CordBundle.anchor + (y - 700), half: CordBundle.Band.rest),
                accuracy: accuracy
            )
        }
    }
}
