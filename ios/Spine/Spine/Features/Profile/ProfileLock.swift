import SwiftUI

/// The profile's picture, then its @handle line, held in a slim glass bar between the top buttons once the page has
/// scrolled each up to them, the way a title page holds its logo (`TitleLock`). Each flies from its place to the bar
/// and back; the crown has folded into the picture by then.
enum ProfileLockLayout {
    static let avatarSize: CGFloat = 30
    static let avatarGap: CGFloat = 8
    private static let buttonsTop: CGFloat = 6
    private static let buttonSize: CGFloat = 38
    private static let height: CGFloat = 38

    /// The picture locks as its middle reaches the buttons, so this is where its top is then.
    static func line(topInset: CGFloat) -> CGFloat {
        TitleLockLayout.line(topInset: topInset) - HallOfFameCrownLayout.avatarDiameter / 2
    }

    /// The room it's held in, level with the buttons: from the buttons on the left to those on the right.
    static func dock(width: CGFloat, topInset: CGFloat, leftButtonsWidth: CGFloat, rightButtonsWidth: CGFloat) -> CGRect {
        let minX = leftButtonsWidth + 10
        return CGRect(
            x: minX,
            y: topInset + buttonsTop + (buttonSize - height) / 2,
            width: max(0, width - rightButtonsWidth - 10 - minX),
            height: height
        )
    }

    /// Where the held row (the picture, then the @handle beside it) starts: centered on the screen, as the picture is in
    /// the page. Someone else's profile has more buttons on the left (Back and Share) than on the right, so a row too
    /// wide for the middle slides over only as far as it must to stay clear of them.
    static func rowMinX(rowWidth: CGFloat, screenWidth: CGFloat, dock: CGRect) -> CGFloat {
        min(max(screenWidth / 2 - rowWidth / 2, dock.minX), dock.maxX - rowWidth)
    }
}

extension View {
    /// Marks the profile's picture in the page as the one that locks.
    func profileLockSlot(_ lock: TitleLock, topInset: CGFloat) -> some View {
        modifier(ProfileLockSlot(lock: lock, line: ProfileLockLayout.line(topInset: topInset)))
    }

    /// Hidden while the picture is out of its place, flying or held at the top.
    func profileLockHidden(_ lock: TitleLock) -> some View {
        modifier(ProfileLockHidden(progress: lock.progress, reach: lock.reach))
    }
}

private struct ProfileLockSlot: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let lock: TitleLock
    let line: CGFloat

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { [line] proxy in
                var frame = proxy.frame(in: .named(TitleLock.space))
                // A fast scroll can't pull the picture off the top of the screen as it flies.
                frame.origin.y = max(frame.minY, line - 40)
                return frame
            } action: { frame in
                lock.slotMoved(to: frame, line: line, reduceMotion: reduceMotion)
            }
    }
}

private struct ProfileLockHidden: ViewModifier, Animatable {
    var progress: CGFloat
    let reach: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(abs(min(progress, reach)) < 0.001 ? 1 : 0)
    }
}

/// The held picture and @handle line and the glass behind them, drawn over the page and under its buttons. Each locks on
/// its own as it's scrolled past: the picture first, alone in the middle, then the @handle line, which the picture
/// makes room for.
struct ProfileLockLayer<Handle: View>: View {
    let avatarLock: TitleLock
    let handleLock: TitleLock
    let username: String
    let avatarURL: String?
    let topInset: CGFloat
    let leftButtonsWidth: CGFloat
    let rightButtonsWidth: CGFloat
    /// What tapping the held picture does; nil leaves it a picture.
    let onTapAvatar: (() -> Void)?
    /// The @handle line, given how far it is from its place (0) to the bar (1), where its words turn white.
    @ViewBuilder let handle: (_ shown: CGFloat) -> Handle

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .named(TitleLock.space)).origin
            ProfileLockFlight(
                avatarProgress: avatarLock.progress,
                handleProgress: handleLock.progress,
                avatarReach: avatarLock.reach,
                handleReach: handleLock.reach,
                avatarSlot: avatarLock.slot.offsetBy(dx: -origin.x, dy: -origin.y),
                handleSlot: handleLock.slot.offsetBy(dx: -origin.x, dy: -origin.y),
                // Drawn from the top of the screen, so the glass covers the status bar; the page's own top sits below it.
                dock: ProfileLockLayout.dock(
                    width: proxy.size.width,
                    topInset: topInset - origin.y,
                    leftButtonsWidth: leftButtonsWidth,
                    rightButtonsWidth: rightButtonsWidth
                ),
                screenWidth: proxy.size.width,
                avatarURL: avatarURL,
                // Only while it's held: in the page and on its way back, the picture there answers.
                onTapAvatar: avatarLock.isLocked ? onTapAvatar : nil,
                handle: handle
            )
        }
        .ignoresSafeArea(edges: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("@\(username)")
        .accessibilityAddTraits(.isHeader)
        .accessibilityActions {
            if let onTapAvatar { Button("Edit your profile", action: onTapAvatar) }
        }
        .accessibilityHidden(!avatarLock.isLocked)
        .sensoryFeedback(.impact(weight: .light), trigger: avatarLock.isLocked) { _, isLocked in isLocked }
        .sensoryFeedback(.impact(weight: .light), trigger: handleLock.isLocked) { _, isLocked in isLocked }
    }
}

private struct ProfileLockFlight<Handle: View>: View, Animatable {
    var avatarProgress: CGFloat
    var handleProgress: CGFloat
    let avatarReach: CGFloat
    let handleReach: CGFloat
    let avatarSlot: CGRect
    let handleSlot: CGRect
    let dock: CGRect
    let screenWidth: CGFloat
    let avatarURL: String?
    let onTapAvatar: (() -> Void)?
    let handle: (_ shown: CGFloat) -> Handle

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(avatarProgress, handleProgress) }
        set {
            avatarProgress = newValue.first
            handleProgress = newValue.second
        }
    }

    static func isInPlace(_ shown: CGFloat) -> Bool {
        abs(shown) < 0.001
    }

    var body: some View {
        let avatarShown = min(avatarProgress, avatarReach)
        let handleShown = min(handleProgress, handleReach)
        let avatarSize = ProfileLockLayout.avatarSize
        let gap = ProfileLockLayout.avatarGap
        // A long @handle shrinks to fit between the buttons.
        let handleScale = min(1, max(0, dock.width - avatarSize - gap) / max(handleSlot.width, 1))
        let handleWidth = handleSlot.width * handleScale
        // The picture sits alone in the screen's middle, and moves over as the @handle comes in beside it.
        let rowWidth = avatarSize + (gap + handleWidth) * handleShown
        let rowMinX = ProfileLockLayout.rowMinX(rowWidth: rowWidth, screenWidth: screenWidth, dock: dock)

        ZStack(alignment: .top) {
            TitleLockGlass(height: dock.maxY + 10)
                .opacity(avatarShown)
                .allowsHitTesting(false)

            handle(handleShown)
                .frame(width: handleSlot.width, height: handleSlot.height)
                .scaleEffect(between(1, handleScale, handleShown))
                .opacity(Self.isInPlace(handleShown) ? 0 : 1)
                .position(
                    x: between(handleSlot.midX, rowMinX + avatarSize + gap + handleWidth / 2, handleShown),
                    y: between(handleSlot.midY, dock.midY, handleShown)
                )
                .allowsHitTesting(false)

            ProfileAvatarCircle(
                url: avatarURL,
                diameter: between(avatarSlot.width, avatarSize, avatarShown),
                shadowAmount: 1 - avatarShown
            )
            .contentShape(Circle().inset(by: -7))
            .onTapGesture { onTapAvatar?() }
            .allowsHitTesting(onTapAvatar != nil)
            .opacity(Self.isInPlace(avatarShown) ? 0 : 1)
            .position(
                x: between(avatarSlot.midX, rowMinX + avatarSize / 2, avatarShown),
                y: between(avatarSlot.midY, dock.midY, avatarShown)
            )
        }
    }

    private func between(_ start: CGFloat, _ end: CGFloat, _ shown: CGFloat) -> CGFloat {
        start + (end - start) * shown
    }
}

/// The profile's round picture, the same in the page and held at the top. No picture shows the grey person icon.
struct ProfileAvatarCircle: View {
    let url: String?
    let diameter: CGFloat
    /// 1 for the page's full shadow, 0 for none.
    var shadowAmount: CGFloat = 1

    var body: some View {
        let scale = diameter / HallOfFameCrownLayout.avatarDiameter
        SpineAsyncImage(url: URL(string: url ?? "")) { phase in
            if case let .success(image) = phase {
                image
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(.white.opacity(0.36))
                    .padding(10 * scale)
            }
        }
        .frame(width: diameter, height: diameter)
        .background(.white.opacity(0.08), in: Circle())
        .clipShape(Circle())
        .overlay {
            Circle()
                .stroke(.white.opacity(0.18), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.44 * shadowAmount), radius: 22 * scale, y: 12 * scale)
    }
}
