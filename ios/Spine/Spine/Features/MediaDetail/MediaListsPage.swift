import Nuke
import SwiftUI
import UIKit

/// What a title's page hands over to open its lists page.
struct MediaListsPresentation {
    let viewModel: MediaDetailViewModel
    let poster: LitPoster
    let flight: LitPosterFlight
    let listPage: (MediaListRow) -> ProfileListDetailView
}

/// Every list a title is in, over its page. The lit poster flies out of the title page's first rail into a glass plate,
/// between how many featured lists there are and how many of the community's. Those two numbers are the switch, and the
/// lists swipe sideways. Scrolling folds the plate to a slim bar. Going back slides the whole page away, like any other.
struct MediaListsPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let viewModel: MediaDetailViewModel
    let poster: LitPoster
    let flight: LitPosterFlight
    let viewerId: Int?
    let selectedTab: AppTab
    let onClosed: () -> Void
    let listPage: (MediaListRow) -> ProfileListDetailView

    // How far in each part of the page is, 0 to 1. Each comes at its own pace.
    @State private var ground: CGFloat = 0
    @State private var rails: CGFloat = 0
    @State private var rise: CGFloat = 0
    @State private var posterFlight: CGFloat = 0
    @State private var glass: CGFloat = 0
    /// How far the page has gone back, off to the right, 0 to 1.
    @State private var leaving: CGFloat = 0
    @State private var hasOpened = false
    @State private var isClosing = false

    @State private var scroll = MediaListsScroll()
    @State private var pager = ScrollPosition(edge: .leading)
    @State private var sides = [ScrollPosition(edge: .top), ScrollPosition(edge: .top)]
    /// How much of the title's colors shines at the top, once it's known how pale they are.
    @State private var light: Double = 0
    @State private var openedList: MediaListRow?

    var body: some View {
        let kinds = viewModel.lists.kinds(viewerId: viewerId)
        GeometryReader { proxy in
            let safeArea = proxy.safeAreaInsets
            let size = CGSize(width: proxy.size.width, height: proxy.size.height + safeArea.top + safeArea.bottom)
            // The back button's top: exactly over the title page's own.
            let top = safeArea.top + 6
            let edge = LeavingPageShape(leaving: leaving)

            ZStack(alignment: .top) {
                Group {
                    topArt
                        .frame(maxHeight: .infinity, alignment: .top)
                        .clipShape(edge)
                        .background {
                            edge
                                .fill(HomeDesign.Palette.pageBackground)
                                // Off the screen until the page leaves, and gone by the time it has.
                                .shadow(color: .black.opacity(0.5 * (1 - leaving)), radius: 20)
                        }
                        .opacity(ground)

                    pages(kinds, size: size, headerHeight: top + MediaListsHeaderLayout.openBottom)
                        .opacity(rails)

                    fadeUnderBar(top: top)
                        .clipShape(edge)
                        .opacity(rails)

                    MediaListsHeader(
                        flight: posterFlight,
                        glass: glass,
                        words: MediaListsHeader.Words(kinds),
                        poster: poster,
                        scroll: scroll,
                        width: size.width,
                        top: top,
                        rail: flight.rail,
                        onSelect: select
                    )
                    .opacity(reduceMotion ? ground : 1)
                }
                .ignoresSafeArea()

                buttons
            }
            .offset(x: leaving * size.width)
        }
        .gesture(BackSwipe(onMoved: swiped, onEnded: swipeEnded))
        // A second tap on Back goes through to the title page's own.
        .allowsHitTesting(!isClosing)
        .sensoryFeedback(.selection, trigger: scroll.side)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lists with \(poster.title)")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
        .onAppear(perform: open)
        .task { await measureLight() }
        .pushDestination(item: $openedList, destination: listPage)
    }

    // MARK: The lists

    /// One side, or two side by side.
    private func pages(_ kinds: [MediaLists.Kind], size: CGSize, headerHeight: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(Array(kinds.enumerated()), id: \.element.id) { index, kind in
                    page(index, of: kinds, rows: kind.rows, size: size, headerHeight: headerHeight)
                        .frame(width: size.width)
                        .accessibilityHidden(index != scroll.side)
                }
            }
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition($pager)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.x / max(geometry.containerSize.width, 1)
        } action: { _, slide in
            scroll.slid(to: slide)
        }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting { bringIn(1 - scroll.side) }
        }
    }

    private func page(
        _ index: Int,
        of kinds: [MediaLists.Kind],
        rows: [MediaListRow],
        size: CGSize,
        headerHeight: CGFloat
    ) -> some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: MediaListsHeaderLayout.railGap) {
                headerButtons(kinds)
                    .frame(height: headerHeight)

                ForEach(rows) { row in
                    LitRailButton(row: row, poster: poster, viewerId: viewerId, glows: true) {
                        openedList = row
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 116)
            // However few its lists, a side can fold the header as far as the other.
            .frame(minHeight: size.height + MediaListsHeaderLayout.foldDistance, alignment: .top)
            .offset(y: 46 * (1 - rise))
        }
        .scrollPosition($sides[index])
        .scrollTargetBehavior(OpenOrFolded())
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { _, offset in
            scroll.scrolled(index, to: offset)
        }
    }

    /// What's under the open header: a button for each side it names.
    private func headerButtons(_ kinds: [MediaLists.Kind]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(kinds.enumerated()), id: \.element.id) { index, kind in
                Button {
                    select(index)
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(kinds.count < 2)
                .accessibilityLabel("\(kind.title), \(kind.count.formatted()) \(kind.count == 1 ? "list" : "lists")")
                .accessibilityAddTraits(kinds.count > 1 && index == scroll.side ? .isSelected : [])
                .accessibilityIdentifier("media-lists.\(kind.id)")
            }
        }
    }

    private func select(_ side: Int) {
        guard side != scroll.side else { return }
        bringIn(side)
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) {
            pager.scrollTo(edge: side == 0 ? .leading : .trailing)
        }
    }

    private func bringIn(_ side: Int) {
        sides[side].scrollTo(y: scroll.offset(bringingIn: side))
    }

    // MARK: The light and the buttons

    private var topArt: some View {
        MediaListsLight(url: posterURL, scroll: scroll, strength: light)
    }

    /// The page itself again, over the rails as they reach the slim bar, so they fade out under it. (Masking the rails
    /// would take their glass away.)
    private func fadeUnderBar(top: CGFloat) -> some View {
        topArt
            .frame(height: top + 62, alignment: .top)
            .background(HomeDesign.Palette.pageBackground)
            .clipped()
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: (top + 38) / (top + 62)),
                        .init(color: .black.opacity(0.94), location: (top + 48) / (top + 62)),
                        .init(color: .black.opacity(0.48), location: (top + 55) / (top + 62)),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
    }

    private var posterURL: URL? { poster.url.flatMap(URL.init(string:)) }

    /// A pale cover would light the page too brightly for white words, so its light is turned down.
    private func measureLight() async {
        guard let request = BlurredArt.request(url: posterURL, style: .listTop),
              let art = try? await ImagePipeline.shared.image(for: request).cgImage,
              let luma = ArtLuma.measure(art)
        else { return }
        withAnimation(SpineMotion.animation(reduceMotion: reduceMotion)) {
            light = min(1, 0.4 / max(luma, 0.01))
        }
    }

    /// Exactly over the title page's own, so they're here from the start and don't fade with the page.
    private var buttons: some View {
        ZStack {
            CircleIconButton(systemName: "chevron.left", label: "Back", action: close)
                .padding(.top, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if selectedTab == .search {
                ExplorationSearchButton(glass: .clear.interactive())
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }

            ExplorationHomeButton(glass: .clear.interactive())
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        .padding(.horizontal, 16)
        // New glass starts out light, and the page is always dark.
        .environment(\.colorScheme, .dark)
    }

    // MARK: Coming and going

    private func open() {
        // Not on the way back from a list.
        guard !hasOpened else { return }
        hasOpened = true
        guard !reduceMotion else {
            (posterFlight, glass, rise) = (1, 1, 1)
            withAnimation(.easeOut(duration: 0.2)) { (ground, rails) = (1, 1) }
            return
        }
        let glide = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.6)
        flight.isAway = true
        withAnimation(.easeOut(duration: 0.2)) { ground = 1 }
        withAnimation(glide) {
            (posterFlight, rise) = (1, 1)
        } completion: {
            // The title's page is out of sight now, so its rail can have its poster back for when this page leaves.
            flight.isAway = false
        }
        withAnimation(glide.delay(0.14)) { glass = 1 }
        withAnimation(.easeOut(duration: 0.34).delay(0.18)) { rails = 1 }
    }

    /// The page slides off to the right, from wherever the finger has taken it.
    private func close() {
        guard !isClosing else { return }
        isClosing = true
        flight.isAway = false
        if reduceMotion, leaving == 0 {
            withAnimation(.easeOut(duration: 0.2)) {
                (ground, rails) = (0, 0)
            } completion: {
                onClosed()
            }
        } else {
            withAnimation(.easeOut(duration: max(0.18, 0.38 * (1 - leaving)))) {
                leaving = 1
            } completion: {
                onClosed()
            }
        }
    }

    /// The finger takes the whole page back with it.
    private func swiped(_ travel: CGFloat) {
        guard !isClosing else { return }
        if flight.isAway { flight.isAway = false }
        leaving = travel
    }

    private func swipeEnded(goesBack: Bool) {
        guard !isClosing else { return }
        if goesBack {
            close()
        } else {
            withAnimation(.smooth(duration: 0.35)) { leaving = 0 }
        }
    }
}

/// The page's outline: the screen itself at rest, and with a screen's round corners from the moment it starts to leave.
private struct LeavingPageShape: Shape {
    var leaving: CGFloat

    var animatableData: CGFloat {
        get { leaving }
        set { leaving = newValue }
    }

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: leaving > 0 ? 55 : 0, style: .continuous).path(in: rect)
    }
}

/// The header follows the finger, and comes to rest open or folded, never in between, as Apple's large titles do.
private struct OpenOrFolded: ScrollTargetBehavior {
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let folded = MediaListsHeaderLayout.foldDistance
        guard target.rect.minY > 0, target.rect.minY < folded else { return }
        target.rect.origin.y = target.rect.minY < folded / 2 ? 0 : folded
    }
}

/// The title's colors at the top of the page, quieter as the header folds.
private struct MediaListsLight: View {
    let url: URL?
    let scroll: MediaListsScroll
    let strength: Double

    var body: some View {
        BlurredArtBackground(url: url, accentHex: nil, style: .listTop, baseOpacity: 0)
            .frame(height: 480)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.62), location: 0.28),
                        .init(color: .clear, location: 0.94),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .opacity((0.9 - 0.6 * scroll.fold) * strength)
    }
}

/// The swipe back, from the same 24 points at the screen's left edge as on every other page (`SwipeBack`). The scroll
/// views under it wait until it has failed, as they do for Apple's.
private struct BackSwipe: UIGestureRecognizerRepresentable {
    /// How far across the page the finger is, 0 to 1.
    let onMoved: (CGFloat) -> Void
    /// Whether the swipe goes back, from where and how fast the finger let go.
    let onEnded: (Bool) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let swipe = UIPanGestureRecognizer()
        swipe.maximumNumberOfTouches = 1
        swipe.delegate = context.coordinator
        return swipe
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let width = max(recognizer.view?.bounds.width ?? 1, 1)
        let travel = min(max(recognizer.translation(in: nil).x / width, 0), 1)
        switch recognizer.state {
        case .began, .changed:
            onMoved(travel)
        case .ended:
            let speed = recognizer.velocity(in: nil).x
            onEnded(speed > 600 || (travel > 0.35 && speed > -100))
        case .cancelled, .failed:
            onEnded(false)
        default:
            break
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touch.location(in: nil).x <= 24
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let swipe = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let movement = swipe.translation(in: nil)
            return movement.x > abs(movement.y)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer.view is UIScrollView
        }
    }
}
