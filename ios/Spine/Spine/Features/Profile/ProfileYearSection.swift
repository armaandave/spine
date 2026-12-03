import Nuke
import SwiftUI

/// The profile's This Year section, under the menu: this year's numbers per turned-on type, the Stats page's own
/// (STAT-312), on a glass plate over a wall of the year's posters. The wall runs off the screen's left and right
/// edges. Its top tucks under the Stats row, fading in from under the menu's glass, and it runs on below the plate,
/// fading off the bottom of the screen. Under 12 posters there's no wall: the numbers sit on glass like the menu's. Each type with something
/// this year opens the Stats page on that type and year. "This Year / All Time" switches the numbers and the ratings
/// line beside the total to All Time and back; the wall stays this year's.
struct ProfileYearSection<Destination: View>: View {
    let year: ProfileYear
    /// The picture behind the profile's header, whose color the ratings line takes, as the signature's does.
    let pictureURL: String?
    @ViewBuilder let destination: (String, StatsPeriod) -> Destination

    /// The section's size; the design's until it's measured.
    @State private var width: CGFloat = 398
    @State private var height: CGFloat = 600
    @State private var allTimeChosen = false

    /// All Time shows only while the server sends its numbers; without them the section is this year's alone.
    private var showsAllTime: Bool {
        allTimeChosen && year.allTime != nil
    }

    private var shown: ProfileYearNumbers {
        showsAllTime ? year.allTime ?? year.thisYear : year.thisYear
    }

    private var period: StatsPeriod {
        showsAllTime ? .allTime : .year(year.year)
    }

    var body: some View {
        let rows = ProfileYearPresentation.rows(for: shown, allTime: showsAllTime)
        Group {
            if year.posters.count >= ProfileYearWall.minimumPosters {
                wall(rows)
            } else {
                numbers(rows)
                    .padding(EdgeInsets(top: 16, leading: 16, bottom: 6, trailing: 16))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(ProfileMenuGroupSurface(shape: RoundedRectangle(cornerRadius: ProfileMenuRow.groupCornerRadius, style: .continuous)))
                    .padding(.top, 20)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    // MARK: The wall

    private func wall(_ rows: [ProfileYearRow]) -> some View {
        numbers(rows)
            .padding(EdgeInsets(top: 16, leading: 16, bottom: 6, trailing: 16))
            .frame(maxWidth: .infinity, alignment: .leading)
            // The same glass as the menu above: plain regular glass, no dark tint.
            .modifier(ProfileMenuGroupSurface(shape: RoundedRectangle(cornerRadius: 15, style: .continuous)))
            .padding(.horizontal, 8)
            // Posters show above the plate and run on below it.
            .padding(.top, ProfileYearWall.tuck + ProfileYearWall.above)
            .padding(.bottom, ProfileYearWall.below)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .background(alignment: .top) {
                // Drawn past the section's bottom, under the tab bar, so the fade reaches the screen's edge, and past
                // the page's side margins, so it runs off the screen's left and right edges.
                ProfileYearWallImage(
                    posters: year.posters,
                    width: width + 2 * ProfileYearWall.pageSide,
                    height: height + ProfileYearWall.bleed
                )
                .accessibilityHidden(true)
            }
            .environment(\.colorScheme, .dark)
            // The top tucks under the Stats row; the menu draws over it.
            .padding(.top, -ProfileYearWall.tuck)
            // It runs on into the page's bottom space (ProfileView's 100 pt), so the wall ends at the page's end.
            .padding(.bottom, -ProfileYearWall.pageBottom)
    }

    // MARK: The numbers

    private func numbers(_ rows: [ProfileYearRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ProfileYearHeaderLayout {
                rangeSwitch
                total
                if let ratings = shown.ratings {
                    ProfileRatingsLine(counts: ProfileSignatureGeometry.counts(ratings), pictureURL: pictureURL)
                        // A range nobody rated in fades out as its line flattens.
                        .opacity(ProfileSignatureGeometry.shows(ratings) ? 1 : 0)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(ProfileSignatureGeometry.accessibilityLabel(ratings))
                        .accessibilityHidden(!ProfileSignatureGeometry.shows(ratings))
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    let isLast = index == rows.count - 1
                    if row.isEmpty {
                        rowLabel(row, isLast: isLast)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(row.accessibilityLabel)
                    } else {
                        NavigationLink {
                            destination(row.mediaType, period)
                        } label: {
                            rowLabel(row, isLast: isLast)
                        }
                        .buttonStyle(ProfileMenuRowButtonStyle())
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(row.accessibilityLabel)
                        .accessibilityHint(showsAllTime ? "Opens all-time stats" : "Opens \(year.year) stats")
                        .accessibilityAddTraits(.isButton)
                    }
                }
            }
            .padding(.top, 10)
        }
    }

    /// "THIS YEAR / ALL TIME": a tap anywhere on it switches to the other, the one shown in full.
    @ViewBuilder
    private var rangeSwitch: some View {
        let words = HStack(spacing: 5) {
            Text("This Year".uppercased())
                .opacity(showsAllTime ? ProfileYearHeaderLayout.unchosen : 1)
            if year.allTime != nil {
                Text("/")
                    .opacity(ProfileYearHeaderLayout.unchosen)
                Text("All Time".uppercased())
                    .opacity(showsAllTime ? 1 : ProfileYearHeaderLayout.unchosen)
            }
        }
        .font(ProfileYearHeaderLayout.switchFont)
        .tracking(0.8)
        .foregroundStyle(.white.opacity(0.7))
        .lineLimit(1)

        if year.allTime != nil {
            Button {
                withAnimation(.smooth(duration: 0.5)) { allTimeChosen.toggle() }
            } label: {
                words
                    // A 44 pt tap area; taken back out below, so the words keep their own height.
                    .padding(.vertical, ProfileYearHeaderLayout.tapInset)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -ProfileYearHeaderLayout.tapInset)
            .sensoryFeedback(.selection, trigger: showsAllTime)
            .accessibilityLabel(showsAllTime ? "All time" : "This year")
            .accessibilityHint(showsAllTime ? "Shows this year" : "Shows all time")
        } else {
            words
        }
    }

    private var total: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(shown.titles.formatted())
                .font(RatingsGlowChart.numberFont)
                .tracking(-2)
                .foregroundStyle(.white)
                .contentTransition(.numericText(value: Double(shown.titles)))
            Text(shown.titles == 1 ? "title" : "titles")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white.opacity(0.64))
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(ProfileYearPresentation.totalAccessibilityLabel(shown, allTime: showsAllTime))
    }

    private func rowLabel(_ row: ProfileYearRow, isLast: Bool) -> some View {
        HStack(spacing: 10) {
            Text(row.count)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white.opacity(row.isEmpty ? 0.58 : 0.9))
                .monospacedDigit()
                .lineLimit(1)
                .contentTransition(.numericText())
            Spacer(minLength: 10)
            if let measure = row.measure {
                Text(measure)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.64))
                    .monospacedDigit()
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
        }
        .frame(height: 34)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle()
                    .fill(.white.opacity(0.12))
                    .frame(height: 0.5)
            }
        }
    }
}

/// The section's top: the range switch, the total 4 pt under it, and the ratings line to the right of both, running
/// from the switch's cap height down to the total's baseline and on to the section's trailing edge.
struct ProfileYearHeaderLayout: Layout {
    static let switchFont = Font.system(size: 13, weight: .black)
    /// The switch's capital letters' height, where the line's top sits above their baseline.
    static let switchCapHeight = UIFont.systemFont(ofSize: 13, weight: .black).capHeight
    /// The range not shown, and the slash between them.
    static let unchosen: Double = 0.42
    static let tapInset: CGFloat = 14
    static let spacing: CGFloat = 4
    /// Room between the words and the line.
    static let gap: CGFloat = 14

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count >= 2 else { return .zero }
        let words = subviews[0].sizeThatFits(.unspecified)
        let total = subviews[1].sizeThatFits(.unspecified)
        let natural = max(words.width, total.width)
        let width = proposal.width.flatMap { $0.isFinite ? max($0, natural) : nil } ?? natural
        return CGSize(width: width, height: words.height + Self.spacing + total.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 2 else { return }
        let words = subviews[0].dimensions(in: .unspecified)
        let total = subviews[1].dimensions(in: .unspecified)
        let totalTop = bounds.minY + words.height + Self.spacing
        subviews[0].place(at: bounds.origin, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: bounds.minX, y: totalTop), proposal: .unspecified)
        guard subviews.count >= 3 else { return }
        let top = bounds.minY + words[.firstTextBaseline] - Self.switchCapHeight
        let bottom = totalTop + total[.firstTextBaseline]
        let leading = bounds.minX + max(words.width, total.width) + Self.gap
        let size = CGSize(width: max(bounds.maxX - leading, 0), height: max(bottom - top, 0))
        subviews[2].place(at: CGPoint(x: leading, y: top), proposal: ProposedViewSize(size))
    }
}

/// The wall's grid, worked out from the posters and the space, never from fixed steps. Every cell is exactly a
/// poster's 2:3 shape, so nothing is cropped, and the rows run from the top down past the wall's faded bottom. The
/// grid takes the most columns, up to 6, whose rows the posters fill; under 12 posters there's no wall.
enum ProfileYearWall {
    static let minimumPosters = 12
    static let maximumAcross = 6
    /// A poster is 2 wide by 3 tall.
    static let posterHeightPerWidth: CGFloat = 1.5
    static let gap: CGFloat = 0
    /// How far the top runs up under the Stats row.
    static let tuck: CGFloat = 48
    /// Full strength this far below the menu's bottom edge.
    static let fadeBelow: CGFloat = 56
    /// The wall between the menu and the plate.
    static let above: CGFloat = 120
    /// ProfileView's space under its last section, which the wall runs on into.
    static let pageBottom: CGFloat = 100
    /// ProfileView's side margin around this section, which the wall runs out into.
    static let pageSide: CGFloat = 16
    /// The wall under the plate, inside the section: the plate sits centered on the wall, with as much of it below
    /// (down to the tab bar, when the page is scrolled to its end) as above (up to the Stats row).
    static var below: CGFloat { above + pageBottom }
    /// Drawn past the page's end, under the tab bar, down to the screen's bottom edge.
    static let bleed: CGFloat = 140
    /// The fade out starts this far above the plate's bottom edge.
    static let fadeOutLead: CGFloat = 60

    struct Grid: Hashable {
        let across: Int
        let down: Int

        var count: Int { across * down }
    }

    static func grid(posters: Int, width: CGFloat, height: CGFloat) -> Grid? {
        guard posters >= minimumPosters, width > 0, height > 0 else { return nil }
        for across in stride(from: maximumAcross, through: 1, by: -1) {
            let cell = cellSize(across: across, width: width)
            // Enough rows to reach the wall's bottom edge; the last one may run past it, into the fade.
            let down = Int(((height + gap) / (cell.height + gap)).rounded(.up))
            if across * down <= posters {
                return Grid(across: across, down: down)
            }
        }
        return nil
    }

    /// How the wall's edges dissolve.
    enum Dissolve: Hashable {
        /// The profile's: in from under the menu at the top, out over a long fade at the bottom, and off the page's
        /// sides.
        case page
        /// A wall that stands alone: every edge dissolves, `edge` points in.
        case alone(edge: CGFloat)

        /// The profile's wall dims its posters so the big numbers on it read. A wall that stands alone has nothing on
        /// it, and its posters show at full strength.
        var dimsPosters: Bool {
            switch self {
            case .page: true
            case .alone: false
            }
        }

        /// Whether the picture of another size shows, stretched, until the wall's own is drawn. The profile's wall lies
        /// behind its numbers and a stretched one passes; a wall that stands alone would show its posters squashed.
        var stretchesWhileRedrawn: Bool {
            switch self {
            case .page: true
            case .alone: false
            }
        }
    }

    static func cellSize(across: Int, width: CGFloat) -> CGSize {
        let cellWidth = (width - CGFloat(across - 1) * gap) / CGFloat(across)
        return CGSize(width: cellWidth, height: cellWidth * posterHeightPerWidth)
    }

    /// A standing wall's opacity along a side `length` long: nothing at either end, full strength `edge` points in.
    static func edgeFadeStops(length: CGFloat, edge: CGFloat) -> [(location: CGFloat, alpha: CGFloat)] {
        guard length > 0 else { return [(0, 1), (1, 1)] }
        let inset = min(max(edge, 0), length / 2) / length
        return [(0, 0), (inset, 1), (1 - inset, 1), (1, 0)]
    }

    /// The wall's opacity down its drawn height, as (location 0...1, alpha): nothing at the top, under the menu; a
    /// third at the menu's bottom edge; full strength down to just above the plate's bottom; then a long fade to
    /// nothing at the screen's bottom edge.
    static func fadeStops(height: CGFloat) -> [(location: CGFloat, alpha: CGFloat)] {
        let full = tuck + fadeBelow
        let fadeOut = max(full, height - bleed - below - fadeOutLead)
        return [
            (0, 0),
            (tuck / height, 0.35),
            (full / height, 1),
            (fadeOut / height, 1),
            ((fadeOut + (height - fadeOut) * 0.45) / height, 0.4),
            (1, 0),
        ]
    }
}

/// The wall as one picture: the posters drawn once, dimmed, with the fades baked in, so scrolling moves a single
/// image instead of dozens of filtered, masked layers. It fades in once drawn, and a wall already drawn this session
/// shows at once.
struct ProfileYearWallImage: View {
    let posters: [MediaSummary]
    let width: CGFloat
    let height: CGFloat
    let dissolve: ProfileYearWall.Dissolve

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    /// The wall `image` was drawn for.
    @State private var imageKey: ProfileYearWallRenderer.Key?

    init(posters: [MediaSummary], width: CGFloat, height: CGFloat, dissolve: ProfileYearWall.Dissolve = .page) {
        self.posters = posters
        self.width = width
        self.height = height
        self.dissolve = dissolve
    }

    var body: some View {
        let key = ProfileYearWallRenderer.Key(
            posters: posters, width: width, height: height, displayScale: displayScale, dissolve: dissolve
        )
        ZStack(alignment: .top) {
            if let shown = shownImage(for: key) {
                Image(uiImage: shown)
                    .resizable()
                    .frame(width: width, height: height)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .task(id: key) {
            guard let key else {
                image = nil
                return
            }
            func show(_ drawn: UIImage) {
                image = drawn
                imageKey = key
            }
            if let cached = ProfileYearWallRenderer.cached(key) {
                show(cached)
                return
            }
            let drawn = await ProfileYearWallRenderer.render(key) { unfinished in
                withAnimation(.easeOut(duration: 0.3)) { show(unfinished) }
            }
            guard let drawn else { return }
            withAnimation(.easeOut(duration: 0.3)) { show(drawn) }
        }
    }

    /// The picture to show while `key`'s is drawn: the last one, unless it was made for another size and this wall can't
    /// show that, else the one kept for `key`.
    private func shownImage(for key: ProfileYearWallRenderer.Key?) -> UIImage? {
        let last = dissolve.stretchesWhileRedrawn || imageKey?.size == key?.size ? image : nil
        return last ?? key.flatMap(ProfileYearWallRenderer.cached)
    }
}

/// Draws the wall into one image, off the main thread, and keeps the last few of each kind for the session: the walls that
/// stand alone are drawn at every size their room takes, and never push the profile's out.
enum ProfileYearWallRenderer {
    struct Key: Hashable {
        let urls: [URL?]
        let grid: ProfileYearWall.Grid
        let width: CGFloat
        let height: CGFloat
        let scale: CGFloat
        let dissolve: ProfileYearWall.Dissolve

        var size: CGSize { CGSize(width: width, height: height) }

        /// Nil when there's no wall to draw: too few posters, or no size yet.
        init?(
            posters: [MediaSummary], width: CGFloat, height: CGFloat, displayScale: CGFloat,
            dissolve: ProfileYearWall.Dissolve = .page
        ) {
            guard let grid = ProfileYearWall.grid(posters: posters.count, width: width, height: height) else { return nil }
            self.grid = grid
            self.dissolve = dissolve
            urls = posters.prefix(grid.count).map { URL(string: $0.displayPosterURL ?? "") }
            self.width = width
            self.height = height
            // The screen's own sharpness: anything less is stretched up and looks soft.
            scale = displayScale
        }
    }

    private struct Kept {
        var images: [Key: UIImage] = [:]
        var order: [Key] = []

        mutating func keep(_ image: UIImage, for key: Key) {
            images[key] = image
            order.removeAll { $0 == key }
            order.append(key)
            if order.count > ProfileYearWallRenderer.keep {
                images[order.removeFirst()] = nil
            }
        }
    }

    private static var profile = Kept()
    private static var alone = Kept()
    private static let keep = 2

    static func cached(_ key: Key) -> UIImage? {
        switch key.dissolve {
        case .page: profile.images[key]
        case .alone: alone.images[key]
        }
    }

    /// How long a wall that stands alone waits for all its posters before it shows the ones it has.
    private static let patience = Duration.seconds(1)

    /// A wall that stands alone is handed to `showUnfinished` once if a poster keeps it waiting.
    static func render(_ key: Key, showUnfinished: @escaping (UIImage) -> Void) async -> UIImage? {
        let cell = ProfileYearWall.cellSize(across: key.grid.across, width: key.width)
        let requests = key.urls.map { SpineImagePipeline.request(url: $0, thumbnailSize: cell) }
        let fade: [(location: CGFloat, alpha: CGFloat)]
        let sideFade: [(location: CGFloat, alpha: CGFloat)]?
        switch key.dissolve {
        case .page:
            fade = ProfileYearWall.fadeStops(height: key.size.height)
            sideFade = nil
        case let .alone(edge):
            fade = ProfileYearWall.edgeFadeStops(length: key.size.height, edge: edge)
            sideFade = ProfileYearWall.edgeFadeStops(length: key.size.width, edge: edge)
        }
        let plan = WallPlan(
            size: key.size,
            scale: key.scale,
            cells: (0..<key.grid.count).map { index in
                CGRect(
                    x: CGFloat(index % key.grid.across) * (cell.width + ProfileYearWall.gap),
                    y: CGFloat(index / key.grid.across) * (cell.height + ProfileYearWall.gap),
                    width: cell.width,
                    height: cell.height
                )
            },
            fade: fade,
            sideFade: sideFade,
            dimmed: key.dissolve.dimsPosters
        )
        // Every poster at its cell's size, all at once, through the app's image caches.
        let posters = await withTaskGroup(of: (Int, UIImage?)?.self) { group in
            for (index, request) in requests.enumerated() {
                group.addTask {
                    guard let request else { return (index, nil) }
                    return (index, try? await ImagePipeline.shared.image(for: request))
                }
            }
            if key.dissolve != .page {
                group.addTask {
                    try? await Task.sleep(for: patience)
                    return nil
                }
            }
            var loaded = [UIImage?](repeating: nil, count: requests.count)
            var waiting = requests.count
            for await arrived in group {
                if let (index, image) = arrived {
                    loaded[index] = image
                    waiting -= 1
                    if waiting == 0 { break }
                } else if !Task.isCancelled {
                    let soFar = loaded
                    showUnfinished(await Task.detached(priority: .userInitiated) { plan.draw(soFar) }.value)
                }
            }
            group.cancelAll()
            return loaded
        }
        guard !Task.isCancelled else { return nil }
        let image = await Task.detached(priority: .userInitiated) { plan.draw(posters) }.value
        guard !Task.isCancelled else { return nil }
        // A wall with a poster that didn't load shows, but isn't kept: the next showing draws it again.
        guard posters.allSatisfy({ $0 != nil }) else { return image }
        switch key.dissolve {
        case .page: profile.keep(image, for: key)
        case .alone: alone.keep(image, for: key)
        }
        return image
    }
}

/// Everything the drawing needs, worked out on the main actor, so the drawing itself runs anywhere.
private nonisolated struct WallPlan: Sendable {
    let size: CGSize
    let scale: CGFloat
    let cells: [CGRect]
    let fade: [(location: CGFloat, alpha: CGFloat)]
    /// The same along the width, for a wall whose sides dissolve too; nil leaves them whole.
    let sideFade: [(location: CGFloat, alpha: CGFloat)]?
    /// Whether the posters are dimmed (see `Dissolve.dimsPosters`) or drawn whole.
    let dimmed: Bool

    /// Each poster filling its poster-shaped cell over the tile color, 10% less saturated, darkened 22%, at 62% (or
    /// whole, on a wall that isn't dimmed). Then the fades applied as the picture's own transparency.
    func draw(_ posters: [UIImage?]) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            let bounds = CGRect(origin: .zero, size: size)
            UIColor(red: 0.102, green: 0.102, blue: 0.098, alpha: 1).setFill()
            cg.fill(bounds)
            for (cell, poster) in zip(cells, posters) {
                guard let poster, poster.size.width > 0, poster.size.height > 0 else { continue }
                cg.saveGState()
                cg.clip(to: cell)
                if dimmed {
                    cg.setAlpha(0.62)
                    cg.beginTransparencyLayer(auxiliaryInfo: nil)
                }
                let fill = max(cell.width / poster.size.width, cell.height / poster.size.height)
                let drawn = CGSize(width: poster.size.width * fill, height: poster.size.height * fill)
                poster.draw(in: CGRect(
                    x: cell.midX - drawn.width / 2,
                    y: cell.midY - drawn.height / 2,
                    width: drawn.width,
                    height: drawn.height
                ))
                if dimmed {
                    cg.setBlendMode(.saturation)
                    UIColor(white: 0.5, alpha: 0.1).setFill()
                    cg.fill(cell)
                    cg.setBlendMode(.normal)
                    UIColor(white: 0, alpha: 0.22).setFill()
                    cg.fill(cell)
                    cg.endTransparencyLayer()
                }
                cg.restoreGState()
            }
            // The fades: the picture keeps only as much of itself as the fade allows at each height.
            let colors = fade.map { UIColor(red: 0, green: 0, blue: 0, alpha: $0.alpha).cgColor } as CFArray
            let locations = fade.map(\.location)
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) {
                cg.setBlendMode(.destinationIn)
                // Past its end too: a size that isn't whole pixels leaves one more row, which would show at full strength.
                cg.drawLinearGradient(
                    gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: .drawsAfterEndLocation
                )
            }
            if let sideFade {
                let sideColors = sideFade.map { UIColor(red: 0, green: 0, blue: 0, alpha: $0.alpha).cgColor } as CFArray
                let sideLocations = sideFade.map(\.location)
                if let gradient = CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sideColors, locations: sideLocations
                ) {
                    cg.setBlendMode(.destinationIn)
                    cg.drawLinearGradient(
                        gradient, start: .zero, end: CGPoint(x: size.width, y: 0), options: .drawsAfterEndLocation
                    )
                }
            }
        }
    }
}

/// One type's line: "92 films" then "171 hours", or "No games yet".
struct ProfileYearRow: Identifiable, Equatable {
    let mediaType: String
    let count: String
    /// The type's time in its own unit, as the Stats page writes it; nil when there's none to show.
    let measure: String?
    let isEmpty: Bool
    let accessibilityLabel: String

    var id: String { mediaType }
}

enum ProfileYearPresentation {
    /// One row per turned-on type, in the server's order. The count names the type ("92 films", "5 anime"), so the
    /// type's name never sits beside its own noun.
    static func rows(for numbers: ProfileYearNumbers, allTime: Bool = false) -> [ProfileYearRow] {
        let during = allTime ? "of all time" : "this year"
        let time = Dictionary(numbers.time.rows.map { ($0.mediaType, $0) }, uniquingKeysWith: { first, _ in first })
        return numbers.mediaTypes.map { type in
            let name = MediaTypeTheme.theme(for: type.mediaType).displayName
            guard type.titles > 0 else {
                let noun = ListCountWords.noun(count: 0, mediaTypes: [type.mediaType], isPeople: false)
                return ProfileYearRow(
                    mediaType: type.mediaType,
                    count: "No \(noun) yet",
                    measure: nil,
                    isEmpty: true,
                    accessibilityLabel: allTime ? "\(name), nothing yet" : "\(name), nothing this year"
                )
            }
            let count = ListCountWords.text(count: type.titles, mediaTypes: [type.mediaType], isPeople: false)
            let measure = time[type.mediaType].flatMap { $0.value > 0 ? StatsTimeSection.value(for: $0) : nil }
            return ProfileYearRow(
                mediaType: type.mediaType,
                count: count,
                measure: measure,
                isEmpty: false,
                accessibilityLabel: [name, count, measure].compactMap { $0 }.joined(separator: ", ") + " \(during)"
            )
        }
    }

    static func totalAccessibilityLabel(_ numbers: ProfileYearNumbers, allTime: Bool = false) -> String {
        "\(numbers.titles.formatted()) \(numbers.titles == 1 ? "title" : "titles") \(allTime ? "of all time" : "this year")"
    }
}
