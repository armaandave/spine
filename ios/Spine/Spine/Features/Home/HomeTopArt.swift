import Foundation
import Observation
import SwiftUI

/// The title whose backdrop is the picture at the top of Home today, with what the museum-style label needs.
nonisolated struct HomeTopArt: Equatable, Codable {
    let ref: MediaRef
    let title: String
    /// Four digits, or nil when the title's page has no date.
    let year: String?
    let backdrop: URL

    /// "Severance · 2022", or just the title when its year is not known.
    var label: String {
        year.map { "\(title) · \($0)" } ?? title
    }
}

/// Which of a list's titles may be the picture, and which one a given day starts at. Pure, so the choice is testable.
nonisolated enum HomeTopArtPick {
    /// The kinds with a backdrop. Books have none.
    static let eligibleTypes: Set<String> = ["movie", "tv", "anime", "game"]

    static func canBePicture(_ ref: MediaRef) -> Bool {
        eligibleTypes.contains(ref.mediaType)
    }

    /// The eligible titles of `media`, in the list's order, each once.
    static func candidates(_ media: [MediaSummary]) -> [MediaSummary] {
        var seen = Set<String>()
        return media.filter { canBePicture($0.ref) && seen.insert($0.ref.id).inserted }
    }

    /// A number that is the same all day and one higher tomorrow.
    static func dayKey(_ date: Date, calendar: Calendar) -> Int {
        calendar.ordinality(of: .day, in: .era, for: date) ?? 0
    }

    /// `list` starting at the day's place in it and wrapping around: the first title is today's pick, the rest are
    /// what to try if it has no backdrop.
    static func rotated(_ list: [MediaSummary], dayKey: Int) -> [MediaSummary] {
        guard !list.isEmpty else { return [] }
        let start = ((dayKey % list.count) + list.count) % list.count
        return Array(list[start...] + list[..<start])
    }
}

/// Today's picture for the top of Home: one of the In progress titles that has a backdrop (else a Trending one), the
/// same all day. The list rows carry no backdrop, so it asks the chosen title's page once, remembers the answer for
/// the day, and starts loading the image as soon as it knows.
@MainActor
@Observable
final class HomeTopArtModel {
    private(set) var art: HomeTopArt?
    /// Whether you may choose the site-wide picture (the project owner): only then does Home take a long press.
    private(set) var canChangeSitePicture = false
    /// Whether the server has a site-wide picture set; while it does, it is the picture for everyone.
    private(set) var hasSitePick = false
    /// Called when `art` changes, so the glow behind the page knows whether a picture covers it at rest.
    @ObservationIgnored var onChange: (HomeTopArt?) -> Void = { _ in }

    /// How many titles one attempt may ask about: normally the first has a backdrop.
    static let maxTries = 3
    static let defaultsKey = "home.topArt.v1"
    /// The server's last answer about the site-wide picture, kept apart from the daily pick.
    static let siteDefaultsKey = "home.sitePicture.v1"

    private nonisolated struct Stored: Codable {
        let dayKey: Int
        let art: HomeTopArt
    }

    private nonisolated struct SiteStored: Codable {
        let art: HomeTopArt?
        let canChange: Bool
    }

    @ObservationIgnored private let mediaRepository: MediaRepository
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var artDay: Int?
    @ObservationIgnored private var siteArt: HomeTopArt?
    /// The lists last offered, to start the daily pick again when the site-wide picture is cleared.
    @ObservationIgnored private var lastInProgress: [MediaSummary]?
    @ObservationIgnored private var lastTrending: [MediaSummary] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Titles whose page answered with no backdrop today: not asked about again.
    @ObservationIgnored private var withoutBackdrop = Set<String>()
    @ObservationIgnored private var withoutBackdropDay = -1

    init(
        mediaRepository: MediaRepository,
        defaults: UserDefaults = .standard,
        calendar: Calendar = .current,
        now: @escaping () -> Date = Date.init
    ) {
        self.mediaRepository = mediaRepository
        self.defaults = defaults
        self.calendar = calendar
        self.now = now
        // The site-wide picture from the last answer is there on the first frame, with no wait for the network.
        if let data = defaults.data(forKey: Self.siteDefaultsKey),
           let site = try? JSONDecoder().decode(SiteStored.self, from: data) {
            canChangeSitePicture = site.canChange
            if let siteArt = site.art {
                self.siteArt = siteArt
                hasSitePick = true
                art = siteArt
                Self.prefetchPicture(siteArt.backdrop)
                return
            }
        }
        restoreDaily()
    }

    /// Today's pick from an earlier launch is there on the first frame.
    private func restoreDaily() {
        let today = HomeTopArtPick.dayKey(now(), calendar: calendar)
        if let data = defaults.data(forKey: Self.defaultsKey),
           let stored = try? JSONDecoder().decode(Stored.self, from: data),
           stored.dayKey == today {
            art = stored.art
            artDay = today
            Self.prefetchPicture(stored.art.backdrop)
        }
    }

    /// Starts making `url` into Home's picture both ways, with what grows behind the status bar and as it always was (for
    /// a busy top), and the melt's copies under it.
    private static func prefetchPicture(_ url: URL) {
        if let request = HomeBackdropBand.request(url: url) { ArtworkPrefetch.prefetchStrips([request]) }
        ArtworkPrefetch.prefetch(HomeBackdropArt.requests(url: url))
    }

    /// Asks the server for the site-wide picture. A failed read changes nothing.
    func loadSitePicture(using repository: MediaRepository) async {
        guard let response = try? await repository.homePicture() else { return }
        applySitePicture(response)
    }

    /// The server's answer: its picture wins over the daily pick for as long as it is set; with none, the daily pick runs.
    func applySitePicture(_ response: HomePictureResponse) {
        canChangeSitePicture = response.canChange
        if let picked = response.picture?.topArt {
            siteArt = picked
            hasSitePick = true
            if art != picked {
                art = picked
                Self.prefetchPicture(picked.backdrop)
                onChange(picked)
            }
            saveSite()
            return
        }
        let hadPick = hasSitePick
        siteArt = nil
        hasSitePick = false
        saveSite()
        guard hadPick else { return }
        art = nil
        artDay = nil
        restoreDaily()
        onChange(art)
        update(inProgress: lastInProgress, trending: lastTrending)
    }

    private func saveSite() {
        if let data = try? JSONEncoder().encode(SiteStored(art: siteArt, canChange: canChangeSitePicture)) {
            defaults.set(data, forKey: Self.siteDefaultsKey)
        }
    }

    var today: Int { HomeTopArtPick.dayKey(now(), calendar: calendar) }

    /// Offers the page's lists. `inProgress` is nil until the rail has loaded, so Trending cannot win a race with it.
    /// Nothing happens once today has a picture, while a pick is being made, or when nothing is eligible.
    func update(inProgress: [MediaSummary]?, trending: [MediaSummary]) {
        lastInProgress = inProgress
        lastTrending = trending
        let key = today
        guard !hasSitePick, artDay != key, task == nil, let inProgress else { return }
        if withoutBackdropDay != key {
            withoutBackdrop = []
            withoutBackdropDay = key
        }
        let skip = withoutBackdrop
        var list = HomeTopArtPick.candidates(inProgress).filter { !skip.contains($0.ref.id) }
        if list.isEmpty { list = HomeTopArtPick.candidates(trending).filter { !skip.contains($0.ref.id) } }
        guard !list.isEmpty else { return }
        task = Task { [weak self] in await self?.resolve(list, key: key) }
    }

    private func resolve(_ list: [MediaSummary], key: Int) async {
        defer { task = nil }
        for media in HomeTopArtPick.rotated(list, dayKey: key).prefix(Self.maxTries) {
            guard let detail = try? await mediaRepository.detail(ref: media.ref) else { continue }
            guard let backdrop = detail.displayBackdropURL.flatMap(URL.init(string:)) else {
                withoutBackdrop.insert(media.ref.id)
                continue
            }
            guard !hasSitePick else { return }
            let picked = HomeTopArt(
                ref: media.ref,
                title: detail.displayTitle,
                year: TrendingTileModel.year(of: detail) ?? TrendingTileModel.year(from: media.releaseDate),
                backdrop: backdrop
            )
            art = picked
            artDay = key
            if let data = try? JSONEncoder().encode(Stored(dayKey: key, art: picked)) {
                defaults.set(data, forKey: Self.defaultsKey)
            }
            Self.prefetchPicture(backdrop)
            onChange(picked)
            return
        }
    }
}

/// The numbers of the top of Home that the picture and the page's scroll depend on.
nonisolated enum HomeTopArtSpec {
    static let referenceWidth: CGFloat = 390
    /// How tall the old picture was on a 390 pt phone: the glow and the status bar's fade are timed to scroll this far.
    static let referenceHeight: CGFloat = 470
    /// The page's scroll is counted this far. By then the glow is off screen, the status bar's fade is full, and the mark
    /// has docked over the feed and stopped swinging (`MarkLock`): past it nothing at the top changes.
    static let scrollCap: CGFloat = referenceHeight * 1.2 + 140

    /// The sharp strip: 2:3 of the page's width tall.
    static func stripHeight(width: CGFloat) -> CGFloat {
        width / HomeBackdropArt.stripAspect
    }

    /// The light shade over the picture's top 520 pt (at 430 pt wide): black 35 % at the top, clear by 16 %, 10 % at
    /// 40 %, clear by 60 %. (opacity, location)
    static let topShade: [(opacity: Double, location: CGFloat)] = [(0.35, 0), (0, 0.16), (0.1, 0.4), (0, 0.6)]
    static let topShadeHeight: CGFloat = 520
    /// The soft band behind the header, so the word reads: from 71 pt above the word, 300 pt tall (at 430 pt wide), black
    /// 30 % in the middle. (opacity, location)
    static let bandShade: [(opacity: Double, location: CGFloat)] = [(0, 0), (0.3, 0.45), (0, 1)]
    static let bandAboveWord: CGFloat = 71
    static let bandHeight: CGFloat = 300

    /// How tall the owner's long-press region is in the scrolling content: from its top to the word.
    static func longPressHeight(width: CGFloat, topInset: CGFloat) -> CGFloat {
        HomeHeaderLayout(width: width, topInset: topInset).wordTop
    }
}

/// The picture, and the colors that carry on under it down the whole page: a background of the scrolling content like
/// the glow, so it scrolls away with the page and stays at the top while the page is pulled (`GlowPlacement`). The
/// sharp strip melts into the page, and under it the blurred copies of the same picture run down the full height of
/// the content, feed included (`HomeMeltCopies`), so there is no flat region and no seam. The strip starts under the
/// status bar, with more of it grown from its own top behind the status bar (`HomePictureUnderStatusBar`); a busy top
/// gets no grown part, and the strip starts at the top of the screen. It gives way to the glow while a tile is open:
/// it fades out as one picture (`HomeBackdropLayers`), with the glow fully there under it, so every point of the page
/// crosses straight from one to the other and there is no dip.
struct HomeTopArtView: View {
    let art: HomeTopArtModel
    let glow: HomeGlowModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How many melt copies the page's height takes, from the content's measured height.
    @State private var copies = 0

    var body: some View {
        // On the open's own sweep, so the picture fades back in all through a close and the glow's colors never cut out.
        let open = glow.isOpen
        let fade = TileMotion.openProgress(swiped: glow.isSwipeOpen, reduceMotion: reduceMotion)
        let backdrop = art.art?.backdrop
        let inset = glow.contentTopInset ?? GlowSpec.estimatedTopInset
        let width = glow.screenWidth
        // The page's own height (the content), plus the status bar's, which the placement lifts the picture under. The
        // melt's copies run past the end and are not clipped: the scroll view can end below the content (the tab bar's
        // safe area), and the picture's colors must reach the bottom of the screen there with no black under them.
        Color.clear
            .frame(maxHeight: .infinity)
            .padding(.bottom, -inset)
            // Two copies more than the height needs: a lazy stack's height is an estimate until its rows are built, and the
            // end of the page must never show the black under the last copy. The count only grows: near a step the estimate
            // can go back and forth as the count is written, which laid Home out forever (a frozen Home).
            .onGeometryChange(for: Int.self) { HomeBackdropArt.meltCopies(pageHeight: $0.size.height + 2 * HomeBackdropArt.meltStep) } action: { count in
                if copies < count { copies = count }
            }
            .overlay(alignment: .top) {
                if let backdrop {
                    HomeBackdropLayers(url: backdrop, width: width, topInset: inset, copies: copies)
                        .opacity(open ? 0 : 1)
                        .animation(fade, value: open)
                }
            }
            .modifier(GlowPlacement(topInset: inset, topOffset: 0))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The picture's layers, top to bottom of the page: the page's black, the melt's copies, the sharp strip, and the two
/// shades that keep the status bar and the word readable. They fade as one picture: the copies overlap, and one that has
/// half faded no longer hides the bottom edge of the copy under it, which cut the page in two just above the tiles'
/// headings as a tile opened or closed.
struct HomeBackdropLayers: View {
    let url: URL
    let width: CGFloat
    let topInset: CGFloat
    let copies: Int

    var body: some View {
        // The shades are drawn for a 430 pt phone and stretched with the width, like the word's place.
        let scale = width / HomePlastinate.referenceWidth
        ZStack(alignment: .top) {
            HomeDesign.Palette.pageBackground
            HomeMeltCopies(url: url, width: width, copies: copies)
            TopStripLoader(request: HomeBackdropBand.request(url: url)) { result in
                switch result {
                case .loading:
                    Color.clear
                case let .strip(image):
                    HomePictureUnderStatusBar(image: image, topInset: topInset, width: width)
                case .none:
                    // A busy top: the strip as it always was, from the top of the screen.
                    SpineAsyncImage(
                        url: url,
                        thumbnailSize: HomeBackdropArt.thumbnailSize,
                        processors: [HomeStripProcessor()]
                    ) { phase in
                        if case let .success(image) = phase {
                            image
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.clear
                        }
                    }
                    .frame(width: width, height: HomeTopArtSpec.stripHeight(width: width))
                    .clipped()
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            LinearGradient(
                stops: HomeTopArtSpec.topShade.map { Gradient.Stop(color: .black.opacity($0.opacity), location: $0.location) },
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: HomeTopArtSpec.topShadeHeight * scale)
            LinearGradient(
                stops: HomeTopArtSpec.bandShade.map { Gradient.Stop(color: .black.opacity($0.opacity), location: $0.location) },
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: HomeTopArtSpec.bandHeight * scale)
            .padding(.top, topInset + HomeHeaderLayout(width: width, topInset: topInset).wordTop - HomeTopArtSpec.bandAboveWord * scale)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        // Only while it fades: at full strength there is nothing to flatten, so scrolling pays nothing for it.
        .compositingGroup()
    }
}

/// The strip starting under the status bar instead of behind it, so the island and the clock never sit on it. The baked
/// image carries more picture above the strip, grown from the strip's own top (`HomeBackdropBand`); only its lower part
/// shows, behind the status bar. The strip's foot moves down with it and still fades out over the melt.
private struct HomePictureUnderStatusBar: View {
    let image: Image
    let topInset: CGFloat
    let width: CGFloat

    var body: some View {
        let band = width * HomeBackdropBand.share
        image
            .resizable()
            .frame(width: width, height: HomeTopArtSpec.stripHeight(width: width) + band)
            .offset(y: topInset - band)
    }
}

/// The melt: overlapping copies of the picture, blurred until only its colors are left, one every 440 pt from 220 pt
/// above the page, down the whole content. Every other copy is flipped, so each join mirrors; a copy fades in over the
/// one before it; and each is darker than the one above (0.55 to 0.28), so the page ends dark. All baked into small
/// bitmaps (`HomeMeltProcessor`): nothing here is a live blur.
private struct HomeMeltCopies: View {
    let url: URL
    let width: CGFloat
    let copies: Int

    var body: some View {
        let size = HomeBackdropArt.meltSize
        ZStack(alignment: .top) {
            ForEach(0 ..< copies, id: \.self) { index in
                SpineAsyncImage(
                    url: url,
                    thumbnailSize: HomeBackdropArt.meltThumbnailSize,
                    processors: [HomeMeltProcessor(variant: HomeBackdropArt.meltVariant(index))]
                ) { phase in
                    if case let .success(image) = phase {
                        image
                            .resizable()
                            .interpolation(.high)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: width + 2 * HomeBackdropArt.meltOverhang, height: size.height)
                .colorMultiply(Color(white: HomeBackdropArt.meltBrightness(top: HomeBackdropArt.meltTop(index))))
                .offset(y: HomeBackdropArt.meltTop(index))
            }
        }
    }
}

/// Where the one who may change Home's picture holds it to choose another: a clear region over the top of the page,
/// above the header row. It is there only while no tile is open, since an open tile rises into it and its own buttons
/// (the close button among them) must get their taps.
struct HomePictureHoldRegion: View {
    let art: HomeTopArtModel
    let tiles: HomeTilesState
    let glow: HomeGlowModel
    let onHold: () -> Void

    var body: some View {
        if art.canChangeSitePicture, tiles.open == nil {
            Color.clear
                .frame(height: HomeTopArtSpec.longPressHeight(
                    width: glow.screenWidth, topInset: glow.contentTopInset ?? 0
                ))
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: 0.5) {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onHold()
                }
        }
    }
}
