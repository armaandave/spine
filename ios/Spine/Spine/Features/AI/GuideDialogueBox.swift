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

/// The colours of the box: the app's own cream for his words, and the warm gold of the light in his eye for a title he
/// is holding, the way the games colour the one word that matters.
enum GuideInk {
    static let gold = Color(red: 1.0, green: 0.80, blue: 0.42)
}

/// The box his line is said in, low over the type bar, as a game draws its dialogue: what they said small at the top,
/// his line in the middle, and what they can answer along the bottom, all on one surface. Its height is steady, with room
/// for their words, two lines of his and the replies; a third line of his, or a second of theirs, makes it taller (upward,
/// so his line stays where it is) and nothing else does.
struct GuideDialogueBox: View {
    let page: GuidePage?
    /// He may begin: he has come down and this is the page on screen.
    let canSpeak: Bool
    /// The tab is on screen: off it, he stops where he is.
    var isActive = true
    /// Their words show: not while they are still flying up to him.
    var showsWords = true
    let replies: [GuideReply]
    /// The row of answers is drawn: a keyboard being up takes it away.
    var showsReplies = true
    /// This is an older page: the way back down takes the place of the answers.
    let showsLatest: Bool
    /// The titles he holds, for the gold words in his line.
    let titles: [GuideNamedTitle]
    /// What he says in place of the page's own line, while the carousel is on a poster he has a reason for.
    var aside: String?
    /// His line is fading out, to be replaced.
    var isFading = false
    /// How far a finger has pulled the words of the page with this key, down being positive; nil once it is not the page on
    /// screen. They are asked for where they are drawn (`GuideBoxPulled`), not here: a finger is a new place every few
    /// milliseconds, and asked for here each one would measure and lay out the whole box again.
    var pull: (_ key: Int) -> CGFloat? = { _ in 0 }
    /// Which way the page is going: his words slide out and in that way (0: they only fade).
    var direction: CGFloat = 0
    /// A finger is pulling the page: an answer under it is not tapped by that touch.
    var isPulling: () -> Bool = { false }
    /// What the page with this key is doing: its letters are coming out, its line is not finished, its line was said.
    var onTalking: (_ key: Int, _ talking: Bool) -> Void
    var onOpen: (_ key: Int, _ open: Bool) -> Void
    var onSpoke: (_ key: Int) -> Void
    var onReply: (GuideReply) -> Void
    var onLatest: () -> Void
    var onOpenTitle: (MediaRef) -> Void

    @ScaledMetric(relativeTo: .title3) private var size: CGFloat = 20
    @State private var textWidth: CGFloat = 0

    fileprivate static let maxLines = 3
    fileprivate static let lineSpacing: CGFloat = 3
    fileprivate static let sideInset: CGFloat = 18
    /// The answers reach closer to the box's edge than its words do: they are shapes of their own.
    fileprivate static let repliesInset: CGFloat = 10
    fileprivate static let topInset: CGFloat = 12
    /// Their words are set in the label type, as the box draws them; a long message takes two lines and its end is cut.
    fileprivate static let wordsFont = UIFont.systemFont(ofSize: 13, weight: .semibold)
    fileprivate static let maxWordsLines = 2
    fileprivate static let wordsToLine: CGFloat = 6
    fileprivate static let lineToReplies: CGFloat = 4
    fileprivate static let repliesHeight: CGFloat = 44

    private var uiFont: UIFont {
        UIFont.systemFont(ofSize: size, weight: .medium)
    }

    /// Lines the box has room for: two, and a third when his line needs it.
    private var lines: Int {
        guard let page, textWidth > 0 else { return 2 }
        let needed = GuideLinePager.lineCount(of: aside ?? page.line, font: uiFont, width: textWidth)
        return min(max(needed, 2), Self.maxLines)
    }

    private var lineRoom: CGFloat {
        CGFloat(lines) * uiFont.lineHeight.rounded(.up) + CGFloat(lines - 1) * Self.lineSpacing
    }

    /// Lines their words take: one, and a second when they need it. A page of his own (the opening) keeps the one.
    private var wordsLines: Int {
        guard let page, textWidth > 0 else { return 1 }
        let needed = GuideLinePager.lineCount(of: page.said, font: Self.wordsFont, width: textWidth)
        return min(max(needed, 1), Self.maxWordsLines)
    }

    private var wordsRoom: CGFloat {
        (CGFloat(wordsLines) * Self.wordsFont.lineHeight).rounded(.up)
    }

    private var height: CGFloat {
        let replies = showsReplies ? Self.lineToReplies + Self.repliesHeight + 4 : 14
        return Self.topInset + wordsRoom + Self.wordsToLine + lineRoom + replies
    }

    var body: some View {
        ZStack(alignment: .top) {
            if let page {
                GuideDialogueContent(
                    page: page, canSpeak: canSpeak && isActive, showsWords: showsWords, replies: replies,
                    showsReplies: showsReplies, showsLatest: showsLatest, titles: titles, aside: aside, isFading: isFading,
                    size: size, uiFont: uiFont, textWidth: textWidth, lineRoom: lineRoom, wordsLines: wordsLines,
                    wordsRoom: wordsRoom, onTalking: onTalking, onOpen: onOpen, onSpoke: onSpoke, onReply: onReply,
                    onLatest: onLatest, onOpenTitle: onOpenTitle
                )
                .modifier(GuideBoxPulled(key: page.key, pull: pull, isPulling: isPulling))
                // Outside the pull, so a page that leaves takes its own along.
                .id(page.key)
                .transition(.guidePage(direction: direction))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .top)
        // His words slide through the box, out of it where the finger takes them, never over what is around it. A little
        // room under it is left for the mark that sits on its bottom edge.
        .mask {
            RoundedRectangle(cornerRadius: HomeFeedSpec.railRadius, style: .continuous).padding(.bottom, -8)
        }
        .background { GuideBoxSurface() }
        // Until the first page is in and he has come down to say it, there is no box to see.
        .opacity(page == nil || !canSpeak ? 0 : 1)
        .animation(.easeOut(duration: 0.25), value: canSpeak)
        .animation(direction == 0 ? .easeOut(duration: 0.2) : .smooth(duration: 0.32), value: page?.key)
        .animation(.smooth(duration: GuideRide.period), value: height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            // A little less than the text has, so a line the pager keeps in three never takes four.
            textWidth = $0 - 2 * Self.sideInset - 4
        }
    }
}

/// His words follow the finger that pulls the page, and dim as they go. A page that has gone keeps where it was let go while
/// it slides out, and is not tapped; the pull it follows is its own, not the next page's.
private struct GuideBoxPulled: ViewModifier {
    let key: Int
    let pull: (_ key: Int) -> CGFloat?
    let isPulling: () -> Bool

    /// Where the words were when the page they belong to went.
    @State private var lastPull: CGFloat = 0

    func body(content: Content) -> some View {
        let live = pull(key)
        let shown = live ?? lastPull
        content
            .offset(y: shown)
            .opacity(1 - Double(min(abs(shown), 80)) / 160)
            .disabled(live == nil || isPulling())
            .onChange(of: live) { _, now in
                if let now { lastPull = now }
            }
    }
}

/// His words going out one way and the next page's coming in from the other, as a page is pulled.
private struct GuideSlide: ViewModifier {
    var offset: CGFloat
    var opacity: Double

    func body(content: Content) -> some View {
        content.offset(y: offset).opacity(opacity)
    }
}

extension AnyTransition {
    /// `direction` is the way the page goes, 1 for down: the words that leave go that way and the ones that come in start
    /// from the other side. With none they cross-fade.
    static func guidePage(direction: CGFloat) -> AnyTransition {
        guard direction != 0 else { return .opacity }
        let rest = GuideSlide(offset: 0, opacity: 1)
        return .asymmetric(
            insertion: .modifier(active: GuideSlide(offset: -direction * 56, opacity: 0), identity: rest),
            removal: .modifier(active: GuideSlide(offset: direction * 56, opacity: 0), identity: rest)
        )
    }
}

/// The surface: the quiet glass of Home's rails, a faint fill and a half-point ring, darker so it recedes. No bright edge.
private struct GuideBoxSurface: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HomeFeedSpec.railRadius, style: .continuous)
        shape
            .fill(Color.white.opacity(0.045))
            .overlay { shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5) }
            .allowsHitTesting(false)
    }
}

/// What is in the box for one page: their words, his line, said a letter at a time, and the answers. A line too long for
/// the box waits behind a small "more" mark at the bottom edge until a tap goes on.
private struct GuideDialogueContent: View {
    let page: GuidePage
    let canSpeak: Bool
    let showsWords: Bool
    let replies: [GuideReply]
    let showsReplies: Bool
    let showsLatest: Bool
    let titles: [GuideNamedTitle]
    let aside: String?
    let isFading: Bool
    let size: CGFloat
    let uiFont: UIFont
    let textWidth: CGFloat
    let lineRoom: CGFloat
    let wordsLines: Int
    let wordsRoom: CGFloat
    var onTalking: (_ key: Int, _ talking: Bool) -> Void
    var onOpen: (_ key: Int, _ open: Bool) -> Void
    var onSpoke: (_ key: Int) -> Void
    var onReply: (GuideReply) -> Void
    var onLatest: () -> Void
    var onOpenTitle: (MediaRef) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var typist = GuideTypist()

    /// What decides what the typist is doing.
    private struct Feed: Equatable {
        let line: String
        let isComplete: Bool
        let silent: Bool
        let canSpeak: Bool
        let width: CGFloat
        let size: CGFloat
    }

    /// What he says now: the carousel's poster in front, or the page's own line.
    private var shownLine: String {
        aside ?? page.line
    }

    private var feed: Feed {
        // An aside is said out loud each time, even on a page whose own line was said before.
        Feed(
            line: shownLine, isComplete: !page.isPending, silent: (aside == nil && page.spoken) || reduceMotion,
            canSpeak: canSpeak, width: textWidth, size: size
        )
    }

    var body: some View {
        // A page of theirs that said nothing (the opening) gives his line the room their words would have had.
        let hasWords = !page.said.isEmpty
        VStack(spacing: 0) {
            if hasWords {
                theirWords
                    .padding(.horizontal, GuideDialogueBox.sideInset)
                    .padding(.top, GuideDialogueBox.topInset)
            }
            GuideSpokenLine(
                typist: typist, size: size, titles: titles,
                matches: GuideTitleNames.matches(in: shownLine, titles: titles), onOpenTitle: onOpenTitle
            )
            .opacity(isFading ? 0 : 1)
            .animation(.easeOut(duration: GuideStageModel.lineFade), value: isFading)
            .frame(height: lineRoom + (hasWords ? 0 : wordsRoom + GuideDialogueBox.wordsToLine))
            .padding(.horizontal, GuideDialogueBox.sideInset)
            .padding(.top, hasWords ? GuideDialogueBox.wordsToLine : GuideDialogueBox.topInset)
            .accessibilityLabel(shownLine)
            .accessibilitySortPriority(3)
            if showsReplies {
                GuideBoxReplies(replies: replies, showsLatest: showsLatest, onReply: onReply, onLatest: onLatest)
                    .padding(.horizontal, GuideDialogueBox.repliesInset)
                    .padding(.top, GuideDialogueBox.lineToReplies)
                    .accessibilitySortPriority(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture { typist.tap() }
        .overlay(alignment: .bottom) {
            if typist.isWaitingForTap {
                GuideMoreMark()
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: typist.isWaitingForTap)
        .onChange(of: feed, initial: true) { _, feed in
            // Before the line, not as the box appears: with Reduce Motion a line that is there from the start is finished by
            // this first update, and his answers wait to hear that it was said.
            typist.onWord = { GuideHaptics.word() }
            typist.onFinish = { [key = page.key] in onSpoke(key) }
            typist.configure(font: uiFont, width: feed.width, maxLines: 3)
            typist.update(line: feed.line, isComplete: feed.isComplete, silent: feed.silent, canSpeak: feed.canSpeak)
        }
        .onChange(of: typist.isTalking, initial: true) { _, talking in onTalking(page.key, talking) }
        // What he says about a poster is no unfinished line: his answers stay where they are while it comes out.
        .onChange(of: typist.isOpen && aside == nil, initial: true) { _, open in onOpen(page.key, open) }
        .onDisappear {
            typist.stop()
            onTalking(page.key, false)
        }
    }

    /// Until he says something their words stand where his line will be, so the box is never empty; then they make way.
    private var theirWords: some View {
        let isWaiting = page.isPending && page.line.isEmpty
        return Text(page.said)
            .font(HomePlastinate.Text.label)
            .foregroundStyle(isWaiting ? HomePlastinate.Ink.ink2 : HomePlastinate.Ink.ink3)
            .multilineTextAlignment(.center)
            .lineLimit(wordsLines)
            .truncationMode(.tail)
            .frame(height: wordsRoom)
            .opacity(page.said.isEmpty || !showsWords ? 0 : 1)
            .animation(.easeOut(duration: 0.3), value: showsWords)
            .offset(y: isWaiting ? (wordsRoom + lineRoom) / 2 + GuideDialogueBox.wordsToLine : 0)
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: isWaiting)
            .accessibilityLabel(page.said.isEmpty ? "" : "You said, \(page.said)")
            .accessibilityHidden(page.said.isEmpty || !showsWords)
            .accessibilitySortPriority(4)
    }
}

/// His line on the page that shows, a letter at a time, with the names of the titles he holds in gold. A tap on a name
/// opens that title.
private struct GuideSpokenLine: View {
    let typist: GuideTypist
    let size: CGFloat
    let titles: [GuideNamedTitle]
    /// Where the titles are named in the whole line.
    let matches: [GuideTitleNames.Match]
    var onOpenTitle: (MediaRef) -> Void

    var body: some View {
        Text(attributed)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(HomePlastinate.Ink.bone)
            .tint(GuideInk.gold)
            .multilineTextAlignment(.center)
            .lineSpacing(GuideDialogueBox.lineSpacing)
            .textRenderer(GuideTypeRenderer(progress: typist.progress))
            // One line takes another's place whole: in a fade SwiftUI would fly the old letters to the new ones' places.
            .contentTransition(.identity)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "spine-title", let host = url.host, let index = Int(host), titles.indices.contains(index)
                else { return .discarded }
                onOpenTitle(titles[index].ref)
                return .handled
            })
            .accessibilityActions {
                ForEach(Array(Set(matches.map(\.title))).sorted(), id: \.self) { index in
                    Button("Open \(titles[index].name)") { onOpenTitle(titles[index].ref) }
                }
            }
    }

    private var attributed: AttributedString {
        var text = AttributedString(typist.pageText)
        let page = typist.pageRange
        for match in matches {
            let shown = match.range.clamped(to: page)
            guard !shown.isEmpty else { continue }
            let start = text.index(text.startIndex, offsetByCharacters: shown.lowerBound - page.lowerBound)
            let end = text.index(text.startIndex, offsetByCharacters: shown.upperBound - page.lowerBound)
            text[start ..< end].foregroundColor = GuideInk.gold
            text[start ..< end].link = URL(string: "spine-title://\(match.title)")
        }
        return text
    }
}

/// The small mark on the box's bottom edge under a full page of a long line: a tap goes on. It bobs slowly, as in the
/// games.
private struct GuideMoreMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(HomePlastinate.Ink.ink2)
            .phaseAnimator(reduceMotion ? [0.0] : [0.0, 3.0]) { view, bob in
                view.offset(y: bob)
            } animation: { _ in
                .easeInOut(duration: 0.8)
            }
            .offset(y: 3)
            .accessibilityHidden(true)
    }
}

// MARK: - Replies

/// What they can answer, along the bottom of the box: up to three quiet pills that hug their words, centred as a group and
/// never stretched, each with a 44 pt hit area. When three don't fit side by side the first two show, and when two don't,
/// the first: a pill is never cut. On an older page the way back down takes their place.
private struct GuideBoxReplies: View {
    let replies: [GuideReply]
    /// This is an older page: show the way back down instead.
    let showsLatest: Bool
    var onReply: (GuideReply) -> Void
    var onLatest: () -> Void

    private static let spacing: CGFloat = 6

    /// What the shown set is, so a new set replaces the old one as a whole.
    private var signature: String {
        showsLatest ? "latest" : replies.map(\.text).joined(separator: "|")
    }

    var body: some View {
        ZStack {
            if showsLatest {
                GuideReplyButton(text: "latest", systemImage: "chevron.down", index: 0, action: onLatest)
                    .id(signature)
                    .transition(.opacity)
            } else if !replies.isEmpty {
                ViewThatFits(in: .horizontal) {
                    row(3)
                    row(2)
                    row(1)
                }
                .id(signature)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: GuideDialogueBox.repliesHeight)
        .animation(.easeOut(duration: 0.2), value: signature)
    }

    /// The first `count` answers side by side.
    private func row(_ count: Int) -> some View {
        HStack(spacing: Self.spacing) {
            ForEach(Array(replies.prefix(count).enumerated()), id: \.offset) { index, reply in
                GuideReplyButton(text: reply.text, systemImage: nil, index: index) { onReply(reply) }
            }
        }
    }
}

/// One answer: a quiet pill in the app's label weight, in a 44 pt hit area. It rises in a moment after the one before it.
private struct GuideReplyButton: View {
    let text: String
    let systemImage: String?
    let index: Int
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .bold))
                }
                Text(text)
                    .lineLimit(1)
            }
            .font(HomePlastinate.Text.label)
        }
        .buttonStyle(GuidePillButtonStyle())
        .opacity(arrived ? 1 : 0)
        .offset(y: arrived || reduceMotion ? 0 : 6)
        .onAppear {
            withAnimation(.smooth(duration: 0.35).delay(reduceMotion ? 0 : Double(index) * 0.06)) { arrived = true }
        }
    }
}

/// The quiet pill: a faint fill and a half-point ring, 32 pt tall inside a 44 pt hit area.
private struct GuidePillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .foregroundStyle(HomePlastinate.Ink.bone.opacity(pressed ? 0.6 : 1))
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background {
                Capsule()
                    .fill(Color.white.opacity(pressed ? 0.16 : 0.07))
                    .overlay { Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5) }
            }
            .frame(minWidth: 44, minHeight: GuideDialogueBox.repliesHeight)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: pressed)
    }
}
