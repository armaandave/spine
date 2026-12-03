import SketchedSpine
import SwiftUI
import UIKit

/// The AI tab's one screen: the creature at the top, what he holds just above his words, and the box his words and your
/// replies are in, low over the field. Everything it shows comes from `GuideStageModel`; this only lays it out and
/// reports where things are.
struct GuideStageView: View {
    @Bindable var model: GuideStageModel
    let mediaTypes: [String]
    /// The AI tab is the tab on screen.
    let isOnScreen: Bool

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.titlePageBuilder) private var titlePage
    @FocusState private var fieldFocused: Bool
    @State private var hasPlaced = false
    @GestureState private var isDragging = false
    /// The light behind what he holds, kept while it fades out so it never cuts away.
    @State private var glow: MeterTint.RGB?
    @State private var glowVisible = false
    /// The title the suggestions' carousel is on, which lights the stage while it is up.
    @State private var carouselGlow: MediaSummary?
    /// The title his line named, opened from its gold word.
    @State private var openedTitle: MediaRef?

    private var isActive: Bool {
        isOnScreen && scenePhase == .active
    }

    var body: some View {
        // The island's height is read out here: inside the part that reaches up under it, no top inset is left to read.
        GeometryReader { outside in
            stage(safeTop: outside.safeAreaInsets.top)
        }
    }

    private func stage(safeTop: CGFloat) -> some View {
        scene(safeTop: safeTop)
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBlock }
            .background { background }
            // The stage's space starts at the top of the screen, where his spine does: it is set before the top safe area
            // is given up, or everything measured in it is that far too high.
            .coordinateSpace(name: GuideStageSpace.name)
            .overlay { flight }
            .ignoresSafeArea(.container, edges: .top)
            .dynamicTypeSize(...HomeDesign.Text.maxCategory)
            .task {
                await model.start()
            }
            .onChange(of: isActive, initial: true) { _, active in
                model.guide.isActive = active
                if active {
                    Task { await model.returned() }
                } else {
                    model.leave()
                    fieldFocused = false
                }
            }
            .onChange(of: reduceMotion, initial: true) { _, reduce in model.guide.reduceMotion = reduce }
            .onChange(of: isDragging) { _, dragging in
                // A finger the system took away never says it lifted: what is pulled comes back. The yield lets a finger
                // that did lift say so first.
                if !dragging { Task { await Task.yield(); model.cancelPull() } }
            }
            .task(id: carouselGlow?.id ?? model.glowMedia?.id) { await updateGlow() }
            .onChange(of: fieldFocused) { _, focused in
                model.isKeyboardUp = focused
                // Tapping the field is a way back down to the newest page.
                if focused, !model.isNewest { model.goToNewest() }
            }
            // The keyboard is for saying, the stage for seeing: it goes down once something is sent, so what he
            // answers has the whole room.
            .onChange(of: model.sends) { fieldFocused = false }
            .accessibilityAction(named: "Earlier exchange") { model.goBack() }
            .accessibilityAction(named: "Later exchange") { model.goForward() }
            .pushDestination(item: $openedTitle) { ref in
                if let titlePage { titlePage.build(ref, nil) }
            }
    }

    // MARK: The scene

    private func scene(safeTop: CGFloat) -> some View {
        GeometryReader { proxy in
            let layout = GuideSceneLayout(
                size: proxy.size, safeTop: safeTop, isCompact: model.isKeyboardUp, heldTop: heldTop(in: proxy.size)
            )
            ZStack(alignment: .topLeading) {
                GuideBack(guide: model.guide)
                heldThings(layout)
                    // Read after his words and before what they can answer.
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(2)
                GuideFront(guide: model.guide)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            // A tap on him pokes him; on the empty stage it only puts the keyboard down.
            .onTapGesture { point in
                if layout.touchesHim(at: point) { model.poke() } else { fieldFocused = false }
            }
            .simultaneousGesture(paging)
            .onChange(of: layout, initial: true) { _, layout in place(layout) }
            .onPreferenceChange(GuideHoldsKey.self) { places in
                if let key = model.currentKey { model.held(places, for: key) }
            }
            .onPreferenceChange(GuideGlowKey.self) { carouselGlow = $0 }
        }
    }

    /// Where he reaches to: the top of what he holds once it has said, else about where a row of posters would be while a
    /// page that holds something waits to draw it, else nothing.
    private func heldTop(in size: CGSize) -> CGFloat? {
        if let top = model.heldTop { return top }
        return model.current?.offer == nil ? nil : GuideSceneLayout.typicalHeldTop(for: size)
    }

    private func place(_ layout: GuideSceneLayout) {
        model.headCenter = layout.head
        model.headHeight = layout.headHeight
        model.guide.place(head: layout.head, height: layout.headHeight, animated: hasPlaced && !reduceMotion)
        hasPlaced = true
    }

    /// The things drawn in his hands: the page on screen's, once he has come down and the page before has let go, that
    /// page's while it goes, and the choice a poster of which he kept in his hand while he works on the answer. A page keeps
    /// its place in this list from one to the other, so nothing is made again.
    private var drawnPages: [GuidePage] {
        var drawn: [GuidePage] = []
        if let leaving = model.leaving, leaving.key != model.currentKey, leaving.offer != nil { drawn.append(leaving) }
        if let kept = model.keptPage { drawn.append(kept) }
        if model.hasArrived, model.leaving == nil, let page = model.current, page.offer != nil { drawn.append(page) }
        return drawn
    }

    @ViewBuilder
    private func heldThings(_ layout: GuideSceneLayout) -> some View {
        ForEach(drawnPages) { page in
            if let offer = page.offer {
                let isLeaving = page.key != model.currentKey && page.key != model.kept?.key
                GuideHeldRoom(room: layout.held, isLeaving: isLeaving) { room in
                    GuideOfferView(
                        offer: offer,
                        context: GuideOfferContext(
                            guide: model.guide, turnID: page.key, state: page.state,
                            isCurrent: page.key == model.pages.last?.key, area: room,
                            onPick: { model.pick($0) },
                            // Left up, the keyboard would come back with the stage and lie over it.
                            onOpen: { fieldFocused = false }, picked: model.picked(on: page),
                            loadTitles: { try await model.titles(turn: page.turnID ?? 0, page: $0) }
                        )
                    )
                }
                // Its holds are let go when it leaves: they are not listed any more, and the things go back under his
                // wings.
                .transformPreference(GuideHoldsKey.self) { if isLeaving { $0 = [] } }
                // Pulled with the finger; what he lets go of is taken back by him from where it is.
                .modifier(GuidePulled(model: model, isLeaving: isLeaving))
                .modifier(GuideLeaving(isLeaving: isLeaving))
                .allowsHitTesting(!isLeaving)
            }
        }
    }

    @ViewBuilder
    private var background: some View {
        ZStack {
            HomeDesign.Palette.pageBackground
            // One light whose colour changes: two, one fading out under the other, let the black through between them.
            let tint = glow?.color ?? .clear
            LinearGradient(colors: [tint, tint.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: GuideGlow.height)
                .frame(maxHeight: .infinity, alignment: .top)
                .opacity(glowVisible ? 1 : 0)
        }
        .ignoresSafeArea()
        // Only light and colour: nothing for VoiceOver to stop on.
        .accessibilityHidden(true)
    }

    /// The light follows the page on screen: it turns to a new title's colour, and a page with none lets it fade out. A title
    /// whose poster has to be counted first keeps the old light until its own is known.
    private func updateGlow() async {
        guard let media = carouselGlow ?? model.glowMedia else {
            showGlow(nil)
            return
        }
        let light = await GuideGlow.light(for: media)
        // A title that was left while its poster was counted lights nothing.
        guard !Task.isCancelled else { return }
        showGlow(light)
    }

    private func showGlow(_ light: MeterTint.RGB?) {
        // Nothing is lit: the new light comes up in its own colour, not from the last one's.
        if let light, !glowVisible { glow = light }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .easeInOut(duration: 0.5)) {
            if let light {
                glow = light
                glowVisible = true
            } else {
                glowVisible = false
            }
        }
    }

    // MARK: Going through the exchanges

    /// Pulling down goes back to the exchange before, pulling up forward to the one after: what he holds and his words follow
    /// the finger, and letting go far enough, or throwing, turns one page.
    private var paging: some Gesture {
        DragGesture(minimumDistance: GuidePull.slop, coordinateSpace: .global)
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { model.pull(by: $0.translation) }
            .onEnded { value in
                let before = model.currentKey
                model.endPull(translation: value.translation, predicted: value.predictedEndTranslation)
                if model.currentKey != before { fieldFocused = false }
            }
    }

    // MARK: Low over the field

    private var bottomBlock: some View {
        VStack(spacing: 0) {
            dialogueBox
                .padding(.horizontal, 16)
            // The box holds what he says and what you can answer; the type and the field are a group of their own. Once the
            // keyboard is going down the field passes over where the bar is, so the bar waits for it to have passed.
            typeBar
                .opacity(model.isKeyboardUp ? 0 : 1)
                .animation(
                    model.isKeyboardUp ? .easeOut(duration: 0.1) : .easeOut(duration: 0.2).delay(0.25),
                    value: model.isKeyboardUp
                )
                .frame(height: model.isKeyboardUp ? 0 : nil)
                .padding(.top, model.isKeyboardUp ? 0 : 10)
                .allowsHitTesting(!model.isKeyboardUp)
                .accessibilityHidden(model.isKeyboardUp)
            GuideField(model: model, focused: $fieldFocused)
                .padding(.horizontal, 16)
                .padding(.top, model.isKeyboardUp ? 8 : 10)
                .padding(.bottom, 8)
        }
    }

    private var typeBar: some View {
        MediaTypeBar(selectedType: $model.mediaType, availableTypes: mediaTypes, allowsEmptySelection: true)
            .padding(.horizontal, 16)
    }

    private var dialogueBox: some View {
        GuideDialogueBox(
            page: model.current, canSpeak: model.hasArrived, isActive: isActive, showsWords: model.flight == nil,
            replies: model.replies, showsReplies: !model.isKeyboardUp,
            showsLatest: model.current != nil && !model.isNewest, titles: model.heldTitles,
            pull: { key in key == model.currentKey ? model.boxPull : nil },
            direction: reduceMotion ? 0 : model.pullDirection, isPulling: { model.isPulling },
            onTalking: { key, talking in if key == model.currentKey { model.isTalking = talking } },
            onOpen: { key, open in if key == model.currentKey { model.isSpeaking = open } },
            onSpoke: { model.spoke($0) },
            onReply: { model.tap($0) }, onLatest: { model.goToNewest() },
            onOpenTitle: {
                fieldFocused = false
                openedTitle = $0
            }
        )
        .simultaneousGesture(paging)
    }

    // MARK: Their words, on their way to him

    @ViewBuilder
    private var flight: some View {
        if let flight = model.flight {
            // Where he is going to be, not where he was: he moves to meet what he holds next as they fly.
            GuideWordsFlightView(flight: flight, to: model.headCenter) { model.wordsArrived() }
                .id(model.sends)
        }
    }
}

/// Their words leaving the field: they lift first, then curve in toward his opening, shrinking and softening as they go,
/// and are taken in. One animation carries `travel` from 0 to 1; each part follows its own curve of it.
private struct GuideWordsFlightView: View {
    let flight: GuideWordsFlight
    /// His head, in the stage's space.
    let to: CGPoint
    let onArrive: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var travel: CGFloat = 0

    private static let font = UIFont.preferredFont(forTextStyle: .body)
    private static let duration: TimeInterval = 0.56

    /// How wide the words are: as the field shows them on one line, never wider than the field.
    private var width: CGFloat {
        min((flight.text as NSString).size(withAttributes: [.font: Self.font]).width, flight.from.width - 32)
    }

    /// Where the words sit in the field: its left edge, less its padding, and the middle of the first line.
    private var start: CGPoint {
        CGPoint(x: flight.from.minX + 16 + width / 2, y: flight.from.midY)
    }

    var body: some View {
        if reduceMotion {
            Color.clear.onAppear { onArrive() }
        } else {
            Text(flight.text)
                .font(.body)
                .foregroundStyle(HomePlastinate.Ink.bone)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: width, alignment: .leading)
                .modifier(WordsInFlight(travel: travel, from: start, to: to))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onAppear {
                    withAnimation(.easeInOut(duration: Self.duration)) { travel = 1 }
                }
                .task {
                    try? await Task.sleep(for: .seconds(Self.duration))
                    if !Task.isCancelled { onArrive() }
                }
        }
    }
}

/// Where the words are at `travel`: the height is steady and the sideways part comes late, so they lift and then curve
/// into the light; they keep their strength until they are close, then are taken in.
private struct WordsInFlight: ViewModifier, Animatable {
    var travel: CGFloat
    let from: CGPoint
    let to: CGPoint

    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }

    func body(content: Content) -> some View {
        let x = from.x + (to.x - from.x) * travel * travel
        let y = from.y + (to.y - from.y) * travel
        // Still readable most of the way up, then drawn into the opening in the last stretch.
        let taken = max(0, (travel - 0.8) / 0.2)
        return content
            .scaleEffect(1 - 0.6 * travel)
            .blur(radius: 4 * travel * travel * travel)
            .opacity(1 - Double(taken * taken))
            .position(x: x, y: y)
    }
}

/// The room a held thing is drawn in. One he has let go of keeps the room it had: the keyboard goes down as something is
/// sent, and laid out again for the bigger stage the thing would jump out of the hands that are taking it away.
private struct GuideHeldRoom<Content: View>: View {
    let room: CGRect
    let isLeaving: Bool
    @ViewBuilder let content: (CGSize) -> Content

    /// The last room it had while he held it.
    @State private var held: CGRect?

    var body: some View {
        let shown = isLeaving ? held ?? room : room
        content(shown.size)
            .frame(width: shown.width, height: shown.height)
            .position(x: shown.midX, y: shown.midY)
            .onChange(of: room, initial: true) { if !isLeaving { held = room } }
    }
}

/// What he holds follows the finger that pulls the page. The pull is read here, in a modifier of its own, and not where the
/// held thing is made: a finger is a new place every few milliseconds, and read there each one would make all of it again,
/// its cards, its measuring of text and its models, when only the offset has changed.
private struct GuidePulled: ViewModifier {
    let model: GuideStageModel
    let isLeaving: Bool

    func body(content: Content) -> some View {
        content
            .offset(y: isLeaving ? 0 : model.pull)
            // A pull that began on a poster is not a tap on it.
            .disabled(model.isPulling)
    }
}

/// What he holds goes when he lets go of it: it dims at once, so words flying over it can be read, then is gone, all within
/// `GuideStageModel.leaveDuration`. A thing that is not leaving is left alone.
private struct GuideLeaving: ViewModifier {
    let isLeaving: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opacity = 1.0

    func body(content: Content) -> some View {
        content
            .opacity(opacity)
            .task(id: isLeaving) {
                guard isLeaving else {
                    opacity = 1
                    return
                }
                if reduceMotion {
                    withAnimation(.easeOut(duration: GuideStageModel.leaveDuration)) { opacity = 0 }
                    return
                }
                withAnimation(.easeOut(duration: 0.1)) { opacity = 0.35 }
                try? await Task.sleep(for: .seconds(0.1))
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: GuideStageModel.leaveDuration - 0.1)) { opacity = 0 }
            }
    }
}
