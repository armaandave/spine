import Nuke
import SwiftUI
import UIKit

/// What a list's share pictures show, over the list editor's blended ground: on the link card its first pictures spread
/// in a stack (the share canvas's "List cards" page, Stack, opening as Spread), on the Story a grid of as many as fit;
/// and who made it, its name, description and count. The card names the list's owner.
struct ListShareContent {
    /// One title or person in the Story's grid.
    struct Cell {
        let url: URL?
        /// The number a ranked list shows under it.
        let rank: Int?
        /// A person's name, under their photo.
        let name: String?
    }

    enum Shape {
        case poster
        /// An album list: square covers.
        case square
        /// A people list: round photos.
        case person
    }

    let name: String
    let description: String?
    let username: String
    let avatarURL: URL?
    /// "24 films · Ranked".
    let countLine: String
    let mediaTypes: [String]
    let isPeople: Bool
    let shape: Shape
    /// The first four pictures in list order: the stack shows three, the ground blends four.
    let pictureURLs: [URL]
    /// The first titles or people in list order, for the Story's grid.
    let cells: [Cell]

    /// The most the Story's grid can show: 7 across, 4 down.
    static let maxCells = 28

    init(list: CustomListDetail, items: [MediaSummary], people: [PersonListEntry]) {
        name = list.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = list.description.trimmingCharacters(in: .whitespacesAndNewlines)
        self.description = description.isEmpty ? nil : description.split(whereSeparator: \.isNewline).joined(separator: " ")
        username = list.owner.username
        avatarURL = list.owner.avatarUrl.flatMap(URL.init(string:))
        isPeople = list.listType == .people
        mediaTypes = list.mediaTypes
        let count = ListCountWords.text(
            count: isPeople ? list.entriesCount : list.itemsCount,
            mediaTypes: list.mediaTypes,
            isPeople: isPeople
        )
        countLine = list.isRanked ? "\(count) · Ranked" : count
        let ranked = list.isRanked
        if isPeople {
            shape = .person
            pictureURLs = people.compactMap { $0.profileUrl.flatMap(URL.init(string:)) }.prefix(4).map { $0 }
            cells = people.prefix(Self.maxCells).enumerated().map { index, person in
                Cell(
                    url: person.profileUrl.flatMap(URL.init(string:)),
                    rank: ranked ? person.position ?? index + 1 : nil,
                    name: person.name
                )
            }
        } else {
            let first = items.first
            let isSquare = first.map {
                PosterSlot.usesSquareArtwork(mediaType: $0.ref.mediaType, orientation: $0.posterOrientation)
            } ?? false
            shape = isSquare ? .square : .poster
            pictureURLs = items.compactMap { $0.displayPosterURL.flatMap(URL.init(string:)) }.prefix(4).map { $0 }
            cells = items.prefix(Self.maxCells).enumerated().map { index, item in
                Cell(
                    url: item.displayPosterURL.flatMap(URL.init(string:)),
                    rank: ranked ? item.shownRank ?? item.position ?? index + 1 : nil,
                    name: nil
                )
            }
        }
    }

    /// A name over 15 characters gets the smaller size.
    var isLongName: Bool { name.count > 15 }
}

/// The pictures a list card is drawn with, loaded first.
struct ListShareArt {
    var pictures: [UIImage] = []
    var avatar: UIImage?
    /// The grid's pictures, one per cell (nil where none loaded).
    var cells: [UIImage?] = []

    static func load(for content: ListShareContent) async -> ListShareArt {
        async let avatar = image(content.avatarURL, thumbnail: CGSize(width: 96, height: 96))
        async let pictures = images(content.pictureURLs, thumbnail: CGSize(width: 340, height: 510))
        async let cells = images(content.cells.map(\.url), thumbnail: CGSize(width: 300, height: 450))
        return await ListShareArt(pictures: pictures.compactMap { $0 }, avatar: avatar, cells: cells)
    }

    /// The images at `urls`, loaded together, in order.
    private static func images(_ urls: [URL?], thumbnail: CGSize) async -> [UIImage?] {
        await withTaskGroup(of: (Int, UIImage?).self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask { (index, await image(url, thumbnail: thumbnail)) }
            }
            var loaded = [UIImage?](repeating: nil, count: urls.count)
            for await (index, picture) in group {
                loaded[index] = picture
            }
            return loaded
        }
    }

    private static func image(_ url: URL?, thumbnail: CGSize?) async -> UIImage? {
        guard let request = SpineImagePipeline.request(url: url, thumbnailSize: thumbnail) else { return nil }
        return try? await ImagePipeline.shared.image(for: request)
    }
}

// MARK: - Pieces both cards draw

/// The list editor's ground: the first four pictures blended into one soft field (a people list: its first photo),
/// darkened, and darker toward the bottom.
private struct ListShareGround: View {
    let content: ListShareContent
    let art: ListShareArt
    let size: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            if content.shape == .person, let photo = art.pictures.first {
                picture(photo, width: size.width + 120, height: size.height + 120)
                    .blur(radius: 40)
                    .saturation(1.2)
                    .opacity(0.8)
                    .offset(x: -60, y: -60)
            } else if !art.pictures.isEmpty {
                let width = size.width / 2 + 140
                let height = size.height / 2 + 140
                let spots = [
                    CGPoint(x: -70, y: -70),
                    CGPoint(x: size.width / 2 - 70, y: -70),
                    CGPoint(x: -70, y: size.height / 2 - 70),
                    CGPoint(x: size.width / 2 - 70, y: size.height / 2 - 70),
                ]
                ForEach(0..<4, id: \.self) { index in
                    picture(art.pictures[index % art.pictures.count], width: width, height: height)
                        .blur(radius: 52)
                        .saturation(1.35)
                        .opacity(0.8)
                        .offset(x: spots[index].x, y: spots[index].y)
                }
            }
            Color.black.opacity(0.3)
            LinearGradient(
                stops: [.init(color: .clear, location: 0.45), .init(color: .black.opacity(0.72), location: 1)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    }

    private func picture(_ image: UIImage, width: CGFloat, height: CGFloat) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: width, height: height)
            .clipped()
    }
}

/// The first three pictures spread from the left: each one back is 10% smaller, 55% of a width further right and a
/// little dimmer, so about half of each shows.
private struct ListShareStack: View {
    let content: ListShareContent
    let art: ListShareArt
    let front: CGSize

    var body: some View {
        let count = Self.count(art)
        let step = (front.width * 0.55).rounded()
        ZStack(alignment: .topLeading) {
            if count == 0 {
                card(nil)
            } else {
                ForEach((0..<count).reversed(), id: \.self) { depth in
                    card(art.pictures[depth])
                        .colorMultiply(Color(white: 1 - 0.17 * Double(depth)))
                        .scaleEffect(1 - 0.1 * CGFloat(depth), anchor: .leading)
                        .offset(x: step * CGFloat(depth))
                }
            }
        }
        .frame(width: Self.width(front: front, count: count), height: front.height, alignment: .topLeading)
    }

    private func card(_ image: UIImage?) -> some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.white.opacity(0.1)
                    ListMediaTypeIcons(mediaTypes: content.mediaTypes, isPeople: content.isPeople, size: front.width * 0.2)
                        .opacity(0.5)
                }
            }
        }
        .frame(width: front.width, height: front.height)
        .clipShape(shape)
        .shadow(color: .black.opacity(0.35), radius: 11, y: 8)
    }

    private var shape: AnyShape {
        switch content.shape {
        case .person: AnyShape(Circle())
        case .square: AnyShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .poster: AnyShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    static func count(_ art: ListShareArt) -> Int {
        min(3, art.pictures.count)
    }

    /// How wide the spread is: the last card's left edge plus its shrunken width.
    static func width(front: CGSize, count: Int) -> CGFloat {
        let backs = CGFloat(max(count, 1) - 1)
        return backs * (front.width * 0.55).rounded() + front.width * (1 - 0.1 * backs)
    }

    /// The front card's size.
    static func front(_ shape: ListShareContent.Shape) -> CGSize {
        switch shape {
        case .person: CGSize(width: 130, height: 130)
        case .square: CGSize(width: 140, height: 140)
        case .poster: CGSize(width: 120, height: 180)
        }
    }
}

/// Who made the list, its name, description and count, in the sizes each card gives.
private struct ListShareWords: View {
    struct Style {
        var avatar: CGFloat
        var ownerRow: CGFloat
        var nameGap: CGFloat
        var nameSize: CGFloat
        var descriptionSize: CGFloat
        var descriptionLines: Int
        var descriptionOpacity: Double
        var countSize: CGFloat
        var alignment: HorizontalAlignment
    }

    let content: ListShareContent
    let art: ListShareArt
    let style: Style

    var body: some View {
        let textAlignment: TextAlignment = style.alignment == .center ? .center : .leading
        VStack(alignment: style.alignment, spacing: 0) {
            HStack(spacing: 9) {
                LogShareAvatar(image: art.avatar, size: style.avatar)
                Text(content.username)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
            }
            .frame(height: style.ownerRow)

            Text(content.name)
                .font(.system(size: style.nameSize, weight: .black))
                .tracking(-0.01 * style.nameSize)
                .lineSpacing(-0.13 * style.nameSize)
                .lineLimit(2)
                .multilineTextAlignment(textAlignment)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, style.nameGap)

            if let description = content.description {
                Text(description)
                    .font(.system(size: style.descriptionSize))
                    .lineSpacing(0.19 * style.descriptionSize)
                    .foregroundStyle(.white.opacity(style.descriptionOpacity))
                    .lineLimit(style.descriptionLines)
                    .multilineTextAlignment(textAlignment)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            }

            HStack(spacing: 6) {
                ListMediaTypeIcons(mediaTypes: content.mediaTypes, isPeople: content.isPeople, size: style.countSize)
                Text(content.countLine)
                    .font(.system(size: style.countSize, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .opacity(0.62)
            .padding(.top, 12)
        }
        .shadow(color: .black.opacity(0.3), radius: 7, y: 1)
    }
}

// MARK: - The cards

/// The list's link card, 1200 x 630 once drawn: the blended ground, the spread on the left, the words on the right, the
/// Spine mark in the corner.
struct ListShareLinkCard: View {
    static let size = CGSize(width: 600, height: 315)

    let content: ListShareContent
    let art: ListShareArt

    var body: some View {
        let front = ListShareStack.front(content.shape)
        let stackWidth = ListShareStack.width(front: front, count: ListShareStack.count(art))
        let wordsLeft = (46 + stackWidth + 36).rounded()
        let wordsWidth = Self.size.width - wordsLeft - 44

        ZStack(alignment: .topLeading) {
            ListShareGround(content: content, art: art, size: Self.size)

            ListShareStack(content: content, art: art, front: front)
                .offset(x: 46, y: (Self.size.height - front.height) / 2)

            ListShareWords(
                content: content,
                art: art,
                style: .init(
                    avatar: 24,
                    ownerRow: 28,
                    nameGap: 8,
                    nameSize: content.isLongName ? 28 : (wordsWidth < 240 ? 30 : 34),
                    descriptionSize: 14,
                    descriptionLines: 2,
                    descriptionOpacity: 0.72,
                    countSize: 14,
                    alignment: .leading
                )
            )
            .frame(width: wordsWidth, height: 235, alignment: .leading)
            .offset(x: wordsLeft, y: 40)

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

/// How the Story's grid is laid out: the biggest pictures that still fit the whole list, else as many as fit.
struct ListShareGridLayout: Equatable {
    let columns: Int
    let cell: CGSize
    let columnGap: CGFloat
    let rowGap: CGFloat
    /// Room under each picture: the rank, and a person's name.
    let labelHeight: CGFloat
    /// How many the grid shows.
    let count: Int

    static let rankHeight: CGFloat = 15
    static let nameHeight: CGFloat = 32

    var rows: Int { (count + columns - 1) / columns }
    var height: CGFloat {
        guard rows > 0 else { return 0 }
        return CGFloat(rows) * (cell.height + labelHeight) + CGFloat(rows - 1) * rowGap
    }

    /// The biggest pictures that show everything in `size`, from 3 across up to 7 (people: 5). When even 7 across
    /// can't, the layout that shows the most, in full rows.
    static func fit(
        count: Int,
        shape: ListShareContent.Shape,
        isRanked: Bool,
        in size: CGSize
    ) -> ListShareGridLayout {
        let options = shape == .person ? 3...5 : 3...7
        let columnGap: CGFloat = shape == .person ? 10 : 6
        let rowGap: CGFloat = shape == .person ? 10 : (isRanked ? 4 : 6)
        let labelHeight = (isRanked ? rankHeight : 0) + (shape == .person ? nameHeight : 0)
        let aspect: CGFloat = shape == .poster ? 1.5 : 1
        var best = ListShareGridLayout(
            columns: 1, cell: .zero, columnGap: columnGap, rowGap: rowGap, labelHeight: labelHeight, count: -1
        )
        for columns in options {
            let width = ((size.width - CGFloat(columns - 1) * columnGap) / CGFloat(columns)).rounded(.down)
            let cell = CGSize(width: width, height: (width * aspect).rounded())
            let rows = max(1, Int((size.height + rowGap) / (cell.height + labelHeight + rowGap)))
            let layout = ListShareGridLayout(
                columns: columns,
                cell: cell,
                columnGap: columnGap,
                rowGap: rowGap,
                labelHeight: labelHeight,
                count: min(count, rows * columns)
            )
            if rows * columns >= count { return layout }
            if layout.count > best.count { best = layout }
        }
        return best
    }
}

/// The Story's grid: the list's first pictures in order, rows centered, each numbered under it when the list is
/// ranked, and a person's name under their photo.
private struct ListShareGrid: View {
    let content: ListShareContent
    let art: ListShareArt
    let layout: ListShareGridLayout

    var body: some View {
        VStack(spacing: layout.rowGap) {
            ForEach(0..<layout.rows, id: \.self) { row in
                HStack(alignment: .top, spacing: layout.columnGap) {
                    ForEach(row * layout.columns..<min((row + 1) * layout.columns, layout.count), id: \.self) { index in
                        cell(index)
                    }
                }
            }
        }
    }

    private func cell(_ index: Int) -> some View {
        let cell = content.cells[index]
        return VStack(spacing: 0) {
            Group {
                if let image = art.cells.indices.contains(index) ? art.cells[index] : nil {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.white.opacity(0.1)
                }
            }
            .frame(width: layout.cell.width, height: layout.cell.height)
            .clipShape(shape)
            .shadow(color: .black.opacity(0.28), radius: 5, y: 5)

            if let rank = cell.rank {
                Text("\(rank)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(height: ListShareGridLayout.rankHeight - 3)
                    .padding(.top, 3)
            }
            if let name = cell.name {
                Text(name)
                    .font(.system(size: 11, weight: .bold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(
                        width: layout.cell.width + layout.columnGap - 2,
                        height: ListShareGridLayout.nameHeight - 6,
                        alignment: .top
                    )
                    .padding(.top, 6)
            }
        }
        .frame(width: layout.cell.width)
    }

    private var shape: AnyShape {
        switch content.shape {
        case .person: AnyShape(Circle())
        case .square: AnyShape(RoundedRectangle(cornerRadius: max(4, layout.cell.width * 0.07), style: .continuous))
        case .poster: AnyShape(RoundedRectangle(cornerRadius: max(5, layout.cell.width * 0.08), style: .continuous))
        }
    }
}

/// The list's Story picture, 1080 x 1920 once drawn: as many of its pictures as fit in a grid over the blended ground,
/// and at the bottom who made it, its name, description and count, then the Spine mark.
struct ListShareStory: View {
    static let size = CGSize(width: 360, height: 640)
    /// The Spine mark's top.
    private static let markTop: CGFloat = 640 - 40 - 22
    private static let gridTop: CGFloat = 48
    private static let gridWidth: CGFloat = 328

    let content: ListShareContent
    let art: ListShareArt

    var body: some View {
        let nameSize: CGFloat = content.isLongName ? 28 : 32
        let nameLines = ShareTextFit.lineCount(content.name, size: nameSize, weight: .black, width: 304, limit: 2)
        let descriptionLines = content.description.map {
            ShareTextFit.lineCount($0, size: 14, weight: .regular, width: 304, limit: 2)
        } ?? 0
        let wordsHeight = 26 + 10 + CGFloat(nameLines) * nameSize * 1.06
            + (descriptionLines > 0 ? 10 + CGFloat(descriptionLines) * 14 * 1.38 : 0) + 12 + 17
        let wordsTop = Self.markTop - 28 - wordsHeight
        let room = CGSize(width: Self.gridWidth, height: wordsTop - 24 - Self.gridTop)
        let layout = ListShareGridLayout.fit(
            count: content.cells.count,
            shape: content.shape,
            isRanked: content.cells.first?.rank != nil,
            in: room
        )

        ZStack(alignment: .topLeading) {
            ListShareGround(content: content, art: art, size: Self.size)

            ListShareGrid(content: content, art: art, layout: layout)
                .frame(width: Self.gridWidth)
                .offset(x: (Self.size.width - Self.gridWidth) / 2, y: Self.gridTop + max(0, (room.height - layout.height) / 2))

            ListShareWords(
                content: content,
                art: art,
                style: .init(
                    avatar: 22,
                    ownerRow: 26,
                    nameGap: 10,
                    nameSize: nameSize,
                    descriptionSize: 14,
                    descriptionLines: 2,
                    descriptionOpacity: 0.74,
                    countSize: 13,
                    alignment: .center
                )
            )
            .frame(width: 304)
            .offset(x: 28, y: wordsTop)

            LogShareSpineMark(iconSize: 22, fontSize: 15)
                .frame(width: Self.size.width)
                .offset(y: Self.markTop)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .clipped()
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}

@MainActor
enum ListSharePicture {
    /// Both pictures: the link card at 1200 x 630 and the Story at 1080 x 1920.
    static func pictures(for content: ListShareContent) async -> (link: UIImage?, story: UIImage?) {
        let art = await ListShareArt.load(for: content)
        return (
            TitleSharePicture.render(ListShareLinkCard(content: content, art: art), size: ListShareLinkCard.size, scale: 2),
            TitleSharePicture.render(ListShareStory(content: content, art: art), size: ListShareStory.size, scale: 3)
        )
    }
}
