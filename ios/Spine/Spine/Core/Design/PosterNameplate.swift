import Nuke
import NukeUI
import SwiftUI
import UIKit

/// A poster with its name under it in glass, as one card: the glass comes straight down out of the poster's corners, and
/// the card's corners are a poster's.
struct NamedPoster: View {
    let name: PosterName
    /// The same for a whole rail (`PosterName.height(for:)`).
    let glassHeight: CGFloat
    let url: String?
    let title: String
    let mediaType: String
    var orientation: PosterOrientation?
    /// On the poster, such as an anime's "Sequel".
    var badge: String?

    private static let slot = PosterSlot.carousel
    private static let shape = RoundedRectangle(cornerRadius: slot.cornerRadius, style: .continuous)

    var body: some View {
        VStack(spacing: 0) {
            MediaArtwork(
                url: url,
                title: title,
                slot: Self.slot,
                mediaType: mediaType,
                orientation: orientation,
                cornerRadius: 0
            )
            .overlay(alignment: .bottomLeading) {
                if let badge {
                    Text(badge)
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(.black.opacity(0.72), in: Capsule())
                        .padding(6)
                }
            }
            PosterNameplate(
                name: name,
                url: url.flatMap(URL.init(string:)),
                glass: PosterGlass(
                    poster: Self.slot.artworkSize(mediaType: mediaType, orientation: orientation),
                    height: glassHeight
                )
            )
        }
        .clipShape(Self.shape)
        .contentShape(Self.shape)
        // Held, the card lifts whole.
        .contentShape(.contextMenuPreview, Self.shape)
    }
}

private struct PosterNameplate: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let name: PosterName
    let url: URL?
    let glass: PosterGlass

    var body: some View {
        LazyImage(
            request: SpineImagePipeline.request(
                // The poster's own size, so it's decoded once for both.
                url: url, thumbnailSize: glass.poster, processors: [PosterGlassProcessor(glass: glass)]
            ),
            transaction: Transaction(animation: SpineMotion.animation(reduceMotion: reduceMotion))
        ) { state in
            words(isPale: state.imageContainer?.userInfo[PosterGlassProcessor.isPale] as? Bool ?? false)
                .frame(width: glass.poster.width, height: glass.height)
                .background {
                    if let image = state.image {
                        image.resizable().transition(.opacity)
                    } else {
                        // The poster is still loading, or there is none.
                        LinearGradient(
                            colors: [Color(white: 0.16), Color(white: 0.3)], startPoint: .top, endPoint: .bottom
                        )
                    }
                }
        }
        .accessibilityHidden(true)
    }

    private func words(isPale: Bool) -> some View {
        let ink = isPale ? Color.black.opacity(0.82) : .white
        return VStack(spacing: 0) {
            ForEach(Array(name.lines.enumerated()), id: \.offset) { _, line in
                Text("\(Text(line.name).foregroundStyle(ink))\(Text(line.note).foregroundStyle(ink.opacity(0.78)))")
                    .font(Font(name.font as CTFont))
                    .lineLimit(1)
                    .frame(maxWidth: PosterName.room)
                    .frame(height: PosterName.lineHeight)
            }
        }
        .shadow(color: .black.opacity(isPale ? 0 : 0.3), radius: 1.5, y: 0.5)
    }
}

/// A title's name as its poster's glass holds it: on one line, or two.
struct PosterName: Equatable {
    struct Line: Equatable {
        var name = ""
        /// Quieter, after the name or on its own.
        var note = ""
    }

    let lines: [Line]
    let font: UIFont

    static let lineHeight: CGFloat = 12.5
    /// How wide a line can be: the poster, less a little at each side.
    static let room = PosterSlot.carousel.size.width - 8

    /// How a name is set, the first that fits: a hair smaller than usual, or in narrower letters, which are easier to read
    /// than much smaller ones.
    private static let usualFonts = [11.5, 11.25, 11].map {
        UIFont.systemFont(ofSize: $0, weight: .semibold, width: .condensed)
    }
    private static let narrowFonts = stride(from: 11.5, through: 9, by: -0.25).map {
        UIFont.systemFont(ofSize: $0, weight: .semibold, width: .compressed)
    }

    /// How tall the glass is in a rail of these: lower when every name is on one line.
    static func height(for names: [PosterName]) -> CGFloat {
        names.contains { $0.lines.count > 1 } ? 31 : 21
    }
}

// MARK: Setting a name

extension PosterName {
    /// Measured once each, as a page asks for all its names again whenever something on it changes.
    private static var known: [String: PosterName] = [:]

    init(_ name: String, note: String? = nil) {
        let key = [name, note].compactMap(\.self).joined(separator: "\n")
        if let known = Self.known[key] {
            self = known
            return
        }
        let lines = note.map { Self.lines(name, note: $0) } ?? Self.lines(name)
        if let font = (Self.usualFonts + Self.narrowFonts).first(where: { Self.fits(lines, in: $0) }) {
            self.init(lines: lines, font: font)
        } else {
            // Any smaller and it can't be read, so it loses its end.
            self.init(lines: note == nil ? Self.filled(name) : lines, font: Self.narrowFonts.last!)
        }
        if Self.known.count >= 1000 { Self.known.removeAll() }
        Self.known[key] = self
    }

    /// Whole if it fits; or broken at a colon or a dash if it fits that way, and else where its longer line is shortest.
    private static func lines(_ name: String) -> [Line] {
        let whole = [Line(name: name)]
        guard !fits(whole, in: usualFonts.last!) else { return whole }
        let ways = ways(toBreak: name)
        return ways.first { $0.isAtPause && fits($0.lines, in: usualFonts.last!) }?.lines
            ?? ways.map { (lines: $0.lines, width: width($0.lines, in: usualFonts[0])) }.min { $0.width < $1.width }?.lines
            ?? whole
    }

    /// As much on the first line as fits, for a name that loses its end.
    private static func filled(_ name: String) -> [Line] {
        let ways = ways(toBreak: name).map(\.lines)
        return ways.last { fits([$0[0]], in: narrowFonts.last!) } ?? ways.first ?? [Line(name: name)]
    }

    private static func ways(toBreak name: String) -> [(lines: [Line], isAtPause: Bool)] {
        let words = name.split(separator: " ").map(String.init)
        func isDash(_ word: String) -> Bool { ["-", "–", "—"].contains(word) }
        return words.indices.dropFirst().map { cut in
            // A dash is dropped, as the line's end says as much.
            let first = words[..<cut].reversed().drop(while: isDash).reversed().joined(separator: " ")
            let second = words[cut...].drop(while: isDash).joined(separator: " ")
            return (
                lines: [Line(name: first), Line(name: second)],
                isAtPause: first.hasSuffix(":") || isDash(words[cut - 1]) || isDash(words[cut])
            )
        }
    }

    /// The note has the second line. One too long for it ("9 of 10 · E4 not watched") starts on the first, after the name.
    private static func lines(_ name: String, note: String) -> [Line] {
        let parts = note.components(separatedBy: " · ")
        let ways = parts.indices.map { cut in
            [
                Line(name: name, note: parts[..<cut].map { " · \($0)" }.joined()),
                Line(note: parts[cut...].joined(separator: " · ")),
            ]
        }
        return ways.first { fits($0, in: usualFonts[0]) }
            ?? ways.min { width($0, in: usualFonts[0]) < width($1, in: usualFonts[0]) }
            ?? [Line(name: name)]
    }

    private static func fits(_ lines: [Line], in font: UIFont) -> Bool {
        // With a point to spare, as a line that's a hair too long loses its end.
        width(lines, in: font) <= room - 1
    }

    /// The longer line's.
    private static func width(_ lines: [Line], in font: UIFont) -> CGFloat {
        lines.map { (($0.name + $0.note) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
    }
}

// MARK: Leaving out a series' name

extension PosterName {
    /// What a page's posters are called where that isn't their whole title. When a title of a series is too long for its
    /// glass, the whole series goes by what comes after its name: "Catching Fire", not "The Hunger Games: Catching
    /// Fire". The name has to be a title or a collection here itself, so "Mission: Impossible" is never an "Impossible".
    static func shortened(_ titles: [String], on page: [String]) -> [String: String] {
        // Any smaller, and a shorter name is better.
        func fits(_ title: String) -> Bool { PosterName(title).font.pointSize >= 9.75 }
        let long = titles.filter { !fits($0) }
        guard !long.isEmpty else { return [:] }

        /// As much of a title as fits, which starts with one or more of these names.
        func shorter(_ title: String, without names: Set<String>) -> (series: String, rest: String)? {
            let ways = names
                .compactMap { name in rest(of: title, after: name).map { (series: name, rest: $0) } }
                .sorted { $0.rest.count > $1.rest.count }
            return ways.first { fits($0.rest) } ?? ways.last
        }
        let names = Set(titles + page.map { $0.replacingOccurrences(of: " Collection", with: "") })
        let series = Set(long.compactMap { shorter($0, without: names)?.series })
        return titles.reduce(into: [:]) { $0[$1] = shorter($1, without: series)?.rest }
    }

    /// Nil for a title that isn't one of the series, and for one that can't go without its name: "Harry Potter and the
    /// Half-Blood Prince" goes on in the middle of a sentence, and "Toy Story 2" would be a "2".
    private static func rest(of title: String, after series: String) -> String? {
        guard let end = title.range(of: series, options: [.anchored, .caseInsensitive])?.upperBound,
              title[end...].first.map({ " :".contains($0) }) == true
        else { return nil }
        let rest = title[end...].drop { " :-–—".contains($0) }
        guard rest.count > 3, let first = rest.first, first.isUppercase || first.isNumber || "'\"‘“".contains(first)
        else { return nil }
        return String(rest)
    }
}
