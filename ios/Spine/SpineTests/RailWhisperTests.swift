import UIKit
import XCTest
@testable import Spine

/// The faint poster colour under each post's glass rail: how it fades across the rail, how strong it is, and that the
/// bake itself carries the fade (the row draws it with no mask).
final class RailWhisperTests: XCTestCase {
    func testItFadesFromTheRailsEdgeToNothingAtFourFifthsOfTheRail() {
        XCTAssertEqual(RailWhisper.alpha(at: 0), 1)
        XCTAssertEqual(RailWhisper.alpha(at: RailWhisper.railEdge), 1, accuracy: 0.0001)
        XCTAssertEqual(RailWhisper.alpha(at: RailWhisper.knee), 0.6, accuracy: 0.0001)
        XCTAssertEqual(RailWhisper.alpha(at: 1), 0)
        // 38 % and 78 % of a 370 pt rail, measured from the bake's left edge 30 pt outside the rail.
        XCTAssertEqual(RailWhisper.alpha(at: (30 + 0.38 * 370) / 320), 0.6, accuracy: 0.0001)
        XCTAssertEqual(RailWhisper.alpha(at: (30 + 0.78 * 370) / 320), 0, accuracy: 0.03)
        var last = 1.0
        for step in 0 ... 100 {
            let value = RailWhisper.alpha(at: Double(step) / 100)
            XCTAssertLessThanOrEqual(value, last + 0.000_001)
            last = value
        }
    }

    func testAColourlessPosterShowsAtHalfStrength() {
        XCTAssertEqual(RailWhisper.opacity(accentHex: "#C8302A"), RailWhisper.opacity)
        XCTAssertEqual(RailWhisper.opacity(accentHex: "#8A8F96"), RailWhisper.greyOpacity)
        XCTAssertEqual(RailWhisper.opacity(accentHex: "#FFFFFF"), RailWhisper.greyOpacity)
        XCTAssertEqual(RailWhisper.opacity(accentHex: nil), RailWhisper.greyOpacity)
        XCTAssertLessThan(RailWhisper.greyOpacity, RailWhisper.opacity)
    }

    func testTheBakeIsThePostersShapeFadedToNothingOnTheRight() throws {
        // A solid red "poster", 120 x 180 px.
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 180), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }())
        let poster = renderer.image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 180))
        }
        let baked = try XCTUnwrap(RailWhisperProcessor().process(poster)?.cgImage)
        XCTAssertEqual(baked.width, 120)
        XCTAssertEqual(baked.height, Int((120 * RailWhisper.frame.height / RailWhisper.frame.width).rounded()))
        func alpha(x: Int) throws -> Double {
            let data = try XCTUnwrap(baked.dataProvider?.data as Data?)
            let row = baked.height / 2
            let index = row * baked.bytesPerRow + x * 4 + 3
            return Double(data[index]) / 255
        }
        XCTAssertEqual(try alpha(x: 2), 1, accuracy: 0.02)
        XCTAssertEqual(try alpha(x: Int(RailWhisper.knee * 120)), 0.6, accuracy: 0.03)
        XCTAssertLessThan(try alpha(x: 119), 0.02)
    }
}
