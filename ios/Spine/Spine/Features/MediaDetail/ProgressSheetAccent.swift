import SwiftUI

/// The poster a progress sheet takes its accent from, with the server's count of its colors when it sent one.
nonisolated struct ProgressSheetPoster: Equatable, Sendable {
    let url: URL?
    let palette: [PosterSwatch]?

    init(url: String?, palette: [PosterSwatch]?) {
        self.url = url.flatMap(URL.init(string:))
        self.palette = palette
    }

    @MainActor
    init(detail: MediaDetail) {
        self.init(url: detail.displayPosterURL, palette: detail.posterPalette)
    }

    @MainActor
    init(media: MediaSummary) {
        self.init(url: media.displayPosterURL, palette: media.posterPalette)
    }
}

/// The color of today's part on a progress sheet, its bar and its words: the poster's primary color, counted like
/// every other poster color (`PosterPaletteStore`) and tuned to read as small bold text on the sheet's dark glass.
nonisolated enum ProgressSheetAccent {
    /// The sheet's glass under the caption, as a relative luminance (about rgb 0.23, measured over Home).
    static let backgroundLuminance = 0.042
    /// WCAG's ratio for small text, and the stricter one with Increase Contrast.
    static let minimumContrast = 4.5
    static let highContrastMinimum = 7.0
    /// A swatch with less color than this (CIELAB chroma) is a grey or a white, not the poster's color.
    static let minimumChroma = 12.0
    /// Dusty colors get this much more saturation, up to `dustyLimit`, so they stand apart from the grey earlier part;
    /// neon ones come down to `neonLimit`.
    static let dustyBoost = 1.5
    static let dustyLimit = 0.45
    static let neonLimit = 0.8
    /// Without a poster, or with one that has no color: the white the app's other poster colors fall back to.
    static let neutral = MeterTint.RGB(red: 0.97, green: 0.97, blue: 0.97)

    /// The poster's primary color, readable on the sheet: the one that covers the most with a strong lean toward the
    /// colorful, so a cover's black, paper and greys give way to the color it is known by. `neutral` when it has none.
    static func pick(from swatches: [PosterSwatch]?, highContrast: Bool = false) -> MeterTint.RGB {
        let colors = (swatches ?? []).compactMap { swatch -> (rgb: MeterTint.RGB, score: Double)? in
            guard swatch.share >= MeterTint.minimumShare, let rgb = MeterTint.RGB(hex: swatch.hex) else { return nil }
            let chroma = HomeTitleTint.chroma(HomeTitleTint.lab(of: rgb))
            return chroma >= minimumChroma ? (rgb, swatch.share.squareRoot() * chroma) : nil
        }
        guard let primary = colors.max(by: { $0.score < $1.score }) else { return neutral }
        return readable(primary.rgb, contrast: highContrast ? highContrastMinimum : minimumContrast)
    }

    /// `color` with its saturation tuned, brightened and then mixed toward white only as far as `contrast` asks, so it
    /// stays the poster's own hue.
    static func readable(_ color: MeterTint.RGB, contrast: Double) -> MeterTint.RGB {
        let hsb = color.hsb
        let vivid = min(max(hsb.saturation, min(hsb.saturation * dustyBoost, dustyLimit)), neonLimit)
        var result = MeterTint.RGB(hue: hsb.hue, saturation: vivid, brightness: hsb.brightness)
        for step in 1...8 where HomeTitleTint.contrast(result, backgroundLuminance) < contrast {
            let brightness = hsb.brightness + (1 - hsb.brightness) * Double(step) / 8
            result = MeterTint.RGB(hue: hsb.hue, saturation: vivid, brightness: brightness)
        }
        let bright = result
        for step in 1...20 where HomeTitleTint.contrast(result, backgroundLuminance) < contrast {
            result = bright.mixed(toward: .white, by: Double(step) * 0.05)
        }
        return result
    }

    /// The accent for `poster`: from the server's colors, else the ones counted on this device. `counted` is the
    /// sheet's own count, which also keeps its color while a changed poster is counted.
    static func color(for poster: ProgressSheetPoster, counted: [PosterSwatch]?, highContrast: Bool) -> Color {
        let known = PosterPaletteStore.shared.known(server: poster.palette, url: poster.url)
        return pick(from: known ?? counted, highContrast: highContrast).color
    }
}

private struct CountsPosterColors: ViewModifier {
    let poster: ProgressSheetPoster
    @Binding var colors: [PosterSwatch]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.task(id: poster) {
            let store = PosterPaletteStore.shared
            guard store.known(server: poster.palette, url: poster.url) == nil,
                  let counted = await store.swatches(server: nil, url: poster.url),
                  !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.45)) { colors = counted }
        }
    }
}

extension View {
    /// Counts the poster's colors on this device when the server sent none, for a progress sheet's accent.
    func countsPosterColors(of poster: ProgressSheetPoster, into colors: Binding<[PosterSwatch]?>) -> some View {
        modifier(CountsPosterColors(poster: poster, colors: colors))
    }
}
