import CoreGraphics
import Foundation

/// Where everything in Home's header and closed row goes, as pure functions of the page's width and the status bar's
/// height, so the lines that grow out of the mark can land exactly on the posters at every width. Coordinates are the
/// page's: x across the whole screen, y down from the top of Home's content (the status bar's height below the screen's
/// top). The design is drawn at 430 pt (`HomePlastinate.referenceWidth`); only the word's height scales with the width,
/// the way the picture does.
nonisolated struct HomeHeaderLayout: Equatable {
    let width: CGFloat
    let topInset: CGFloat

    // MARK: Fixed numbers

    /// From the word's top to its baseline: 0.86 of the font size.
    static let baselineShare: CGFloat = 0.86
    /// The font's x-height share, which the mark's body is as tall as.
    static let xHeightShare: CGFloat = 0.54
    /// The logo path's own units: its body runs from 72 to 600 (the x-height), its three prongs hang to 875.
    static let logoBodyTop: CGFloat = 72
    static let logoBaseline: CGFloat = 600
    static let logoBottom: CGFloat = 875
    static let logoHalfWidth: CGFloat = 355
    /// The date sits this far above the word's top, the avatar its own height and 10 pt above the date.
    static let dateAboveWord: CGFloat = 20
    static let avatarSize: CGFloat = 36
    static let avatarAboveDate: CGFloat = 10
    /// The date's line.
    static let dateLine: CGFloat = 16
    /// "H" ends this far before the mark and "me" starts this far after it.
    static let wordGap: CGFloat = 1
    /// From the tail's tip (the lowest prong) to the closed row's top, where the lines land; the posters are 2 pt below.
    static let tailToRow: CGFloat = 72

    /// The "H" and the "me" as the word sets them (80 pt Inter Tight Black, tracking -3): each one's box and where its
    /// ink starts and ends in it.
    static let hInk = HomePlastinate.Display.ink(
        of: "H", size: HomePlastinate.Text.wordSize, tracking: HomePlastinate.Text.wordTracking
    )
    static let meInk = HomePlastinate.Display.ink(
        of: "me", size: HomePlastinate.Text.wordSize, tracking: HomePlastinate.Text.wordTracking
    )
    /// The "H" box's width, the tracking after it included.
    static let hBoxWidth: CGFloat = hInk.advance

    /// Page points per logo unit: the mark's body (units 72 to 600) is the font's x-height.
    static let unit: CGFloat = xHeightShare * HomePlastinate.Text.wordSize / (logoBaseline - logoBodyTop)
    /// The mark's box (the logo's own 710 x 803 units).
    static let markWidth: CGFloat = 2 * logoHalfWidth * unit
    static let markHeight: CGFloat = (logoBottom - logoBodyTop) * unit

    /// The word's ink from the "H"'s left edge to the "e"'s right edge, with the mark between them.
    static let inkSpan: CGFloat = hInk.advance + wordGap + markWidth + wordGap + meInk.maxX - hInk.minX

    init(width: CGFloat, topInset: CGFloat) {
        self.width = width
        self.topInset = topInset
    }

    // MARK: The word

    /// The design's vertical places scale with the width, like the picture.
    var scale: CGFloat { width / HomePlastinate.referenceWidth }
    /// Where the word's top is on screen at rest (231 at 430 pt).
    var wordTopOnScreen: CGFloat { 231 * scale }
    var wordTop: CGFloat { wordTopOnScreen - topInset }
    var baseline: CGFloat { wordTop + Self.baselineShare * HomePlastinate.Text.wordSize }

    var unit: CGFloat { Self.unit }

    /// The page's middle: the word's ink, the profile picture and the date are all centered on it, so the mark sits
    /// left of it by however much the word needs.
    var centerX: CGFloat { width / 2 }

    /// The mark's box (the logo's own 710 x 803 units), its unit 600 on the baseline.
    var markRect: CGRect {
        CGRect(
            x: hLeft + Self.hBoxWidth + Self.wordGap,
            y: baseline + (Self.logoBodyTop - Self.logoBaseline) * unit,
            width: Self.markWidth,
            height: Self.markHeight
        )
    }

    /// The word's three pieces: "H" ends before the mark's left edge, "me" starts after its right edge, and the ink
    /// from the "H"'s left to the "e"'s right is centered on the page.
    var hLeft: CGFloat { centerX - Self.inkSpan / 2 - Self.hInk.minX }
    var meLeft: CGFloat { markRect.maxX + Self.wordGap }

    /// The profile picture is centered above the date, and the date above the word.
    var avatarLeft: CGFloat { centerX - Self.avatarSize / 2 }
    var dateTop: CGFloat { wordTop - Self.dateAboveWord }
    var avatarTop: CGFloat { dateTop - Self.avatarAboveDate - Self.avatarSize }

    // MARK: The mark's prongs

    /// Where each line leaves the mark: the two wings' tips and the tail's end.
    var leftWing: CGPoint { prong(x: -318, y: 640, lift: 2) }
    var rightWing: CGPoint { prong(x: 318, y: 640, lift: 2) }
    var tail: CGPoint { prong(x: 0, y: 875, lift: 3) }

    private func prong(x: CGFloat, y: CGFloat, lift: CGFloat) -> CGPoint {
        CGPoint(x: markRect.midX + x * unit, y: baseline + (y - Self.logoBaseline) * unit - lift)
    }

    // MARK: The closed row

    /// The closed row's top, where the lines land; the posters are 2 pt below it.
    var rowTop: CGFloat { tail.y + Self.tailToRow }
    /// The header's height while no tile is open: down to the row.
    var restHeight: CGFloat { rowTop }
    /// The header's height while a tile is open: the open tile starts at the same place on screen on every phone
    /// (`OpenPose.sectionTopScreen`), so its centered poster's foot is always 378 pt down.
    var openHeight: CGFloat { OpenPose.sectionTopScreen - topInset }
}

/// Where Up next, Friends and the cord's bend sit under the closed row.
nonisolated enum HomeSectionSpec {
    /// From the closed row's bottom to whatever comes next: Up next's glass plate, or the Friends heading with no Up next.
    static let rowToNext: CGFloat = 44
    /// Up next's glass plate, under its heading: 11 pt, the 54 pt posters, 11 pt.
    static let upNextHeight: CGFloat = 76
    /// From the plate's bottom to the Friends heading.
    static let upNextToFriends: CGFloat = 28
    /// The S-bend starts this far above the closed row's headings, just under the posters.
    static let bendAboveHeadings: CGFloat = 4
    /// Everything left of this is the cord's; headings, posters and words start at `contentLeft`.
    static let cordX: CGFloat = 28
    static let contentLeft: CGFloat = 54
    static let rightInset: CGFloat = 20

    /// Where the S-bend starts, in the page's y, for a closed row whose top (where the lines land) is `rowTop`: just under
    /// the posters. From there it passes between the two headings and under In progress's small caps.
    static func bendStart(rowTop: CGFloat) -> CGFloat {
        rowTop + TileGeometry.titleClosedTop - bendAboveHeadings
    }

    /// Where the cord reaches the left edge, heading straight down: level with the top of whatever comes after the closed
    /// row (Up next's plate, or the Friends heading).
    static func bendEnd(rowTop: CGFloat) -> CGFloat {
        rowTop + TileGeometry.closedHeight + rowToNext
    }
}
