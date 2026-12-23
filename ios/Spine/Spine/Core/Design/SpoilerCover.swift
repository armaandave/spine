import SwiftUI

/// The logs whose spoilers were shown this app session, by diary entry id, and the progress notes (`id(progress:)`).
/// Showing a log's spoilers anywhere (Home, its page, a title's friends or reviews) shows them everywhere else too, until
/// the app quits.
@MainActor
@Observable
final class SpoilerReveals {
    static let shared = SpoilerReveals()

    private var ids: Set<Int> = []

    /// A progress note's id here: below zero, where no log's is.
    nonisolated static func id(progress: Int) -> Int { -progress }

    func isRevealed(_ id: Int?) -> Bool {
        id.map(ids.contains) ?? false
    }

    func reveal(_ id: Int?) {
        if let id { ids.insert(id) }
    }

    /// Signing out forgets them, so the next account starts with every spoiler blurred.
    func clear() {
        ids = []
    }
}

/// Words marked as spoilers: blurred, with "Contains spoilers. Tap to view." in italics over them, until a tap clears
/// them. The tap shows the log's spoilers everywhere (`SpoilerReveals`).
struct SpoilerCover<Content: View>: View {
    /// The log the words belong to.
    let entryId: Int?
    /// Whether the words are marked as spoilers. The viewer's own never are.
    let isMarked: Bool
    var blur: CGFloat = 6
    var fontSize: CGFloat = 13
    /// Where the italic line sits over the blurred words.
    var alignment: Alignment = .topLeading
    @ViewBuilder let content: Content

    /// A log without an id (none in practice) still clears when tapped.
    @State private var revealedHere = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let covered = isMarked && !revealedHere && !SpoilerReveals.shared.isRevealed(entryId)
        content
            .blur(radius: covered ? blur : 0)
            .opacity(covered ? 0.5 : 1)
            .allowsHitTesting(!covered)
            .accessibilityHidden(covered)
            .overlay(alignment: alignment) {
                if covered {
                    Button(action: reveal) {
                        Text("Contains spoilers. Tap to view.")
                            .font(.system(size: fontSize, weight: .medium).italic())
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                    .accessibilityLabel("Contains spoilers")
                    .accessibilityHint("Shows the spoilers")
                }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: revealedHere) { _, revealed in revealed }
    }

    private func reveal() {
        withAnimation(.easeOut(duration: reduceMotion ? 0.1 : 0.35)) {
            revealedHere = true
            SpoilerReveals.shared.reveal(entryId)
        }
    }
}
