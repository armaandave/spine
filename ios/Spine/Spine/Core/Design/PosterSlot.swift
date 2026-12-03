import SwiftUI

enum PosterSlot {
    case searchRow
    case libraryRow
    case diaryRow
    /// The small poster in a diary entry row.
    case diaryEntry
    /// A month's posters in the diary's month list.
    case diaryMonth
    case profileRow
    case profileRail
    case listPreview
    /// A poster in a list's glass rail on the Lists page.
    case listRail
    case hero
    case carousel
    case seasonCard
    case logSheet
    case pickerGrid
    case tagGrid
    case episodeStill
    case hofCrown
    /// Square album art on Search's featured tiles.
    case featuredSquare
    /// Stats' Top from a tagged list: two rows of five that fill the row. The size here is the one for the 430 pt
    /// phone; the grid sizes its own cells to the row (`StatsTopGridMetrics`).
    case statsTopGrid
    /// A post in the activity feed; its text is as tall as this.
    case activityPost
    /// A card in the Home feed; square art takes 90x90.
    case feedCard
    /// A poster in an open Home tile's carousel.
    case homeCarousel
    /// The poster on a post page's header.
    case postHero

    var size: CGSize {
        switch self {
        case .searchRow:
            CGSize(width: 54, height: 81)
        case .libraryRow, .diaryRow, .profileRow:
            CGSize(width: 56, height: 84)
        case .diaryEntry:
            CGSize(width: 42, height: 63)
        case .diaryMonth:
            CGSize(width: 26, height: 39)
        case .profileRail:
            CGSize(width: 70, height: 105)
        case .listPreview:
            CGSize(width: 45, height: 67)
        case .listRail:
            CGSize(width: 52, height: 78)
        case .hero:
            CGSize(width: 191, height: 286.5)
        case .carousel:
            CGSize(width: 100, height: 150)
        case .seasonCard:
            CGSize(width: 90, height: 135)
        case .logSheet:
            CGSize(width: 106, height: 159)
        case .pickerGrid:
            CGSize(width: 104, height: 156)
        case .tagGrid:
            CGSize(width: 80, height: 120)
        case .episodeStill:
            CGSize(width: 72, height: 42)
        case .hofCrown:
            CGSize(width: 64, height: 96)
        case .featuredSquare:
            CGSize(width: 60, height: 60)
        case .statsTopGrid:
            CGSize(width: 75, height: 112)
        case .activityPost:
            CGSize(width: 74, height: 111)
        case .feedCard:
            CGSize(width: 60, height: 90)
        case .homeCarousel, .postHero:
            CGSize(width: 120, height: 180)
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .episodeStill, .diaryMonth:
            4
        case .diaryEntry:
            6
        case .listRail:
            7
        case .hero, .logSheet, .postHero:
            10
        case .homeCarousel:
            12
        case .feedCard, .statsTopGrid:
            6
        default:
            8
        }
    }

    /// Whether a title's art is square (an album's cover) rather than a portrait poster.
    static func usesSquareArtwork(mediaType: String?, orientation: PosterOrientation?) -> Bool {
        orientation == .square
            || ((orientation == nil || orientation == .unknown)
                && MediaTypeTheme.theme(for: mediaType ?? "unknown").artworkOrientation == .square)
    }

    func artworkSize(mediaType: String?, orientation: PosterOrientation?) -> CGSize {
        guard Self.usesSquareArtwork(mediaType: mediaType, orientation: orientation) else { return size }
        if self == .feedCard {
            return CGSize(width: 90, height: 90)
        }
        if self == .postHero {
            // As much art as a 120x180 poster: the square's side is the square root of its area.
            return CGSize(width: 147, height: 147)
        }
        return CGSize(width: size.width, height: size.width)
    }
}

enum PosterContentMode {
    case fill
    case fit
}
