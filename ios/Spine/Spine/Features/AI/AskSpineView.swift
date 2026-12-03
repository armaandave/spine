import SwiftUI

/// The chat about a title, over its page. Spine flies out of its circle at the bottom left, the page going dark behind
/// it, and lets the title's poster down on strands; the circle it left stretches into the text box. Closing plays it back.
struct AskSpineView: View {
    let model: AskSpineModel

    var body: some View {
        if let subject = model.subject, let chat = model.chat {
            AskSpineChat(model: model, subject: subject, chat: chat)
                .accessibilityAddTraits(.isModal)
                // The page is dark whatever the phone's setting: grey words and glass have to read on it.
                .environment(\.colorScheme, .dark)
        }
    }
}

private struct AskSpineChat: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isComposing: Bool
    @State private var width: CGFloat = 0

    let model: AskSpineModel
    let subject: SpineSubject
    @Bindable var chat: AIChatViewModel

    private var isOpen: Bool { model.phase == .open }

    var body: some View {
        ZStack(alignment: .top) {
            // The ground and Spine keep their places when the keyboard comes up; the lines and the text box make room.
            GeometryReader { proxy in
                ground(proxy.size)
            }
            .ignoresSafeArea(.keyboard)

            VStack(spacing: 10) {
                lines
                prompts
                composer
            }

            GeometryReader { proxy in
                AskSpineHero(
                    subject: subject,
                    container: proxy.size,
                    isOpen: isOpen,
                    isSpineHere: model.phase != .pulling,
                    isSmall: !chat.entries.isEmpty,
                    onTap: close
                )
            }
            .ignoresSafeArea(.keyboard)

            closeButton
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task {
            // As the reeling in ends: sooner, the keyboard would cover it.
            if !reduceMotion {
                try? await Task.sleep(for: .seconds(RailPull.duration - 0.06))
            }
            isComposing = true
        }
        .accessibilityAction(.escape, close)
    }

    private func close() {
        isComposing = false
        model.close(reduceMotion: reduceMotion)
    }

    /// Opening runs on `opening`; closing takes just as long as Spine's flight back, so it all arrives together.
    private func motion(_ opening: Animation) -> Animation? {
        if reduceMotion { return .easeOut(duration: 0.15) }
        return isOpen ? opening : .timingCurve(0.45, 0, 0.2, 1, duration: AskSpineModel.leavingDuration)
    }

    // MARK: Ground

    /// A dark disc that spreads out of Spine's circle, then the poster's color behind the poster.
    private func ground(_ size: CGSize) -> some View {
        // From a bottom corner past the far top one, the status bar included.
        let diameter = hypot(size.width, size.height + 120) * 2
        return ZStack(alignment: .top) {
            Circle()
                .fill(SpinePalette.pageBackground)
                .frame(width: diameter, height: diameter)
                .scaleEffect(isOpen || reduceMotion ? 1 : RailPull.circleSize / diameter)
                .animation(motion(.timingCurve(0.3, 0, 0.15, 1, duration: 0.55)), value: isOpen)
                .opacity(isOpen ? 1 : 0)
                .animation(
                    isOpen ? .linear(duration: 0.08) : .linear(duration: 0.1).delay(reduceMotion ? 0 : 0.3),
                    value: isOpen
                )
                .position(x: SpineDockLayout.centerX, y: size.height - SpineDockLayout.centerY)

            RadialGradient(
                colors: [BlurredArtBackground.baseColor(accentHex: subject.accentHex).opacity(0.75), .clear],
                center: .center,
                startRadius: 0,
                endRadius: size.width * 0.85
            )
            .frame(width: size.width * 1.7, height: size.width * 1.7)
            .position(x: size.width / 2, y: chat.entries.isEmpty ? 220 : 20)
            .animation(.smooth(duration: 0.5), value: chat.entries.isEmpty)
            .opacity(isOpen ? 1 : 0)
            .animation(isOpen ? .easeOut(duration: 0.5).delay(0.2) : .easeOut(duration: 0.15), value: isOpen)
            .allowsHitTesting(false)
        }
        // All of the page is under it, whatever the disc has covered so far.
        .contentShape(Rectangle())
    }

    // MARK: Lines

    private var lines: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                AIChatLines(viewModel: chat)
            }
            .padding(.horizontal, 16)
            .padding(.top, AskSpineHero.smallHeight + 24)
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
                Color.clear.frame(height: AskSpineHero.smallHeight)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 24)
                Color.black
            }
        }
        .opacity(isOpen ? 1 : 0)
        .animation(.easeOut(duration: isOpen ? 0.25 : 0.12), value: isOpen)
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
                        .offset(y: isOpen || reduceMotion ? 0 : 24)
                        .opacity(isOpen ? 1 : 0)
                        .animation(
                            isOpen
                                ? .spring(duration: 0.45, bounce: 0.2).delay(reduceMotion ? 0 : 0.26 + Double(index) * 0.05)
                                : .easeOut(duration: 0.12),
                            value: isOpen
                        )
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

    /// Starts as the circle Spine left, at its size and place, and stretches to the send button. The glass is the
    /// rail's own, at the rail's height.
    private var composer: some View {
        let circle = RailPull.circleSize
        let fieldWidth = max(width - SpineDockLayout.margin * 2 - circle - 8, circle)
        return HStack(alignment: .bottom, spacing: 0) {
            TextField("Ask Spine", text: $chat.draft, axis: .vertical)
                .lineLimit(1 ... 5)
                .focused($isComposing)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                // Its full width from the start, so the words never wrap again as the glass around them stretches.
                .frame(width: fieldWidth)
                .opacity(isOpen ? 1 : 0.02)
                .animation(isOpen ? .easeOut(duration: 0.2).delay(0.16) : .easeOut(duration: 0.1), value: isOpen)
                .frame(minHeight: circle)
                .frame(width: isOpen ? fieldWidth : circle, height: isOpen ? nil : circle, alignment: .leading)
                .clipShape(.rect(cornerRadius: RailPull.circleSize / 2))
                // A tap anywhere on the glass starts typing, not only one on the words.
                .contentShape(.rect(cornerRadius: RailPull.circleSize / 2))
                .onTapGesture { isComposing = true }
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: RailPull.circleSize / 2))

            Spacer(minLength: 0)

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
            .scaleEffect(isOpen || reduceMotion ? 1 : 0.5)
            .opacity(isOpen ? 1 : 0)
        }
        .animation(motion(.spring(duration: 0.5, bounce: 0.14)), value: isOpen)
        .padding(.horizontal, SpineDockLayout.margin)
        .padding(.bottom, SpineDockLayout.bottomPadding)
        // While the buttons are reeled in, the page's own circle shows.
        .opacity(model.phase == .pulling ? 0.01 : 1)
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
        .opacity(isOpen ? 1 : 0)
        .animation(isOpen ? .easeOut(duration: 0.25).delay(0.2) : .easeOut(duration: 0.12), value: isOpen)
    }
}

/// Spine with the poster hanging from it, the way Home's open tiles hang theirs, and the title under them. It starts and
/// ends in the page's circle with the poster drawn up into it. Once there are lines to read, it all shrinks to the top.
private struct AskSpineHero: View {
    /// The room Spine and the poster take at the top once they're small.
    static let smallHeight: CGFloat = 112
    private static let smallTop: CGFloat = 8

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isFloating = false

    let subject: SpineSubject
    let container: CGSize
    let isOpen: Bool
    /// False while the page's own Spine is still drawing the buttons in.
    let isSpineHere: Bool
    let isSmall: Bool
    let onTap: () -> Void

    var body: some View {
        let poster = posterSize
        let hangHeight = HangingPoster<EmptyView>.markSize.height + strandLength + poster.height
        let smallScale = (Self.smallHeight - Self.smallTop) / hangHeight
        let isShrunk = isSmall && isOpen
        VStack(spacing: 14) {
            hanging(poster: poster, height: hangHeight, thickness: isShrunk ? 0.8 / smallScale : 1)
            words
        }
        .frame(width: container.width)
        .offset(y: isFloating ? -4 : 0)
        .animation(
            isFloating ? .easeInOut(duration: 2.4).repeatForever(autoreverses: true) : .easeOut(duration: 0.2),
            value: isFloating
        )
        .scaleEffect(isShrunk ? smallScale : 1, anchor: .top)
        .padding(.top, isShrunk ? Self.smallTop : top)
        .animation(flight(.spring(duration: 0.5, bounce: 0.14)), value: isShrunk)
        .onChange(of: isOpen, initial: true) {
            isFloating = isOpen && !reduceMotion
        }
    }

    /// Up and across run on different curves, so Spine swings over in an arc, the poster coming down out of it on the way.
    private func hanging(poster: CGSize, height: CGFloat, thickness: CGFloat) -> some View {
        let markHeight = HangingPoster<EmptyView>.markSize.height
        let home = CGSize(
            width: SpineDockLayout.centerX - container.width / 2,
            height: container.height - SpineDockLayout.centerY - top - markHeight / 2
        )
        let isHome = !isOpen && !reduceMotion
        return HangingPoster(
            drop: isHome ? 0 : 1,
            thickness: thickness,
            width: container.width,
            strandLength: strandLength,
            poster: poster
        ) {
            MediaArtwork(
                url: subject.posterURL,
                title: subject.title,
                slot: .carousel,
                mediaType: subject.ref.mediaType,
                orientation: subject.posterOrientation,
                sizeOverride: poster
            )
            .onTapGesture(perform: onTap)
            .shadow(color: .black.opacity(0.4), radius: 18, y: 10)
        }
        .animation(isOpen ? .spring(duration: 0.6, bounce: 0.2).delay(0.2) : .easeIn(duration: 0.24), value: isOpen)
        .scaleEffect(
            isHome ? SpineDockLayout.markHeight / markHeight : 1,
            anchor: UnitPoint(x: 0.5, y: markHeight / 2 / height)
        )
        .animation(flight(.spring(duration: 0.6, bounce: 0.22)), value: isOpen)
        .offset(x: isHome ? home.width : 0)
        .animation(flight(.spring(duration: 0.62, bounce: 0.08)), value: isOpen)
        .offset(y: isHome ? home.height : 0)
        .animation(flight(.spring(duration: 0.52, bounce: 0.18)), value: isOpen)
        .opacity(isSpineHere ? 1 : 0)
        // The hand-off from the page's Spine is at once, whatever else moves with it.
        .animation(nil, value: isSpineHere)
        // With no flight, it fades.
        .opacity(isOpen || !reduceMotion ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: isOpen)
    }

    private var words: some View {
        VStack(spacing: 2) {
            Text(subject.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            if let year = subject.year {
                Text(year)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, 32)
        .opacity(isSmall ? 0 : 1)
        .opacity(isOpen ? 1 : 0)
        .animation(
            isOpen ? .easeOut(duration: 0.3).delay(reduceMotion ? 0 : 0.4) : .easeOut(duration: 0.12),
            value: isOpen
        )
        .allowsHitTesting(false)
    }

    private func flight(_ opening: Animation) -> Animation? {
        if reduceMotion { return nil }
        return isOpen ? opening : .timingCurve(0.45, 0, 0.2, 1, duration: AskSpineModel.leavingDuration)
    }

    // MARK: Sizes

    /// What the keyboard, the text box, the prompts, Spine and a title of two lines leave for the room over Spine, the
    /// strands and the poster, which share it.
    private var room: CGFloat { min(max(container.height - 566, 120), 260) }
    private var top: CGFloat { room * 0.11 }
    private var strandLength: CGFloat { room * 0.22 }

    /// In the artwork's own shape.
    private var posterSize: CGSize {
        let ratio = min(max(subject.posterAspectRatio, 0.5), 1.8)
        let height = room * 0.67
        if ratio > 1.2 {
            return CGSize(width: height * 1.25, height: height * 1.25 / ratio)
        }
        return CGSize(width: height * ratio, height: height)
    }
}

/// Spine and a poster on three strands from its prongs, with the curves of Home's open carousel (`OpenPose`): the tail's
/// falls straight to the poster's middle, the wings' lean out and come down near its corners. `drop` lets the poster down
/// out of the tail (0 is all the way up, gone); the strands are worked out from it on every frame, so they stay tied.
private struct HangingPoster<Artwork: View>: View, Animatable {
    /// The mark's size over Home's open tiles.
    static var markSize: CGSize {
        CGSize(
            width: HomeHeaderLayout.markWidth * OpenPose.markScale,
            height: HomeHeaderLayout.markHeight * OpenPose.markScale
        )
    }

    /// How far toward its corners the wings' strands land, as a part of half the poster's width.
    private static var landing: CGFloat { 0.75 }

    var drop: CGFloat
    /// Thickens the strands when it all is drawn small.
    var thickness: CGFloat
    let width: CGFloat
    let strandLength: CGFloat
    let poster: CGSize
    @ViewBuilder let artwork: Artwork

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(drop, thickness) }
        set {
            drop = newValue.first
            thickness = newValue.second
        }
    }

    var body: some View {
        let mark = CGRect(origin: CGPoint(x: (width - Self.markSize.width) / 2, y: 0), size: Self.markSize)
        let header = OpenPose.Header(markRect: mark, scale: OpenPose.markScale, height: mark.height)
        let tail = OpenPose.origin(d: 0, header: header).point
        let top = OpenPose.mix(tail, CGPoint(x: width / 2, y: mark.maxY + strandLength), drop)
        let scale = OpenPose.lerp(OpenPose.reeledScale, 1, drop)
        let strands = strands(to: top, scale: scale, header: header)
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for strand in strands {
                    HomeStrand.stroke(
                        strand,
                        fadeTo: OpenPose.mix(strand.start, strand.end, HomeStrand.wingFadeShare),
                        tint: .white,
                        in: &context
                    )
                }
            }
            .allowsHitTesting(false)

            artwork
                .scaleEffect(scale, anchor: .top)
                .offset(x: top.x - poster.width / 2, y: top.y)
                .opacity(Double(OpenPose.clamp(1 - (1 - drop) * 1.6)))

            HomeMarkShape()
                .fill(.white, style: FillStyle(eoFill: true))
                .frame(width: mark.width, height: mark.height)
                .opacity(SpineDockLayout.markOpacity)
                .offset(x: mark.minX)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(width: width, height: mark.height + strandLength + poster.height, alignment: .topLeading)
    }

    /// The wings' strands, then the tail's on top.
    private func strands(to top: CGPoint, scale: CGFloat, header: OpenPose.Header) -> [HomeLine] {
        [-1, 1, 0].map { (side: CGFloat) in
            let origin = OpenPose.origin(d: side, header: header)
            var line = OpenPose.cubic(
                from: origin.point,
                angle: origin.angle,
                to: CGPoint(x: top.x + side * poster.width / 2 * Self.landing * scale, y: top.y),
                inside: HomeLineGeometry.insideMark * header.scale
            )
            // The carousel's own looks: its centered strand, and its neighbors'.
            line.width = (side == 0 ? 1.05 : 0.75) * thickness
            line.opacity = (side == 0 ? 0.85 : 0.57) * Double(OpenPose.clamp(drop * 1.5))
            return line
        }
    }
}
