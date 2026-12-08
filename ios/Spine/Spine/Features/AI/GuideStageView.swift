import SwiftUI
import UIKit

/// The AI tab's one screen, Ask Spine's stage as a whole tab: the mark floating under the status bar, one compact thing hanging
/// from it on hairline strands, his words under it, and glass controls under those. Everything it shows comes from
/// `GuideStageModel`; this only lays it out.
struct GuideStageView: View {
    @Bindable var model: GuideStageModel
    let mediaTypes: [String]
    /// The AI tab is the tab on screen.
    let isOnScreen: Bool

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.titlePageBuilder) private var titlePage
    @FocusState private var fieldFocused: Bool
    @Namespace private var zoom
    /// What the strands hold now, as the held things say.
    @State private var grips: [GuideGrip] = []
    /// A finger is moving the page, and how far the page has gone with it.
    @State private var drag: CGFloat = 0
    @State private var isDragging = false
    /// Which way the page is going while it is pulled and until it has landed: 1 for down (an earlier exchange), -1 for up.
    @State private var direction: CGFloat = 0
    /// The suggestions' carousel is open.
    @State private var isCarouselUp = false
    /// The title his line named, opened from its gold word.
    @State private var openedTitle: MediaRef?

    /// The bottom inset past which the keyboard is up: the tab bar's is about 83, a keyboard's at least 250.
    private static let keyboardInset: CGFloat = 160

    private var isActive: Bool {
        isOnScreen && scenePhase == .active
    }

    var body: some View {
        // The island's height is read out here: inside the part that reaches up under it, no top inset is left to read.
        GeometryReader { outside in
            stage(safeTop: outside.safeAreaInsets.top, isCompact: outside.safeAreaInsets.bottom > Self.keyboardInset)
        }
    }

    private func stage(safeTop: CGFloat, isCompact: Bool) -> some View {
        scene(safeTop: safeTop, isCompact: isCompact)
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBlock(isCompact: isCompact) }
            .background { background }
            // The stage's space starts at the top of the screen: it is set before the top safe area is given up, or everything
            // measured in it is that far too high.
            .coordinateSpace(name: GuideStageSpace.name)
            .ignoresSafeArea(.container, edges: .top)
            .environment(\.guideZoom, zoom)
            .dynamicTypeSize(...HomeDesign.Text.maxCategory)
            .task {
                await model.start()
            }
            .onChange(of: isActive, initial: true) { _, active in
                if active {
                    Task { await model.returned() }
                } else {
                    model.leave()
                    fieldFocused = false
                }
            }
            .onChange(of: fieldFocused) { _, focused in
                model.isKeyboardUp = focused
                // Tapping the field is a way back down to the newest page.
                if focused, !model.isNewest { model.goToNewest() }
            }
            // The keyboard is for saying, the stage for seeing: it goes down once something is sent, so what he answers has the
            // whole room.
            .onChange(of: model.sends) { fieldFocused = false }
            .accessibilityAction(named: "Earlier exchange") { model.goBack() }
            .accessibilityAction(named: "Later exchange") { model.goForward() }
            .pushDestination(item: $openedTitle) { ref in
                if let titlePage {
                    titlePage.build(ref, nil)
                        .navigationTransition(.zoom(sourceID: GuideDestination.title(ref).id, in: zoom))
                }
            }
    }

    // MARK: The scene

    private func scene(safeTop: CGFloat, isCompact: Bool) -> some View {
        GeometryReader { proxy in
            GuideSmall(value: isCompact ? 1 : 0) { small in
                let geometry = GuideStageGeometry(size: proxy.size, safeTop: safeTop, small: small)
                let bigRoom = GuideStageGeometry(size: proxy.size, safeTop: safeTop, small: 0).heldRoom
                ZStack(alignment: .topLeading) {
                    pages(geometry: geometry, bigRoom: bigRoom)
                    GuideFigure(
                        pose: GuideFigurePose(mark: geometry.mark, grips: isDragging ? [] : grips, mood: model.mood)
                    )
                    .modifier(GuideArrival(hasArrived: model.hasArrived, height: geometry.mark.maxY + 40))
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: isCompact)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .onPreferenceChange(GuideGripsKey.self) { grips = $0 }
            .onPreferenceChange(GuideFrontKey.self) { front in
                isCarouselUp = front != nil
                model.carousel(front: front?.mediaID, isMoving: front?.isMoving ?? false)
            }
        }
    }

    /// The page on screen: what he holds and his words, which a drag moves and a change of exchange slides away.
    private func pages(geometry: GuideStageGeometry, bigRoom: CGSize) -> some View {
        ZStack(alignment: .top) {
            if let page = model.current {
                pageContent(page, geometry: geometry, bigRoom: bigRoom)
                    .id(page.key)
                    .transition(reduceMotion ? .opacity : .guidePage(direction: direction))
            }
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        .offset(y: drag)
        .opacity(1 - Double(min(abs(drag), 80)) / 160)
        .animation(pageAnimation, value: model.currentKey)
        .contentShape(Rectangle())
        // A tap on him pokes him; on the empty stage it only puts the keyboard down.
        .onTapGesture { point in
            if geometry.mark.insetBy(dx: -12, dy: -12).contains(point) { model.poke() } else { fieldFocused = false }
        }
        .simultaneousGesture(paging)
    }

    private var pageAnimation: Animation {
        if reduceMotion { return .easeOut(duration: 0.15) }
        return direction == 0 ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0)
    }

    private func pageContent(_ page: GuidePage, geometry: GuideStageGeometry, bigRoom: CGSize) -> some View {
        let held = page.held
        let words = GuideWords(
            page: page, canSpeak: model.hasArrived && isActive, titles: model.heldTitles, aside: model.carouselLine,
            isFading: model.isLineFading,
            onTalking: { key, talking in if key == model.currentKey { model.isTalking = talking } },
            onOpen: { key, open in if key == model.currentKey { model.isSpeaking = open } },
            onSpoke: { model.spoke($0) },
            onOpenTitle: {
                fieldFocused = false
                openedTitle = $0
            }
        )
        .padding(.horizontal, 28)
        return ZStack(alignment: .top) {
            if let held {
                // What he holds is centred on the middle of the free stage, and his words hang right under it.
                GuideOfferView(
                    offer: held,
                    context: GuideOfferContext(
                        turnID: page.key, state: page.waits ? .waiting : page.state,
                        isCurrent: page.key == model.pages.last?.key, area: geometry.heldRoom, bigArea: bigRoom,
                        small: geometry.small, onPick: { model.pick($0) },
                        // Left up, the keyboard would come back with the stage and lie over it.
                        onOpen: { fieldFocused = false },
                        loadTitles: { try await model.titles(turn: page.turnID ?? 0, page: $0) }
                    )
                )
                .overlay(alignment: .bottom) {
                    words.alignmentGuide(.bottom) { $0[.top] - (20 - 8 * geometry.small) }
                }
                .frame(width: geometry.size.width, height: geometry.heldRoom.height)
                .padding(.top, geometry.freeMiddle - geometry.heldRoom.height / 2)
                .transition(reduceMotion ? .opacity : .lowered)
            } else {
                words.padding(.top, geometry.heldTop + geometry.heldRoom.height * 0.12)
            }
        }
        .frame(width: geometry.size.width, alignment: .top)
        .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.1), value: held != nil)
    }

    // MARK: Background

    /// The first title he holds, as its page has it: black, the title's own art baked soft, and a wash. It crossfades from one
    /// exchange to the next; with nothing held the page is plain black.
    private var background: some View {
        let media = model.backgroundMedia
        return ZStack {
            HomeDesign.Palette.pageBackground
            if let media {
                PostPageBackground(url: media.displayPosterURL.flatMap(URL.init(string:)), accentHex: media.posterAccentColor)
                    .id(media.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: reduceMotion ? 0.15 : 0.3), value: media?.id)
        .ignoresSafeArea()
        // Only light and colour: nothing for VoiceOver to stop on.
        .accessibilityHidden(true)
    }

    // MARK: Going through the exchanges

    /// Pulling down goes back to the exchange before, pulling up forward to the one after: the page follows the finger, and
    /// letting go far enough, or throwing, turns one page. Nothing else moves, and nothing opens.
    private var paging: some Gesture {
        DragGesture(minimumDistance: GuidePull.slop, coordinateSpace: .global)
            .onChanged { value in
                // An open carousel is the finger's own: it swipes sideways and a vertical drag leaves it be.
                guard !isCarouselUp, GuidePull.isVertical(value.translation) else { return }
                let finger = value.translation.height
                let hasPage = finger > 0 ? model.canGoBack : model.canGoForward
                if !isDragging { isDragging = true }
                direction = hasPage ? (finger > 0 ? 1 : -1) : 0
                drag = GuidePull.offset(forFinger: finger, hasPage: hasPage)
            }
            .onEnded { value in
                guard isDragging else { return }
                let finger = value.translation.height
                let hasPage = finger > 0 ? model.canGoBack : model.canGoForward
                let turns = GuidePull.turns(finger: finger, predicted: value.predictedEndTranslation.height, hasPage: hasPage)
                withAnimation(pageAnimation) {
                    isDragging = false
                    drag = 0
                    if turns {
                        if finger > 0 { model.goBack() } else { model.goForward() }
                    }
                }
                if turns { fieldFocused = false }
                // The way the page went is kept while it lands, so the page that leaves and the one that comes in go the same way.
                Task {
                    try? await Task.sleep(for: .seconds(0.5))
                    if !isDragging { direction = 0 }
                }
            }
    }

    // MARK: Under the stage

    private func bottomBlock(isCompact: Bool) -> some View {
        VStack(spacing: 10) {
            if !isCompact {
                GuideReplies(replies: model.replies) { model.tap($0) }
                    .transition(.opacity)
            }
            GuideField(model: model, mediaTypes: mediaTypes, focused: $fieldFocused)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .animation(.easeOut(duration: 0.2), value: isCompact)
    }
}

/// The first time the tab is up in a session he is lowered in from above the top edge while his light comes up; afterwards he is
/// simply there.
private struct GuideArrival: ViewModifier {
    let hasArrived: Bool
    /// How far above its place he starts: out past the top edge.
    let height: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDown = false

    func body(content: Content) -> some View {
        content
            .offset(y: isDown || reduceMotion ? 0 : -height)
            .opacity(isDown || reduceMotion ? 1 : 0)
            .animation(reduceMotion ? nil : .spring(duration: 0.6, bounce: 0.1), value: isDown)
            .onChange(of: hasArrived, initial: true) { _, arrived in
                if arrived { isDown = true }
            }
    }
}

/// What a page does as it comes or goes: it moves and fades.
private struct GuideSlide: ViewModifier {
    var offset: CGFloat
    var opacity: Double

    func body(content: Content) -> some View {
        content.offset(y: offset).opacity(opacity)
    }
}

extension AnyTransition {
    /// `direction` is the way the page goes, 1 for down: what leaves goes that way and what comes in starts from the other
    /// side. With none the page rises a little as it fades in: what is said now comes up from where it was said.
    static func guidePage(direction: CGFloat) -> AnyTransition {
        guard direction != 0 else {
            return .asymmetric(
                insertion: .modifier(active: GuideSlide(offset: 8, opacity: 0), identity: GuideSlide(offset: 0, opacity: 1)),
                removal: .opacity
            )
        }
        let rest = GuideSlide(offset: 0, opacity: 1)
        return .asymmetric(
            insertion: .modifier(active: GuideSlide(offset: -direction * 40, opacity: 0), identity: rest),
            removal: .modifier(active: GuideSlide(offset: direction * 40, opacity: 0), identity: rest)
        )
    }

    /// What he holds, lowered into its place on its strands as it arrives.
    static var lowered: AnyTransition {
        .modifier(active: GuideSlide(offset: -18, opacity: 0), identity: GuideSlide(offset: 0, opacity: 1))
    }
}
