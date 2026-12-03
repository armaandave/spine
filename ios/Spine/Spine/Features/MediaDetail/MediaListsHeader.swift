import CoreText
import SwiftUI

/// Where everything in the lists page's header is: the title's poster standing in a glass plate, with how many lists
/// there are of each kind either side of it. Everything hangs from `top`, the top of the back button, and three numbers
/// move it.
///
/// `fold` is how far the page's scrolling has folded it, from open (0) to a slim bar beside the back button (1).
/// `flight` is how far the poster has come from its place in the title page's first rail, and `glass` how far the plate
/// has opened out from behind it.
struct MediaListsHeaderLayout: Equatable {
    /// The scroll that folds it. The plate's bottom edge moves with the finger, so the first rail keeps its gap under it.
    static let foldDistance: CGFloat = 118
    /// The plate's bottom edge while open, from `top`.
    static let openBottom: CGFloat = 166
    static let railGap: CGFloat = 12

    /// With one kind of list there's nothing to switch, so the header is a line, "3 [poster] lists". How wide its words
    /// are while open.
    struct Line: Equatable {
        let count: CGFloat
        let word: CGFloat
    }

    let width: CGFloat
    let top: CGFloat
    /// An album's cover in place of a poster.
    let isSquare: Bool
    /// The poster's place in the rail.
    let rail: CGRect
    var line: Line?
    var fold: CGFloat
    var flight: CGFloat = 1
    var glass: CGFloat = 1

    private func mix(_ from: CGFloat, _ to: CGFloat, _ amount: CGFloat) -> CGFloat {
        from + (to - from) * amount
    }

    // MARK: The poster

    private var openPoster: CGSize { isSquare ? CGSize(width: 124, height: 124) : CGSize(width: 100, height: 150) }
    private var slimPoster: CGSize { isSquare ? CGSize(width: 38, height: 38) : CGSize(width: 27, height: 40) }

    /// The poster once it has landed.
    private var landed: CGRect {
        let size = CGSize(
            width: mix(openPoster.width, slimPoster.width, fold),
            height: mix(openPoster.height, slimPoster.height, fold)
        )
        // In the middle of the plate, or wherever the line it's in puts it.
        let aside = line.map { ($0.count - $0.word) * lineScale / 2 } ?? 28 * fold
        return CGRect(
            x: width / 2 + aside - size.width / 2,
            y: top + (isSquare ? mix(26, 3, fold) : 2 * fold),
            width: size.width,
            height: size.height
        )
    }

    var poster: CGRect {
        CGRect(
            x: mix(rail.minX, landed.minX, flight),
            y: mix(rail.minY, landed.minY, flight),
            width: mix(rail.width, landed.width, flight),
            height: mix(rail.height, landed.height, flight)
        )
    }

    var posterCorner: CGFloat { mix(PosterSlot.listRail.cornerRadius, 13 - 8 * fold, flight) }
    var ring: CGFloat { 1.5 + 0.5 * flight * (1 - fold) }
    var shadowY: CGFloat { mix(6, 16 - 12 * fold, flight) }
    var shadowRadius: CGFloat { mix(9, 21 - 15 * fold, flight) }

    // MARK: The plate

    var plate: CGRect {
        let left, right: CGFloat
        if let line {
            // It folds to a capsule round the line.
            let slim = ((line.count + line.word) * Self.slimLine + slimPoster.width) / 2 + Self.slimLineGap + 18
            left = mix(14, width / 2 - slim, fold)
            right = mix(width - 14, width / 2 + slim, fold)
        } else {
            // Its left edge leads, so its corner rolls round the back button without touching it.
            left = mix(14, 72, min(1, 2.1 * fold))
            right = width - mix(14, 16, fold)
        }
        // While the poster is in the air, the plate rides with it and grows with it.
        let scale = 1 - 0.48 * (1 - flight) * (1 - fold)
        let x = mix(poster.minX, left, glass)
        return CGRect(
            x: x,
            y: poster.minY + (top + 52 - 56 * fold - landed.minY) * scale,
            width: max(mix(poster.maxX, right, glass) - x, 0),
            height: (114 - 62 * fold) * scale
        )
    }

    var plateCorner: CGFloat { min(30 - 4 * fold, plate.height / 2) }
    var plateOpacity: Double { min(1, 3 * glass) }

    // MARK: The words

    /// They come in as the plate finishes opening.
    var wordsOpacity: Double { min(1, max(0, 2.2 * glass - 1.2)) }

    /// A number and its name: a stack in their half of the open plate, side by side in the slim bar.
    struct Side: Equatable {
        let number: CGPoint
        let numberScale: CGFloat
        let name: CGPoint
    }

    /// The first side is left of the poster, the second right of it. The widths are the number's while open and its
    /// name's.
    func side(_ index: Int, number: CGFloat, name: CGFloat) -> Side {
        let half = index == 0 ? (from: plate.minX, to: poster.minX) : (from: poster.maxX, to: plate.maxX)
        let center = (half.from + half.to) / 2
        // A number too long for its half starts smaller.
        let room = (width - 28 - openPoster.width) / 2 - 20
        let eased = 1 - (1 - fold) * (1 - fold)
        // They slide beside each other only at the end. Until then they stay a neat stack.
        let late = min(1, max(0, 2.5 * fold - 1.05))
        let beside = late * late * (3 - 2 * late)
        return Side(
            number: CGPoint(x: center - (6 + name) / 2 * beside, y: plate.minY + 43.5 - 17.6 * eased),
            numberScale: mix(min(1, room / max(number, 1)), Self.slimNumber, eased),
            name: CGPoint(x: center + (6 + number * Self.slimNumber) / 2 * beside, y: plate.minY + 91.5 - 65.2 * fold)
        )
    }

    /// From 70 pt to 18.
    private static let slimNumber: CGFloat = 0.257
    /// From 54 pt to 18.
    private static let slimLine: CGFloat = 1 / 3
    private static let slimLineGap: CGFloat = 10

    var lineScale: CGFloat { mix(1, Self.slimLine, fold) }
    /// Between the line's words and its poster.
    var lineGap: CGFloat { mix(24, Self.slimLineGap, fold) }
}

/// A word in Inter Tight Black as a shape, so it stays sharp at every size on its way from a headline to a bar.
struct HeadlineWord {
    /// The ink starts at x = 0, and the middle of a digit is at y = 0.
    let path: Path
    /// The ink's.
    let width: CGFloat

    init(_ text: String, size: CGFloat, tracking: CGFloat) {
        let font = HomePlastinate.Display.uiFont(size: size)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: font, .kern: tracking])
        )
        let letters = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var places = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &places)
            for (glyph, place) in zip(glyphs, places) {
                guard let outline = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
                letters.addPath(outline, transform: CGAffineTransform(translationX: place.x, y: place.y))
            }
        }
        let ink = letters.boundingBoxOfPath
        width = ink.width
        // Font outlines run up, the screen's down.
        path = Path(letters).applying(
            CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: -ink.minX, y: -font.capHeight / 2)
        )
    }

    /// The word at `scale`, with its left edge (`anchor` 0), middle (0.5) or right edge (1) at `point`.
    func placed(at point: CGPoint, anchor: CGFloat, scale: CGFloat) -> Path {
        path.applying(
            CGAffineTransform(translationX: point.x - width * anchor * scale, y: point.y).scaledBy(x: scale, y: scale)
        )
    }
}

/// How far the lists page has scrolled and which side of it shows, as the finger moves. Only the header and the light at
/// the top read it, so scrolling redraws those and not the rails.
@Observable
final class MediaListsScroll {
    /// 0 with the header open, 1 once it's a slim bar.
    private(set) var fold: CGFloat = 0
    /// How far the page is pulled down past its top.
    private(set) var pull: CGFloat = 0
    /// 0 on the first side, 1 on the second.
    private(set) var slide: CGFloat = 0
    /// The side on screen, or most of it.
    private(set) var side = 0

    @ObservationIgnored private var offsets: [CGFloat] = [0, 0]

    /// A side has scrolled up or down.
    func scrolled(_ side: Int, to offset: CGFloat) {
        offsets[side] = offset
        if side == self.side { show(offset) }
    }

    /// The page has moved sideways.
    func slid(to slide: CGFloat) {
        let slide = min(max(slide, 0), 1)
        if self.slide != slide { self.slide = slide }
        let side = slide > 0.5 ? 1 : 0
        guard self.side != side else { return }
        self.side = side
        show(offsets[side])
    }

    /// Where a side belongs as it comes in: as folded as the one on screen, and past that wherever it was left.
    func offset(bringingIn side: Int) -> CGFloat {
        let shown = max(offsets[self.side], 0)
        let folded = MediaListsHeaderLayout.foldDistance
        return shown < folded ? shown : max(offsets[side], folded)
    }

    private func show(_ offset: CGFloat) {
        let fold = min(max(offset / MediaListsHeaderLayout.foldDistance, 0), 1)
        if self.fold != fold { self.fold = fold }
        let pull = max(-offset, 0)
        if self.pull != pull { self.pull = pull }
    }
}

/// The lists page's header, drawn from its layout at every step of the page's scrolling and of the poster's flight.
struct MediaListsHeader: View, Animatable {
    /// What's written either side of the poster.
    enum Words {
        struct Side {
            let number: HeadlineWord
            let name: String
            let nameWidth: CGFloat

            init(_ kind: MediaLists.Kind) {
                number = HeadlineWord(kind.count.formatted(), size: 70, tracking: -3)
                name = kind.title
                nameWidth = (kind.title as NSString)
                    .size(withAttributes: [.font: UIFont.systemFont(ofSize: 16, weight: .semibold)])
                    .width
            }
        }

        /// The two kinds of lists, which are the switch between them.
        case sides([Side])
        /// "3 [poster] lists".
        case line(count: HeadlineWord, word: HeadlineWord)

        init(_ kinds: [MediaLists.Kind]) {
            if kinds.count > 1 {
                self = .sides(kinds.map { Side($0) })
            } else {
                let count = kinds.first?.count ?? 0
                self = .line(
                    count: HeadlineWord(count.formatted(), size: 54, tracking: -2),
                    word: HeadlineWord(count == 1 ? "list" : "lists", size: 54, tracking: -2)
                )
            }
        }
    }

    var flight: CGFloat
    var glass: CGFloat

    let words: Words
    let poster: LitPoster
    let scroll: MediaListsScroll
    let width: CGFloat
    let top: CGFloat
    /// The poster's place in the title page's rail.
    let rail: CGRect
    let onSelect: (Int) -> Void

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(flight, glass) }
        set {
            flight = newValue.first
            glass = newValue.second
        }
    }

    private var layout: MediaListsHeaderLayout {
        var line: MediaListsHeaderLayout.Line?
        if case let .line(count, word) = words {
            line = MediaListsHeaderLayout.Line(count: count.width, word: word.width)
        }
        return MediaListsHeaderLayout(
            width: width,
            top: top,
            isSquare: poster.isSquare,
            rail: rail,
            line: line,
            fold: scroll.fold,
            flight: flight,
            glass: glass
        )
    }

    var body: some View {
        let layout = self.layout
        ZStack(alignment: .topLeading) {
            plate(layout)

            // Under the words, so it doesn't darken them.
            RoundedRectangle(cornerRadius: layout.posterCorner, style: .continuous)
                .fill(.black)
                .frame(width: layout.poster.width, height: layout.poster.height)
                .shadow(color: .black.opacity(0.5), radius: layout.shadowRadius, y: layout.shadowY)
                .position(x: layout.poster.midX, y: layout.poster.midY)
                .allowsHitTesting(false)

            writing(layout)
                .opacity(layout.wordsOpacity)
                .allowsHitTesting(false)

            LitPosterImage(poster: poster, size: layout.poster.size)
                .clipShape(RoundedRectangle(cornerRadius: layout.posterCorner, style: .continuous))
                .overlay { LitRing(corner: layout.posterCorner, width: layout.ring) }
                .position(x: layout.poster.midX, y: layout.poster.midY)
                .allowsHitTesting(false)
        }
        .offset(y: scroll.pull)
        .accessibilityHidden(true)
    }

    /// While it's open, touches go through it to the page, so a drag on it scrolls (the page has a button under each
    /// side). Folded, the rails pass under it, so it takes the taps itself.
    private func plate(_ layout: MediaListsHeaderLayout) -> some View {
        let frame = layout.plate
        let shape = RoundedRectangle(cornerRadius: layout.plateCorner, style: .continuous)
        return Color.clear
            .frame(width: frame.width, height: frame.height)
            // Clear, as the rails' is, so the title's colors light it.
            .glassEffect(.clear, in: shape)
            // The page is always dark; light glass would wash out the white words.
            .environment(\.colorScheme, .dark)
            .opacity(layout.plateOpacity)
            .contentShape(shape)
            .onTapGesture { point in
                onSelect(frame.minX + point.x < layout.poster.midX ? 0 : 1)
            }
            .allowsHitTesting(layout.fold == 1)
            .position(x: frame.midX, y: frame.midY)
    }

    @ViewBuilder
    private func writing(_ layout: MediaListsHeaderLayout) -> some View {
        switch words {
        case let .sides(sides):
            ForEach(sides.indices, id: \.self) { index in
                let side = sides[index]
                let place = layout.side(index, number: side.number.width, name: side.nameWidth)
                ZStack(alignment: .topLeading) {
                    side.number
                        .placed(at: place.number, anchor: 0.5, scale: place.numberScale)
                        .fill(.white)
                    Text(side.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .fixedSize()
                        .position(place.name)
                }
                // The side that isn't shown is dimmer, and the light moves with the swipe.
                .opacity(1 - 0.58 * abs(scroll.slide - CGFloat(index)))
            }
        case let .line(count, word):
            count
                .placed(
                    at: CGPoint(x: layout.poster.minX - layout.lineGap, y: layout.plate.midY),
                    anchor: 1,
                    scale: layout.lineScale
                )
                .fill(.white)
            word
                .placed(
                    at: CGPoint(x: layout.poster.maxX + layout.lineGap, y: layout.plate.midY),
                    anchor: 0,
                    scale: layout.lineScale
                )
                .fill(.white)
        }
    }
}

/// The title's poster at any size on its way: the rail's small picture, which is on screen already, under the large one
/// its page shows.
private struct LitPosterImage: View {
    let poster: LitPoster
    let size: CGSize

    var body: some View {
        if let url = poster.url.flatMap(URL.init(string:)) {
            ZStack {
                image(url, slot: .listRail)
                image(url, slot: .hero)
            }
            .frame(width: size.width, height: size.height)
        } else {
            MediaArtwork(
                url: nil,
                title: poster.title,
                slot: .listRail,
                mediaType: poster.mediaType,
                orientation: poster.orientation,
                sizeOverride: size
            )
        }
    }

    private func image(_ url: URL, slot: PosterSlot) -> some View {
        SpineAsyncImage(
            url: url,
            thumbnailSize: slot.artworkSize(mediaType: poster.mediaType, orientation: poster.orientation)
        ) { phase in
            if case let .success(image) = phase {
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            }
        }
    }
}
