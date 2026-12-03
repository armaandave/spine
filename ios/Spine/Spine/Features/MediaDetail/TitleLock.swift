import SwiftUI

/// A title page's logo, held at the top of the screen once the page has scrolled it up to the buttons. It flies from
/// its place in the page to between the buttons, stays there, and flies back when its place comes down again. A title
/// without a logo does the same in words.
@MainActor
@Observable
final class TitleLock {
    /// The page's own coordinates, so a page sliding in or between titles never counts as scrolling.
    nonisolated static let space = "title-lock.page"

    /// The title's place in the page. It stops at the lock line, where the flight starts and ends, so a fast scroll
    /// can't pull the logo off the top of the screen.
    private(set) var slot = CGRect.zero
    private(set) var isLocked = false
    /// 0 in its place, 1 locked. Changed only with an animation.
    private(set) var progress: CGFloat = 0

    func slotMoved(to frame: CGRect, line: CGFloat, reduceMotion: Bool) {
        slot = frame
        // It lets go a little lower than it locks, so resting on the line doesn't flicker.
        let locks = frame.minY < line + (isLocked ? 8 : 0)
        guard locks != isLocked else { return }
        isLocked = locks
        withAnimation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.74)) {
            progress = locks ? 1 : 0
        }
    }
}

enum TitleLockLayout {
    /// The page's buttons: 44 pt circles, 6 under the status bar, one on the left and two on the right.
    private static let buttonsTop: CGFloat = 6
    private static let buttonSize: CGFloat = 44
    private static let leftButtonsWidth: CGFloat = 60
    private static let rightButtonsWidth: CGFloat = 112
    private static let height: CGFloat = 38

    /// The title locks as its top reaches the buttons.
    static func line(topInset: CGFloat) -> CGFloat {
        topInset + buttonsTop + buttonSize + 4
    }

    /// Where it's held: halfway between the back button and Share, level with them.
    static func dock(width: CGFloat, topInset: CGFloat) -> CGRect {
        let dockWidth = max(0, width - 2 * (rightButtonsWidth + 10))
        return CGRect(
            x: (leftButtonsWidth + width - rightButtonsWidth - dockWidth) / 2,
            y: topInset + buttonsTop + (buttonSize - height) / 2,
            width: dockWidth,
            height: height
        )
    }
}

extension View {
    /// Marks the title in the page as the one that locks. Words fade as they go; a logo is the same picture the whole
    /// way, so it's here or in `TitleLockLayer`, never both.
    func titleLockSlot(_ lock: TitleLock, isLogo: Bool, topInset: CGFloat) -> some View {
        modifier(TitleLockSlot(lock: lock, isLogo: isLogo, line: TitleLockLayout.line(topInset: topInset)))
    }
}

private struct TitleLockSlot: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let lock: TitleLock
    let isLogo: Bool
    let line: CGFloat

    func body(content: Content) -> some View {
        content
            .modifier(TitleLockSlotOpacity(progress: lock.progress, isLogo: isLogo))
            .onGeometryChange(for: CGRect.self) { [line] proxy in
                var frame = proxy.frame(in: .named(TitleLock.space))
                frame.origin.y = max(frame.minY, line - 1)
                return frame
            } action: { frame in
                lock.slotMoved(to: frame, line: line, reduceMotion: reduceMotion)
            }
    }
}

private struct TitleLockSlotOpacity: ViewModifier, Animatable {
    var progress: CGFloat
    let isLogo: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(isLogo ? (TitleLockFlight.isInPlace(progress) ? 1 : 0) : 1 - progress)
    }
}

/// The locked title and the glass behind it, drawn over the page and under its buttons.
struct TitleLockLayer: View {
    let lock: TitleLock
    let title: String
    /// Nil for a title shown in words.
    let logoURL: URL?
    let topInset: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .named(TitleLock.space)).origin
            TitleLockFlight(
                progress: lock.progress,
                slot: lock.slot.offsetBy(dx: -origin.x, dy: -origin.y),
                dock: TitleLockLayout.dock(width: proxy.size.width, topInset: topInset),
                title: title,
                logoURL: logoURL
            )
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isHeader)
        .accessibilityHidden(!lock.isLocked)
        .sensoryFeedback(.impact(weight: .light), trigger: lock.isLocked) { _, isLocked in isLocked }
    }
}

private struct TitleLockFlight: View, Animatable {
    var progress: CGFloat
    let slot: CGRect
    let dock: CGRect
    let title: String
    let logoURL: URL?

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    static func isInPlace(_ progress: CGFloat) -> Bool {
        abs(progress) < 0.001
    }

    var body: some View {
        ZStack(alignment: .top) {
            TitleLockGlass(solidHeight: dock.maxY)
                .opacity(progress)

            TitleLockMark(title: title, logoURL: logoURL)
                .frame(
                    width: logoURL == nil ? dock.width : between(slot.width, dock.width),
                    height: logoURL == nil ? dock.height : between(slot.height, dock.height)
                )
                .scaleEffect(logoURL == nil ? between(1.5, 1) : 1)
                .opacity(logoURL == nil ? progress : (Self.isInPlace(progress) ? 0 : 1))
                .position(x: between(slot.midX, dock.midX), y: between(slot.midY, dock.midY))
        }
    }

    private func between(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        start + (end - start) * progress
    }
}

private struct TitleLockMark: View {
    let title: String
    let logoURL: URL?

    var body: some View {
        if let logoURL {
            // Loaded with the page, so it's ready before it's needed.
            SpineAsyncImage(url: logoURL) { phase in
                switch phase {
                case let .success(image):
                    image
                        .resizable()
                        .scaledToFit()
                case .failure:
                    words
                default:
                    Color.clear
                }
            }
        } else {
            words
        }
    }

    private var words: some View {
        Text(title)
            .font(.system(size: 16, weight: .heavy))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
    }
}

/// The glass behind the locked title: the page shows through it, softly enough that its words don't compete with the
/// title. Clear glass alone leaves them readable, and the material alone is a gray band.
private struct TitleLockGlass: View {
    private static let fade: CGFloat = 30

    let solidHeight: CGFloat

    var body: some View {
        ZStack {
            Color.clear
                .glassEffect(.clear, in: .rect)
                // Glass bends what's at its edges, so those stay off the screen.
                .padding([.horizontal, .top], -60)
            Rectangle()
                .fill(.ultraThinMaterial)
                .opacity(0.75)
        }
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.fade)
            }
        }
        .frame(height: solidHeight + Self.fade)
        .environment(\.colorScheme, .dark)
    }
}
