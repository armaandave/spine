import SwiftUI
import UIKit

/// Draws a line with only the first part of it showing, a letter fading in after the last: the line is laid out whole
/// from the start, so nothing moves while he speaks.
struct GuideTypeRenderer: TextRenderer {
    /// How much of the line shows, 0 to 1.
    var progress: Double

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let slices = layout.flatMap { $0 }.flatMap { $0 }
        let shown = progress * Double(slices.count)
        for (index, slice) in slices.enumerated() {
            let opacity = min(max(shown - Double(index), 0), 1)
            guard opacity > 0 else { break }
            var layer = context
            layer.opacity = opacity
            layer.draw(slice, options: .disablesSubpixelQuantization)
        }
    }
}

/// The dialogue of one page: what they said, small and dim, and his line, said a letter at a time. A line that is too
/// long for the box waits behind a small "more" mark until a tap goes on.
struct GuideDialogueView: View {
    let page: GuidePage
    /// He may begin: he has come down and this is the page on screen.
    let canSpeak: Bool
    /// Their words show: not while they are still flying up to him.
    var showsWords = true
    /// The dialogue sits in a glass panel (a way to look at it) instead of straight on the dark.
    var inPanel = false
    var onTalking: (Bool) -> Void
    var onOpen: (Bool) -> Void
    var onSpoke: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title3) private var size: CGFloat = 20
    @State private var typist = GuideTypist()
    @State private var width: CGFloat = 0

    private static let maxLines = 3
    private static let lineSpacing: CGFloat = 3
    private static let sideMargin: CGFloat = 28

    private var uiFont: UIFont {
        UIFont.systemFont(ofSize: size, weight: .medium)
    }

    /// What decides what the typist is doing.
    private struct Feed: Equatable {
        let line: String
        let isComplete: Bool
        let silent: Bool
        let canSpeak: Bool
        let width: CGFloat
        let size: CGFloat
    }

    private var feed: Feed {
        Feed(
            line: page.line, isComplete: !page.isPending, silent: page.spoken || reduceMotion, canSpeak: canSpeak,
            width: width, size: size
        )
    }

    /// Three lines of his, so the room above never changes with how much he says.
    private var lineBoxHeight: CGFloat {
        CGFloat(Self.maxLines) * uiFont.lineHeight.rounded(.up) + CGFloat(Self.maxLines - 1) * Self.lineSpacing
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .frame(height: 22 + lineBoxHeight + (inPanel ? 28 : 0), alignment: .bottom)
            .contentShape(Rectangle())
            .onTapGesture { typist.tap() }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                // A little less than the text has, so a line the pager keeps in three never takes four.
                width = $0 - 2 * Self.sideMargin - (inPanel ? 24 : 0) - 4
            }
            .onChange(of: feed, initial: true) { _, feed in
                typist.configure(font: uiFont, width: feed.width, maxLines: Self.maxLines)
                typist.update(line: feed.line, isComplete: feed.isComplete, silent: feed.silent, canSpeak: feed.canSpeak)
            }
            .onChange(of: typist.isTalking, initial: true) { _, talking in onTalking(talking) }
            .onChange(of: typist.isOpen, initial: true) { _, open in onOpen(open) }
            .onAppear {
                typist.onWord = { GuideHaptics.word() }
                typist.onFinish = { onSpoke() }
            }
            .onDisappear {
                typist.stop()
                onTalking(false)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(page.line)
            .accessibilityAddTraits(.isStaticText)
    }

    @ViewBuilder
    private var content: some View {
        let stack = VStack(spacing: 6) {
            Text(page.said)
                .font(HomePlastinate.Text.label)
                .foregroundStyle(HomePlastinate.Ink.ink3)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: 16)
                .opacity(page.said.isEmpty || !showsWords ? 0 : 1)
                .animation(.easeOut(duration: 0.3), value: showsWords)
            line
        }
        .padding(.horizontal, Self.sideMargin)
        if inPanel {
            stack
                .padding(.vertical, 14)
                .glassEffect(.regular, in: .rect(cornerRadius: 26))
                .padding(.horizontal, 12)
        } else {
            stack
        }
    }

    private var line: some View {
        Text(typist.pageText)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(HomePlastinate.Ink.bone)
            .multilineTextAlignment(.center)
            .lineSpacing(Self.lineSpacing)
            .textRenderer(GuideTypeRenderer(progress: typist.progress))
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .overlay(alignment: .bottomTrailing) {
                if typist.isWaitingForTap {
                    MoreMark()
                        .offset(x: 18, y: 18)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: typist.isWaitingForTap)
    }
}

/// The small mark under a full page of a long line: a tap goes on.
private struct MoreMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(HomePlastinate.Ink.ink2)
            .phaseAnimator(reduceMotion ? [1.0] : [0.35, 1.0]) { view, opacity in
                view.opacity(opacity)
            } animation: { _ in
                .easeInOut(duration: 0.55)
            }
            .accessibilityHidden(true)
    }
}
