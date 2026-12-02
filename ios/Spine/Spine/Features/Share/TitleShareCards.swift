import Nuke
import SwiftUI
import UIKit

/// What a title's share pictures show: the top of its media page (backdrop, logo or title, who made it, the facts, the
/// poster) over Spine's own ratings box. The design is the share canvas's "Title cards" page, Hero + Ratings, with the
/// Light matte on the backdrop. A title card doesn't name who shares it.
struct TitleShareContent {
    let title: String
    /// "Paul Thomas Anderson · 2025"; a season's "Season 2 · 2025".
    let subtitle: String?
    /// "2h 42m · Thriller".
    let facts: String?
    let shape: LogShareContent.ArtShape
    let posterURL: String?
    let backdropURL: URL?
    let logoURL: URL?
    /// Spine's ratings, half a star to five, as the media page counts them.
    let counts: [Int]
    let average: Double
    let ratingCount: Int
    let hasRatings: Bool

    init(detail: MediaDetail) {
        let parts = PostHero.titleParts(detail.displayTitle)
        let year = parts.year ?? DiaryLogFormat.year(detail.releaseDate)
        switch detail.ref.mediaType {
        case "season":
            title = PostHero.titleParts(detail.title).title
            let season = detail.ref.seasonNumber.map { $0 == 0 ? "Specials" : "Season \($0)" }
            subtitle = Self.joined([season, year])
        case "episode":
            title = parts.title
            let code = detail.ref.seasonNumber.flatMap { season in
                detail.ref.episodeNumber.map { "S\(season) E\($0)" }
            }
            subtitle = Self.joined([code, year])
        default:
            title = parts.title
            subtitle = Self.joined([PostHeroFacts.maker(for: detail).map { PostHeroFacts.words(for: $0) }, year])
        }
        let genres = Self.names(detail.details?["genres"])
        let length = PostHeroFacts.length(for: detail).map { PostHeroFacts.words(for: $0) }
        facts = Self.joined(Array(([length] + genres.map(Optional.some)).compactMap { $0 }.prefix(2)))

        if PosterSlot.usesSquareArtwork(mediaType: detail.ref.mediaType, orientation: detail.posterOrientation) {
            shape = .square
        } else if detail.ref.readsLikeBook {
            shape = .book
        } else {
            shape = .poster
        }
        posterURL = detail.displayPosterURL
        backdropURL = detail.displayBackdropURL.flatMap(URL.init(string:))
        logoURL = detail.displayLogoURL.flatMap(URL.init(string:))

        let community = detail.community
        counts = RatingsChartGeometry.counts(from: community?.ratingDistribution ?? [])
        average = RatingsChartGeometry.average(payload: community?.averageRating.flatMap(Double.init), counts: counts)
        ratingCount = community?.ratingCount ?? counts.reduce(0, +)
        hasRatings = RatingsChartGeometry.hasRatings(counts: counts, ratingCount: community?.ratingCount)
    }

    /// A short title gets the biggest size, a long one shrinks so it still fits.
    func titleSize(short: CGFloat, medium: CGFloat, long: CGFloat) -> CGFloat {
        title.count <= 16 ? short : title.count <= 26 ? medium : long
    }

    private static func joined(_ parts: [String?]) -> String? {
        let present = parts.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return present.isEmpty ? nil : present.joined(separator: " · ")
    }

    /// The genres as the page lists them: plain names, or objects with a name.
    private static func names(_ value: JSONValue?) -> [String] {
        switch value {
        case let .string(name):
            [name]
        case let .object(object):
            object["name"]?.stringValue.map { [$0] } ?? []
        case let .array(values):
            values.flatMap { names($0) }
        default:
            []
        }
    }
}

/// The pictures a title card is drawn with, loaded first, and the poster's color for the number and the line.
struct TitleShareArt {
    var poster: UIImage?
    var backdrop: UIImage?
    var logo: UIImage?
    var tint: Color = .white
    /// How much the blurred poster is darkened when there's no backdrop: a light cover more than a dark one.
    var dim: Double = 0.5

    static func load(for content: TitleShareContent) async -> TitleShareArt {
        async let poster = image(content.posterURL.flatMap(URL.init(string:)))
        async let backdrop = image(content.backdropURL)
        async let logo = image(content.logoURL)
        var tint = MediaPageTint.known(content.posterURL)
        if tint == nil {
            tint = await MediaPageTint.load(content.posterURL)
        }
        var art = await TitleShareArt(poster: poster, backdrop: backdrop, logo: logo, tint: tint ?? .white)
        if let poster = art.poster {
            art.dim = min(max(0.3 / max(LogShareArt.averageLuminance(poster), 0.01), 0.42), 0.6)
        }
        return art
    }

    private static func image(_ url: URL?) async -> UIImage? {
        guard let request = SpineImagePipeline.request(url: url, thumbnailSize: nil) else { return nil }
        return try? await ImagePipeline.shared.image(for: request)
    }

    /// The poster's own shape, kept near a poster's or a cover's.
    func artRatio(_ shape: LogShareContent.ArtShape) -> CGFloat {
        LogShareArtView.aspectRatio(of: poster, shape: shape)
    }

    /// The logo's width over its height, nil without one.
    var logoRatio: CGFloat? {
        guard let logo, logo.size.height > 0 else { return nil }
        return logo.size.width / logo.size.height
    }
}

// MARK: - Pieces both cards draw

/// Fine grey film grain over the backdrop: the Light matte's texture.
struct ShareGrain: View {
    let opacity: Double

    var body: some View {
        if let tile = Self.tile {
            Image(uiImage: tile)
                .resizable(resizingMode: .tile)
                .opacity(opacity)
                .blendMode(.overlay)
                .allowsHitTesting(false)
        }
    }

    /// A 128 pt tile of grey noise at 2x, the same every time.
    private static let tile: UIImage? = {
        let side = 256
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        var seed: UInt32 = 0x9E37_79B9
        for index in 0..<(side * side) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let value = UInt8(truncatingIfNeeded: seed >> 24)
            pixels[index * 4] = value
            pixels[index * 4 + 1] = value
            pixels[index * 4 + 2] = value
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                  width: side,
                  height: side,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: side * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else { return nil }
        return UIImage(cgImage: image, scale: 2, orientation: .up)
    }()
}

/// The backdrop as the Light matte softens it: a touch of blur, a little less contrast and color, a faint wash and grain.
private struct TitleShareMattePhoto: View {
    let image: UIImage
    let size: CGSize

    var body: some View {
        ZStack {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .clipped()
                .blur(radius: 1, opaque: true)
                .contrast(0.9)
                .saturation(0.9)
            Color(red: 22 / 255, green: 22 / 255, blue: 24 / 255).opacity(0.12)
            ShareGrain(opacity: 0.07)
        }
        .frame(width: size.width, height: size.height)
        .compositingGroup()
    }
}

/// The poster blurred across the card, when the title has no backdrop.
private struct TitleShareBlurredPoster: View {
    let image: UIImage?
    let blur: CGFloat
    let saturation: Double
    let brightness: Double
    let size: CGSize

    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.04, blue: 0.045)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width + 140, height: size.height + 140)
                    .clipped()
                    .blur(radius: blur, opaque: true)
                    .saturation(saturation)
                    .colorMultiply(Color(white: brightness))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

/// The logo, or the title in heavy type, then who made it and the facts.
private struct TitleShareWords: View {
    let content: TitleShareContent
    let art: TitleShareArt
    let width: CGFloat
    /// The logo's largest box.
    let logoHeight: CGFloat
    let logoMaxWidth: CGFloat
    let showsLogo: Bool
    let titleSize: CGFloat
    let titleWeight: Font.Weight
    let titleLines: Int
    let subtitleGap: CGFloat
    let subtitleSize: CGFloat
    let factsSize: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsLogo, let logo = art.logo, let ratio = art.logoRatio {
                let logoWidth = min(logoMaxWidth, logoHeight * ratio)
                Image(uiImage: logo)
                    .resizable()
                    .frame(width: logoWidth, height: logoWidth / ratio)
                    .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
                    .accessibilityLabel(content.title)
            } else {
                Text(content.title)
                    .font(.system(size: titleSize, weight: titleWeight))
                    .tracking(-0.015 * titleSize)
                    .lineSpacing(-0.1 * titleSize)
                    .lineLimit(titleLines)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let subtitle = content.subtitle {
                Text(subtitle)
                    .font(.system(size: subtitleSize))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
                    .padding(.top, subtitleGap)
            }
            if let facts = content.facts {
                Text(facts)
                    .font(.system(size: factsSize))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                    .padding(.top, 3)
            }
        }
        .frame(width: width, alignment: .leading)
        .shadow(color: .black.opacity(0.25), radius: 6, y: 1)
    }
}

/// Spine's ratings box from the media page, sized for a picture: the inner light, the average in the poster's color with
/// white stars and the count, and the glowing line with a white hairline at the average. Without ratings: "No ratings
/// yet" over a flat line.
private struct TitleShareRatings: View {
    let content: TitleShareContent
    let tint: Color
    let width: CGFloat
    let height: CGFloat
    /// Where the number sits in the box.
    let numberOrigin: CGPoint
    let numberSize: CGFloat
    let emptySize: CGFloat
    /// The chart's top in the box, and its own geometry.
    let chartTop: CGFloat
    let peakTop: CGFloat
    let amplitude: CGFloat
    let inset: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            innerLight
            TitleShareChart(
                counts: content.counts,
                average: shownAverage,
                showsHairline: content.hasRatings,
                width: width,
                peakTop: peakTop,
                amplitude: amplitude,
                inset: inset,
                tint: tint
            )
            .offset(y: chartTop)
            Group {
                if content.hasRatings {
                    number
                } else {
                    Text("No ratings yet")
                        .font(.system(size: emptySize, weight: .heavy))
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
            .offset(x: numberOrigin.x, y: numberOrigin.y)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    /// The average as the number shows it, one decimal.
    private var shownAverage: Double {
        Double(String(format: "%.1f", content.average)) ?? content.average
    }

    private var number: some View {
        VStack(alignment: .leading, spacing: (12 / 5).rounded()) {
            HStack(alignment: .firstTextBaseline, spacing: (12 * 0.6).rounded()) {
                Text(String(format: "%.1f", content.average))
                    .font(Self.numberFont(size: numberSize))
                    .tracking(-numberSize / 22)
                    .frame(height: (numberSize * 1.09).rounded())
                    .foregroundStyle(tint)
                    .shadow(color: tint.opacity(0.24), radius: 6)
                    .shadow(color: tint.opacity(0.14), radius: 14)
                TitleShareStars(fills: RatingsChartGeometry.starFills(average: content.average), size: 12)
            }
            .lineLimit(1)
            Text("\(content.ratingCount.formatted()) \(content.ratingCount == 1 ? "rating" : "ratings")")
                .font(.system(size: 12, weight: .heavy))
                .foregroundStyle(.white.opacity(0.8))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Spine rating \(String(format: "%.1f", content.average)) out of 5")
    }

    /// No stroke and no fill: a soft white light just inside the top and sides, fading out toward the bottom.
    private var innerLight: some View {
        let box = CGRect(origin: .zero, size: CGSize(width: width, height: height))
        return Path { path in
            path.addRect(box.insetBy(dx: -40, dy: -40))
            path.addRoundedRect(in: box, cornerSize: CGSize(width: 20, height: 20), style: .circular)
        }
        .fill(Color.white.opacity(0.09), style: FillStyle(eoFill: true))
        .blur(radius: 9)
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .circular))
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 0.35),
                    .init(color: .clear, location: 0.92),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    /// Inter Tight Black, as the media page's number (`RatingsGlowChart.numberFont`), at `size`.
    static func numberFont(size: CGFloat) -> Font {
        let weightAxis = 0x7767_6874 // 'wght'
        let descriptor = UIFontDescriptor(fontAttributes: [
            .name: "InterTight-Regular",
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [weightAxis: 900],
        ])
        return Font(UIFont(descriptor: descriptor, size: size))
    }
}

/// The white stars beside the number, the last one filled to the fraction, with their soft glow.
private struct TitleShareStars: View {
    let fills: [Double]
    let size: CGFloat

    var body: some View {
        HStack(spacing: size / 8) {
            ForEach(Array(fills.enumerated()), id: \.offset) { _, fill in
                Image(systemName: FeedMark.star.symbolName)
                    .font(.system(size: size, weight: .bold))
                    .foregroundStyle(.white)
                    .mask(alignment: .leading) {
                        Rectangle().scale(x: fill, y: 1, anchor: .leading)
                    }
            }
        }
        .shadow(color: .white.opacity(0.5), radius: 2)
        .shadow(color: .white.opacity(0.26), radius: 6)
    }
}

/// The media page's line (monotone cubic through the ten steps) at a picture's size: its glow, the soft fill under it,
/// and the average as a white hairline.
private struct TitleShareChart: View {
    let counts: [Int]
    let average: Double
    let showsHairline: Bool
    let width: CGFloat
    let peakTop: CGFloat
    let amplitude: CGFloat
    let inset: CGFloat
    let tint: Color

    private var floorY: CGFloat { peakTop + amplitude }
    private var step: CGFloat { (width - 2 * inset) / CGFloat(RatingsChartGeometry.stepCount - 1) }

    var body: some View {
        let ys = Self.ys(counts: counts, floorY: floorY, amplitude: amplitude)
        let slopes = RatingsChartGeometry.slopes(ys)
        let curve = curvePath(ys: ys, slopes: slopes)
        ZStack(alignment: .topLeading) {
            area(curve: curve, top: min(ys.min() ?? floorY, floorY - 1))
            curve.stroke(tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .blur(radius: 8)
                .opacity(0.45)
            curve.stroke(tint, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                .blur(radius: 3)
                .opacity(0.45)
            curve.stroke(tint, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            if showsHairline {
                hairline(ys: ys, slopes: slopes)
            }
        }
        .frame(width: width, height: floorY + 12, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private func area(curve: Path, top: CGFloat) -> some View {
        var path = curve
        path.addLine(to: CGPoint(x: x(RatingsChartGeometry.stepCount - 1), y: floorY))
        path.addLine(to: CGPoint(x: x(0), y: floorY))
        path.closeSubpath()
        let height = floorY + 12
        return path.fill(
            LinearGradient(
                colors: [tint.opacity(0.18), tint.opacity(0)],
                startPoint: UnitPoint(x: 0.5, y: top / height),
                endPoint: UnitPoint(x: 0.5, y: floorY / height)
            )
        )
    }

    /// The average: a 1 pt white line from near the top to the floor, brightest where it crosses the curve.
    private func hairline(ys: [CGFloat], slopes: [CGFloat]) -> some View {
        let position = min(max(average * 2 - 1, 0), Double(RatingsChartGeometry.stepCount - 1))
        let crossing = curveY(at: position, ys: ys, slopes: slopes)
        let top = RatingsChartGeometry.hairlineTop
        let length = floorY - top
        let location = min(max((crossing - top) / length, 0.1), 0.9)
        return Rectangle()
            .fill(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0), location: 0),
                        .init(color: .white.opacity(0.95), location: location),
                        .init(color: .white.opacity(0), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(width: 1, height: length)
            .shadow(color: .white.opacity(0.6), radius: 1.5)
            .shadow(color: .white.opacity(0.35), radius: 5)
            .offset(x: inset + CGFloat(position) * step - 0.5, y: top)
    }

    private func x(_ index: Int) -> CGFloat {
        inset + CGFloat(index) * step
    }

    private func curvePath(ys: [CGFloat], slopes m: [CGFloat]) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: x(0), y: ys[0]))
        for i in 0..<(ys.count - 1) {
            path.addCurve(
                to: CGPoint(x: x(i + 1), y: ys[i + 1]),
                control1: CGPoint(x: x(i) + step / 3, y: ys[i] + m[i] / 3),
                control2: CGPoint(x: x(i + 1) - step / 3, y: ys[i + 1] - m[i + 1] / 3)
            )
        }
        return path
    }

    /// The curve's height at step `position` (0...9, fractions between steps).
    private func curveY(at position: Double, ys: [CGFloat], slopes m: [CGFloat]) -> CGFloat {
        let u = min(CGFloat(position), CGFloat(ys.count - 1) - 0.000_001)
        let i = Int(u.rounded(.down))
        let t = u - CGFloat(i)
        let t2 = t * t
        let t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * ys[i] + (t3 - 2 * t2 + t) * m[i]
            + (-2 * t3 + 3 * t2) * ys[i + 1] + (t3 - t2) * m[i + 1]
    }

    static func ys(counts: [Int], floorY: CGFloat, amplitude: CGFloat) -> [CGFloat] {
        let most = CGFloat(max(counts.max() ?? 1, 1))
        return counts.map { floorY - CGFloat($0) / most * amplitude }
    }
}

// MARK: - The cards

/// The title's link card, 1200 x 630 once drawn: the backdrop under the Light matte with a dark side on the left, the
/// logo or title and the facts over it, the poster on the right, and the ratings box under the words.
struct TitleShareLinkCard: View {
    static let size = CGSize(width: 600, height: 315)

    let content: TitleShareContent
    let art: TitleShareArt

    var body: some View {
        let ratio = art.artRatio(content.shape)
        let posterHeight: CGFloat = content.shape == .square ? 196 : 214
        let posterLeft = Self.size.width - 40 - posterHeight * ratio
        let columnWidth = posterLeft - 28 - 36
        let boxTop: CGFloat = 130
        let chartFloor: CGFloat = 8 + 74

        ZStack(alignment: .topLeading) {
            if let backdrop = art.backdrop {
                TitleShareMattePhoto(image: backdrop, size: CGSize(width: 620, height: 335))
                    .offset(x: -10, y: -10)
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.8), location: 0),
                        .init(color: .black.opacity(0.62), location: 0.45),
                        .init(color: .black.opacity(0.14), location: 0.76),
                        .init(color: .black.opacity(0.2), location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            } else {
                TitleShareBlurredPoster(
                    image: art.poster,
                    blur: 30,
                    saturation: 1.18,
                    brightness: min(art.dim, 0.48),
                    size: Self.size
                )
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.45), location: 0),
                        .init(color: .black.opacity(0.3), location: 0.55),
                        .init(color: .black.opacity(0.12), location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }

            LogShareArtView(image: art.poster, shape: content.shape, aspectRatio: ratio)
                .frame(width: min(posterHeight * ratio, 400), height: posterHeight)
                .offset(x: posterLeft, y: (Self.size.height - posterHeight) / 2)

            TitleShareRatings(
                content: content,
                tint: art.tint,
                width: columnWidth + 16,
                height: 72 + chartFloor,
                numberOrigin: CGPoint(x: 18, y: 9),
                numberSize: 40,
                emptySize: 16,
                chartTop: 72,
                peakTop: 8,
                amplitude: 74,
                inset: 20
            )
            .offset(x: 28, y: boxTop)

            TitleShareWords(
                content: content,
                art: art,
                width: columnWidth,
                logoHeight: 48,
                logoMaxWidth: min(columnWidth, 250),
                showsLogo: true,
                titleSize: content.titleSize(short: 28, medium: 24, long: 21),
                titleWeight: .black,
                titleLines: 2,
                subtitleGap: 8,
                subtitleSize: 14.5,
                factsSize: 13.5
            )
            .offset(x: 36, y: 24)

            LogShareSpineMark(iconSize: 20, fontSize: 14)
                .padding(.top, 18)
                .padding(.trailing, 22)
                .frame(width: Self.size.width, alignment: .trailing)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .clipped()
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}

/// The title's Story picture, 1080 x 1920 once drawn. With a backdrop: the backdrop clear at the top under the Light
/// matte, fading into its own blur, the poster on the right with the words beside it, the ratings box under them.
/// Without one: the poster in the middle over its own blur, the words and the box under it.
struct TitleShareStory: View {
    static let size = CGSize(width: 360, height: 640)

    let content: TitleShareContent
    let art: TitleShareArt

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let backdrop = art.backdrop {
                withBackdrop(backdrop)
            } else {
                withoutBackdrop
            }
            LogShareSpineMark(iconSize: 22, fontSize: 15)
                .frame(width: Self.size.width)
                .offset(y: Self.size.height - 40 - 22)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .clipped()
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func withBackdrop(_ backdrop: UIImage) -> some View {
        let ratio = art.artRatio(content.shape)
        let posterWidth: CGFloat = 108
        let posterHeight = content.shape == .square ? posterWidth : (posterWidth / ratio).rounded()
        let posterTop: CGFloat = 172
        let boxTop = posterTop + posterHeight + 22

        TitleShareBlurredPoster(image: backdrop, blur: 34, saturation: 1.4, brightness: 0.34, size: Self.size)
        TitleShareMattePhoto(image: backdrop, size: CGSize(width: 376, height: 368))
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.5),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .offset(x: -8, y: -8)
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0.28), location: 0),
                .init(color: .clear, location: 0.22),
                .init(color: .clear, location: 0.45),
                .init(color: .black.opacity(0.3), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )

        LogShareArtView(image: art.poster, shape: content.shape, aspectRatio: ratio)
            .frame(width: posterWidth, height: posterHeight)
            .offset(x: Self.size.width - 22 - posterWidth, y: posterTop)

        TitleShareWords(
            content: content,
            art: art,
            width: 192,
            logoHeight: 54,
            logoMaxWidth: 192,
            showsLogo: true,
            titleSize: content.titleSize(short: 26, medium: 22, long: 19),
            titleWeight: .black,
            titleLines: 3,
            subtitleGap: 9,
            subtitleSize: 13.5,
            factsSize: 12.5
        )
        .offset(x: 22, y: posterTop + 8)

        ratings.offset(x: 20, y: boxTop)
    }

    @ViewBuilder
    private var withoutBackdrop: some View {
        let ratio = art.artRatio(content.shape)
        let posterHeight: CGFloat = content.shape == .square ? 176 : 200
        let titleSize = content.titleSize(short: 28, medium: 24, long: 21)
        let titleLines = ShareTextFit.lineCount(content.title, size: titleSize, weight: .heavy, width: 316, limit: 2)
        let columnHeight = CGFloat(titleLines) * titleSize * 1.08 + 8 + 18 + 2 + 16
        let total = posterHeight + 20 + columnHeight + 22 + 182
        let top = max(44, 40 + (530 - total) / 2)
        let columnTop = top + posterHeight + 20

        TitleShareBlurredPoster(image: art.poster, blur: 30, saturation: 1.18, brightness: art.dim, size: Self.size)
        LinearGradient(
            colors: [.black.opacity(0.1), .black.opacity(0.38)],
            startPoint: .top,
            endPoint: .bottom
        )

        LogShareArtView(image: art.poster, shape: content.shape, aspectRatio: ratio)
            .frame(width: posterHeight * ratio, height: posterHeight)
            .offset(x: (Self.size.width - posterHeight * ratio) / 2, y: top)

        TitleShareWords(
            content: content,
            art: art,
            width: 316,
            logoHeight: 54,
            logoMaxWidth: 316,
            showsLogo: false,
            titleSize: titleSize,
            titleWeight: .heavy,
            titleLines: 2,
            subtitleGap: 8,
            subtitleSize: 14,
            factsSize: 13
        )
        .offset(x: 22, y: columnTop)

        ratings.offset(x: 20, y: columnTop + columnHeight + 22)
    }

    private var ratings: some View {
        TitleShareRatings(
            content: content,
            tint: art.tint,
            width: 320,
            height: 182,
            numberOrigin: CGPoint(x: 22, y: 10),
            numberSize: 44,
            emptySize: 17,
            chartTop: 80,
            peakTop: 10,
            amplitude: 92,
            inset: 24
        )
    }
}

extension ShareTextFit {
    /// How many lines `text` takes at `width` in the system font, at most `limit`.
    static func lineCount(_ text: String, size: CGFloat, weight: UIFont.Weight, width: CGFloat, limit: Int) -> Int {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        let height = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        ).height
        return min(max(Int((height / font.lineHeight).rounded()), 1), limit)
    }
}

@MainActor
enum TitleSharePicture {
    /// Both pictures: the link card at 1200 x 630 and the Story at 1080 x 1920.
    static func pictures(for content: TitleShareContent) async -> (link: UIImage?, story: UIImage?) {
        let art = await TitleShareArt.load(for: content)
        return (
            render(TitleShareLinkCard(content: content, art: art), size: TitleShareLinkCard.size, scale: 2),
            render(TitleShareStory(content: content, art: art), size: TitleShareStory.size, scale: 3)
        )
    }

    static func render(_ view: some View, size: CGSize, scale: CGFloat) -> UIImage? {
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = scale
        renderer.isOpaque = true
        return renderer.uiImage
    }
}
