import SwiftUI

/// The search field, with the media type picker under it when `showsMediaLens` is on. The field is a Liquid Glass
/// capsule with only the magnifier and the words in it; a clear button shows once something is typed, and while
/// searching a round glass ✕ slides out of the field to leave the search.
struct MediaSearchBar: View {
    @FocusState private var isFocused: Bool
    @Namespace private var glass
    @Binding var text: String
    @Binding var selectedMediaType: String
    let availableTypes: [String]
    var placeholderPrefix = "Search"
    var horizontalPadding: CGFloat = 16
    var showsMediaLens = true
    let onLensSelect: (String) -> Void
    let onSearch: (String) -> Void
    let onClear: () -> Void
    /// The page is still searching (showing Recently opened or results), so the ✕ stays out with the keyboard down
    /// and nothing typed.
    var isActive = false
    /// A search is out: a glint runs round the field's edge.
    var isLoading = false
    /// The types whose titles are in, while a search of all of them fills (`MediaTypeBar`).
    var loadedTypes: Set<String>?
    /// Off for a picker that opens already searching for one title: its Cancel is the way out.
    var showsDismiss = true
    /// The ✕ beside the field: the keyboard goes away, what was typed is cleared, and the page may leave searching.
    var onDismiss: () -> Void = {}
    var onFocusChange: (Bool) -> Void = { _ in }
    var focusRequest: Int = 0
    /// Scans a book, from a button at the end of the field; nil for none.
    var onScan: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            searchRow
                .padding(.horizontal, horizontalPadding)
                .padding(.top, 2)
                .padding(.bottom, 5)

            if showsMediaLens {
                MediaTypeBar(
                    selectedType: $selectedMediaType,
                    availableTypes: availableTypes,
                    loadedTypes: loadedTypes,
                    onSelect: onLensSelect
                )
                .padding(.horizontal, horizontalPadding)
                .padding(.top, 5)
                .padding(.bottom, 8)
            }
        }
        .onChange(of: isFocused) { _, focused in
            onFocusChange(focused)
        }
        .onChange(of: focusRequest) {
            Task { @MainActor in
                await Task.yield()
                isFocused = true
            }
        }
    }

    /// Typing, something typed, or the page still showing a search.
    private var isSearching: Bool {
        isFocused || isActive || !text.isEmpty
    }

    private var searchRow: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                field

                if isSearching && showsDismiss {
                    Button(action: dismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID("close", in: glass)
                    .accessibilityLabel("Close search")
                }
            }
        }
        // Over the container, since glass covers what's drawn inside it, and only as far as the round ✕.
        .overlay {
            ZStack {
                if isLoading {
                    SearchGlint()
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: isLoading)
            .padding(.trailing, isSearching && showsDismiss ? 52 : 0)
        }
        .animation(.smooth(duration: 0.35), value: isSearching)
        // The pages it sits on are dark; light glass would wash out the white words.
        .environment(\.colorScheme, .dark)
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            TextField(searchPlaceholder, text: $text)
                .focused($isFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit(performSearch)

            if !text.isEmpty {
                Button(action: clear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }

            if let onScan {
                Button(action: onScan) {
                    Image(systemName: "barcode.viewfinder")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Scan book")
                .accessibilityIdentifier("search.scan")
                .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: onScan == nil)
        .padding(.leading, 14)
        .padding(.trailing, text.isEmpty && onScan == nil ? 14 : 8)
        .frame(minHeight: 44)
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("field", in: glass)
    }

    private var searchPlaceholder: String {
        "\(placeholderPrefix) \(MediaTypeTheme.theme(for: selectedMediaType).displayName.lowercased())"
    }

    private func performSearch() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSearch(trimmed)
    }

    private func clear() {
        text = ""
        onClear()
    }

    private func dismiss() {
        isFocused = false
        if !text.isEmpty {
            clear()
        }
        onDismiss()
    }
}

/// A glint running round the search field's edge while a search is out: one thin white line with a long, fading tail.
private struct SearchGlint: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When it set off, so it always leaves from the same place.
    @State private var start = Date.now

    private static let lap: TimeInterval = 2.4
    /// How far it reaches behind its brightest point and ahead of it, as parts of the edge.
    private static let tail = 0.34
    private static let nose = 0.04
    private static let strokes = 48

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            Canvas { context, size in
                let edge = Capsule().path(in: CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5))
                guard !reduceMotion else {
                    context.stroke(edge, with: .color(.white.opacity(0.3)), lineWidth: 1)
                    return
                }
                // A capsule's edge starts at its right end and runs clockwise: half way round is the left end.
                let head = (0.5 + timeline.date.timeIntervalSince(start) / Self.lap).truncatingRemainder(dividingBy: 1)
                // Faint strokes, each a little longer than the last, add up to the brightest point.
                for stroke in 1 ... Self.strokes {
                    let reach = pow(Double(stroke) / Double(Self.strokes), 1.6)
                    let piece = edge.stretch(from: head - Self.tail * reach, to: head + Self.nose * reach)
                    context.stroke(piece, with: .color(.white.opacity(0.03)), lineWidth: 1)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private extension Path {
    /// The part of a closed path between two places on it, as fractions of its length. It may cross the path's start.
    func stretch(from: Double, to: Double) -> Path {
        var part = trimmedPath(from: max(from, 0), to: min(to, 1))
        if from < 0 { part.addPath(trimmedPath(from: from + 1, to: 1)) }
        if to > 1 { part.addPath(trimmedPath(from: 0, to: to - 1)) }
        return part
    }
}
