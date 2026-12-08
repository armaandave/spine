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
    /// The drag will turn the page when it is let go: only then are the strands let go of.
    @State private var willTurn = false
    /// Whether a finger is on the stage's drag now; it goes out by itself when the system takes the touch away.
    @GestureState private var isTouching = false
    @State private var gate = GuideTouchGate()
    /// The tab bar's bottom inset with no keyboard, to tell how much of the stage the keyboard has taken.
    @State private var restInset: CGFloat = 0
    /// Which way the page is going while it is pulled and until it has landed: 1 for down (an earlier exchange), -1 for up.
    @State private var direction: CGFloat = 0
    /// The suggestions' carousel is open.
    @State private var isCarouselUp = false
    /// The title his line named, opened from its gold word.
    @State private var openedTitle: MediaRef?
    /// The page whose cut line has been opened to show all of it.
    @State private var openedLine: Int?
    @ScaledMetric(relativeTo: .title3) private var unit: CGFloat = 1

    /// The bottom inset past which the keyboard is up: the tab bar's is about 83, a keyboard's at least 250.
    private static let keyboardInset: CGFloat = 160

    private var isActive: Bool {
        isOnScreen && scenePhase == .active
    }

    var body: some View {
        // The island's height is read out here: inside the part that reaches up under it, no top inset is left to read.
        GeometryReader { outside in
            let bottom = outside.safeAreaInsets.bottom
            stage(safeTop: outside.safeAreaInsets.top, isCompact: bottom > Self.keyboardInset, keyboard: max(bottom - restInset, 0))
                .onChange(of: bottom, initial: true) { _, bottom in
                    if bottom <= Self.keyboardInset { restInset = bottom }
                }
        }
    }

    private func stage(safeTop: CGFloat, isCompact: Bool, keyboard: CGFloat) -> some View {
        scene(safeTop: safeTop, isCompact: isCompact, keyboard: keyboard)
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBlock(isCompact: isCompact) }
            .background { background }
            // The stage's space starts at the top of the screen: it is set before the top safe area is given up, or everything
            // measured in it is that far too high.
            .coordinateSpace(name: GuideStageSpace.name)
            .ignoresSafeArea(.container, edges: .top)
            .environment(\.guideZoom, zoom)
            .environment(\.guideGate, gate)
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

    private func scene(safeTop: CGFloat, isCompact: Bool, keyboard: CGFloat) -> some View {
        GeometryReader { proxy in
            GuideSmall(value: isCompact ? 1 : 0) { small in
                let geometry = GuideStageGeometry(size: proxy.size, safeTop: safeTop, small: small)
                // What a card is planned for once is the room with the keyboard down, whatever the keyboard has taken now.
                let bigGeometry = GuideStageGeometry(
                    size: CGSize(width: proxy.size.width, height: proxy.size.height + keyboard), safeTop: safeTop, small: 0
                )
                ZStack(alignment: .topLeading) {
                    pages(geometry: geometry, bigGeometry: bigGeometry)
                    GuideFigure(
                        pose: GuideFigurePose(
                            mark: geometry.mark, grips: willTurn ? [] : grips, mood: model.mood,
                            hasArrived: model.hasArrived, pokes: model.pokes, beats: model.beats
                        )
                    )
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
    private func pages(geometry: GuideStageGeometry, bigGeometry: GuideStageGeometry) -> some View {
        ZStack(alignment: .top) {
            if let page = model.current {
                pageContent(page, geometry: geometry, bigGeometry: bigGeometry)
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
            closeLine()
        }
        .simultaneousGesture(paging)
        // A touch the system takes away never ends the drag, so the stage lets go of it here.
        .onChange(of: isTouching) { _, touching in
            guard !touching else { return }
            gate.end()
            guard isDragging else { return }
            withAnimation(pageAnimation) {
                isDragging = false
                willTurn = false
                drag = 0
            }
            direction = 0
        }
    }

    /// A line that was opened settles back, giving the room to what he holds again.
    private func closeLine() {
        guard openedLine != nil else { return }
        withAnimation(lineAnimation) { openedLine = nil }
    }

    /// The Ask Spine spring.
    private var lineAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.5, bounce: 0.1)
    }

    /// The split of the free stage between what he holds and his words, from the whole line measured at each size.
    private func wordsPlan(_ page: GuidePage, geometry: GuideStageGeometry) -> GuideWordsPlan {
        // The width the words are laid out in: the stage less their side margins and a little more, so a line counted in three
        // never takes four. A poster he speaks about from the carousel is measured too, so his line changing does not move the room.
        let width = geometry.size.width - 2 * Self.wordsMargin - 12
        let lines = [page.line, model.carouselLine ?? ""]
        let small = geometry.small
        let minimum = page.held.map { Self.minimumRoom(for: $0, small: small) }
        return GuideWordsPlan.make(
            geometry: geometry, minimumHeld: minimum,
            saidHeight: page.said.isEmpty ? 0 : UIFont.preferredFont(forTextStyle: .subheadline).lineHeight + 8,
            expanded: openedLine == page.key,
            lineCount: { base in
                let font = UIFont.systemFont(ofSize: base * unit, weight: .medium)
                return lines.map { GuideLinePager.lineCount(of: $0, font: font, width: width) }.max() ?? 0
            },
            lineHeight: { UIFont.systemFont(ofSize: $0 * unit, weight: .medium).lineHeight + GuideWords.lineSpacing }
        )
    }

    private static let wordsMargin: CGFloat = 28

    /// The least room what he holds is given: a poster of a title or of a row at its least, and the name or label under it. With
    /// the keyboard up the posters are already small, and the least comes down to that.
    private static func minimumRoom(for held: GuideOffer, small: CGFloat) -> CGFloat {
        let big: CGFloat
        if case .title = held {
            big = GuideWordsPlan.titlePoster + GuideRowFoot.name("").height
        } else {
            big = GuideWordsPlan.rowPoster + GuideRowFoot.label("").height
        }
        let clamped = min(max(small, 0), 1)
        return big + (GuideRowPlan.smallHeight - big) * clamped
    }

    private var pageAnimation: Animation {
        if reduceMotion { return .easeOut(duration: 0.15) }
        return direction == 0 ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0)
    }

    private func pageContent(_ page: GuidePage, geometry: GuideStageGeometry, bigGeometry: GuideStageGeometry) -> some View {
        let held = page.held
        let plan = wordsPlan(page, geometry: geometry)
        let isOpened = openedLine == page.key
        let words = GuideWords(
            page: page, canSpeak: model.hasArrived && isActive, titles: model.heldTitles, aside: model.carouselLine,
            isFading: model.isLineFading, baseSize: plan.size, visibleLines: plan.isCut ? plan.lines : nil, isCut: plan.isCut,
            canExpand: plan.canExpand,
            onToggle: { withAnimation(lineAnimation) { openedLine = isOpened ? nil : page.key } },
            onTalking: { key, talking in if key == model.currentKey { model.isTalking = talking } },
            onOpen: { key, open in if key == model.currentKey { model.isSpeaking = open } },
            onSpoke: { model.spoke($0) },
            onOpenTitle: {
                fieldFocused = false
                openedTitle = $0
            }
        )
        .padding(.horizontal, Self.wordsMargin)
        return ZStack(alignment: .top) {
            if let held {
                // What he holds is centred on the middle of the free stage, and his words hang right under it.
                GuideOfferView(
                    offer: held,
                    context: GuideOfferContext(
                        turnID: page.key, state: page.waits ? .waiting : page.state,
                        isCurrent: page.key == model.pages.last?.key, area: CGSize(width: geometry.size.width, height: plan.heldHeight),
                        bigArea: CGSize(width: geometry.size.width, height: wordsPlan(page, geometry: bigGeometry).heldHeight),
                        small: geometry.small, onPick: { model.pick($0) },
                        // Left up, the keyboard would come back with the stage and lie over it.
                        onOpen: { fieldFocused = false },
                        loadTitles: { try await model.titles(turn: page.turnID ?? 0, page: $0) }
                    )
                )
                // A line opened to show all of it takes the room, and what he holds steps out until it closes.
                .opacity(isOpened ? 0 : 1)
                .allowsHitTesting(!isOpened)
                // Its words hang from the room it is given, not from what it would take: given none, it stands over them.
                .frame(height: isOpened ? plan.heldHeight : nil, alignment: .bottom)
                .overlay(alignment: .bottom) {
                    words.alignmentGuide(.bottom) { $0[.top] - (20 - 8 * geometry.small) }
                }
                .frame(width: geometry.size.width, height: plan.heldHeight)
                .padding(.top, plan.heldCenter - plan.heldHeight / 2)
                .transition(reduceMotion ? .opacity : .lowered)
            } else {
                words.padding(.top, plan.wordsTop)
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
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                // Whatever the finger was over is not tapped when it lifts, whichever way it went.
                gate.begin()
                closeLine()
                // An open carousel is the finger's own: it swipes sideways and a vertical drag leaves it be.
                guard !isCarouselUp, GuidePull.isVertical(value.translation) else { return }
                let finger = value.translation.height
                let hasPage = finger > 0 ? model.canGoBack : model.canGoForward
                if !isDragging { isDragging = true }
                direction = hasPage ? (finger > 0 ? 1 : -1) : 0
                drag = GuidePull.offset(forFinger: finger, hasPage: hasPage)
                // The strands hold on until the page is on its way: a drag that springs back never lets go of them.
                let turning = hasPage && abs(finger) > GuidePull.commit
                if turning != willTurn { willTurn = turning }
            }
            .onEnded { value in
                gate.end()
                guard isDragging else { return }
                let finger = value.translation.height
                let hasPage = finger > 0 ? model.canGoBack : model.canGoForward
                let turns = GuidePull.turns(finger: finger, predicted: value.predictedEndTranslation.height, hasPage: hasPage)
                withAnimation(pageAnimation) {
                    isDragging = false
                    willTurn = false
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
