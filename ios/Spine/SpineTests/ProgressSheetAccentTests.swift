import SwiftUI
import XCTest
@testable import Spine

/// The poster color a progress sheet marks today's part with.
@MainActor
final class ProgressSheetAccentTests: XCTestCase {
    private func swatch(_ hex: String, _ share: Double) -> PosterSwatch { PosterSwatch(hex: hex, share: share) }

    /// How far apart the accent's hue is from `hex`'s, round the wheel: 0 to 0.5.
    private func hueGap(_ color: MeterTint.RGB, _ hex: String) throws -> Double {
        let gap = abs(color.hsb.hue - (try XCTUnwrap(MeterTint.RGB(hex: hex))).hsb.hue)
        return min(gap, 1 - gap)
    }

    func testEachPosterGivesItsOwnHueAndReadsAsSmallText() throws {
        // Bright, dark, neon and dusty ones, in both contrast settings.
        for hex in ["#C8102E", "#7A1010", "#10206A", "#1F6FB2", "#0A4F2A", "#00FF40", "#B48A5A", "#5A3E8C", "#B8AD95"] {
            for highContrast in [false, true] {
                let color = ProgressSheetAccent.pick(from: [swatch("#050505", 0.6), swatch(hex, 0.4)], highContrast: highContrast)
                XCTAssertEqual(try hueGap(color, hex), 0, accuracy: 0.01, hex)
                XCTAssertGreaterThanOrEqual(
                    HomeTitleTint.contrast(color, ProgressSheetAccent.backgroundLuminance), highContrast ? 7 : 4.5, hex
                )
            }
        }
    }

    func testAColorThatAlreadyReadsIsLeftAlone() throws {
        let orange = try XCTUnwrap(MeterTint.RGB(hex: "#F2A65A"))
        XCTAssertGreaterThan(HomeTitleTint.contrast(orange, ProgressSheetAccent.backgroundLuminance), 4.5)
        let color = ProgressSheetAccent.pick(from: [swatch("#F2A65A", 1)])
        XCTAssertEqual(color.red, orange.red, accuracy: 0.001)
        XCTAssertEqual(color.green, orange.green, accuracy: 0.001)
        XCTAssertEqual(color.blue, orange.blue, accuracy: 0.001)
    }

    func testBlackGreyAndPaperGiveWayToThePostersRealColor() throws {
        // Hades' and Death Stranding's own palettes, and a cream cover with a little blue between them.
        let hades = [swatch("#723B2E", 0.293), swatch("#020101", 0.257), swatch("#A5987D", 0.169), swatch("#ED6C3F", 0.074)]
        XCTAssertEqual(try hueGap(ProgressSheetAccent.pick(from: hades), "#ED6C3F"), 0, accuracy: 0.01)
        let paper = [swatch("#E8DCC8", 0.6), swatch("#ADACAC", 0.3), swatch("#1F6FB2", 0.08)]
        XCTAssertEqual(try hueGap(ProgressSheetAccent.pick(from: paper), "#1F6FB2"), 0, accuracy: 0.01)
        let nearlyGrey = [swatch("#0F1111", 0.733), swatch("#343F42", 0.239), swatch("#8B7B59", 0.028)]
        XCTAssertEqual(try hueGap(ProgressSheetAccent.pick(from: nearlyGrey), "#8B7B59"), 0, accuracy: 0.01)
    }

    func testNoPosterOrNoColorIsTheNeutralWhite() {
        XCTAssertEqual(ProgressSheetAccent.pick(from: nil), ProgressSheetAccent.neutral)
        XCTAssertEqual(
            ProgressSheetAccent.pick(from: [swatch("#050505", 0.5), swatch("#8A8A8A", 0.49), swatch("#C8102E", 0.01)]),
            ProgressSheetAccent.neutral
        )
    }

    func testTheServersColorsComeFirstThenTheOnesCountedHere() {
        let blue = [swatch("#1F6FB2", 1)], red = [swatch("#C8102E", 1)]
        func color(palette: [PosterSwatch]?, counted: [PosterSwatch]?) -> Color {
            ProgressSheetAccent.color(for: ProgressSheetPoster(url: nil, palette: palette), counted: counted, highContrast: false)
        }
        XCTAssertEqual(color(palette: blue, counted: red), ProgressSheetAccent.pick(from: blue).color)
        XCTAssertEqual(color(palette: nil, counted: red), ProgressSheetAccent.pick(from: red).color)
        XCTAssertEqual(color(palette: nil, counted: nil), ProgressSheetAccent.neutral.color)
    }
}
