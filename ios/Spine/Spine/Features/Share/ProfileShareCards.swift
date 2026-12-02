import Nuke
import SwiftUI
import UIKit

/// What a profile's share pictures show: the profile's picture, photo, name, @handle and Hall of Fame crown. The design
/// is the share canvas's "Profile cards" page, Crown.
struct ProfileShareContent {
    struct Pick {
        let posterURL: URL?
        let isSquare: Bool
    }

    let name: String
    let username: String
    let avatarURL: URL?
    let backdropURL: URL?
    /// The crown's cards: the picks of the owner's turned-on types, in crown order, as the profile shows them.
    let picks: [Pick]
    /// The Logs number the profile shows.
    let logs: Int
    /// The ratings signature's steps, half a star to five; nil before they've rated anything.
    let ratingCounts: [Int]?
    /// The signature's color: the profile picture's, as beside the @handle on the profile, else white.
    let lineTint: Color

    init(profile: UserProfile, ratings: StatsRatings?) {
        logs = profile.counts.diaryEntries
        ratingCounts = ratings.flatMap { ProfileSignatureGeometry.shows($0) ? ProfileSignatureGeometry.counts($0) : nil }
        lineTint = MediaPageTint.known(ProfileFavorites.backdropURL(for: profile)) ?? .white
        name = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? profile.username
            : profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        username = profile.username
        avatarURL = URL(string: profile.avatarUrl ?? "")
        backdropURL = URL(string: ProfileFavorites.backdropURL(for: profile) ?? "")
        picks = ProfileFavorites.slots(
            from: profile.hallOfFamePicks,
            enabledMediaTypes: profile.preferences.enabledMediaTypes
        ).map { slot in
            let size = HallOfFameCrownLayout.visualSize(for: slot, cardSize: HallOfFameCrownLayout.cardSize)
            return Pick(posterURL: URL(string: slot.item?.displayPosterURL ?? ""), isSquare: size.height < size.width + 1)
        }
    }

    /// A short name gets the biggest size, a long one shrinks so it still fits two lines.
    func nameSize(short: CGFloat, medium: CGFloat, long: CGFloat) -> CGFloat {
        name.count <= 8 ? short : name.count <= 12 ? medium : long
    }
}

/// The pictures a profile card is drawn with, loaded first: an image that hasn't loaded can't be drawn.
struct ProfileShareArt {
    var avatar: UIImage?
    var backdrop: UIImage?
    var picks: [UIImage?] = []

    static func load(for content: ProfileShareContent) async -> ProfileShareArt {
        async let avatar = image(content.avatarURL, thumbnail: CGSize(width: 140, height: 140))
        async let backdrop = image(content.backdropURL, thumbnail: nil)
        var picks: [UIImage?] = []
        for pick in content.picks {
            picks.append(await image(pick.posterURL, thumbnail: CGSize(width: 100, height: 150)))
        }
        return await ProfileShareArt(avatar: avatar, backdrop: backdrop, picks: picks)
    }

    private static func image(_ url: URL?, thumbnail: CGSize?) async -> UIImage? {
        guard let request = SpineImagePipeline.request(url: url, thumbnailSize: thumbnail) else { return nil }
        return try? await ImagePipeline.shared.image(for: request)
    }
}

/// The profile's photo with its Hall of Fame fanned in the arc under it, in the header's own 340 x 210 frame and with
/// the header's own layout (`HallOfFameCrownLayout`, cards below the avatar).
struct ProfileShareCrown: View {
    static let size = CGSize(width: 340, height: HallOfFameCrownLayout.crownHeight)
    private static let avatar = HallOfFameCrownLayout.avatarDiameter

    let content: ProfileShareContent
    let art: ProfileShareArt

    var body: some View {
        let placements = Self.placements(for: content)
        ZStack(alignment: .topLeading) {
            ForEach(Array(placements.enumerated()), id: \.offset) { index, placement in
                let size = Self.cardSize(content.picks[index])
                let offset = HallOfFameCrownLayout.cardOffset(for: size, at: placement)
                card(art.picks.indices.contains(index) ? art.picks[index] : nil, size: size)
                    .scaleEffect(placement.scale, anchor: .top)
                    .rotationEffect(placement.rotation, anchor: .top)
                    .position(x: Self.size.width / 2, y: Self.size.height / 2)
                    .offset(x: offset.width, y: offset.height)
                    .zIndex(placement.zIndex)
            }

            avatar
                .position(x: Self.size.width / 2, y: Self.avatar / 2)
                .zIndex(200)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
    }

    private var avatar: some View {
        Group {
            if let image = art.avatar {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                // The profile header's own placeholder, on solid ground: the picture would show through it.
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(.white.opacity(0.36))
                    .padding(10)
                    .background(Color(white: 0.1))
            }
        }
        .frame(width: Self.avatar, height: Self.avatar)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1) }
        .shadow(color: .black.opacity(0.44), radius: 17, y: 12)
    }

    private func card(_ image: UIImage?, size: CGSize) -> some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.white.opacity(0.1)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.42), radius: 9, y: 8)
    }

    static func cardSize(_ pick: ProfileShareContent.Pick) -> CGSize {
        let card = HallOfFameCrownLayout.cardSize
        return pick.isSquare ? CGSize(width: card.width, height: card.width) : card
    }

    static func placements(for content: ProfileShareContent) -> [HallOfFameCrownPlacement] {
        HallOfFameCrownLayout.placements(count: content.picks.count, avatarDiameter: avatar, position: .belowAvatar)
    }

    /// How far the photo and its turned cards reach in the frame: (left, right, bottom).
    static func bounds(for content: ProfileShareContent) -> (minX: CGFloat, maxX: CGFloat, maxY: CGFloat) {
        var minX = (size.width - avatar) / 2
        var maxX = (size.width + avatar) / 2
        var maxY = avatar
        for (index, placement) in placements(for: content).enumerated() {
            let card = cardSize(content.picks[index])
            let offset = HallOfFameCrownLayout.cardOffset(for: card, at: placement)
            let centerX = size.width / 2 + offset.width
            let top = size.height / 2 + offset.height - card.height / 2
            let tilt = placement.rotation.radians
            for corner in [CGPoint(x: -card.width / 2, y: 0), CGPoint(x: card.width / 2, y: 0),
                           CGPoint(x: -card.width / 2, y: card.height), CGPoint(x: card.width / 2, y: card.height)] {
                let x = corner.x * placement.scale
                let y = corner.y * placement.scale
                let pointX = centerX + x * cos(tilt) - y * sin(tilt)
                let pointY = top + x * sin(tilt) + y * cos(tilt)
                minX = min(minX, pointX)
                maxX = max(maxX, pointX)
                maxY = max(maxY, pointY)
            }
        }
        return (minX, maxX, maxY)
    }
}

/// The name, big and heavy; under it the @handle with the ratings signature after it, as on the profile, and the
/// number of logs.
private struct ProfileShareName: View {
    let content: ProfileShareContent
    let size: CGFloat
    let weight: Font.Weight
    let handleSize: CGFloat
    let alignment: HorizontalAlignment

    var body: some View {
        VStack(alignment: alignment, spacing: 6) {
            Text(content.name)
                .font(.system(size: size, weight: weight))
                .tracking(-0.02 * size)
                .lineSpacing(-3)
                .lineLimit(2)
                .multilineTextAlignment(alignment == .center ? .center : .leading)
            HStack(spacing: handleSize * 0.4) {
                Text("@\(content.username)")
                    .font(.system(size: handleSize, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let counts = content.ratingCounts {
                    ProfileShareSignature(counts: counts, tint: content.lineTint, height: handleSize * 0.82)
                }
            }
            Text("\(content.logs.formatted()) \(content.logs == 1 ? "log" : "logs")")
                .font(.system(size: handleSize * 0.8, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
        }
        .shadow(color: .black.opacity(0.32), radius: 7, y: 2)
    }
}

/// The profile's ratings signature, drawn whole for a picture: the same line and glow as beside the @handle on the
/// profile (`ProfileRatingsLine`), at `height`.
private struct ProfileShareSignature: View {
    let counts: [Int]
    let tint: Color
    let height: CGFloat

    var body: some View {
        let geometry = ProfileSignatureGeometry.self
        let scale = height / geometry.size.height
        let width = geometry.size.width * scale
        let ys = geometry.ys(counts: counts).map { $0 * scale }
        let curve = geometry.path(ys: ys, width: width)
        ZStack {
            curve.stroke(tint, style: StrokeStyle(lineWidth: 2.4 * scale, lineCap: .round, lineJoin: .round))
                .blur(radius: 3 * scale)
                .opacity(0.45)
            curve.stroke(tint, style: StrokeStyle(lineWidth: 1.75 * scale, lineCap: .round, lineJoin: .round))
                .blur(radius: 2 * scale)
                .opacity(0.45)
            curve.stroke(tint, style: StrokeStyle(lineWidth: 1.75 * scale, lineCap: .round, lineJoin: .round))
        }
        .frame(width: width, height: height)
    }
}

/// The profile's link card, 1200 x 630 once drawn: its picture across the card, the crown and photo on the left, the
/// name and @handle on the right, the Spine mark in the corner.
struct ProfileShareLinkCard: View {
    static let size = CGSize(width: 600, height: 315)
    private static let crownScale: CGFloat = 0.75

    let content: ProfileShareContent
    let art: ProfileShareArt

    var body: some View {
        let bounds = ProfileShareCrown.bounds(for: content)
        let width = (bounds.maxX - bounds.minX) * Self.crownScale
        let crownLeft = 18 + (304 - width) / 2 - bounds.minX * Self.crownScale
        let crownTop = (Self.size.height - bounds.maxY * Self.crownScale) / 2

        ZStack(alignment: .topLeading) {
            if let backdrop = art.backdrop {
                Image(uiImage: backdrop)
                    .resizable()
                    .scaledToFill()
                    .frame(width: Self.size.width, height: Self.size.height)
                    .clipped()
            } else {
                ProfileSharePlainBackground(angle: .degrees(135))
            }
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.12), location: 0),
                    .init(color: .black.opacity(0.5), location: 0.55),
                    .init(color: .black.opacity(0.84), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                stops: [.init(color: .clear, location: 0.4), .init(color: .black.opacity(0.34), location: 1)],
                startPoint: .leading,
                endPoint: .trailing
            )

            ProfileShareCrown(content: content, art: art)
                .scaleEffect(Self.crownScale, anchor: .topLeading)
                .offset(x: crownLeft, y: crownTop)

            ProfileShareName(
                content: content,
                size: content.nameSize(short: 42, medium: 34, long: 30),
                weight: .heavy,
                handleSize: 20,
                alignment: .leading
            )
            .frame(width: 204, height: Self.size.height, alignment: .leading)
            .offset(x: 356)

            LogShareSpineMark(iconSize: 20, fontSize: 14)
                .padding(.top, 18)
                .padding(.trailing, 22)
                .frame(width: Self.size.width, alignment: .trailing)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}

/// The profile's Story picture, 1080 x 1920 once drawn: the top of the profile page as a picture. Its picture blurred
/// behind everything and clear at the top, the photo where the profile puts it (on the picture's fading lower edge), the
/// crown under it, then the name, the Spine mark at the bottom.
struct ProfileShareStory: View {
    static let size = CGSize(width: 360, height: 640)
    private static let crownScale: CGFloat = 0.85
    /// The photo's top, as far down the picture as on the profile page (about 30 percent of the screen).
    private static let avatarTop: CGFloat = 195
    /// The clear picture at the top: as tall as the profile's (about 47 percent of the screen), fading out under the
    /// photo.
    private static let pictureHeight: CGFloat = 300

    let content: ProfileShareContent
    let art: ProfileShareArt

    var body: some View {
        let bounds = ProfileShareCrown.bounds(for: content)
        let nameSize = content.nameSize(short: 34, medium: 30, long: 27)
        let crownTop = Self.avatarTop
        let crownLeft = (Self.size.width - (bounds.maxX - bounds.minX) * Self.crownScale) / 2
            - bounds.minX * Self.crownScale

        ZStack(alignment: .topLeading) {
            if let backdrop = art.backdrop {
                LogShareBackdrop(image: backdrop, dim: 0.34, blur: 34, size: Self.size)
            } else {
                ProfileSharePlainBackground(angle: .degrees(160))
            }
            Color.black.opacity(0.3)

            if let backdrop = art.backdrop {
                Image(uiImage: backdrop)
                    .resizable()
                    .scaledToFill()
                    .frame(width: Self.size.width, height: Self.pictureHeight)
                    .clipped()
                    .overlay {
                        LinearGradient(
                            stops: [.init(color: .black.opacity(0.14), location: 0), .init(color: .clear, location: 0.3)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: 0.55),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
            }

            ProfileShareCrown(content: content, art: art)
                .scaleEffect(Self.crownScale, anchor: .topLeading)
                .offset(x: crownLeft, y: crownTop)

            ProfileShareName(content: content, size: nameSize, weight: .black, handleSize: 15, alignment: .center)
                .frame(width: 312)
                .offset(x: 24, y: crownTop + bounds.maxY * Self.crownScale + 18)

            LogShareSpineMark(iconSize: 22, fontSize: 15)
                .frame(width: Self.size.width)
                .offset(y: Self.size.height - 40 - 22)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .clipped()
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}

/// A profile with no picture: Settings' own purple-to-teal fill.
private struct ProfileSharePlainBackground: View {
    let angle: Angle

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: Color(red: 84 / 255, green: 56 / 255, blue: 133 / 255), location: 0),
                .init(color: Color(red: 20 / 255, green: 59 / 255, blue: 69 / 255), location: 0.5),
                .init(color: .black, location: 1),
            ],
            startPoint: UnitPoint(x: 0.5 - 0.5 * sin(angle.radians), y: 0.5 + 0.5 * cos(angle.radians)),
            endPoint: UnitPoint(x: 0.5 + 0.5 * sin(angle.radians), y: 0.5 - 0.5 * cos(angle.radians))
        )
    }
}

@MainActor
enum ProfileSharePicture {
    /// Both pictures: the link card at 1200 x 630 and the Story at 1080 x 1920.
    static func pictures(for content: ProfileShareContent) async -> (link: UIImage?, story: UIImage?) {
        let art = await ProfileShareArt.load(for: content)
        return (
            render(ProfileShareLinkCard(content: content, art: art), size: ProfileShareLinkCard.size, scale: 2),
            render(ProfileShareStory(content: content, art: art), size: ProfileShareStory.size, scale: 3)
        )
    }

    private static func render(_ view: some View, size: CGSize, scale: CGFloat) -> UIImage? {
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = scale
        renderer.isOpaque = true
        return renderer.uiImage
    }
}
