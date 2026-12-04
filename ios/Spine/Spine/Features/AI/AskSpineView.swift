import SwiftUI

/// The chat about a title, over its page. The page's poster slides to the top and Spine flies up out of its circle to
/// hold it, the title's blurred art coming in behind them. Closing slides them both back to their places.
struct AskSpineView: View {
    let model: AskSpineModel

    var body: some View {
        if let subject = model.subject, let chat = model.chat {
            AskSpineChat(model: model, subject: subject, chat: chat)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                // The art is dark whatever the phone's setting: grey words and glass have to read on it.
                .environment(\.colorScheme, .dark)
        }
    }
}

private struct AskSpineChat: View {
    /// When Spine has landed and come to rest, arms and all. The keyboard and the glass that comes up with it wait for it:
    /// bringing up the keyboard holds the app still for about 0.1 s, which shows in anything still moving.
    private static let landing = 0.65

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isComposing: Bool
    /// False for the first frame, with Spine and the poster still where the page has them, and again from the ✕ on.
    @State private var isUp = false

    let model: AskSpineModel
    let subject: SpineSubject
    @Bindable var chat: AIChatViewModel

    var body: some View {
        ZStack(alignment: .top) {
            PostPageBackground(url: subject.posterURL.flatMap(URL.init(string:)), accentHex: subject.accentHex)
                .opacity(isUp ? 1 : 0)
                .animation(.easeInOut(duration: 0.3), value: isUp)

            VStack(spacing: 10) {
                lines
                prompts
                composer
            }

            // Keeps its place when the keyboard comes up; the lines and the text box make room.
            AskSpineStage(
                subject: subject,
                pageFrame: model.posterFrames[subject.ref.id],
                isUp: isUp,
                isSmall: !chat.entries.isEmpty
            )
            .ignoresSafeArea(.keyboard)

            closeButton
        }
        // All of the page is under it.
        .contentShape(Rectangle())
        .onAppear { isUp = true }
        .task {
            if !reduceMotion {
                try? await Task.sleep(for: .seconds(Self.landing))
            }
            guard isUp else { return }
            isComposing = true
        }
        .accessibilityAction(.escape, close)
    }

    private func close() {
        isComposing = false
        isUp = false
        model.close()
    }

    /// What isn't Spine or the poster fades in once they're on their way, and is gone before they're back.
    private func fade(delay: Double = 0.2) -> Animation {
        isUp ? .easeOut(duration: 0.25).delay(reduceMotion ? 0 : delay) : .easeOut(duration: 0.12)
    }

    // MARK: Lines

    private var lines: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                AIChatLines(viewModel: chat)
            }
            .padding(.horizontal, 16)
            .padding(.top, AskSpineLayout.smallHeight + 24)
            .padding(.bottom, 8)
        }
        .defaultScrollAnchor(.top, for: .alignment)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .scrollDismissesKeyboard(.interactively)
        .scrollDisabled(chat.entries.isEmpty)
        // Lines fade out before they reach Spine.
        .mask {
            VStack(spacing: 0) {
                Color.clear.frame(height: AskSpineLayout.smallHeight)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 24)
                Color.black
            }
        }
        .opacity(isUp ? 1 : 0)
        .animation(fade(), value: isUp)
    }

    // MARK: Prompts

    @ViewBuilder
    private var prompts: some View {
        if chat.entries.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(subject.prompts.enumerated()), id: \.element.id) { index, prompt in
                        Button {
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
                                chat.ask(prompt.message)
                            }
                        } label: {
                            Text(prompt.label)
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 14)
                                .frame(height: 40)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .opacity(isUp ? 1 : 0)
                        .animation(fade(delay: Self.landing + Double(index) * 0.05), value: isUp)
                    }
                }
                .padding(.horizontal, SpineDockLayout.margin)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollClipDisabled()
            .transition(.opacity)
        }
    }

    // MARK: Text box

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask Spine", text: $chat.draft, axis: .vertical)
                .lineLimit(1 ... 5)
                .focused($isComposing)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: RailPull.circleSize)
                // A tap anywhere on the glass starts typing, not only one on the words.
                .contentShape(.rect(cornerRadius: RailPull.circleSize / 2))
                .onTapGesture { isComposing = true }
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: RailPull.circleSize / 2))

            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
                    chat.send()
                }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 18, weight: .bold))
                    .opacity(chat.canSend ? 1 : 0.4)
                    .frame(width: RailPull.circleSize, height: RailPull.circleSize)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .disabled(!chat.canSend)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, SpineDockLayout.margin)
        .padding(.bottom, SpineDockLayout.bottomPadding)
        .opacity(isUp ? 1 : 0)
        // Up with the keyboard.
        .animation(fade(delay: Self.landing), value: isUp)
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 17, weight: .bold))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Close")
        .padding(.horizontal, SpineDockLayout.margin)
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .opacity(isUp ? 1 : 0)
        .animation(fade(), value: isUp)
    }
}

/// Spine holding the poster, and the title under them: from their places on the page to the top of the chat and back.
/// Once there are lines to read, they shrink to make room.
private struct AskSpineStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isFloating = false

    let subject: SpineSubject
    /// The page's own poster on the screen. Nil for an episode's page, which has none.
    let pageFrame: CGRect?
    let isUp: Bool
    let isSmall: Bool

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            let layout = AskSpineLayout(
                container: proxy.size,
                artwork: PosterSlot.hero.artworkSize(mediaType: subject.ref.mediaType, orientation: subject.posterOrientation),
                page: pageFrame?.offsetBy(dx: -origin.x, dy: -origin.y)
            )
            let up: CGFloat = isUp || reduceMotion ? 1 : 0
            ZStack(alignment: .top) {
                // Spine sets out a moment after the poster, each on its own spring, and is drawn from where both are.
                Tween(value: up) { poster in
                    Tween(value: up) { spine in
                        Tween(value: isSmall ? 1 : 0) { small in
                            HeldPoster(layout: layout, poster: poster, spine: spine, small: small) { artwork }
                                // The numbers are what move: nothing drawn from them has an animation of its own.
                                .transaction { $0.animation = nil }
                        }
                        .animation(reduceMotion ? nil : .spring(duration: 0.5, bounce: 0.1), value: isSmall)
                    }
                    .animation(
                        isUp ? .spring(duration: 0.5, bounce: 0.1).delay(0.06) : .spring(duration: 0.4, bounce: 0),
                        value: isUp
                    )
                }
                .animation(isUp ? .spring(duration: 0.5, bounce: 0.12) : .spring(duration: 0.38, bounce: 0), value: isUp)

                Text(subject.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                    .padding(.top, layout.poster(small: 0).maxY + 14)
                    .opacity(isSmall ? 0 : 1)
                    .opacity(isUp ? 1 : 0)
                    .animation(
                        isUp ? .easeOut(duration: 0.3).delay(reduceMotion ? 0 : 0.3) : .easeOut(duration: 0.12),
                        value: isUp
                    )
            }
            .frame(maxWidth: .infinity, alignment: .top)
            .offset(y: isFloating ? -4 : 0)
            .animation(
                isFloating ? .easeInOut(duration: 2.4).repeatForever(autoreverses: true) : .easeOut(duration: 0.2),
                value: isFloating
            )
        }
        .opacity(isUp || !reduceMotion ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: isUp)
        .onChange(of: isUp) {
            isFloating = isUp && !reduceMotion
        }
        .allowsHitTesting(false)
    }

    /// The page's own artwork, at its size there, so it's the same picture from the first frame.
    private var artwork: some View {
        MediaArtwork(
            url: subject.posterURL,
            title: subject.title,
            slot: .hero,
            mediaType: subject.ref.mediaType,
            orientation: subject.posterOrientation
        )
        .shadow(color: .black.opacity(0.48), radius: 22, y: 12)
    }
}

/// One number on its way to `value`, for views worked out from several that each move on their own animation.
private struct Tween<Content: View>: View, Animatable {
    var value: CGFloat
    @ViewBuilder let content: (CGFloat) -> Content

    var animatableData: CGFloat {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        content(value)
    }
}

/// Where Spine and the poster go, in the chat's own space.
private struct AskSpineLayout {
    /// The room they take at the top once they're small.
    static let smallHeight: CGFloat = 112

    let container: CGSize
    /// The poster's size on the page, before any scaling.
    let artwork: CGSize
    let page: CGRect?

    /// What the keyboard, the text box, the prompts, Spine and a title of two lines leave for the room over Spine, the arms
    /// and the poster, which share it.
    private var room: CGFloat { min(max(container.height - 556, 120), 280) }

    /// The poster in Spine's arms, big or small.
    func poster(small: CGFloat) -> CGRect {
        let bigHeight = min(artwork.height, room * 0.77, 190 * artwork.height / artwork.width)
        let height = OpenPose.lerp(bigHeight, 64, small)
        let top = OpenPose.lerp(room * 0.1 + HomeHeaderLayout.markHeight * OpenPose.markScale + room * 0.11, 48, small)
        let width = height * artwork.width / artwork.height
        return CGRect(x: (container.width - width) / 2, y: top, width: width, height: height)
    }

    /// The poster `along` its way from the page (0) to Spine's arms (1). With none on the page it's there from the start.
    func poster(along: CGFloat, small: CGFloat) -> CGRect {
        let held = poster(small: small)
        guard let page else { return held }
        return CGRect(
            x: OpenPose.lerp(page.minX, held.minX, along),
            y: OpenPose.lerp(page.minY, held.minY, along),
            width: OpenPose.lerp(page.width, held.width, along),
            height: OpenPose.lerp(page.height, held.height, along)
        )
    }

    /// Spine `along` its way from its circle (0) to over the poster (1): up first, then across.
    func mark(along: CGFloat, small: CGFloat) -> CGRect {
        let heldHeight = OpenPose.lerp(HomeHeaderLayout.markHeight * OpenPose.markScale, 27, small)
        let held = CGPoint(x: container.width / 2, y: OpenPose.lerp(room * 0.1, 8, small) + heldHeight / 2)
        let home = CGPoint(x: SpineDockLayout.centerX, y: container.height - SpineDockLayout.centerY)
        let corner = CGPoint(x: home.x, y: held.y)
        let center = OpenPose.mix(OpenPose.mix(home, corner, along), OpenPose.mix(corner, held, along), along)
        let height = OpenPose.lerp(SpineDockLayout.markHeight, heldHeight, along)
        let width = height * OpenPose.logoBox.width / OpenPose.logoBox.height
        return CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
    }

    /// All the arms ever cover, with room for Spine and the poster coming and going: they're drawn again on every frame, so
    /// not on a canvas of the whole screen.
    func armsFrame(small: CGFloat) -> CGRect {
        let mark = mark(along: 1, small: small)
        let poster = poster(small: small)
        return CGRect(x: poster.minX, y: mark.minY, width: poster.width, height: poster.minY - mark.minY)
            .insetBy(dx: -60, dy: -30)
    }
}

/// Spine and the poster at one moment, and the arms between them: Home's strands, from the same places on the mark. They
/// reach out as Spine arrives and let go as it leaves.
private struct HeldPoster<Artwork: View>: View {
    /// How far the wings' arms lean out from straight down: more than Home's, whose posters hang wider, for the same bow.
    private static var lean: Double { 1.15 }

    let layout: AskSpineLayout
    let poster: CGFloat
    let spine: CGFloat
    let small: CGFloat
    @ViewBuilder let artwork: Artwork

    var body: some View {
        let frame = layout.poster(along: poster, small: small)
        let mark = layout.mark(along: spine, small: small)
        let reachable = layout.armsFrame(small: small)
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                context.translateBy(x: -reachable.minX, y: -reachable.minY)
                drawArms(from: mark, to: frame, in: &context)
            }
            .frame(width: reachable.width, height: reachable.height)
            .position(x: reachable.midX, y: reachable.midY)

            artwork
                .scaleEffect(frame.width / layout.artwork.width)
                .position(x: frame.midX, y: frame.midY)
                .opacity(layout.page == nil ? Double(OpenPose.clamp(poster)) : 1)

            HomeMarkShape()
                .fill(.white, style: FillStyle(eoFill: true))
                .frame(width: mark.width, height: mark.height)
                .opacity(SpineDockLayout.markOpacity)
                .position(x: mark.midX, y: mark.midY)
        }
        .accessibilityHidden(true)
    }

    private func drawArms(from mark: CGRect, to poster: CGRect, in context: inout GraphicsContext) {
        // Only over the poster: from the side they'd stretch across it. All the way out a little before Spine's spring has
        // crept to its end, or they'd creep too.
        let reach = OpenPose.clamp((spine - 0.88) / 0.1)
        guard reach > 0 else { return }
        let header = OpenPose.Header(markRect: mark, scale: mark.height / HomeHeaderLayout.markHeight, height: 0)
        // The wings', then the tail's on top.
        for side: CGFloat in [-1, 1, 0] {
            let arm = OpenPose.cubic(
                from: OpenPose.origin(d: side, header: header).point,
                angle: .pi / 2 - Double(side) * Self.lean,
                to: CGPoint(x: poster.midX + side * poster.width * 0.43, y: poster.minY),
                inside: HomeLineGeometry.insideMark * header.scale
            )
            HomeStrand.stroke(
                arm.path.trimmedPath(from: 0, to: reach),
                from: arm.start,
                to: OpenPose.mix(arm.start, arm.end, HomeStrand.wingFadeShare),
                tint: .white,
                width: side == 0 ? 1.05 : 0.9,
                opacity: side == 0 ? 0.85 : 0.75,
                in: &context
            )
        }
    }
}
