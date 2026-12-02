import SwiftUI

/// The search field, with the media type picker under it when `showsMediaLens` is on. The field is a Liquid Glass
/// capsule with only the magnifier and the words in it; while searching a round glass ✕ slides out of the field to
/// leave the search (it also clears what was typed).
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
    /// A search is on its way: a thin rainbow runs around the field's edge until it lands.
    var isLoading = false
    /// The ✕ beside the field: the keyboard goes away, what was typed is cleared, and the page may leave searching.
    var onDismiss: () -> Void = {}
    var onFocusChange: (Bool) -> Void = { _ in }
    var focusRequest: Int = 0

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

                if isSearching {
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
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("field", in: glass)
        // On top of the glass, which would otherwise wash it out.
        .overlay { SearchLoadingRing(isActive: isLoading) }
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

/// A hairline of color that turns around the search field while results are on their way, with a soft glow of the
/// same colors under it. It fades in and out, so an instant answer barely shows it. With Reduce Motion it holds still.
private struct SearchLoadingRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isActive: Bool

    /// One turn every 2.4 seconds.
    private static let degreesPerSecond = 150.0
    private static let colors: [Color] = [
        Color(red: 1.0, green: 0.38, blue: 0.62),
        Color(red: 1.0, green: 0.62, blue: 0.28),
        Color(red: 1.0, green: 0.87, blue: 0.38),
        Color(red: 0.38, green: 0.9, blue: 0.62),
        Color(red: 0.32, green: 0.76, blue: 1.0),
        Color(red: 0.5, green: 0.47, blue: 1.0),
        Color(red: 0.86, green: 0.42, blue: 1.0),
        Color(red: 1.0, green: 0.38, blue: 0.62),
    ]

    var body: some View {
        TimelineView(.animation(paused: !isActive || reduceMotion)) { context in
            // Kept within one turn: the raw clock in degrees is too big for the gradient to stay exact.
            let turn = Angle.degrees(
                (context.date.timeIntervalSinceReferenceDate * Self.degreesPerSecond).truncatingRemainder(dividingBy: 360)
            )
            let colors = AngularGradient(
                colors: Self.colors,
                center: .center,
                startAngle: turn,
                endAngle: turn + .degrees(360)
            )
            ZStack {
                Capsule()
                    .strokeBorder(colors, lineWidth: 4)
                    .blur(radius: 7)
                    .opacity(0.85)
                Capsule()
                    .strokeBorder(colors, lineWidth: 1.5)
            }
        }
        .opacity(isActive ? 1 : 0)
        .animation(.easeInOut(duration: isActive ? 0.25 : 0.45), value: isActive)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
