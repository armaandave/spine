import SketchedSpine
import SwiftUI
import UIKit

/// How the screen is put together where the design has a choice to look at. Debug builds take it from launch arguments
/// so the options can be compared side by side; the chosen one is the default.
struct GuideStageVariant {
    /// The type bar sits at the top, under the island, instead of above the field.
    var typeBarAtTop = false
    /// His line sits in a glass panel instead of straight on the dark.
    var dialoguePanel = false
    /// A faint light of the art's colors behind what he holds.
    var glow = true
    /// Words already in the field when the tab opens, to look at the keyboard and typing without typing.
    var draft = ""

    static let current: GuideStageVariant = {
        var variant = GuideStageVariant()
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        variant.typeBarAtTop = arguments.contains("--guide-typebar-top")
        variant.dialoguePanel = arguments.contains("--guide-panel")
        variant.glow = !arguments.contains("--guide-no-glow")
        if let index = arguments.firstIndex(of: "--guide-draft"), arguments.indices.contains(index + 1) {
            variant.draft = arguments[index + 1]
        }
        #endif
        return variant
    }()
}

/// The AI tab's one screen: the creature at the top, what he holds in the middle, his words and your replies low over
/// the field. Everything it shows comes from `GuideStageModel`; this only lays it out and reports where things are.
struct GuideStageView: View {
    @Bindable var model: GuideStageModel
    let mediaTypes: [String]
    /// The AI tab is the tab on screen.
    let isOnScreen: Bool

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var fieldFocused: Bool
    @State private var hasPlaced = false
    /// The art the light behind what he holds is made of, kept while it fades out so it never cuts away.
    @State private var glow: MediaSummary?
    @State private var glowVisible = false

    private let variant = GuideStageVariant.current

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
            .ignoresSafeArea(.container, edges: .top)
            .coordinateSpace(name: GuideStageSpace.name)
            .overlay { flight }
            .dynamicTypeSize(...HomeDesign.Text.maxCategory)
            .task {
                if !variant.draft.isEmpty, model.draft.isEmpty { model.draft = variant.draft }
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
            .onChange(of: model.glowMedia?.id, initial: true) { updateGlow() }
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
    }

    // MARK: The scene

    private func scene(safeTop: CGFloat) -> some View {
        GeometryReader { proxy in
            // With the type bar up at the top, he hangs from under it.
            let layout = GuideSceneLayout(
                size: proxy.size, safeTop: safeTop + (variant.typeBarAtTop ? 40 : 0), isCompact: model.isKeyboardUp
            )
            ZStack(alignment: .topLeading) {
                GuideBack(guide: model.guide)
                heldThings(layout)
                GuideFront(guide: model.guide)
                if variant.typeBarAtTop {
                    typeBar
                        .padding(.top, safeTop + 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { fieldFocused = false }
            .simultaneousGesture(paging)
            .onChange(of: layout, initial: true) { _, layout in place(layout) }
            .onPreferenceChange(GuideHoldsKey.self) { places in
                if let key = model.currentKey { model.held(places, for: key) }
            }
        }
    }

    private func place(_ layout: GuideSceneLayout) {
        model.headCenter = layout.head
        model.guide.place(head: layout.head, height: layout.headHeight, animated: hasPlaced && !reduceMotion)
        hasPlaced = true
    }

    @ViewBuilder
    private func heldThings(_ layout: GuideSceneLayout) -> some View {
        if let leaving = model.leaving, leaving.key != model.currentKey, let offer = leaving.offer {
            offerView(offer, page: leaving, layout: layout)
                // Its holds are let go: they are not listed any more, and the things go back under his wings.
                .transformPreference(GuideHoldsKey.self) { $0 = [] }
                .allowsHitTesting(false)
        }
        // On the first visit he has to come down before he holds anything.
        if model.hasArrived, let page = model.current, let offer = page.offer {
            offerView(offer, page: page, layout: layout)
                .id(page.key)
        }
    }

    private func offerView(_ offer: GuideOffer, page: GuidePage, layout: GuideSceneLayout) -> some View {
        GuideOfferView(
            offer: offer,
            context: GuideOfferContext(
                guide: model.guide, turnID: page.key, state: page.state, isCurrent: page.key == model.pages.last?.key,
                area: layout.held.size, onPick: { model.pick($0) },
                loadTitles: { try await model.titles(turn: page.turnID ?? 0, page: $0) }
            )
        )
        .frame(width: layout.held.width, height: layout.held.height)
        .position(x: layout.held.midX, y: layout.held.midY)
    }

    @ViewBuilder
    private var background: some View {
        ZStack {
            HomeDesign.Palette.pageBackground
            if variant.glow, let media = glow {
                BlurredArtBackground(
                    url: media.displayPosterURL.flatMap(URL.init(string:)), accentHex: media.posterAccentColor,
                    style: .glow, artOpacity: 0.45, baseOpacity: 0
                )
                .frame(height: 520)
                .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
                .frame(maxHeight: .infinity, alignment: .top)
                .opacity(glowVisible ? 1 : 0)
                .id(media.id)
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
    }

    /// The light follows the page on screen: new art fades in over the old, and a page with none lets it fade out.
    private func updateGlow() {
        let next = model.glowMedia
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .easeInOut(duration: 0.5)) {
            if let next {
                glow = next
                glowVisible = true
            } else {
                glowVisible = false
            }
        }
    }

    // MARK: Going through the exchanges

    /// A swipe down goes back to the exchange before, a swipe up forward to the one after.
    private var paging: some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .global)
            .onEnded { value in
                let rise = value.translation.height
                guard abs(rise) > abs(value.translation.width) * 1.4 else { return }
                let thrown = value.predictedEndTranslation.height
                if rise > 56 || thrown > 160 {
                    fieldFocused = false
                    model.goBack()
                } else if rise < -56 || thrown < -160 {
                    fieldFocused = false
                    model.goForward()
                }
            }
    }

    // MARK: Low over the field

    private var bottomBlock: some View {
        VStack(spacing: 0) {
            dialogue
            if !model.isKeyboardUp {
                // What he says and what you can answer sit together; the type and the field are a group of their own.
                GuideRepliesRow(
                    replies: model.replies, showsLatest: model.current != nil && !model.isNewest,
                    onReply: { model.tap($0) }, onLatest: { model.goToNewest() }
                )
                .padding(.top, 8)
                if !variant.typeBarAtTop {
                    typeBar
                        .padding(.top, 12)
                }
            }
            GuideField(model: model, focused: $fieldFocused)
                .padding(.horizontal, 16)
                .padding(.top, model.isKeyboardUp ? 6 : 8)
                .padding(.bottom, 8)
        }
    }

    private var typeBar: some View {
        MediaTypeBar(selectedType: $model.mediaType, availableTypes: mediaTypes, allowsEmptySelection: true)
            .padding(.horizontal, 16)
    }

    private var dialogue: some View {
        ZStack {
            if let page = model.current {
                GuideDialogueView(
                    page: page, canSpeak: model.hasArrived, showsWords: model.flight == nil,
                    inPanel: variant.dialoguePanel,
                    onTalking: { if page.key == model.currentKey { model.isTalking = $0 } },
                    onOpen: { if page.key == model.currentKey { model.isSpeaking = $0 } },
                    onSpoke: { model.spoke(page.key) }
                )
                .id(page.key)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.currentKey)
        .simultaneousGesture(paging)
    }

    // MARK: Their words, on their way to him

    @ViewBuilder
    private var flight: some View {
        if let flight = model.flight {
            GuideWordsFlightView(flight: flight) { model.wordsArrived() }
                .id(model.sends)
        }
    }
}

/// Their words leaving the field: they lift first, then curve in toward his opening, shrinking and softening as they go,
/// and are taken in. One animation carries `travel` from 0 to 1; each part follows its own curve of it.
private struct GuideWordsFlightView: View {
    let flight: GuideWordsFlight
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
                .modifier(WordsInFlight(travel: travel, from: start, to: flight.to))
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

/// The repository the stage reads, for the pages behind what he holds: the held things' "+N" page asks it for the rest.
private struct GuideRepositoryKey: EnvironmentKey {
    static let defaultValue: AIRepository? = nil
}

extension EnvironmentValues {
    var guideRepository: AIRepository? {
        get { self[GuideRepositoryKey.self] }
        set { self[GuideRepositoryKey.self] = newValue }
    }
}
