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

    /// The light at the top of the screen for a poster: the colour the server saved for it, else the poster's own, taken
    /// from the colours counted on it (`swatches`), else (no picture to read) a plain grey of the same strength.
    ///
    /// A poster's own colour is its loudest big area, chosen the way the poster pills and the In progress meter choose:
    /// black borders, white paper and specks are left out, and among the rest a vivid colour beats a dull one that covers
    /// a little more, so a poster that is mostly brown with a red in it lights red, not brown.
    static func tint(accentHex: String?, swatches: [PosterSwatch]? = nil) -> MeterTint.RGB {
        let colour = accent(accentHex) ?? swatches.flatMap { MeterTint.make(from: $0)?.ramp.first }
        guard let colour else {
            return MeterTint.RGB(hue: 0, saturation: 0, brightness: brightness)
        }
        let hsb = colour.hsb
        return MeterTint.RGB(hue: hsb.hue, saturation: min(hsb.saturation, saturationCap), brightness: brightness)
    }

    /// The server's saved colour for a poster, when it sent one that reads.
    private static func accent(_ hex: String?) -> MeterTint.RGB? {
        hex.flatMap(MeterTint.RGB.init(hex:))
    }

    /// The light for `media`. A saved colour, the server's counted colours or ones counted here before are used at once,
    /// with nothing to wait for. Otherwise the poster is counted now, from the picture the app already loaded, off the
    /// main thread and once per poster, and this returns when it is; a title with no picture, or one that can't be read,
    /// gets the plain grey.
    @MainActor
    static func light(for media: MediaSummary) async -> GuideGlowLight {
        var swatches: [PosterSwatch]?
        if accent(media.posterAccentColor) == nil {
            let url = FeedCardArt.url(from: media.displayPosterURL)
            swatches = PosterPaletteStore.shared.known(server: media.posterPalette, url: url)
            if swatches == nil, url != nil {
                swatches = await PosterPaletteStore.shared.swatches(server: nil, url: url)
            }
        }
        return GuideGlowLight(id: media.id, tint: tint(accentHex: media.posterAccentColor, swatches: swatches))
    }
}

/// One title's light as the stage draws it: whose it is, so a new title's fades in over the old, and its colour.
nonisolated struct GuideGlowLight: Equatable, Sendable {
    let id: String
    let tint: MeterTint.RGB
}
