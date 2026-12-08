import ActivityKit
import CoreText
import SwiftUI
import UIKit
import WidgetKit

/// An import on the Lock Screen and in the Dynamic Island: how many titles have come in out of the file's, and about
/// how long is left.
struct ImportActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ImportActivityAttributes.self) { context in
            ImportLockScreenView(words: ImportActivityWords(attributes: context.attributes, state: context.state))
                .activityBackgroundTint(Color(red: 11 / 255, green: 11 / 255, blue: 10 / 255).opacity(0.88))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let words = ImportActivityWords(attributes: context.attributes, state: context.state)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ImportSourceMark(source: words.source, size: 26)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    SpineMark(size: 20)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(words.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ImportActivityProgress(words: words, numberSize: 34)
                        .padding(.horizontal, 4)
                }
            } compactLeading: {
                ImportSourceMark(source: words.source, size: 20)
            } compactTrailing: {
                ImportRing(words: words)
            } minimal: {
                ImportRing(words: words)
            }
            .keylineTint(.white)
        }
    }
}

/// The Lock Screen's card: the source and where the import stands, the number so far and the bar.
struct ImportLockScreenView: View {
    let words: ImportActivityWords

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ImportSourceMark(source: words.source, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(words.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                    if let detail = words.detail {
                        Text(detail)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.62))
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                SpineMark(size: 18)
            }
            ImportActivityProgress(words: words, numberSize: 44)
        }
        .padding(16)
    }
}

/// The big number with its "of 657 films", and the bar under it. A failed import shows neither.
struct ImportActivityProgress: View {
    let words: ImportActivityWords
    let numberSize: CGFloat

    var body: some View {
        if !words.failed {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    Text(words.matched.formatted())
                        .font(ImportActivityFont.number(size: numberSize))
                        .monospacedDigit()
                        .tracking(-numberSize * 0.03)
                        .foregroundStyle(.white)
                        .contentTransition(.numericText(value: Double(words.matched)))
                    Text(words.ofLine)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
                ImportBar(fraction: words.fraction)
            }
        }
    }
}

struct ImportBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(.white).frame(width: max(6, proxy.size.width * fraction))
            }
        }
        .frame(height: 6)
    }
}

/// The Dynamic Island's small view: a ring that fills as the import goes, then a check (or an exclamation mark).
struct ImportRing: View {
    let words: ImportActivityWords

    var body: some View {
        ZStack {
            if words.done {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
            } else if words.failed {
                Image(systemName: "exclamationmark")
                    .font(.system(size: 12, weight: .bold))
            } else {
                Circle().stroke(.white.opacity(0.25), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: words.fraction)
                    .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .foregroundStyle(.white)
        .frame(width: 18, height: 18)
    }
}

/// The source's own logo, as the app's import pages show it.
struct ImportSourceMark: View {
    let source: String
    let size: CGFloat

    var body: some View {
        Group {
            switch source {
            case "letterboxd":
                Image("RatingLetterboxd").resizable().scaledToFit()
            case "mal_export":
                rounded(Image("RatingMAL").resizable().scaledToFit())
            case "goodreads":
                rounded(Image("RatingGoodreads").resizable().scaledToFit())
            case "margins":
                rounded(Image("MarginsIcon").resizable().scaledToFit())
            case "storygraph":
                rounded(Image("StoryGraphIcon").resizable().scaledToFit())
            default:
                rounded(
                    Text(String(source.prefix(1)).uppercased())
                        .font(.system(size: size * 0.6, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: size, height: size)
                        .background(.white.opacity(0.12))
                )
            }
        }
        .frame(width: size, height: size)
    }

    private func rounded(_ content: some View) -> some View {
        content.clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }
}

struct SpineMark: View {
    let size: CGFloat

    var body: some View {
        Image("TabSpineFilled")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(.white)
    }
}

/// What the activity says for where the import stands.
struct ImportActivityWords {
    let attributes: ImportActivityAttributes
    let state: ImportActivityAttributes.ContentState

    var source: String { attributes.source }
    var matched: Int { state.matched }
    var done: Bool { state.phase == "done" }
    var failed: Bool { state.phase == "failed" }

    var title: String {
        if done { return "\(attributes.sourceName) import done" }
        if failed { return "\(attributes.sourceName) import didn't finish" }
        return "Importing from \(attributes.sourceName)"
    }

    var detail: String? {
        if done { return nil }
        if failed { return "Open Spine to see why." }
        if let minutes = state.minutesLeft { return "Still going – about \(minutes) min left" }
        return state.total > 0 ? "Still going" : "Reading your file"
    }

    /// "of 657 films" while it runs; "films came in" once it's done.
    var ofLine: String {
        if done { return "\(attributes.noun(for: matched)) came in" }
        if state.total > 0 { return "of \(state.total.formatted()) \(attributes.noun(for: state.total))" }
        return attributes.noun(for: matched)
    }

    var fraction: Double {
        if done { return 1 }
        guard state.total > 0 else { return 0 }
        return min(1, max(0, Double(state.matched) / Double(state.total)))
    }
}

/// Inter Tight Black, the app's display face, bundled into this extension too.
enum ImportActivityFont {
    private static let weightAxis = 0x7767_6874 // 'wght'

    static func number(size: CGFloat) -> Font {
        let descriptor = UIFontDescriptor(fontAttributes: [
            .name: "InterTight-Regular",
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [weightAxis: 900],
        ])
        return Font(UIFont(descriptor: descriptor, size: size))
    }
}
