import Foundation

/// The lists a title is in (`GET /media/<source>/<type>/<id>/lists/`): Spine's featured ones, and everyone's the viewer
/// may see. The server sends each in the order shown.
struct MediaLists: Decodable, Equatable {
    var featured = MediaListGroup()
    var community = MediaListGroup()
}

/// At most a hundred of the community's.
struct MediaListGroup: Decodable, Equatable {
    var results: [MediaListRow] = []
}

extension MediaListGroup {
    private enum CodingKeys: String, CodingKey {
        case results
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A list this build can't read is left out, not the others with it.
        results = try container.decode(FeaturedLossyArray<MediaListRow>.self, forKey: .results).elements
    }
}

/// One list a title is in: where the title stands in it, and the titles around it.
struct MediaListRow: Decodable, Equatable, Identifiable {
    let id: Int
    /// A featured list's leaves out its source ("Top 500 Films", not "Letterboxd's Top 500 Films"): the icon says it.
    let name: String
    let mediaTypes: [String]
    let itemsCount: Int
    /// This title and the ones around it, up to seven, in the list's order.
    let items: [MediaSummary]
    /// This title's place in `items`.
    let index: Int
    /// How many titles come before `items` in the list.
    let before: Int
    /// "17 of 500", on a list that has places.
    let place: Int?
    let places: Int?
    /// An award it won, and when.
    var won: Bool?
    var yearWon: String?
    /// The whole card of a featured list, for its source and the page it opens.
    var featured: FeaturedListCard?
    /// Who made one of the community's.
    var owner: UserSummary?

    /// What the rail says about this title: "17 of 500", the year it won ("" when nobody wrote it down; the trophy says
    /// the rest), or how long a list without places is.
    var standing: String {
        if won == true { return yearWon ?? "" }
        if let place, let places { return "\(place.formatted()) of \(places.formatted())" }
        return ListCountWords.text(count: itemsCount, mediaTypes: mediaTypes, isPeople: false)
    }

    /// Who made a community list, as its rail says it.
    func ownerName(viewerId: Int?) -> String? {
        guard let owner else { return nil }
        return owner.id == viewerId ? "You" : owner.username
    }

    /// "Best Picture, Oscars, won 2020".
    func spokenLabel(viewerId: Int?) -> String {
        let maker = ownerName(viewerId: viewerId).map { "by \($0)" } ?? featured?.source?.shownName
        let standing = won == true ? "won \(standing)" : standing
        return [name, maker, standing]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}
