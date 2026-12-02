import Foundation
import Observation
import SwiftUI

/// The two tiles, left to right.
enum HomeTileID: String, CaseIterable, Hashable {
    case inProgress
    case trending

    /// 0 for the left tile, 1 for the right.
    var index: Int {
        switch self {
        case .inProgress: 0
        case .trending: 1
        }
    }

    var title: String {
        switch self {
        case .inProgress: "In progress"
        case .trending: "Trending"
        }
    }

    var identifier: String {
        switch self {
        case .inProgress: "home.tile.in-progress"
        case .trending: "home.tile.trending"
        }
    }
}

/// Which tile is open and which poster it is on. The scroll offset is never kept here: the carousel reduces it to a
/// whole poster number before it reaches this state, so a swipe changes state only when the number does.
///
/// Focus is an item id, not a position, so it survives the rail reloading under an open tile: the tile follows the
/// title, and when the title is gone the focus moves to its nearest surviving neighbor.
///
/// A tile can keep a rest place: the title the closed row builds around (it is in the middle slot) and that a tap on the
/// middle poster opens on. It too is an id, so a reload keeps it on the same title. Closing a tile rests it on the title that
/// was centered, so it stays there after the tile closes.
@MainActor
@Observable
final class HomeTilesState {
    /// The open tile; nil when both are closed.
    private(set) var open: HomeTileID?
    /// The tile whose every poster is mounted: from the start of an open until the flight home has finished. A
    /// closed tile mounts only the fan's three.
    private(set) var mounted: HomeTileID?
    /// The focused poster's item id while a tile is open (kept until the tile has finished closing).
    private(set) var focusID: String?
    /// The item ids each tile shows, in order, as the section last reported them.
    private(set) var ids: [HomeTileID: [String]] = [:]

    /// The open tile's carousel offset in poster units (0 on the first poster, 1.5 halfway to the third). Written by
    /// the carousel on every scroll frame and read only by the In progress panel, so nothing else is invalidated by
    /// a scroll. Nil until the carousel reports after an open: a panel that appears first falls back to `focusIndex`.
    var scrollPosition: Double?
    /// The open carousel is being dragged or is still gliding. Written by the carousel when its scroll phase changes
    /// (not on every frame), and read by the In progress panel: still, its buttons act on the nearest title even when
    /// the carousel has come to rest a little off a poster.
    var isCarouselMoving = false

    /// The tile a finger is swiping sideways from the closed row, from when the swipe is recognized until the finger
    /// lifts: its closed half keeps the finger meanwhile, though the tile has opened under it. Changes only then.
    private(set) var swipingTile: HomeTileID?
    /// The tile whose row a swipe is moving, from when the swipe is recognized until the row has settled on a title: its
    /// carousel doesn't snap to a poster meanwhile. Changes only then.
    private(set) var swipeDrivenTile: HomeTileID?
    /// The tile a swipe opened, until it closes: as its posters fly out of the closed row, they move with the finger.
    /// Changes only then.
    private(set) var swipeOpenedTile: HomeTileID?
    /// The swipe as the swiped tile's carousel follows it. Written on every frame of the swipe and read only by that
    /// carousel (`TileSwipeFollower`), so nothing else is redrawn by it.
    private(set) var swipe: TileSwipe?

    /// The title each tile rests on, with its place in the list as last known. A tile that has never closed on a
    /// title has none and rests on its first.
    private var rests: [HomeTileID: Rest] = [:]

    private struct Rest {
        var id: String
        var index: Int
    }

    /// The focused poster's place in the open tile's list.
    var focusIndex: Int? {
        guard let open, let focusID else { return nil }
        return ids[open]?.firstIndex(of: focusID)
    }

    /// The place in `tile`'s list of the title it rests on: the front of its fan, and where it opens.
    func restIndex(_ tile: HomeTileID) -> Int {
        let list = ids[tile] ?? []
        guard !list.isEmpty, let rest = rests[tile] else { return 0 }
        return list.firstIndex(of: rest.id) ?? min(max(rest.index, 0), list.count - 1)
    }

    /// Whether `tile` would rest at the same place in `newIDs` as it does now (`keepRest`), so its carousel would not
    /// move under the fan.
    func keepsRestPlace(_ tile: HomeTileID, in newIDs: [String]) -> Bool {
        guard let rest = rests[tile], !newIDs.isEmpty else { return true }
        let next = newIDs.firstIndex(of: rest.id) ?? min(max(rest.index, 0), newIDs.count - 1)
        return next == restIndex(tile)
    }

    /// The id of the title `tile` rests on.
    func restID(_ tile: HomeTileID) -> String? {
        guard let list = ids[tile], !list.isEmpty else { return nil }
        return list[restIndex(tile)]
    }

    func isOpen(_ tile: HomeTileID) -> Bool {
        open == tile
    }

    /// Whether every poster of `tile` is mounted.
    func isFullyMounted(_ tile: HomeTileID) -> Bool {
        mounted == tile
    }

    // MARK: Lists

    /// The ids `tile` now shows. A reload keeps the focus on its title; a focused title that has gone moves the
    /// focus to the nearest one left, and a list that has emptied closes the tile.
    func sync(_ newIDs: [String], for tile: HomeTileID) {
        let oldIDs = ids[tile] ?? []
        guard newIDs != oldIDs else { return }
        ids[tile] = newIDs
        keepRest(of: tile, in: newIDs)

        guard open == tile else { return }
        guard !newIDs.isEmpty else {
            close()
            focusID = nil
            mounted = nil
            return
        }
        guard let focusID, !newIDs.contains(focusID) else { return }
        self.focusID = Self.nearest(to: focusID, in: oldIDs, surviving: newIDs)
    }

    /// A reload: the rest place stays on its title, or at the same place in the list when the title has gone.
    private func keepRest(of tile: HomeTileID, in newIDs: [String]) {
        guard rests[tile] != nil else { return }
        guard !newIDs.isEmpty else {
            rests[tile] = nil
            return
        }
        let index = restIndex(tile)
        rests[tile] = Rest(id: newIDs[index], index: index)
    }

    /// The title closest to `gone` in the old list that is still in the new one: looking outward from where it was,
    /// the one after it before the one before it. Failing that, the new list's end nearest its old place.
    nonisolated static func nearest(to gone: String, in oldIDs: [String], surviving newIDs: [String]) -> String? {
        guard !newIDs.isEmpty else { return nil }
        let survivors = Set(newIDs)
        if let oldIndex = oldIDs.firstIndex(of: gone) {
            for distance in 1 ..< max(oldIDs.count, 2) {
                for candidate in [oldIndex + distance, oldIndex - distance] where oldIDs.indices.contains(candidate) {
                    if survivors.contains(oldIDs[candidate]) { return oldIDs[candidate] }
                }
            }
            return newIDs[min(oldIndex, newIDs.count - 1)]
        }
        return newIDs.first
    }

    // MARK: Opening and closing

    /// Mounts all of `tile`'s posters, in the fan, ahead of `openTile(_:)`. A newly mounted poster has no earlier pose to
    /// fly from, so the section mounts first and opens a frame or two later.
    func mount(_ tile: HomeTileID) {
        guard open == nil else { return }
        mounted = tile
    }

    /// Opens `tile` on the title it rests on (its first until it has been closed). Nothing happens for a tile with no
    /// titles or while a tile is open.
    func openTile(_ tile: HomeTileID, focusing index: Int? = nil) {
        guard open == nil, let rest = restID(tile) else { return }
        mounted = tile
        open = tile
        // On the title that was tapped (its place in the list), else the one the tile rests on.
        if let index, let list = ids[tile], list.indices.contains(index) {
            focusID = list[index]
        } else {
            focusID = rest
        }
        scrollPosition = nil
    }

    /// What a tap on a closed tile does. The change runs inside `animation` so that every view the change moves
    /// (the rest of the page sliding down as the tile grows, not only the tile) moves under the same curve. A tile of
    /// more than three posters mounts them first and opens a frame or two later, so the new ones have a place in the
    /// fan to fly from.
    func requestOpen(
        _ tile: HomeTileID, posterCount: Int, animation: Animation, defersMount: Bool = true, focusing index: Int? = nil
    ) {
        guard open == nil else { return }
        guard defersMount, posterCount > TileGeometry.fanMountedCount else {
            withAnimation(animation) { openTile(tile, focusing: index) }
            return
        }
        mount(tile)
        Task { [weak self] in
            try? await Task.sleep(for: TileMotion.mountLead)
            self?.openAfterMount(tile, animation: animation, focusing: index)
        }
    }

    /// The tile may have lost its mount in the lead (the flight home of an earlier close can end just then), and
    /// `openTile` mounts it again, so only an open tile stops this.
    private func openAfterMount(_ tile: HomeTileID, animation: Animation, focusing index: Int?) {
        guard open == nil else { return }
        withAnimation(animation) { openTile(tile, focusing: index) }
    }

    /// Closes the open tile inside `animation`, for the same reason `requestOpen` opens inside one. Whoever closes a
    /// tile from outside (a tab change, a refresh) should use this, not `close()`.
    func requestClose(animation: Animation) {
        guard open != nil else { return }
        withAnimation(animation) { close() }
    }

    /// Starts closing. The tile rests on the title that was centered in its carousel, as it was left: its closed group shows
    /// that title beside the middle (`TileGeometry.fanSlots`) and the posters fly home to those places. The focus and the
    /// mounted posters stay until `finishClosing()`, so the posters can fly home. A swipe still moving the row ends with it.
    func close() {
        if let open, let focusID, let index = focusIndex { rests[open] = Rest(id: focusID, index: index) }
        open = nil
        swipingTile = nil
        swipeDrivenTile = nil
        swipeOpenedTile = nil
        swipe = nil
    }

    // MARK: Swiping from the closed row

    /// A sideways swipe on `tile`'s half of the closed row has been recognized: its row starts where the tile rests. The
    /// caller opens the tile as a tap does, on that title, and the carousel follows the finger from there. Returns false,
    /// and starts nothing, while a tile is open or for a tile with no titles.
    @discardableResult
    func beginSwipe(_ tile: HomeTileID) -> Bool {
        guard open == nil, restID(tile) != nil else { return false }
        let rest = restIndex(tile)
        swipingTile = tile
        swipeDrivenTile = tile
        swipeOpenedTile = tile
        swipe = TileSwipe(tile: tile, rest: rest, position: Double(rest))
        return true
    }

    /// Where the finger has taken the row, in titles (`TileGeometry.swipePosition`).
    func moveSwipe(to position: Double) {
        guard swipe != nil, swipe?.glide == nil else { return }
        swipe?.position = position
    }

    /// The finger has lifted with the row moving at `speed` (titles a second): it glides onto the title a scroll view's
    /// deceleration would bring it to.
    func endSwipe(speed: Double) {
        swipingTile = nil
        guard var swipe, swipe.glide == nil else { return }
        let landing = TileGeometry.swipeLanding(
            position: swipe.position, speed: speed, count: ids[swipe.tile]?.count ?? 0
        )
        swipe.glide = TileGeometry.SwipeGlide(from: swipe.position, speed: speed, landing: landing)
        self.swipe = swipe
    }

    /// The row has settled on its title, or the person has taken hold of it: the carousel is theirs again.
    func finishSwipe() {
        swipingTile = nil
        swipeDrivenTile = nil
        swipe = nil
    }

    /// Drops a swipe whose tile didn't open.
    func cancelSwipe() {
        finishSwipe()
        swipeOpenedTile = nil
    }

    /// The flight home is over: the tile goes back to mounting only its fan, and the focus resets. Does nothing if a
    /// tile has opened since.
    func finishClosing() {
        guard open == nil else { return }
        mounted = nil
        focusID = nil
    }

    /// Moves the focus to the title `id` in the open tile. Returns whether the focus changed.
    @discardableResult
    func focus(_ id: String) -> Bool {
        guard let open, ids[open]?.contains(id) == true, focusID != id else { return false }
        focusID = id
        return true
    }

    // MARK: Glow

    /// The open tile's focused poster, or nil while both tiles are closed.
    func focusedMedia(model: HomeTilesModel) -> MediaSummary? {
        guard let open, let focusID else { return nil }
        return model.media(for: open, id: focusID)
    }

    /// The poster in front of `tile`'s fan: the title it rests on.
    func frontMedia(_ tile: HomeTileID, model: HomeTilesModel) -> MediaSummary? {
        guard let id = restID(tile) else { return nil }
        return model.media(for: tile, id: id)
    }

    /// Points Home's glow at the focused poster while a tile is open, and back at the In progress tile's front poster
    /// when both are closed. While a tile closes it stays on its poster until the posters have flown home (`mounted`):
    /// the picture fades back in over it, so the colors never cut out.
    func syncGlow(_ glow: HomeGlowModel, model: HomeTilesModel) {
        let isOpen = open != nil
        if glow.isOpen != isOpen { glow.isOpen = isOpen }
        let media = focusedMedia(model: model)
        let closing = open == nil && mounted != nil
        if glow.focused != media, !(closing && media == nil) { glow.focused = media }
        let left = frontMedia(.inProgress, model: model)
        if glow.restLeft != left { glow.restLeft = left }
    }
}
