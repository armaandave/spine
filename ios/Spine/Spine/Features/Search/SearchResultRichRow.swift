import SwiftUI

/// A search result, or a title opened lately: the art, the title with what you typed set apart, what it is, and where
/// you and your friends stand on it.
struct SearchResultRichRow: View {
    let result: MediaSummary
    var query = ""
    /// The kind leads the line under the title when the search covers every kind.
    var showsKind = true
    var accessory: SearchResultAccessory = .chevron

    /// The art column's width, so the list can start its separators where the text starts.
    static var artWidth: CGFloat { PosterSlot.libraryRow.size.width }

    private static let inProgressBlue = Color(red: 0.61, green: 0.86, blue: 1)
    /// Friends shown as faces; more than this adds "+N".
    private static let faces = 3
    /// Library's poster pill drawn against this poster as Library's grid poster draws it: 56 of 80 pt, so five stars
    /// and a heart (48 pt) fit inside the 3.5 pt inset.
    private static let pillScale = PosterSlot.libraryRow.size.width / PosterSlot.tagGrid.size.width
    private static let pillInset = 5 * pillScale
    /// One height for the stars pill and the word pill, so every row's pill sits the same.
    private static let pillHeight: CGFloat = 14

    var body: some View {
        HStack(spacing: 14) {
            MediaArtwork(
                url: result.displayPosterURL,
                title: result.title,
                slot: .libraryRow,
                mediaType: result.ref.mediaType,
                orientation: result.posterOrientation
            )
            .posterHoldMenu(result)
            .shadow(color: .black.opacity(0.4), radius: 7, y: 5)
            .overlay(alignment: .bottom) {
                standingView
                    .padding(Self.pillInset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(width: Self.artWidth)

            VStack(alignment: .leading, spacing: 3) {
                title
                    .font(.system(size: 17))
                    .lineLimit(2)

                SearchRowMadeByLine(result: result, showsKind: showsKind)

                if friends != nil {
                    friendsView
                        .padding(.top, 5)
                }
            }
            // The words take the row's width before the spacer does, so the line under the title is measured against
            // the whole column, not an even split with the spacer.
            .layoutPriority(1)

            Spacer(minLength: 8)

            accessoryView
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityHint(pickHint)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    /// What tapping a picker's row does, for VoiceOver (its Selected trait says where it stands); none for a chevron.
    private var pickHint: String {
        switch accessory {
        case .chevron: ""
        case let .selection(isSelected): isSelected ? "Removes it from the list" : "Adds it to the list"
        }
    }

    @ViewBuilder
    private var accessoryView: some View {
        switch accessory {
        case .chevron:
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        case let .selection(isSelected):
            // The log sheet's glass toggles: clear glass with a plus; picked, it fills a muted green (the system green
            // through 60% of the glass; full green glared on Search's black) and the check pops in.
            // Two fixed symbols over the glass (a changing symbol, or one inside the glass, crossfades): the one
            // going out is gone in two frames and the one coming in springs up from small, so they never overlap.
            // Plain glass, not interactive: the whole row is the button.
            Color.clear
                .frame(width: 30, height: 30)
                .glassEffect(isSelected ? .regular.tint(.green.opacity(0.6)) : .regular, in: .circle)
                .animation(.snappy(duration: 0.25), value: isSelected)
                .overlay {
                    ZStack {
                        pickSymbol("plus", shown: !isSelected)
                        pickSymbol("checkmark", shown: isSelected)
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                }
        }
    }

    private var isPicked: Bool {
        if case .selection(isSelected: true) = accessory { return true }
        return false
    }

    private func pickSymbol(_ name: String, shown: Bool) -> some View {
        Image(systemName: name)
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown ? 1 : 0.4)
            .animation(shown ? .snappy(duration: 0.3, extraBounce: 0.25) : .linear(duration: 0.06), value: shown)
    }

    private var title: Text {
        let text = result.displayTitle
        guard let found = SearchRowText.match(in: text, query: query) else {
            return Text(text).fontWeight(.semibold).foregroundStyle(.white)
        }
        let quiet = Color.white.opacity(0.86)
        let before = Text(found.before).fontWeight(.semibold).foregroundStyle(quiet)
        let match = Text(found.match).fontWeight(.heavy).foregroundStyle(.white)
        let after = Text(found.after).fontWeight(.semibold).foregroundStyle(quiet)
        return Text("\(before)\(match)\(after)")
    }

    private var standing: SearchRowText.Standing? {
        SearchRowText.standing(for: result.userState, mediaType: result.ref.mediaType)
    }

    private var friends: MediaFriendsSummary? {
        guard let friends = result.friends, friends.count > 0 else { return nil }
        return friends
    }

    /// Your standing on the poster's foot: Library's stars-and-heart pill, or the status word in the same glass.
    @ViewBuilder
    private var standingView: some View {
        switch standing {
        case let .rated(stars, liked):
            marksPill(LibraryPosterMarks.marks(rating: stars, liked: liked))
        case let .status(word):
            // 8 pt heavy: the widest word ("Watching", 41 pt) and its padding fit the 49 pt inside the inset.
            Text(word)
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(["Watching", "Reading", "Playing", "Listening"].contains(word) ? Self.inProgressBlue : .primary)
                .lineLimit(1)
                .padding(.horizontal, 4)
                .frame(height: Self.pillHeight)
                .glassEffect(.regular.tint(.black.opacity(0.3)), in: .capsule)
        case .liked:
            marksPill(LibraryPosterMarks.marks(rating: nil, liked: true))
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private func marksPill(_ marks: LibraryPosterMarks?) -> some View {
        if let marks {
            PosterMarksPill(marks: marks, scale: Self.pillScale, height: Self.pillHeight)
        }
    }

    /// The faces of friends who've done something with it; their names are left to VoiceOver.
    @ViewBuilder
    private var friendsView: some View {
        if let friends {
            let shown = friends.people.prefix(Self.faces)
            HStack(spacing: 5) {
                HStack(spacing: -2) {
                    ForEach(shown) { person in
                        UserAvatar(urlString: person.avatarUrl, size: 20)
                            .overlay(Circle().stroke(.black, lineWidth: 1.5))
                    }
                }
                if friends.count > shown.count {
                    Text("+\(friends.count - shown.count)")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
        }
    }

    private var accessibilityText: String {
        var parts = [result.displayTitle]
        if let line = SearchRowText.spokenLine(
            mediaType: result.ref.mediaType,
            makers: result.madeBy,
            year: SearchRowText.year(of: result),
            showsKind: showsKind
        ) {
            parts.append(line)
        }
        switch standing {
        case let .rated(stars, liked):
            parts.append("You rated it \(stars) stars" + (liked ? ", liked" : ""))
        case let .status(word):
            parts.append(word)
        case .liked:
            parts.append("Liked")
        case nil:
            break
        }
        if let friendsLine = friends.flatMap(SearchRowText.friendsLine) { parts.append("Friends: \(friendsLine)") }
        return parts.joined(separator: ", ")
    }
}

/// The line under a result's title: the kind's icon when the search covers every kind, then who made it and the year
/// ("Denis Villeneuve · 2021"). The year is never cut: a name too long for the line ends in "…". With no maker known
/// it says the year, with no year the maker, and with neither the kind ("Game").
private struct SearchRowMadeByLine: View {
    let result: MediaSummary
    let showsKind: Bool

    var body: some View {
        let credits = SearchRowText.credits(result.madeBy)
        let year = SearchRowText.year(of: result)
        HStack(spacing: 5) {
            if showsKind {
                // The media picker's own icon, in a slot as wide as the widest, so every row's words start together.
                MediaTypeGlyph(theme: .theme(for: result.ref.mediaType), size: 10)
                    .saturation(0)
                    .opacity(0.6)
                    .frame(width: 16)
            }
            if credits.count > 1 {
                ViewThatFits(in: .horizontal) {
                    credit(credits[0], year: year)
                    credit(credits[1], year: year)
                }
            } else if let only = credits.first {
                credit(only, year: year)
            } else if let plain = year ?? TrendingTileModel.kind(of: result.ref.mediaType) {
                Text(plain)
                    .lineLimit(1)
            }
        }
        .font(.system(size: 13.5, weight: .semibold))
        .foregroundStyle(.white.opacity(0.6))
    }

    private func credit(_ credit: SearchRowText.Credit, year: String?) -> some View {
        HStack(spacing: 0) {
            Text(credit.name)
                .lineLimit(1)
                .truncationMode(.tail)
            if credit.more > 0 {
                Text(" +\(credit.more)")
                    .monospacedDigit()
                    .fixedSize()
            }
            if let year {
                Text(" · \(year)")
                    .fixedSize()
            }
        }
    }
}
