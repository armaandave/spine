import SwiftUI

/// The profile's picture and @username, held in a slim glass bar between the top buttons once the page has scrolled the
/// picture up to them, the way a title page holds its logo (`TitleLock`). The picture flies from its place to the bar
/// and back; the crown has folded into it by then.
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

    /// Where it's held, level with the buttons: halfway between back and the right buttons on a pushed profile, in the
    /// screen's middle otherwise.
    static func dock(width: CGFloat, topInset: CGFloat, leftButtonsWidth: CGFloat, rightButtonsWidth: CGFloat) -> CGRect {
        let midX = leftButtonsWidth > 0 ? (leftButtonsWidth + width - rightButtonsWidth) / 2 : width / 2
        let halfWidth = max(0, min(midX - leftButtonsWidth, width - rightButtonsWidth - midX) - 10)
        return CGRect(
            x: midX - halfWidth,
            y: topInset + buttonsTop + (buttonSize - height) / 2,
            width: 2 * halfWidth,
            height: height
        )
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
        content.opacity(ProfileLockFlight.isInPlace(min(progress, reach)) ? 1 : 0)
    }
}

/// The held picture and @username and the glass behind them, drawn over the page and under its buttons.
struct ProfileLockLayer: View {
    let lock: TitleLock
    let username: String
    let avatarURL: String?
    let topInset: CGFloat
    let leftButtonsWidth: CGFloat
    let rightButtonsWidth: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .named(TitleLock.space)).origin
            ProfileLockFlight(
                progress: lock.progress,
                reach: lock.reach,
                slot: lock.slot.offsetBy(dx: -origin.x, dy: -origin.y),
                // Drawn from the top of the screen, so the glass covers the status bar; the page's own top sits below it.
                dock: ProfileLockLayout.dock(
                    width: proxy.size.width,
                    topInset: topInset - origin.y,
                    leftButtonsWidth: leftButtonsWidth,
                    rightButtonsWidth: rightButtonsWidth
                ),
                username: username,
                avatarURL: avatarURL
            )
        }
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("@\(username)")
        .accessibilityAddTraits(.isHeader)
        .accessibilityHidden(!lock.isLocked)
        .sensoryFeedback(.impact(weight: .light), trigger: lock.isLocked) { _, isLocked in isLocked }
    }
}

private struct ProfileLockFlight: View, Animatable {
    var progress: CGFloat
    let reach: CGFloat
    let slot: CGRect
    let dock: CGRect
    let username: String
    let avatarURL: String?

    @State private var nameWidth: CGFloat = 0

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private var shown: CGFloat { min(progress, reach) }

    static func isInPlace(_ shown: CGFloat) -> Bool {
        abs(shown) < 0.001
    }

    var body: some View {
        let avatarSize = ProfileLockLayout.avatarSize
        let nameSpace = max(0, dock.width - avatarSize - ProfileLockLayout.avatarGap)
        let rowWidth = avatarSize + ProfileLockLayout.avatarGap + min(nameWidth, nameSpace)
        let rowMinX = dock.midX - rowWidth / 2

        ZStack(alignment: .top) {
            TitleLockGlass(height: dock.maxY + 10)
                .opacity(shown)

            name
                .lineLimit(1)
                .frame(width: min(nameWidth, nameSpace))
                .background {
                    name
                        .fixedSize()
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { nameWidth = $0 }
                }
                .opacity(shown)
                .position(
                    x: rowMinX + avatarSize + ProfileLockLayout.avatarGap + min(nameWidth, nameSpace) / 2,
                    y: dock.midY
                )

            ProfileAvatarCircle(url: avatarURL, diameter: between(slot.width, avatarSize), shadowAmount: 1 - shown)
                .opacity(Self.isInPlace(shown) ? 0 : 1)
                .position(x: between(slot.midX, rowMinX + avatarSize / 2), y: between(slot.midY, dock.midY))
        }
    }

    private var name: some View {
        Text("@\(username)")
            .font(.system(size: 16, weight: .heavy))
            .foregroundStyle(.white)
    }

    private func between(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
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
