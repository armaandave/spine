import SwiftUI

struct HallOfFameCrownPlacement: Equatable {
    let index: Int
    let x: CGFloat
    let y: CGFloat
    let rotation: Angle
    let scale: CGFloat
    let zIndex: Double
}

enum HallOfFameCrownPosition {
    case aboveAvatar
    case belowAvatar

    var transformAnchor: UnitPoint {
        switch self {
        case .aboveAvatar: .bottom
        case .belowAvatar: .top
        }
    }

    var revealYOffset: CGFloat {
        switch self {
        case .aboveAvatar: 20
        case .belowAvatar: -20
        }
    }
}

struct HallOfFameCrownLayout {
    static let avatarDiameter: CGFloat = 128
    static let crownHeight: CGFloat = 210
    /// Every crown is drawn as a slice of the full one (seven cards below the avatar):
    /// the same card size and the same angle between neighbors, centered, whatever the count.
    /// Eight cards close up and shrink to fit the full crown's spread, so the outer ones don't climb beside the avatar.
    static let cardSize = CGSize(width: 54, height: 81)
    private static let fullCrownCount = 7
    private static let angleStep: Double = 26
    private static let maxAngle = angleStep * Double(fullCrownCount - 1) / 2
    /// Three cards or fewer sit this much closer to the avatar than a full crown's middle card;
    /// four to six step back down to where the full crown sits.
    private static let smallCrownLift: CGFloat = 29

    static func avatarLift(forCount count: Int) -> CGFloat {
        let count = min(max(count, 3), fullCrownCount)
        return smallCrownLift * CGFloat(fullCrownCount - count) / CGFloat(fullCrownCount - 3)
    }

    static func placements(
        count: Int,
        avatarDiameter: CGFloat,
        collapseProgress: CGFloat = 0,
        position: HallOfFameCrownPosition = .aboveAvatar
    ) -> [HallOfFameCrownPlacement] {
        let count = max(count, 0)
        guard count > 0 else { return [] }

        let collapseProgress = clampedCollapseProgress(collapseProgress)
        let remaining = 1 - collapseProgress
        let collapsedScale: CGFloat = 0.28
        let radiusX = avatarDiameter * 1.12
        let radiusY = avatarDiameter * 0.95
        let baseY = avatarDiameter * 0.10 + avatarLift(forCount: count)
        let step = count > fullCrownCount ? 2 * maxAngle / Double(count - 1) : angleStep
        // Cards shrink with the closer angle, so neighbors keep the full crown's spacing.
        let fit = CGFloat(step / angleStep)

        return (0..<count).map { index in
            let offsetFromCenter = Double(index) - Double(count - 1) / 2
            let degrees = offsetFromCenter * step
            let radians = degrees * .pi / 180
            let normalizedDistance = abs(degrees) / maxAngle
            let scale = (1.04 - CGFloat(normalizedDistance) * 0.10) * fit
            let x = sin(radians) * radiusX
            let aboveY = baseY - cos(radians) * radiusY
            let y = position == .aboveAvatar ? aboveY : -aboveY
            let rotationDirection: Double = position == .aboveAvatar ? 1 : -1
            let zIndex = 10 - normalizedDistance

            return HallOfFameCrownPlacement(
                index: index,
                x: x * remaining,
                y: y * remaining,
                rotation: .degrees(degrees * 0.58 * rotationDirection * Double(remaining)),
                scale: scale + (collapsedScale - scale) * collapseProgress,
                zIndex: zIndex * Double(remaining)
            )
        }
    }

    static func visualSize(for slot: FavoriteSlot, cardSize: CGSize) -> CGSize {
        let isSquare = slot.item?.ref.mediaType == "music"
            || slot.item?.posterOrientation == .square
        return isSquare ? CGSize(width: cardSize.width, height: cardSize.width) : cardSize
    }

    /// Where a card's frame goes, from the crown's center. A square album card takes the middle of a poster's place
    /// along its tilt: moved straight down instead, it would slide onto its neighbor where the crown's ends tilt.
    static func cardOffset(for size: CGSize, at placement: HallOfFameCrownPlacement) -> CGSize {
        let inset = (cardSize.height - size.height) / 2
        let tilt = placement.rotation.radians
        return CGSize(
            width: placement.x - inset * placement.scale * sin(tilt),
            height: placement.y - inset + inset * placement.scale * cos(tilt)
        )
    }

    /// Room kept above the avatar on every profile (an album card's height at a full crown's gap), so the avatar
    /// sits in the same place whatever the favorites.
    static func avatarTopClearance(collapseProgress: CGFloat) -> CGFloat {
        let center = placements(count: fullCrownCount, avatarDiameter: avatarDiameter, position: .belowAvatar)[fullCrownCount / 2]
        let gap = crownHeight / 2 + center.y - cardSize.height / 2 - avatarDiameter
        return (cardSize.width + gap) * (1 - clampedCollapseProgress(collapseProgress))
    }

    /// How far below the crown's top the lowest card reaches, counting its scale and tilt.
    /// Cards are placed without taking up layout space, so the header has to ask.
    static func lowestCardEdge(for slots: [FavoriteSlot]) -> CGFloat {
        let placements = placements(count: slots.count, avatarDiameter: avatarDiameter, position: .belowAvatar)

        return zip(slots, placements).map { slot, placement in
            let size = visualSize(for: slot, cardSize: cardSize)
            let top = crownHeight / 2 + cardOffset(for: size, at: placement).height - size.height / 2
            let tilt = abs(placement.rotation.radians)
            return top + placement.scale * (size.height * cos(tilt) + size.width / 2 * sin(tilt))
        }.max() ?? 0
    }

    /// How much further down the name sits than it does under a full crown (seven cards below),
    /// so it keeps the same distance from the lowest card on every profile. Smaller crowns sit
    /// closer to the avatar, so their names move up.
    static func nameOffset(for slots: [FavoriteSlot], collapseProgress: CGFloat) -> CGFloat {
        (lowestCardEdge(for: slots) - fullCrownCardEdge) * (1 - clampedCollapseProgress(collapseProgress))
    }

    private static let fullCrownCardEdge = lowestCardEdge(
        for: Array(repeating: FavoriteSlot(id: "movie", title: "", item: nil), count: fullCrownCount)
    )

    private static func clampedCollapseProgress(_ collapseProgress: CGFloat) -> CGFloat {
        min(1, max(0, collapseProgress))
    }
}
