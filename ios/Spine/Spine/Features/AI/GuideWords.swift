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

/// The warm gold of the light in his eye, for a title he is holding and names in his line.
enum GuideInk {
    static let gold = Color(red: 1.0, green: 0.80, blue: 0.42)
}

/// What is said on one page, as text on the stage with nothing behind it: what they said, small and quiet, and his line under
/// it, said a letter at a time. How big the line is set and how many of its lines show is the stage's to say (`GuideWordsPlan`);
/// a line cut to fit fades out at its last line and a tap opens it whole.
struct GuideWords: View {
    let page: GuidePage
    /// He may begin: he has come down and this is the page on screen.
    let canSpeak: Bool
    /// The titles he holds, for the gold words in his line.
    let titles: [GuideNamedTitle]
    /// What he says in place of the page's own line, while the carousel is on a poster he has a reason for.
    var aside: String?
    /// His line is fading out, to be replaced.
    var isFading = false
    /// The size to set the line in before Dynamic Type, and how many of its lines show, the last fading out when it is cut.
    var baseSize: CGFloat = 20
    var visibleLines: Int?
    var isCut = false
    /// A tap opens the line or closes it again, once it has been said.
    var canExpand = false
    var onToggle: () -> Void = {}
    /// What the page is doing: its letters are coming out, its line is not finished, its line was said.
    var onTalking: (_ key: Int, _ talking: Bool) -> Void
    var onOpen: (_ key: Int, _ open: Bool) -> Void
    var onSpoke: (_ key: Int) -> Void
    var onOpenTitle: (MediaRef) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title3) private var unit: CGFloat = 1
    @State private var typist = GuideTypist()

    static let lineSpacing: CGFloat = 3

    /// What he says now: the carousel's poster in front, or the page's own line.
    private var shownLine: String {
        aside ?? page.line
    }

    private var size: CGFloat {
        baseSize * unit
    }

    /// What decides what the typist is doing.
    private struct Feed: Equatable {
        let line: String
        let isComplete: Bool
        let silent: Bool
        let canSpeak: Bool
    }

    private var feed: Feed {
        // An aside is said out loud each time, even on a page whose own line was said before.
        Feed(
            line: shownLine, isComplete: !page.isPending, silent: (aside == nil && page.spoken) || reduceMotion,
            canSpeak: canSpeak
        )
    }

    var body: some View {
        VStack(spacing: 8) {
            if !page.said.isEmpty {
                Text(page.said)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityLabel("You said, \(page.said)")
            }
            GuideSpokenLine(
                typist: typist, size: size, lines: visibleLines, isCut: isCut, titles: titles,
                matches: GuideTitleNames.matches(in: shownLine, titles: titles), onOpenTitle: onOpenTitle
            )
            .opacity(isFading ? 0 : 1)
            .animation(.easeOut(duration: GuideStageModel.lineFade), value: isFading)
            .accessibilityLabel(shownLine)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            // The first tap while it types finishes the line; one after that opens a line that is cut, or closes it again.
            if typist.isTalking { typist.tap() } else if canExpand { onToggle() }
        }
        .onChange(of: feed, initial: true) { _, feed in
            // Before the line, not as it appears: with Reduce Motion a line that is there from the start is finished by this
            // first update, and his answers wait to hear that it was said.
            typist.onFinish = { [key = page.key] in onSpoke(key) }
            typist.update(line: feed.line, isComplete: feed.isComplete, silent: feed.silent, canSpeak: feed.canSpeak)
        }
        // Back from a page he stopped for, he goes on from where he was.
        .onAppear {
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
}

/// His line on the page that shows, a letter at a time, with the names of the titles he holds in gold. A tap on a name opens
/// that title.
private struct GuideSpokenLine: View {
    let typist: GuideTypist
    let size: CGFloat
    /// How many lines show, or nil for all of them, and whether the last of those fades out.
    let lines: Int?
    let isCut: Bool
    let titles: [GuideNamedTitle]
    /// Where the titles are named in the whole line.
    let matches: [GuideTitleNames.Match]
    var onOpenTitle: (MediaRef) -> Void

    var body: some View {
        Text(attributed)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(.white)
            .tint(GuideInk.gold)
            .multilineTextAlignment(.center)
            .lineSpacing(GuideWords.lineSpacing)
            .textRenderer(GuideTypeRenderer(progress: typist.progress))
            // One line takes another's place whole: in a fade SwiftUI would fly the old letters to the new ones' places.
            .contentTransition(.identity)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: shownHeight, alignment: .top)
            .clipped()
            // A line cut to fit fades out at its last line; it never ends in dots.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    if isCut {
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: lineHeight)
                    }
                }
            }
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

    private var lineHeight: CGFloat {
        UIFont.systemFont(ofSize: size, weight: .medium).lineHeight + GuideWords.lineSpacing
    }

    private var shownHeight: CGFloat? {
        lines.map { CGFloat($0) * lineHeight }
    }

    private var attributed: AttributedString {
        var text = AttributedString(typist.text)
        let page = 0 ..< typist.text.count
        for match in matches {
            let shown = match.range.clamped(to: page)
            guard !shown.isEmpty else { continue }
            let start = text.index(text.startIndex, offsetByCharacters: shown.lowerBound)
            let end = text.index(text.startIndex, offsetByCharacters: shown.upperBound)
            text[start ..< end].foregroundColor = GuideInk.gold
            text[start ..< end].link = URL(string: "spine-title://\(match.title)")
        }
        return text
    }
}
