import SwiftUI

/// The list editor's background, made of the list: its first four posters (or photos) blurred side by side into
/// one wash, strongest at the top and faintly tinted to the bottom, as the log sheet's `LogBackdrop` is made of
/// its title. An empty list starts as a soft neutral glow, and each new title's colors fade in as it's added.
/// The blur is baked into each cached image, so nothing is re-blurred while the form scrolls or the keyboard
/// moves. Put it in `.background`, never in a ZStack beside the page (see `LogBackdrop`).
struct ListComposerGround: View {
    /// Up to four picture URLs, in the list's order.
    let urls: [String]

    var body: some View {
        ZStack(alignment: .top) {
            SpinePalette.pageBackground

            RadialGradient(
                colors: [.white.opacity(0.1), .clear],
                center: .top,
                startRadius: 0,
                endRadius: 560
            )

            GeometryReader { proxy in
                let count = max(urls.count, 1)
                let band = proxy.size.width / CGFloat(count)
                // Each picture is a band wider than its share, faded at both ends, so neighbors melt together.
                let width = count == 1 ? proxy.size.width : band * 1.9
                ZStack(alignment: .topLeading) {
                    ForEach(Array(urls.enumerated()), id: \.element) { index, url in
                        SpineAsyncImage(
                            url: URL(string: url),
                            thumbnailSize: CGSize(width: 40, height: 60),
                            processors: LogBackdrop.processors
                        ) { phase in
                            if case let .success(image) = phase {
                                image
                                    .resizable()
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: width, height: proxy.size.height)
                        .mask(Self.edgeFade(isOn: count > 1))
                        .offset(x: count == 1 ? 0 : band * (CGFloat(index) + 0.5) - width / 2)
                        .transition(.opacity)
                    }
                }
            }
            .opacity(0.75)
            .animation(.easeInOut(duration: 0.6), value: urls)

            LinearGradient(colors: [.white.opacity(0.08), .clear], startPoint: .top, endPoint: .center)

            LinearGradient(
                stops: [
                    .init(color: SpinePalette.pageBackground.opacity(0.2), location: 0),
                    .init(color: SpinePalette.pageBackground.opacity(0.55), location: 0.35),
                    .init(color: SpinePalette.pageBackground.opacity(0.8), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static func edgeFade(isOn: Bool) -> LinearGradient {
        LinearGradient(
            stops: isOn
                ? [
                    .init(color: .clear, location: 0),
                    .init(color: .white, location: 0.28),
                    .init(color: .white, location: 0.72),
                    .init(color: .clear, location: 1),
                ]
                : [.init(color: .white, location: 0), .init(color: .white, location: 1)],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

/// One picture in the cover stack beside the list's name.
struct ListComposerCoverEntry: Identifiable, Equatable {
    let id: String
    let url: String?
    let title: String
    let mediaType: String?
    let orientation: PosterOrientation?
}

/// The list's first three titles, stacked like the log sheet's poster, the first in front. With nothing in the
/// list yet it's three empty cards, and tapping them adds titles.
struct ListComposerCover: View {
    let entries: [ListComposerCoverEntry]
    let isPeople: Bool
    let onAdd: () -> Void

    private static let poster = PosterSlot.logSheet.size
    private static let photo: CGFloat = 96
    private static let step: CGFloat = 20

    var body: some View {
        if entries.isEmpty {
            Button(action: onAdd) {
                empty
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPeople ? "Add people" : "Add titles")
        } else {
            stack
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Cover: \(entries.map(\.title).joined(separator: ", "))")
        }
    }

    private var frontSize: CGSize {
        if isPeople {
            return CGSize(width: Self.photo, height: Self.photo)
        }
        guard let front = entries.first else { return Self.poster }
        return PosterSlot.logSheet.artworkSize(mediaType: front.mediaType, orientation: front.orientation)
    }

    private var stack: some View {
        ZStack(alignment: .leading) {
            // Back to front, so the first title draws last.
            ForEach(Array(entries.enumerated()).reversed(), id: \.element.id) { depth, entry in
                picture(entry)
                    .scaleEffect(1 - CGFloat(depth) * 0.075, anchor: .leading)
                    .offset(x: CGFloat(depth) * Self.step)
                    .opacity(1 - Double(depth) * 0.3)
                    .shadow(color: .black.opacity(0.35), radius: 11, y: 8)
            }
        }
        .frame(width: frontSize.width + Self.step * 2, height: frontSize.height, alignment: .leading)
        .animation(.snappy(duration: 0.35), value: entries)
    }

    @ViewBuilder
    private func picture(_ entry: ListComposerCoverEntry) -> some View {
        if isPeople {
            PersonArtwork(urlString: entry.url, name: entry.title, size: Self.photo)
        } else {
            MediaArtwork(
                url: entry.url,
                title: entry.title,
                slot: .logSheet,
                mediaType: entry.mediaType,
                orientation: entry.orientation,
                sizeOverride: frontSize
            )
        }
    }

    private var empty: some View {
        let size = isPeople ? CGSize(width: Self.photo, height: Self.photo) : Self.poster
        let shape = isPeople
            ? AnyShape(Circle())
            : AnyShape(RoundedRectangle(cornerRadius: PosterSlot.logSheet.cornerRadius, style: .continuous))
        return ZStack(alignment: .leading) {
            ForEach([2, 1, 0], id: \.self) { depth in
                shape
                    .fill(.white.opacity(0.075 - Double(depth) * 0.02))
                    .overlay {
                        if depth == 0 {
                            shape.stroke(.white.opacity(0.12), lineWidth: 0.5)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(1 - CGFloat(depth) * 0.075, anchor: .leading)
                    .offset(x: CGFloat(depth) * Self.step)
            }
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: size.width, height: size.height)
        }
        .frame(width: size.width + Self.step * 2, height: size.height, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The row that opens the search, at the top of the titles: Apple's own "Add Music" row, in white.
struct ListComposerAddRow: View {
    let title: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(.white.opacity(0.14), in: Circle())
            Text(title)
                .foregroundStyle(.white)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// The row being held in the list editor, and the place it was picked up from.
struct ListComposerLift: Equatable {
    let id: String
    let startIndex: Int
}

/// A title or person row's controls: hold it to pick it up and drag it (`ListComposerRowHold`), let go without
/// moving for its actions, swipe it left to remove it. VoiceOver gets the moves as actions.
struct ListComposerEntryControls: ViewModifier {
    let title: String
    let isLifted: Bool
    @Binding var showsActions: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let hold: ListComposerRowHold
    let moveUp: () -> Void
    let moveDown: () -> Void
    let toTop: () -> Void
    let toBottom: () -> Void
    let remove: () -> Void

    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 18))
            // A held row lights up while it's carried.
            .listRowBackground(isLifted ? Color.white.opacity(0.22) : LogComposerStyle.rowBackground)
            .gesture(hold)
            .confirmationDialog(title, isPresented: $showsActions, titleVisibility: .visible) {
                if canMoveUp {
                    Button("Move to Top", action: toTop)
                }
                if canMoveDown {
                    Button("Move to Bottom", action: toBottom)
                }
                Button("Remove", role: .destructive, action: remove)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                // The app's white tint would blank the red button.
                Button("Remove", systemImage: "trash", role: .destructive, action: remove)
                    .tint(.red)
            }
            .accessibilityActions {
                if canMoveUp {
                    Button("Move up", action: moveUp)
                    Button("Move to top", action: toTop)
                }
                if canMoveDown {
                    Button("Move down", action: moveDown)
                    Button("Move to bottom", action: toBottom)
                }
                Button("Remove", action: remove)
            }
    }
}

/// How tall every title and person row is, so the list's rows line up whatever they hold.
enum ListComposerRowMetrics {
    static let height: CGFloat = 64
    static let numberWidth: CGFloat = 24
    static let posterPortrait = CGSize(width: 38, height: 57)
    static let posterSquare = CGSize(width: 46, height: 46)
    static let photo: CGFloat = 46
}

/// A title in the list: its number when the list is ranked, its poster, its name and "1966 · Gillo Pontecorvo".
/// The whole row moves: hold it to lift it (or for its menu), swipe it left to remove it.
struct ListComposerTitleRow: View {
    let item: MediaSummary
    let rank: Int?

    var body: some View {
        HStack(spacing: 12) {
            if let rank {
                ListComposerRankNumber(rank: rank)
            }

            MediaArtwork(
                url: item.displayPosterURL,
                title: item.title,
                slot: .diaryEntry,
                mediaType: item.ref.mediaType,
                orientation: item.posterOrientation,
                sizeOverride: posterSize
            )
            .frame(width: ListComposerRowMetrics.posterSquare.width, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let meta = Self.meta(for: item) {
                    Text(meta)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            ListComposerGrip()
        }
        .frame(height: ListComposerRowMetrics.height)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Hold to move or remove")
    }

    private var posterSize: CGSize {
        PosterSlot.usesSquareArtwork(mediaType: item.ref.mediaType, orientation: item.posterOrientation)
            ? ListComposerRowMetrics.posterSquare
            : ListComposerRowMetrics.posterPortrait
    }

    /// The year it came out and who made it, as far as the list knows them.
    static func meta(for item: MediaSummary) -> String? {
        let year = item.year.map(String.init)
            ?? item.releaseDate.flatMap { $0.count >= 4 ? String($0.prefix(4)) : nil }
        let maker = item.madeBy?.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let parts = [year, maker].compactMap { $0 }
        if parts.isEmpty {
            let subtitle = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            return subtitle?.isEmpty == false ? subtitle : nil
        }
        return parts.joined(separator: " · ")
    }
}

/// A person in a people list, the same shape as a title row with a round photo.
struct ListComposerPersonRow: View {
    let person: PersonListEntry
    let rank: Int?

    var body: some View {
        HStack(spacing: 12) {
            if let rank {
                ListComposerRankNumber(rank: rank)
            }

            PersonArtwork(urlString: person.profileUrl, name: person.name, size: ListComposerRowMetrics.photo)

            VStack(alignment: .leading, spacing: 2) {
                Text(person.name)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let department = person.knownForDepartment, !department.isEmpty {
                    Text(department)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            ListComposerGrip()
        }
        .frame(height: ListComposerRowMetrics.height)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Hold to move or remove")
    }
}

private struct ListComposerRankNumber: View {
    let rank: Int

    var body: some View {
        Text("\(rank)")
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.55))
            .frame(minWidth: ListComposerRowMetrics.numberWidth, alignment: .trailing)
            .contentTransition(.numericText(value: Double(rank)))
    }
}

/// Three lines at the row's end, saying the row moves. Decoration: the whole row is what you hold.
private struct ListComposerGrip: View {
    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.body)
            .foregroundStyle(.white.opacity(0.35))
            .accessibilityHidden(true)
    }
}

/// "Removed Akira · Undo", over the bottom of the editor for a few seconds after a removal.
struct ListComposerUndoToast: View {
    let text: String
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Button("Undo", action: onUndo)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(.white.opacity(0.14), in: Capsule())
                .contentShape(Capsule())
                .buttonStyle(.plain)
        }
        .padding(.leading, 20)
        .padding(.trailing, 6)
        .frame(height: 48)
        .glassEffect(.regular, in: .capsule)
    }
}
