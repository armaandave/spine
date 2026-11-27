import SwiftUI

/// Every number, color, font and motion curve of the Home redesign. Views read these and hard-code none.
nonisolated enum HomeDesign {
    // MARK: Metric

    nonisolated enum Metric {
        static let pageMargin: CGFloat = 16
        static let tileGap: CGFloat = 12
        static let tileOpenHeight: CGFloat = 410
        /// The closed row: two groups of three posters with their headings under them, from where the lines land to the
        /// bottom of the small caps under each heading.
        static let tileClosedHeight: CGFloat = 140
        static let tileCorner: CGFloat = 30

        /// 30% shorter than the mock's 164.
        static let cardHeight: CGFloat = 115
        /// A log that draws its bar and has a review line (or the spoilers chip) to keep: one line taller, so the line
        /// sits between the headline and the bar.
        static let logCardHeight: CGFloat = 136
        /// The log's check at the end of its bar, and the gap before it.
        static let checkSize: CGFloat = 14
        static let checkGap: CGFloat = 8
        static let cardCorner: CGFloat = 20
        static let cardPoster = CGSize(width: 60, height: 90)
        static let cardSquare = CGSize(width: 90, height: 90)
        /// The poster's (or square art's) left and top inset.
        static let cardInset: CGFloat = 12
        /// Where the text starts when the art is a poster (square art: `cardTextLeadingSquare`): inset, art, 14.
        static let cardTextLeading: CGFloat = 86
        static let cardTextLeadingSquare: CGFloat = 116
        static let cardTrailing: CGFloat = 14
        static let cardGap: CGFloat = 10
        static let cardTextTop: CGFloat = 9
        /// The meter's drawing ends this far above the card's bottom, level with the counts.
        static let meterBottom: CGFloat = 15
        /// A window meter's series line ends this far above the card's bottom.
        static let meterLineBottom: CGFloat = 17

        static let glowHeight: CGFloat = 440

        static let carouselPoster = CGSize(width: 120, height: 180)
        static let carouselStep: CGFloat = 134
        static let carouselTop: CGFloat = 70
        static let carouselRestScale: CGFloat = 0.84
        static let carouselRestBrightness: Double = 0.5
        static let posterRadius: CGFloat = 12

        /// One of the posters in the closed row: the three on each side of the seam. `x` and `y` are the poster's
        /// top-left in the row (the page's content width wide, the page margins left out), `degrees` its rotation,
        /// `brightness` what the black overlay leaves of it (1 is untouched).
        nonisolated struct Fan: Equatable {
            let x: CGFloat
            let y: CGFloat
            let width: CGFloat
            let height: CGFloat
            let degrees: Double
            let brightness: Double
            let z: Double
            let opacity: Double
        }

        /// The closed row: three posters in a group on each side of the middle, left to right, the In progress group
        /// against the left margin and the Trending group against the right one.
        static let stripGap: CGFloat = 10
        /// Between the two groups.
        static let stripGroupGap: CGFloat = 24
        /// The posters' top, below the row's top (where the lines land).
        static let stripTop: CGFloat = 2
        static let stripCorner: CGFloat = 4
        /// A poster's height over its width.
        static let stripRatio: CGFloat = 1.5

        /// A strip poster's width: what is left of the page's content after the middle gap and four poster gaps, in
        /// six (56 at 430 pt, about 49.5 at 393 pt).
        static func stripPosterWidth(contentWidth: CGFloat) -> CGFloat {
            ((contentWidth - stripGroupGap) / 2 - 2 * stripGap) / 3
        }

        /// The poster at `index` (0 to 2 from the group's left; anything else waits hidden at the last place) in the
        /// group on the side `side` of the middle: -1 for In progress, which sits on the left, and 1 for Trending.
        static func fan(index: Int, side: CGFloat, contentWidth: CGFloat) -> Fan {
            let role = min(max(index, 0), 2)
            let width = stripPosterWidth(contentWidth: contentWidth)
            let group = 3 * width + 2 * stripGap
            let left = side < 0 ? 0 : contentWidth - group
            let shown = index <= 2
            return Fan(
                x: left + CGFloat(role) * (width + stripGap),
                y: stripTop,
                width: width,
                height: width * stripRatio,
                degrees: 0,
                brightness: 1,
                z: shown ? (role == 1 ? 5 : 4) : 1,
                opacity: shown ? 1 : 0
            )
        }
    }

    // MARK: Palette

    nonisolated enum Palette {
        static let starGold = Color(red: 0xFF / 255, green: 0xD4 / 255, blue: 0x5C / 255)
        static let heart = Color(red: 0xFF / 255, green: 0x6B / 255, blue: 0x8A / 255)
        /// The rewatch glyph on dark-ink cards, and the deeper green that still reads on light-ink cards.
        static let rewatchGreen = Color(red: 0x4A / 255, green: 0xDE / 255, blue: 0x80 / 255)
        static let rewatchGreenDeep = Color(red: 0x0F / 255, green: 0x7A / 255, blue: 0x3B / 255)
        /// The spoiler eye: a muted brick red, softer than a warning red, on dark and light art alike.
        static let spoilerRed = Color(red: 0xC9 / 255, green: 0x52 / 255, blue: 0x4A / 255)
        /// Text on light art.
        static let lightInk = Color(red: 0x0D / 255, green: 0x1A / 255, blue: 0x1F / 255)
        /// Initials on an avatar disc.
        static let avatarInk = Color(red: 0x1B / 255, green: 0x1B / 255, blue: 0x1B / 255)
        static let pageBackground = Color.black
        /// WCAG relative luminance of a poster's accent color at or above which its card gets dark text.
        static let lightInkMinLuminance: Double = 0.40
    }

    // MARK: Text

    nonisolated enum Text {
        static let username = Font.system(size: 13.5, weight: .bold)
        static let title = Font.system(size: 17, weight: .semibold)
        static let tag = Font.system(size: 15, weight: .bold)
        static let headline = Font.system(size: 15)
        static let review = Font.system(size: 14)
        static let quiet = Font.system(size: 13.5, weight: .semibold)
        static let counts = Font.system(size: 12.5, weight: .bold)
        static let pill = Font.system(size: 12.5, weight: .bold)
        /// The day after a card's username.
        static let day = Font.system(size: 12, weight: .medium)
        static let tileTitle = Font.system(size: 17, weight: .heavy)
        static let tileTitleOpen = Font.system(size: 24, weight: .heavy)
        static let tileSubtitle = Font.system(size: 12, weight: .semibold)
        static let panelTitle = Font.system(size: 19, weight: .heavy)

        /// Every fixed-size row clamps its Dynamic Type with this.
        static let maxCategory = DynamicTypeSize.xxLarge
    }

    // MARK: Motion

    nonisolated enum Motion {
        /// The design's cubic-bezier(.25, 1, .35, 1).
        static let softCurve = (c1x: 0.25, c1y: 1.0, c2x: 0.35, c2y: 1.0)
        /// The design's cubic-bezier(.3, 1.2, .4, 1).
        static let springCurve = (c1x: 0.3, c1y: 1.2, c2x: 0.4, c2y: 1.0)

        // Durations in seconds, as plain numbers.
        static let tileHeightDuration = 0.62
        static let tileWidthDuration = 0.62
        static let transformDuration = 0.45
        static let panelRiseDuration = 0.319
        static let springDuration = 0.7
        static let glowCrossfadeDuration = 0.3
        /// What every animation becomes when Reduce Motion is on.
        static let reducedDuration = 0.1

        /// The design's cubic-bezier(.25, 1, .35, 1) is front-loaded: nearly all of a poster's flight happens in the
        /// first quarter of its time, which is why the old close read as a whip. The close uses this gentler curve
        /// instead: it still settles without overshoot (no control point leaves 0...1) but spreads the travel over
        /// the whole duration, so each poster's path is easy to follow.
        static let closeCurve = (c1x: 0.33, c1y: 0.55, c2x: 0.2, c2y: 1.0)

        // A tile opens and closes over these lengths, both ways. Everything that moves does so on `closeCurve`
        // and together: the tile's frame, the page below it, the front poster and its two neighbors share one
        // duration and start at the same moment (no stagger), so they travel in step.
        static let closeFrameDuration = 0.548
        /// The other tile going out and coming back in: its slide and shrink and its fade.
        static let closeSlideDuration = 0.446
        static let closeTileFadeDuration = 0.289
        static let closeNeighborDelay = 0.0
        static let closeNeighborDuration = 0.548
        /// The posters that end hidden behind the front one draw in while they fade.
        static let closeRestDuration = 0.383
        static let closeFadeDuration = 0.191

        // Opening is the close played backwards in time, on the same curve and over the same lengths: the front
        // poster and its two neighbors travel together for `closeNeighborDuration`, and the posters that were
        // hidden behind the front one start late so that each ends exactly with the others. They stay invisible
        // until they have landed, off the screen's edges: the row is not clipped, so a fade in flight showed them.
        static let openFrontDelay = closeNeighborDelay
        static let openRestDelay = closeNeighborDuration - closeRestDuration
        static let openFadeDelay = closeNeighborDuration

        static func soft(duration: Double, reduceMotion: Bool) -> Animation {
            guard !reduceMotion else { return reduced }
            return .timingCurve(softCurve.c1x, softCurve.c1y, softCurve.c2x, softCurve.c2y, duration: duration)
        }

        /// A tile closing: `closeCurve` over `duration`.
        static func closing(duration: Double, reduceMotion: Bool) -> Animation {
            guard !reduceMotion else { return reduced }
            return .timingCurve(closeCurve.c1x, closeCurve.c1y, closeCurve.c2x, closeCurve.c2y, duration: duration)
        }

        static func tileHeight(reduceMotion: Bool) -> Animation {
            soft(duration: tileHeightDuration, reduceMotion: reduceMotion)
        }

        static func tileWidth(reduceMotion: Bool) -> Animation {
            soft(duration: tileWidthDuration, reduceMotion: reduceMotion)
        }

        static func transform(reduceMotion: Bool) -> Animation {
            soft(duration: transformDuration, reduceMotion: reduceMotion)
        }

        static func panelRise(reduceMotion: Bool) -> Animation {
            soft(duration: panelRiseDuration, reduceMotion: reduceMotion)
        }

        static func spring(reduceMotion: Bool) -> Animation {
            guard !reduceMotion else { return reduced }
            return .timingCurve(
                springCurve.c1x, springCurve.c1y, springCurve.c2x, springCurve.c2y,
                duration: springDuration
            )
        }

        /// The small bounce on a checked tick or a pressed control.
        static func pop(reduceMotion: Bool) -> Animation {
            guard !reduceMotion else { return reduced }
            return .spring(response: 0.4, dampingFraction: 0.6)
        }

        static func glowCrossfade(reduceMotion: Bool) -> Animation {
            guard !reduceMotion else { return reduced }
            return .easeOut(duration: glowCrossfadeDuration)
        }

        static var reduced: Animation {
            .easeOut(duration: reducedDuration)
        }
    }
}
