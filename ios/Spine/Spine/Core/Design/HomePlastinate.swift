import CoreText
import SwiftUI
import UIKit

/// The numbers, colors and type of Home's "Plastinate" look (`~/projects/spine-notes/home-friends/round-4`), written at
/// the design's 430 pt phone. Views read these and hard-code none.
nonisolated enum HomePlastinate {
    /// The width the design is drawn at.
    static let referenceWidth: CGFloat = 430

    // MARK: Ink

    /// Warm bone for headings, titles and names, with its quieter steps.
    nonisolated enum Ink {
        static let bone = Color(red: 0xF6 / 255, green: 0xEF / 255, blue: 0xE0 / 255)
        /// Counts, days, subtitles.
        static let ink2 = bone.opacity(0.74)
        /// Outlines of pills.
        static let ink3 = bone.opacity(0.5)
        /// The rule along the top of a post.
        static let rule = bone.opacity(0.30)
        /// The half-point ring round a poster.
        static let ring = bone.opacity(0.34)
        /// A review's text.
        static let text = bone.opacity(0.92)
        /// Every line that grows out of the mark.
        static let ivory = Color(red: 0xED / 255, green: 0xE3 / 255, blue: 0xD1 / 255)
    }

    // MARK: Display type

    /// Inter Tight Black: the bundled variable font (`Resources/Fonts`, registered under `UIAppFonts`) with its weight
    /// axis set to 900 through the font descriptor, at a fixed size (the page's headings do not scale with Dynamic
    /// Type, like the ratings chart's number).
    nonisolated enum Display {
        private static let weightAxis = 0x7767_6874 // 'wght'

        static func uiFont(size: CGFloat) -> UIFont {
            let descriptor = UIFontDescriptor(fontAttributes: [
                .name: "InterTight-Regular",
                UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [weightAxis: 900],
            ])
            return UIFont(descriptor: descriptor, size: size)
        }

        static func font(size: CGFloat) -> Font {
            Font(uiFont(size: size))
        }

        /// The advance of `text` set in the display font at `size` with `tracking` after every letter, as the page
        /// sets it.
        static func width(of text: String, size: CGFloat, tracking: CGFloat) -> CGFloat {
            let attributed = NSAttributedString(
                string: text,
                attributes: [.font: uiFont(size: size), .kern: tracking]
            )
            return attributed.size().width
        }
    }

    // MARK: Type

    nonisolated enum Text {
        /// The word "Home": Inter Tight 900, 80 pt, tracking -3.
        static let wordSize: CGFloat = 80
        static let wordTracking: CGFloat = -3
        /// A section's heading on the closed row and over Up next: 27 pt, line 30.
        static let sectionSize: CGFloat = 27
        static let sectionLine: CGFloat = 30
        static let sectionTracking: CGFloat = -0.8
        /// "Friends": 42 pt, line 44.
        static let friendsSize: CGFloat = 42
        static let friendsLine: CGFloat = 44
        static let friendsTracking: CGFloat = -2
        /// A day word: 32 pt, line 36.
        static let dayWordSize: CGFloat = 32
        static let dayWordLine: CGFloat = 36
        static let dayWordTracking: CGFloat = -1.2
        /// The small caps under a heading: "5 TITLES", "3 COMING UP".
        static let caps = Font.system(size: 10.5, weight: .semibold)
        static let capsTracking: CGFloat = 10.5 * 0.1
    }
}
