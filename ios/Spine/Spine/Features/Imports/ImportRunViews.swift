import SwiftUI

enum ImportPalette {
    static let page = Color(red: 11 / 255, green: 11 / 255, blue: 10 / 255)
}

/// A poster on the import screens: a still frame with a hairline, nothing else.
struct ImportPoster: View {
    let url: URL?
    var cornerRadius: CGFloat = 6

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        // The picture fills an overlay, so a cover that isn't 2:3 stays inside its place.
        Color.clear
            .overlay {
                SpineAsyncImage(url: url, thumbnailSize: CGSize(width: 180, height: 270)) { phase in
                    if case let .success(image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.06)
                    }
                }
            }
            .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}

/// The import's big number, rolling as it changes.
struct ImportBigNumber: View {
    let value: Int
    var size: CGFloat = 96

    var body: some View {
        Text(value.formatted())
            .font(HomePlastinate.Display.font(size: size))
            .monospacedDigit()
            .tracking(-size * 0.03)
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .contentTransition(.numericText(value: Double(value)))
            .animation(.snappy(duration: 0.5), value: value)
    }
}

/// A hairline that fills as the import goes.
struct ImportProgressLine: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.14))
                Rectangle().fill(.white).frame(width: proxy.size.width * fraction)
            }
        }
        .frame(height: 1)
        .animation(.easeOut(duration: 0.6), value: fraction)
        .accessibilityHidden(true)
    }
}

/// Posters landing in rows of four as the server finds their titles: the newest row fills at the bottom and the rows
/// above it move up under the fade. Rows never reshuffle: each poster keeps the place it came in at, even after it
/// drops off the front of the server's list, and a title found without a picture takes no place.
struct ImportPosterLanding: View {
    /// The server's newest posters, in the order their titles were found.
    let posters: [URL]

    /// Every poster shown so far, in the order it came in: its place here is its place on the wall.
    @State private var placed: [URL]
    @State private var seen: Set<URL>

    private let columns = 4
    private let spacing: CGFloat = 8
    private let inset: CGFloat = 18

    init(posters: [URL]) {
        self.posters = posters
        var seen = Set<URL>()
        _placed = State(initialValue: posters.filter { seen.insert($0).inserted })
        _seen = State(initialValue: seen)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = (proxy.size.width - inset * 2 - spacing * CGFloat(columns - 1)) / CGFloat(columns)
            let height = width * 1.5
            let count = placed.count
            let landingRow = count / columns
            let rowsShown = Int(proxy.size.height / (height + spacing)) + 2
            let first = max(0, (landingRow - rowsShown + 1) * columns)

            ZStack(alignment: .topLeading) {
                ForEach(openSlots(count: count), id: \.self) { column in
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(.white.opacity(0.1), lineWidth: 1)
                        .frame(width: width, height: height)
                        .offset(
                            x: inset + CGFloat(column) * (width + spacing),
                            y: proxy.size.height - (height + spacing)
                        )
                }
                ForEach(first..<count, id: \.self) { index in
                    let row = index / columns
                    ImportPoster(url: placed[index])
                        .frame(width: width, height: height)
                        .offset(
                            x: inset + CGFloat(index % columns) * (width + spacing),
                            y: proxy.size.height - CGFloat(landingRow - row + 1) * (height + spacing)
                        )
                        .transition(
                            .asymmetric(
                                insertion: .offset(y: 36).combined(with: .scale(scale: 0.86)).combined(with: .opacity),
                                removal: .opacity
                            )
                        )
                }
            }
            .animation(.spring(duration: 0.7, bounce: 0.18), value: count)
        }
        .onChange(of: posters) { _, newest in
            var seenNow = seen
            var placedNow = placed
            for url in newest where seenNow.insert(url).inserted {
                placedNow.append(url)
            }
            seen = seenNow
            placed = placedNow
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.1), location: 0.08),
                    .init(color: .black, location: 0.36),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .clipped()
        .accessibilityHidden(true)
    }

    /// The landing row's empty places, still waiting for a poster.
    private func openSlots(count: Int) -> [Int] {
        let filled = count % columns
        guard filled > 0 else { return [] }
        return Array(filled..<columns)
    }
}

/// While an import runs: posters landing, the number of titles found so far out of the file's, and the promise of a
/// notification.
struct ImportingContent: View {
    let source: ImportSourceKind
    let matched: Int
    let total: Int?
    let posters: [URL]
    /// The line under the number while there's no total yet ("Uploading letterboxd.zip").
    let status: String?
    /// Overrides the line's fill (the upload's own progress).
    var fraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ImportPosterLanding(posters: posters)
                .frame(maxHeight: .infinity)

            HStack(alignment: .lastTextBaseline, spacing: 10) {
                ImportBigNumber(value: matched)
                Text(ofLine)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .padding(.bottom, 8)
            }
            .padding(.horizontal, 14)
            .accessibilityElement(children: .combine)

            ImportProgressLine(fraction: fraction ?? ImportProgressMath.fraction(matched: matched, total: total))
                .padding(.horizontal, 18)
                .padding(.top, 12)

            Label {
                Text(status ?? "You can leave. You'll get a notification when it's done.")
            } icon: {
                Image(systemName: status == nil ? "bell.badge.fill" : "arrow.up.circle.fill")
            }
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.62))
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 28)
        }
    }

    private var ofLine: String {
        if let total, total > 0 {
            return "of \(total.formatted()) \(source.noun(total))"
        }
        return source.noun(matched)
    }
}

/// A wall of what came in, newest first, filling the top of the Done screen edge to edge: up to four rows of six.
struct ImportPosterWall: View {
    let posters: [URL]

    var body: some View {
        let shown = Array(posters.suffix(24).reversed())
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 6), spacing: 2) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, url in
                ImportPoster(url: url, cornerRadius: 3)
                    .aspectRatio(2 / 3, contentMode: .fit)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A title the import couldn't find, and what's waiting on it. Search opens Choose Film; once a title is chosen it
/// shows here with a check, and tapping changes it.
struct ImportCheckRow: View {
    let source: ImportSourceKind
    let entry: ImportUnmatched
    let isSaving: Bool
    let onSearch: () -> Void

    var body: some View {
        Button(action: onSearch) {
            HStack(spacing: 12) {
                poster
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.resolved?.title ?? entry.title)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(detail)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }
                Spacer(minLength: 10)
                accessory
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!entry.canResolve || isSaving)
        .accessibilityLabel(accessibilityText)
    }

    private var poster: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return ZStack {
            shape.fill(.white.opacity(0.08))
            Image(systemName: entry.mediaType == "book" ? "book.closed.fill" : "film.fill")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.4))
            if let url = entry.resolved?.displayPosterURL.flatMap(URL.init(string:)) {
                ImportPoster(url: url, cornerRadius: 5)
                    .transition(.opacity)
            }
        }
        .frame(width: 36, height: 54)
    }

    @ViewBuilder
    private var accessory: some View {
        if isSaving {
            ProgressView()
                .frame(width: 34, height: 34)
        } else if entry.resolved != nil {
            Image(systemName: "checkmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Color.green, in: Circle())
                .transition(.scale.combined(with: .opacity))
        } else if entry.canResolve {
            Label("Search", systemImage: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .glassEffect(.regular, in: .capsule)
        }
    }

    private var detail: String {
        // Once chosen, the row says what it was put on, as Search said it ("Andrei Tarkovsky · 1979").
        if let resolved = entry.resolved {
            let maker = SearchRowText.credits(resolved.madeBy).first.map { $0.more > 0 ? "\($0.name) +\($0.more)" : $0.name }
            let chosen = [maker, SearchRowText.year(of: resolved)].compactMap { $0 }
            if !chosen.isEmpty { return chosen.joined(separator: " · ") }
        }
        var parts: [String] = []
        if let author = entry.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            parts.append(author)
        } else if let year = entry.year {
            parts.append(String(year))
        }
        let carried = ImportCountKind.carriedLine(entry.carries)
        if !carried.isEmpty { parts.append(carried) }
        if !entry.canResolve { parts.append("Couldn't be found") }
        return parts.joined(separator: " · ")
    }

    private var accessibilityText: String {
        if let resolved = entry.resolved {
            return "\(entry.title), put on \(resolved.title). \(detail). Tap to change."
        }
        return "\(entry.title), \(detail)" + (entry.canResolve ? ". Search" : "")
    }
}
