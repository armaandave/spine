import Nuke
import SwiftUI
import XCTest
@testable import Spine

/// The tiles' numbers from the mock (R3HomeLeft), for the content width it is drawn at (358) and another phone's.
final class TileGeometryTests: XCTestCase {
    private let width: CGFloat = 358
    private let accuracy: CGFloat = 0.0001

    // MARK: Section

    func testContainerHeight() {
        // The closed row is 140 tall whatever the width; open it is 410.
        XCTAssertEqual(TileGeometry.containerHeight(isOpen: false), 140)
        XCTAssertEqual(TileGeometry.containerHeight(isOpen: true), 410)
        // The posters end above the headings, which end inside the row: heading at 94, small caps under its 30 pt line.
        let front = HomeDesign.Metric.fan(index: 0, side: -1, contentWidth: width)
        XCTAssertLessThan(front.y + front.height, TileGeometry.titleClosedTop)
        XCTAssertEqual(TileGeometry.titleClosedTop, 94)
        XCTAssertEqual(TileGeometry.subtitleClosedTop, 126)
        XCTAssertLessThan(TileGeometry.subtitleClosedTop + 14, TileGeometry.closedHeight + 1)
    }

    func testClosedFrames() {
        let left = TileGeometry.frame(tile: 0, open: nil)
        XCTAssertEqual(left, TileFrame(height: 140, slide: 0, opacity: 1, z: 1, isOpen: false, hitTestable: true))
        XCTAssertEqual(TileGeometry.frame(tile: 1, open: nil), left)
    }

    func testTheOpenTileIs410Tall() {
        for tile in 0 ... 1 {
            XCTAssertEqual(TileGeometry.frame(tile: tile, open: tile), TileFrame(
                height: 410, slide: 0, opacity: 1, z: 3, isOpen: true, hitTestable: true
            ))
        }
    }

    func testTheOtherTileStaysPutAndTakesNoTouches() {
        // Its posters are reeled into its wing prong by themselves (`OpenPose.poster`), so its frame does not move.
        for (tile, open) in [(0, 1), (1, 0)] {
            XCTAssertEqual(TileGeometry.frame(tile: tile, open: open), TileFrame(
                height: 140, slide: 0, opacity: 1, z: 1, isOpen: false, hitTestable: false
            ))
        }
    }

    func testTheStripPostersAndTheSeamOnA430Phone() {
        // 430 pt wide: 398 of content between 16 pt margins, so a section x is the screen's less 16.
        let contentWidth: CGFloat = 398
        let margin = HomeDesign.Metric.pageMargin
        let poster = HomeDesign.Metric.stripPosterWidth(contentWidth: contentWidth)
        // In progress runs left to right from the left margin, Trending ends at the right one.
        let expected: [[CGFloat]] = [
            [16, 16 + (poster + 10), 16 + 2 * (poster + 10)],
            [414 - 3 * poster - 20, 414 - 2 * poster - 10, 414 - poster],
        ]
        for tile in 0 ... 1 {
            for index in 0 ..< 3 {
                let natural = TileGeometry.naturalCenter(index: index, contentWidth: contentWidth)
                let pose = TileGeometry.fanPose(tile: tile, index: index, contentWidth: contentWidth)
                XCTAssertEqual(
                    natural.x + pose.offsetX - poster / 2 + margin, expected[tile][index], accuracy: accuracy,
                    "tile \(tile) role \(index)"
                )
                XCTAssertEqual(
                    natural.y + pose.offsetY - poster * 0.75, HomeDesign.Metric.stripTop, accuracy: accuracy
                )
                XCTAssertEqual(pose.scale, poster / 120, accuracy: accuracy)
                XCTAssertEqual(pose.radius, 4)
            }
        }
        // The seam is only there open: 9 pt in from the screen's right edge once In progress is open and 8 pt from
        // its left once Trending is.
        XCTAssertEqual(TileGeometry.seamLeft(open: 0, contentWidth: contentWidth) + margin, 430 - 9, accuracy: accuracy)
        XCTAssertEqual(TileGeometry.seamLeft(open: 1, contentWidth: contentWidth) + margin, 8, accuracy: accuracy)
        // The headings: In progress's starts at the left margin, Trending's box ends at the right one; open, both at the section's left, which is the page's 16 pt margin.
        XCTAssertEqual(TileGeometry.labelLeft(tile: 0, contentWidth: contentWidth), 0)
        XCTAssertEqual(
            TileGeometry.labelLeft(tile: 1, contentWidth: contentWidth) + TileGeometry.labelWidth,
            contentWidth, accuracy: accuracy
        )
    }

    func testTheEmptyPlacesAreTheOnesNoTitleFills() {
        XCTAssertEqual(TileGeometry.emptyRoles(count: 0), [1, 2])
        XCTAssertEqual(TileGeometry.emptyRoles(count: 1), [1, 2])
        XCTAssertEqual(TileGeometry.emptyRoles(count: 2), [2])
        XCTAssertEqual(TileGeometry.emptyRoles(count: 3), [])
        XCTAssertEqual(TileGeometry.emptyRoles(count: 10), [])
    }

    // MARK: Carousel layout

    func testCarouselPaddingCentersTheFirstPoster() {
        XCTAssertEqual(TileGeometry.carouselPadding(contentWidth: 358), 119)
        XCTAssertEqual(TileGeometry.carouselPadding(contentWidth: 370), 125)
        XCTAssertEqual(TileGeometry.step, 134)
        XCTAssertEqual(TileGeometry.spacing, 14)
        XCTAssertEqual(TileGeometry.top, 70)
    }

    func testNaturalCentersStepByOnePosterAndAGap() {
        for index in 0 ..< 10 {
            let center = TileGeometry.naturalCenter(index: index, contentWidth: width)
            XCTAssertEqual(center.x, 179 + CGFloat(index) * 134, accuracy: accuracy)
            XCTAssertEqual(center.y, 160, accuracy: accuracy)
        }
    }

    // MARK: Fan

    func testTheFanPosesAreTheClosedRowTurnedIntoTransforms() {
        // At 358 of content a poster is 49 wide and 73.5 tall; the natural center of the first poster is 179.
        let poster = HomeDesign.Metric.stripPosterWidth(contentWidth: width)
        XCTAssertEqual(poster, 49, accuracy: accuracy)
        let front = TileGeometry.fanPose(tile: 0, index: 0, contentWidth: width)
        XCTAssertEqual(front.scale, poster / 120, accuracy: accuracy)
        XCTAssertEqual(front.offsetX, poster / 2 - 179, accuracy: accuracy)
        XCTAssertEqual(front.offsetY, 2 + poster * 0.75 - 160, accuracy: accuracy)
        XCTAssertEqual([front.degrees, front.brightness, front.opacity, front.z], [0, 1, 1, 4])
        XCTAssertEqual(front.radius, 4)

        let second = TileGeometry.fanPose(tile: 0, index: 1, contentWidth: width)
        XCTAssertEqual(second.offsetX - front.offsetX, (poster + 10) - 134, accuracy: accuracy, "a poster and a gap to the right")
        XCTAssertEqual([second.brightness, second.opacity, second.z], [1, 1, 5], "the middle poster is on top")
        let third = TileGeometry.fanPose(tile: 0, index: 2, contentWidth: width)
        XCTAssertEqual([third.brightness, third.z], [1, 4])

        // Trending's first poster is leftmost of the group at the right margin.
        let right = TileGeometry.fanPose(tile: 1, index: 0, contentWidth: width)
        XCTAssertEqual(right.offsetX, width - 3 * poster - 20 + poster / 2 - 179, accuracy: accuracy)
        XCTAssertEqual(TileGeometry.fanPose(tile: 1, index: 1, contentWidth: width).offsetX - right.offsetX, (poster + 10) - 134, accuracy: accuracy)
    }

    func testPostersPastTheFanAreHiddenBehindIt() {
        let poster = HomeDesign.Metric.stripPosterWidth(contentWidth: width)
        let third = TileGeometry.fanPose(tile: 0, index: 2, contentWidth: width)
        for index in 3 ..< 10 {
            let pose = TileGeometry.fanPose(tile: 0, index: index, contentWidth: width)
            XCTAssertEqual(pose.opacity, 0, "poster \(index)")
            XCTAssertEqual(pose.brightness, 1, accuracy: accuracy)
            XCTAssertEqual(pose.degrees, 0)
            XCTAssertEqual(pose.z, 1)
            XCTAssertEqual(pose.scale, poster / 120, accuracy: accuracy)
            // They wait at the third place: their natural center plus the offset is the third poster's.
            let natural = TileGeometry.naturalCenter(index: index, contentWidth: width)
            let thirdNatural = TileGeometry.naturalCenter(index: 2, contentWidth: width)
            XCTAssertEqual(natural.x + pose.offsetX, thirdNatural.x + third.offsetX, accuracy: accuracy)
            XCTAssertEqual(pose.offsetY, third.offsetY, accuracy: accuracy)
        }
    }

    func testEveryFanPosterLandsOnTheFansCenterForEveryCount() {
        // Whatever the count, a poster's natural center plus its offset is where the fan wants it.
        for contentWidth: CGFloat in [343, 358, 370] {
            for tile in 0 ... 1 {
                for index in 0 ..< 10 {
                    let fan = HomeDesign.Metric.fan(
                        index: index, side: TileGeometry.side(tile: tile), contentWidth: contentWidth
                    )
                    let natural = TileGeometry.naturalCenter(index: index, contentWidth: contentWidth)
                    let pose = TileGeometry.fanPose(tile: tile, index: index, contentWidth: contentWidth)
                    XCTAssertEqual(natural.x + pose.offsetX, fan.x + fan.width / 2, accuracy: accuracy)
                    XCTAssertEqual(natural.y + pose.offsetY, fan.y + fan.height / 2, accuracy: accuracy)
                    XCTAssertEqual(pose.scale * TileGeometry.posterSize.width, fan.width, accuracy: accuracy)
                }
            }
        }
    }

    // MARK: Open

    func testTheOpenPoseAtTheFirstPoster() {
        // Scroll 0: poster 0 is in the middle.
        let focus = TileGeometry.focusIndex(scrollX: 0, count: 5)
        XCTAssertEqual(focus, 0)
        let first = TileGeometry.openPose(index: 0, focus: focus)
        XCTAssertEqual(first, PosterPose(
            offsetX: 0, offsetY: 0, scale: 1, degrees: 0, brightness: 1, opacity: 1, z: 20
        ))
        let second = TileGeometry.openPose(index: 1, focus: focus)
        XCTAssertEqual(second.scale, 0.84)
        XCTAssertEqual(second.brightness, 0.5)
        XCTAssertEqual(second.dim, 0.5)
        XCTAssertEqual(second.z, 19)
        XCTAssertEqual(second.offsetX, 0)
        XCTAssertEqual(TileGeometry.openPose(index: 4, focus: focus).z, 16)
    }

    func testTheOpenPoseAtScroll268() {
        // 268 is two steps: poster 2 is in the middle.
        let focus = TileGeometry.focusIndex(scrollX: 268, count: 5)
        XCTAssertEqual(focus, 2)
        XCTAssertEqual(TileGeometry.openPose(index: 2, focus: focus).scale, 1)
        XCTAssertEqual(TileGeometry.openPose(index: 2, focus: focus).z, 20)
        XCTAssertEqual(TileGeometry.openPose(index: 2, focus: focus).dim, 0)
        XCTAssertEqual(TileGeometry.openPose(index: 0, focus: focus).scale, 0.84)
        XCTAssertEqual(TileGeometry.openPose(index: 0, focus: focus).z, 18)
        XCTAssertEqual(TileGeometry.openPose(index: 1, focus: focus).z, 19)
        XCTAssertEqual(TileGeometry.openPose(index: 3, focus: focus).z, 19)
        XCTAssertEqual(TileGeometry.openPose(index: 4, focus: focus).z, 18)
    }

    func testPoseChoosesTheFanOrTheOpenCarousel() {
        XCTAssertEqual(
            TileGeometry.pose(tile: 0, index: 1, focus: 0, isOpen: false, contentWidth: width),
            TileGeometry.fanPose(tile: 0, index: 1, contentWidth: width)
        )
        XCTAssertEqual(
            TileGeometry.pose(tile: 0, index: 1, focus: 0, isOpen: true, contentWidth: width),
            TileGeometry.openPose(index: 1, focus: 0)
        )
    }

    func testAClosedTileIgnoresTheFocus() {
        // The fan is built from where the tile rests, not from where an open tile is looking.
        for focus in 0 ..< 10 {
            for index in 0 ..< 10 {
                XCTAssertEqual(
                    TileGeometry.pose(
                        tile: 1, index: index, focus: focus, isOpen: false, rest: 4, count: 10, contentWidth: width
                    ),
                    TileGeometry.fanPose(tile: 1, index: index, rest: 4, count: 10, contentWidth: width)
                )
            }
        }
    }

    // MARK: Rest

    func testTheRestTitleIsInTheMiddleSlotWithItsNeighborsBesideIt() {
        // In the middle of the list: the title before it on the left, the one after it on the right.
        var slots = TileGeometry.fanSlots(rest: 4, count: 10)
        XCTAssertEqual([slots.front, slots.second, slots.third], [3, 4, 5])
        slots = TileGeometry.fanSlots(rest: 1, count: 3)
        XCTAssertEqual([slots.front, slots.second, slots.third], [0, 1, 2])
        // At the start: titles 0, 1 and 2, the rest title in the first or the middle slot.
        slots = TileGeometry.fanSlots(rest: 0, count: 10)
        XCTAssertEqual([slots.front, slots.second, slots.third], [0, 1, 2])
        slots = TileGeometry.fanSlots(rest: 1, count: 10)
        XCTAssertEqual([slots.front, slots.second, slots.third], [0, 1, 2])
        // At the end: the last three, the rest title in the middle or the last slot.
        slots = TileGeometry.fanSlots(rest: 8, count: 10)
        XCTAssertEqual([slots.front, slots.second, slots.third], [7, 8, 9])
        slots = TileGeometry.fanSlots(rest: 9, count: 10)
        XCTAssertEqual([slots.front, slots.second, slots.third], [7, 8, 9])
        slots = TileGeometry.fanSlots(rest: 2, count: 3)
        XCTAssertEqual([slots.front, slots.second, slots.third], [0, 1, 2])
    }

    func testTheClosedSlotsMapToTitlesBothWays() {
        for count in [1, 2, 3, 4, 10] {
            for rest in 0 ..< count {
                var seen: [Int] = []
                for slot in 0 ..< min(count, 3) {
                    let title = TileGeometry.closedIndex(slot: slot, rest: rest, count: count)
                    XCTAssertEqual(TileGeometry.closedSlot(index: title, rest: rest, count: count), slot)
                    seen.append(title)
                }
                XCTAssertEqual(seen.count, min(count, 3))
                XCTAssertEqual(Set(seen).count, seen.count)
                // The rest title is in the row, and in the middle slot whenever the list has a title on each side of it.
                XCTAssertNotNil(TileGeometry.closedSlot(index: rest, rest: rest, count: count))
                if rest > 0, rest < count - 1 {
                    XCTAssertEqual(TileGeometry.closedSlot(index: rest, rest: rest, count: count), 1)
                }
                for index in 0 ..< count where !seen.contains(index) {
                    XCTAssertNil(TileGeometry.closedSlot(index: index, rest: rest, count: count))
                }
            }
        }
    }

    func testShortListsFillOnlyTheSlotsTheyHave() {
        var slots = TileGeometry.fanSlots(rest: 0, count: 1)
        XCTAssertEqual(slots.front, 0)
        XCTAssertNil(slots.second)
        XCTAssertNil(slots.third)
        slots = TileGeometry.fanSlots(rest: 0, count: 2)
        XCTAssertEqual([slots.front, slots.second], [0, 1])
        XCTAssertNil(slots.third)
        slots = TileGeometry.fanSlots(rest: 1, count: 2)
        XCTAssertEqual([slots.front, slots.second], [0, 1], "two titles fill the first two slots whichever is the rest")
        XCTAssertNil(slots.third)
        slots = TileGeometry.fanSlots(rest: 0, count: 0)
        XCTAssertEqual(slots.front, 0)
        XCTAssertNil(slots.second)
    }

    func testARestPastTheEndsIsKeptInsideTheList() {
        XCTAssertEqual(TileGeometry.fanSlots(rest: 99, count: 5).front, 2)
        XCTAssertEqual(TileGeometry.fanSlots(rest: -3, count: 5).front, 0)
    }

    func testEachPosterHasOneRoleAndTheRestAreHidden() {
        let roles = (0 ..< 10).map { TileGeometry.fanRole(index: $0, rest: 5, count: 10) }
        XCTAssertEqual(roles[4], .front)
        XCTAssertEqual(roles[5], .second, "the rest title is in the middle slot")
        XCTAssertEqual(roles[6], .third)
        XCTAssertEqual(roles.filter { $0 == .hidden }.count, 7)
        // The first title's fan is the original one.
        for index in 0 ..< 10 {
            XCTAssertEqual(
                TileGeometry.fanPose(tile: 0, index: index, rest: 0, count: 10, contentWidth: width),
                TileGeometry.fanPose(tile: 0, index: index, contentWidth: width)
            )
        }
    }

    func testTheFrontPosterLandsInTheFrontSlotWhateverTheRest() {
        // A closed carousel is scrolled to the rest title, so its natural place is that far to the left.
        for contentWidth: CGFloat in [343, 358, 370] {
            for tile in 0 ... 1 {
                for rest in 0 ..< 10 {
                    for index in 0 ..< 10 {
                        let role = TileGeometry.fanRole(index: index, rest: rest, count: 10)
                        let fan = HomeDesign.Metric.fan(
                            index: role.slot, side: TileGeometry.side(tile: tile), contentWidth: contentWidth
                        )
                        let natural = TileGeometry.naturalCenter(index: index, contentWidth: contentWidth)
                        let pose = TileGeometry.fanPose(
                            tile: tile, index: index, rest: rest, count: 10, contentWidth: contentWidth
                        )
                        let onScreenX = natural.x - TileGeometry.scrollX(forIndex: rest) + pose.offsetX
                        XCTAssertEqual(onScreenX, fan.x + fan.width / 2, accuracy: accuracy, "rest \(rest) poster \(index)")
                        XCTAssertEqual(natural.y + pose.offsetY, fan.y + fan.height / 2, accuracy: accuracy)
                    }
                }
            }
        }
    }

    func testTheMiddlePosterOfAGroupIsOnTopSoTheOuterOnesFoldInBehindIt() {
        for tile in 0 ... 1 {
            let z = (0 ... 2).map { TileGeometry.fanPose(tile: tile, index: $0, contentWidth: width).z }
            XCTAssertEqual(z[1], z.max())
            XCTAssertGreaterThan(z[1], z[0])
            XCTAssertGreaterThan(z[1], z[2])
        }
    }

    func testTheFoldFollowsTheScrollOneToOne() {
        XCTAssertEqual(TileGeometry.foldProgress(scroll: 0, tilesBottom: 320), 0)
        XCTAssertEqual(TileGeometry.foldProgress(scroll: 160, tilesBottom: 320), 0.5, accuracy: accuracy)
        XCTAssertEqual(TileGeometry.foldProgress(scroll: 80, tilesBottom: 320), 0.25, accuracy: accuracy)
        // Closed all the way once the tile has left the top of the screen, and no further.
        XCTAssertEqual(TileGeometry.foldProgress(scroll: 320, tilesBottom: 320), 1)
        XCTAssertEqual(TileGeometry.foldProgress(scroll: 500, tilesBottom: 320), 1)
        // Pulled past the top: not folded.
        XCTAssertEqual(TileGeometry.foldProgress(scroll: -40, tilesBottom: 320), 0)
    }

    func testTheFoldEndsWhereTheGlowsTilesEndBeforeTheyAreMeasured() {
        XCTAssertEqual(
            TileGeometry.foldProgress(scroll: GlowSpec.estimatedTilesBottom, tilesBottom: nil), 1
        )
        XCTAssertEqual(TileGeometry.foldProgress(scroll: 100, tilesBottom: 0), 0, "nothing to divide by")
    }

    func testTheOpenFoldGoesFromRestToFullyFoldedAsTheRowLeavesTheTop() {
        XCTAssertEqual(TileGeometry.openFoldProgress(scroll: 0, rowBottom: 300), 0, "at rest")
        XCTAssertEqual(TileGeometry.openFoldProgress(scroll: -30, rowBottom: 300), 0, "pulled past the top")
        XCTAssertEqual(TileGeometry.openFoldProgress(scroll: 150, rowBottom: 300), 0.5, accuracy: accuracy)
        XCTAssertEqual(TileGeometry.openFoldProgress(scroll: 300, rowBottom: 300), 1, "row bottom at the top")
        XCTAssertEqual(TileGeometry.openFoldProgress(scroll: 450, rowBottom: 300), 1, "fully off")
    }

    func testTheOpenFoldMovesEveryPosterTowardTheFocusedOneAndNeverTheFocusedOne() {
        let count = 5
        for focus in 0 ..< count {
            for index in 0 ..< count {
                let slots = CGFloat(index - focus)
                let offset = TileGeometry.openFoldOffset(slotsFromFocus: slots, progress: 1)
                let weight = TileGeometry.openFoldWeight(slotsFromFocus: slots)
                if index == focus {
                    XCTAssertEqual(offset, 0, "the focused poster stays")
                    XCTAssertEqual(weight, 0, "and is neither shrunk nor darkened")
                } else {
                    // Fully folded, it sits where the focused poster does.
                    XCTAssertEqual(CGFloat(index - focus) * TileGeometry.step + offset, 0, accuracy: accuracy)
                    XCTAssertEqual(weight, 1)
                    XCTAssertEqual(offset > 0, index < focus, "left ones slide right, right ones slide left")
                }
                XCTAssertEqual(
                    TileGeometry.openFoldOffset(slotsFromFocus: slots, progress: 0), 0, "nothing moves at rest"
                )
            }
        }
    }

    func testOnlyTheFocusedPosterAndItsTwoNeighborsStayAsTheOpenCarouselFolds() {
        for slots: CGFloat in [-1, 0, 1, -0.5, 0.5] {
            XCTAssertEqual(TileGeometry.openFoldOpacity(slotsFromFocus: slots, progress: 1), 1, "\(slots) stays")
        }
        for slots: CGFloat in [-3, -2, 2, 3] {
            XCTAssertEqual(TileGeometry.openFoldOpacity(slotsFromFocus: slots, progress: 1), 0, "\(slots) fades out")
            XCTAssertEqual(TileGeometry.openFoldOpacity(slotsFromFocus: slots, progress: 0), 1, "\(slots) at rest")
        }
        XCTAssertEqual(TileGeometry.openFoldOpacity(slotsFromFocus: 1.5, progress: 1), 0.5, accuracy: 0.0001)
        XCTAssertEqual(TileGeometry.openFoldOpacity(slotsFromFocus: 2, progress: 0.5), 0.5, accuracy: 0.0001)
    }

    func testOnlyTheSideWithNeighborsSlidesWhenTheFocusIsFirstOrLast() {
        let count = 4
        func moved(focus: Int) -> [Int] {
            (0 ..< count).filter {
                TileGeometry.openFoldOffset(slotsFromFocus: CGFloat($0 - focus), progress: 1) != 0
            }
        }
        XCTAssertEqual(moved(focus: 0), [1, 2, 3], "all to the right of the first")
        XCTAssertEqual(moved(focus: 3), [0, 1, 2], "all to the left of the last")
        XCTAssertEqual(moved(focus: 1), [0, 2, 3])
        // One neighbor: only that one.
        XCTAssertEqual((0 ..< 2).filter {
            TileGeometry.openFoldOffset(slotsFromFocus: CGFloat($0), progress: 1) != 0
        }, [1])
    }

    func testTheOpenFoldWeightGrowsToOneStepAndNoFurther() {
        XCTAssertEqual(TileGeometry.openFoldWeight(slotsFromFocus: 0.5), 0.5, accuracy: accuracy)
        XCTAssertEqual(TileGeometry.openFoldWeight(slotsFromFocus: -0.5), 0.5, accuracy: accuracy)
        XCTAssertEqual(TileGeometry.openFoldWeight(slotsFromFocus: -3), 1)
        XCTAssertEqual(TileGeometry.openFoldOffset(slotsFromFocus: 2, progress: 0.5), -TileGeometry.step, accuracy: accuracy)
    }

    // MARK: Focus

    func testFocusIndexRoundsToTheNearestPoster() {
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 0, count: 5), 0)
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 66.9, count: 5), 0)
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 67, count: 5), 1)
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 134, count: 5), 1)
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 200, count: 5), 1)
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 201, count: 5), 2)
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 268, count: 5), 2)
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 536, count: 5), 4)
    }

    func testFocusIndexIsKeptInsideTheList() {
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: -300, count: 5), 0, "pulled past the start")
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 5000, count: 5), 4, "pulled past the end")
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 5000, count: 2), 1)
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 5000, count: 1), 0)
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 5000, count: 10), 9)
        XCTAssertEqual(TileGeometry.focusIndex(scrollX: 100, count: 0), 0)
    }

    func testScrollXForIndexRoundTrips() {
        for count in [2, 5, 10] {
            for index in 0 ..< count {
                XCTAssertEqual(TileGeometry.focusIndex(scrollX: TileGeometry.scrollX(forIndex: index), count: count), index)
            }
        }
    }

    // MARK: Corner radius

    func testTheCornerRadiusReadsTheSameAtEverySize() {
        for scale: CGFloat in [0.467, 0.7, 0.84, 1] {
            for onScreen: CGFloat in [10, 12] {
                let radius = TileGeometry.cornerRadius(onScreen, forScale: scale)
                XCTAssertEqual(radius * scale, onScreen, accuracy: accuracy, "scale \(scale)")
            }
        }
        XCTAssertEqual(TileGeometry.cornerRadius(12, forScale: 1), 12)
        XCTAssertEqual(TileGeometry.cornerRadius(12, forScale: 0), 1200, "a zero scale cannot divide by zero")
        // Four in the strip and twelve once open.
        XCTAssertEqual(TileGeometry.fanPose(tile: 0, index: 0, contentWidth: width).radius, 4)
        XCTAssertEqual(TileGeometry.openPose(index: 0, focus: 0).radius, 12)
        XCTAssertEqual(TileGeometry.openPose(index: 1, focus: 0).radius, 12)
    }

    // MARK: Opacity

    func testAPosterFromBehindTheFanStaysClearUntilItHasBeenDrawnOnce() {
        let width = TileGeometry.referenceContentWidth
        for rest in [0, 4, 9] {
            for index in 0 ..< 10 {
                let role = TileGeometry.fanRole(index: index, rest: rest, count: 10)
                let open = TileGeometry.openPose(index: index, focus: rest)
                let fan = TileGeometry.fanPose(tile: 0, index: index, rest: rest, count: 10, contentWidth: width)
                let fresh = TileGeometry.cellOpacity(pose: open, role: role, isOpen: true, entered: false)
                XCTAssertEqual(fresh, role == .hidden ? 0 : 1, "index \(index), rest \(rest)")
                XCTAssertEqual(TileGeometry.cellOpacity(pose: open, role: role, isOpen: true, entered: true), 1)
                XCTAssertEqual(
                    TileGeometry.cellOpacity(pose: fan, role: role, isOpen: false, entered: false), fan.opacity
                )
            }
        }
    }

    // MARK: Mounting

    func testAClosedTileMountsOnlyTheFan() {
        for index in 0 ..< 3 {
            XCTAssertTrue(TileGeometry.isMounted(index: index, rest: 0, count: 10, allMounted: false))
        }
        for index in 3 ..< 10 {
            XCTAssertFalse(TileGeometry.isMounted(index: index, rest: 0, count: 10, allMounted: false))
        }
        // Resting on the fifth: the fourth, fifth and sixth.
        let mounted = (0 ..< 10).filter { TileGeometry.isMounted(index: $0, rest: 4, count: 10, allMounted: false) }
        XCTAssertEqual(mounted, [3, 4, 5])
        XCTAssertEqual(mounted.count, TileGeometry.fanMountedCount)
    }

    func testAnOpeningTileMountsEveryPoster() {
        for index in 0 ..< 10 {
            XCTAssertTrue(TileGeometry.isMounted(index: index, rest: 4, count: 10, allMounted: true))
        }
    }

    func testOpeningWarmsThePostersAroundTheFanThatItDoesNotShow() {
        XCTAssertTrue(TileGeometry.openPrefetchIndexes(rest: 0, count: 2).isEmpty)
        XCTAssertTrue(TileGeometry.openPrefetchIndexes(rest: 0, count: 3).isEmpty)
        XCTAssertEqual(TileGeometry.openPrefetchIndexes(rest: 0, count: 5), [3, 4])
        XCTAssertEqual(TileGeometry.openPrefetchIndexes(rest: 0, count: 10), [3, 4, 5])
        XCTAssertEqual(TileGeometry.openPrefetchIndexes(rest: 5, count: 10), [2, 3, 7])
        XCTAssertEqual(TileGeometry.openPrefetchIndexes(rest: 9, count: 10), [4, 5, 6])
    }

    // MARK: Label

    func testTheClosedLabelSitsUnderItsPosters() {
        XCTAssertEqual(TileGeometry.titleClosedTop, 94)
        XCTAssertEqual(TileGeometry.subtitleClosedTop, 126, accuracy: 0.0001)
        // The open tile has no title of its own: Close sits level with the compact word, above the section.
        XCTAssertEqual(OpenPose.chromeTopLocal, 93.2 - 148, accuracy: 0.1)
    }

    // MARK: Panel

    func testALongSeriesWindowSitsAsOnThePanel() throws {
        // Episode 40 of 62: a feed card puts the window at 23, the panel (15 behind) at 25.
        let card = try XCTUnwrap(ProgressMeterModel.make(unit: .episodes, from: 38, to: 40, total: 62))
        guard case let .window(cardFirst, _, _) = card.kind else { return XCTFail("a window") }
        XCTAssertEqual(cardFirst, 23)

        let panel = try XCTUnwrap(TileGeometry.panelMeter(card))
        guard case let .window(first, span, total) = panel.kind else { return XCTFail("still a window") }
        XCTAssertEqual(first, 25)
        XCTAssertEqual(span, 20)
        XCTAssertEqual(total, 62)
        XCTAssertEqual(panel.from, 38)
        XCTAssertEqual(panel.to, 40)
    }

    func testPanelMeterLeavesOtherMetersAlone() throws {
        let ticks = ProgressMeterModel.make(unit: .episodes, from: 4, to: 5, total: 10)
        XCTAssertEqual(TileGeometry.panelMeter(ticks), ticks)
        let bar = ProgressMeterModel.make(unit: .pages, from: 100, to: 212, total: 400)
        XCTAssertEqual(TileGeometry.panelMeter(bar), bar)
        XCTAssertNil(TileGeometry.panelMeter(nil))
    }

    func testTheWindowFadesInOverTheFirstQuarter() {
        XCTAssertEqual(TileGeometry.windowFade(index: 0, count: 20), 0.025 / 0.24, accuracy: 0.0001)
        XCTAssertEqual(TileGeometry.windowFade(index: 4, count: 20), 0.225 / 0.24, accuracy: 0.0001)
        XCTAssertEqual(TileGeometry.windowFade(index: 5, count: 20), 1)
        XCTAssertEqual(TileGeometry.windowFade(index: 19, count: 20), 1)
        XCTAssertEqual(TileGeometry.windowFade(index: 0, count: 0), 1)
        for index in 1 ..< 20 {
            XCTAssertGreaterThanOrEqual(
                TileGeometry.windowFade(index: index, count: 20),
                TileGeometry.windowFade(index: index - 1, count: 20)
            )
        }
    }

    func testPanelNumbersFromTheMock() {
        XCTAssertEqual(TileGeometry.panelTop, 268)
        XCTAssertEqual(TileGeometry.panelInset, 16)
        XCTAssertEqual(TileGeometry.buttonHeight, 44)
        XCTAssertEqual(TileGeometry.closeSize, 36)
        // The panel's last pixel stays inside the tile: top, a 23 pt title row, the 34 pt block, 12 and a button.
        XCTAssertLessThan(268 + 23 + TileGeometry.panelMeterBlock + 12 + TileGeometry.buttonHeight, 410)
    }

    // MARK: Motion and art

    @MainActor
    func testReduceMotionMakesEveryTileAnimationTheShortFade() {
        let reduced = HomeDesign.Motion.reduced
        XCTAssertEqual(TileMotion.frame(reduceMotion: true), reduced)
        XCTAssertEqual(TileMotion.slide(reduceMotion: true), reduced)
        XCTAssertEqual(TileMotion.fade(reduceMotion: true), reduced)
        XCTAssertEqual(TileMotion.art(reduceMotion: true), reduced)
        for role in [TileGeometry.FanRole.front, .second, .third, .hidden] {
            XCTAssertEqual(TileMotion.open(role: role, reduceMotion: true), reduced)
        }
        XCTAssertEqual(TileMotion.focus(reduceMotion: true), reduced)
        XCTAssertEqual(TileMotion.openFade(reduceMotion: true), reduced)
        XCTAssertEqual(TileMotion.dim(reduceMotion: true), reduced)
        XCTAssertEqual(TileMotion.panelRise(reduceMotion: true), reduced)
        XCTAssertEqual(TileMotion.closePop(reduceMotion: true), reduced)
        for role in [TileGeometry.FanRole.front, .second, .third, .hidden] {
            XCTAssertEqual(TileMotion.close(role: role, reduceMotion: true), reduced)
        }
        XCTAssertEqual(TileMotion.closeFade(reduceMotion: true), reduced)
        XCTAssertEqual(TileMotion.frame(closing: true, reduceMotion: true), reduced)
        XCTAssertEqual(TileMotion.slide(closing: true, reduceMotion: true), reduced)
        XCTAssertEqual(TileMotion.fade(closing: true, reduceMotion: true), reduced)
    }

    @MainActor
    func testOpeningRunsTheCloseTimingsAndTheCloseIsOnTheGentlerCurve() {
        // Opening is the close played backwards: the same lengths and curve both ways.
        for closing in [false, true] {
            XCTAssertEqual(
                TileMotion.frame(closing: closing, reduceMotion: false),
                HomeDesign.Motion.closing(duration: 0.548, reduceMotion: false)
            )
            XCTAssertEqual(
                TileMotion.slide(closing: closing, reduceMotion: false),
                HomeDesign.Motion.closing(duration: 0.446, reduceMotion: false)
            )
            XCTAssertEqual(
                TileMotion.fade(closing: closing, reduceMotion: false),
                TileMotion.fade(closing: true, reduceMotion: false)
            )
        }

        let curve = HomeDesign.Motion.closeCurve
        let closeFrame = Animation.timingCurve(curve.c1x, curve.c1y, curve.c2x, curve.c2y, duration: 0.548)
        XCTAssertEqual(TileMotion.frame(closing: true, reduceMotion: false), closeFrame)
        // The poster the tile closes on lands with the tile, and its neighbors travel with it, with no delay.
        XCTAssertEqual(TileMotion.close(role: .front, reduceMotion: false), closeFrame)
        XCTAssertEqual(TileMotion.close(role: .second, reduceMotion: false), closeFrame.delay(0))
        XCTAssertEqual(TileMotion.close(role: .third, reduceMotion: false), closeFrame.delay(0))
        XCTAssertEqual(
            TileMotion.close(role: .hidden, reduceMotion: false),
            .timingCurve(curve.c1x, curve.c1y, curve.c2x, curve.c2y, duration: 0.383)
        )
        XCTAssertEqual(TileMotion.closeFade(reduceMotion: false), .easeOut(duration: 0.04))
        // The mounted posters are kept until the longest close is over.
        XCTAssertGreaterThan(TileMotion.unmountDelay, .seconds(0.548))
    }

    @MainActor
    func testTheTileAnimationsKeepTheMocksDurations() {
        XCTAssertEqual(TileMotion.frame(reduceMotion: false), .timingCurve(0.25, 1, 0.35, 1, duration: 0.62))
        XCTAssertEqual(TileMotion.slide(reduceMotion: false), .timingCurve(0.25, 1, 0.35, 1, duration: 0.5))
        XCTAssertEqual(TileMotion.focus(reduceMotion: false), .timingCurve(0.25, 1, 0.35, 1, duration: 0.45))
    }

    @MainActor
    func testOpeningIsTheClosePlayedBackwardsOnTheSameCurve() {
        let curve = HomeDesign.Motion.closeCurve
        func timing(_ duration: Double) -> Animation {
            .timingCurve(curve.c1x, curve.c1y, curve.c2x, curve.c2y, duration: duration)
        }
        // The front poster and its neighbors travel together over the close's whole length.
        XCTAssertEqual(TileMotion.open(role: .front, reduceMotion: false), timing(0.548).delay(0))
        XCTAssertEqual(TileMotion.open(role: .second, reduceMotion: false), timing(0.548))
        XCTAssertEqual(TileMotion.open(role: .third, reduceMotion: false), timing(0.548))
        // The rest start late, so they end with them, and appear only once they have landed.
        XCTAssertEqual(
            TileMotion.open(role: .hidden, reduceMotion: false),
            timing(0.383).delay(HomeDesign.Motion.openRestDelay)
        )
        XCTAssertEqual(HomeDesign.Motion.openRestDelay, 0.165, accuracy: 0.0001)
        XCTAssertEqual(
            TileMotion.openFade(reduceMotion: false),
            Animation.easeIn(duration: 0.191).delay(HomeDesign.Motion.openFadeDelay)
        )
        XCTAssertEqual(HomeDesign.Motion.openFadeDelay, 0.548, accuracy: 0.0001)
    }

    @MainActor
    func testPostersAreDecodedAtTheCarouselSizeAndAlbumsAreSquare() {
        func media(_ type: String, _ orientation: PosterOrientation) -> MediaSummary {
            MediaSummary(
                ref: MediaRef(itemId: nil, source: "tmdb", mediaType: type, mediaId: "art-\(type)", seasonNumber: nil, episodeNumber: nil),
                title: "Art", posterUrl: "https://example.com/art.jpg", posterOrientation: orientation
            )
        }
        XCTAssertEqual(TilePosterArt.size(for: media("movie", .portrait)), CGSize(width: 120, height: 180))
        XCTAssertEqual(TilePosterArt.size(for: media("music", .square)), CGSize(width: 120, height: 120))
        let request = TilePosterArt.request(for: media("movie", .portrait))
        XCTAssertEqual(request?.url?.absoluteString, "https://example.com/art.jpg")
        XCTAssertNotNil(request?.thumbnail, "decoded at its display size, never at full size")
        XCTAssertNil(TilePosterArt.request(for: MediaSummary(
            ref: MediaRef(itemId: nil, source: "tmdb", mediaType: "movie", mediaId: "none", seasonNumber: nil, episodeNumber: nil),
            title: "None"
        )))
    }
}
