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

        static func uiFont(size: CGFloat, weight: CGFloat = 900) -> UIFont {
            let descriptor = UIFontDescriptor(fontAttributes: [
                .name: "InterTight-Regular",
                UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [weightAxis: weight],
            ])
            return UIFont(descriptor: descriptor, size: size)
        }

        static func font(size: CGFloat, weight: CGFloat = 900) -> Font {
            Font(uiFont(size: size, weight: weight))
        }

        /// How `text` sits in its box when set in the display font at `size` with `tracking` after every letter: the
        /// box's width (the advance, tracking included), and where the letters' ink starts and ends in it (the ink may
        /// run a little past the box when the tracking is negative).
        struct Ink: Equatable {
            let advance: CGFloat
            let minX: CGFloat
            let maxX: CGFloat
        }

        static func ink(of text: String, size: CGFloat, tracking: CGFloat, weight: CGFloat = 900) -> Ink {
            let attributed = NSAttributedString(
                string: text,
                attributes: [.font: uiFont(size: size, weight: weight), .kern: tracking]
            )
            let line = CTLineCreateWithAttributedString(attributed)
            let image = CTLineGetImageBounds(line, nil)
            let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            return Ink(advance: advance, minX: image.minX, maxX: image.maxX)
        }

        /// The advance of `text` set in the display font at `size` with `tracking` after every letter.
        static func width(of text: String, size: CGFloat, tracking: CGFloat) -> CGFloat {
            ink(of: text, size: size, tracking: tracking).advance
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
        /// "Friends": Inter Tight 800, 22 pt, line 26.
        static let friendsSize: CGFloat = 22
        static let friendsWeight: CGFloat = 800
        static let friendsLine: CGFloat = 26
        static let friendsTracking: CGFloat = -0.5
        /// A day's label in `label`, on a 16 pt line.
        static let dayLabelLine: CGFloat = 16
        /// The app's small label, in sentence case with no extra tracking: "5 titles", "Up next", a day, a username,
        /// Profile's section headings.
        static let label = Font.system(size: 13, weight: .semibold)
    }
}
