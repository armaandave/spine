import CoreGraphics

/// The light behind what he holds: the title's own colour at one quiet strength for every title, so a loud poster never
/// takes the screen over and a dark one is never missing.
nonisolated enum GuideGlow {
    /// How bright the light is at the top of the screen, as a share of full: about the strength of a mid-tone poster's.
    static let brightness = 0.21
    /// The most colour it carries: the loudest red is still a dim red.
    static let saturationCap = 0.8
    /// How far down the screen it reaches, in points.
    static let height: CGFloat = 520

    /// The light at the top of the screen for a poster whose colour is `accentHex`; a title with none gets a plain grey one
    /// of the same strength.
    static func tint(accentHex: String?) -> MeterTint.RGB {
        guard let accent = accentHex.flatMap(MeterTint.RGB.init(hex:)) else {
            return MeterTint.RGB(hue: 0, saturation: 0, brightness: brightness)
        }
        let hsb = accent.hsb
        return MeterTint.RGB(hue: hsb.hue, saturation: min(hsb.saturation, saturationCap), brightness: brightness)
    }
}
