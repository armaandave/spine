import Foundation

struct UserSummary: Codable, Identifiable, Hashable {
    let id: Int
    let username: String
    let displayName: String
    let avatarUrl: String?
}

struct UserProfile: Codable, Identifiable {
    let id: Int
    let username: String
    let displayName: String
    let email: String?
    let bio: String?
    let pronouns: String?
    let location: String?
    let avatarUrl: String?
    let profileBackdropUrl: String?
    let profileBackdropItem: MediaSummary?
    let isPrivate: Bool
    /// Someone else's private account the viewer doesn't follow, or one they block: only the header shows.
    var restricted: Bool? = nil
    let viewerRelationship: ViewerRelationship
    let counts: ProfileCounts
    /// Hall of Fame picks in crown order, including ones of types the owner turned off (the crown hides those).
    var hallOfFame: [MediaSummary]? = nil
    let preferences: UserPreferences

    var isRestricted: Bool {
        restricted ?? false
    }

    var hallOfFamePicks: [MediaSummary] {
        hallOfFame ?? []
    }
}

extension UserProfile {
    func replacingHallOfFame(_ hallOfFame: [MediaSummary]) -> UserProfile {
        UserProfile(
            id: id,
            username: username,
            displayName: displayName,
            email: email,
            bio: bio,
            pronouns: pronouns,
            location: location,
            avatarUrl: avatarUrl,
            profileBackdropUrl: profileBackdropUrl,
            profileBackdropItem: profileBackdropItem,
            isPrivate: isPrivate,
            restricted: restricted,
            viewerRelationship: viewerRelationship,
            counts: counts,
            hallOfFame: hallOfFame,
            preferences: preferences
        )
    }

    func replacingPreferences(_ preferences: UserPreferences) -> UserProfile {
        UserProfile(
            id: id,
            username: username,
            displayName: displayName,
            email: email,
            bio: bio,
            pronouns: pronouns,
            location: location,
            avatarUrl: avatarUrl,
            profileBackdropUrl: profileBackdropUrl,
            profileBackdropItem: profileBackdropItem,
            isPrivate: isPrivate,
            restricted: restricted,
            viewerRelationship: viewerRelationship,
            counts: counts,
            hallOfFame: hallOfFame,
            preferences: preferences
        )
    }

    func replacingAvatarUrl(_ avatarUrl: String?) -> UserProfile {
        UserProfile(
            id: id,
            username: username,
            displayName: displayName,
            email: email,
            bio: bio,
            pronouns: pronouns,
            location: location,
            avatarUrl: avatarUrl,
            profileBackdropUrl: profileBackdropUrl,
            profileBackdropItem: profileBackdropItem,
            isPrivate: isPrivate,
            restricted: restricted,
            viewerRelationship: viewerRelationship,
            counts: counts,
            hallOfFame: hallOfFame,
            preferences: preferences
        )
    }

    func replacingProfileBackdrop(_ response: ProfileBackdropSaveResponse) -> UserProfile {
        UserProfile(
            id: id,
            username: username,
            displayName: displayName,
            email: email,
            bio: bio,
            pronouns: pronouns,
            location: location,
            avatarUrl: avatarUrl,
            profileBackdropUrl: response.profileBackdropUrl,
            profileBackdropItem: response.profileBackdropItem,
            isPrivate: isPrivate,
            restricted: restricted,
            viewerRelationship: viewerRelationship,
            counts: counts,
            hallOfFame: hallOfFame,
            preferences: preferences
        )
    }
}

struct ViewerRelationship: Codable {
    let following: Bool
    let followedBy: Bool
    let requested: Bool
    let blocked: Bool
}

struct ProfileCounts: Codable {
    let followers: Int
    let following: Int
    let diaryEntries: Int
    let lists: Int
    let libraryItems: Int
    let reviews: Int
    let plannedItems: Int
    let likedItems: Int
    let tags: Int
    /// Rows on the profile's Activity list for this viewer. Only the profile screens send it.
    let activity: Int?

    init(
        followers: Int,
        following: Int,
        diaryEntries: Int,
        lists: Int,
        libraryItems: Int = 0,
        reviews: Int = 0,
        plannedItems: Int = 0,
        likedItems: Int = 0,
        tags: Int = 0,
        activity: Int? = nil
    ) {
        self.followers = followers
        self.following = following
        self.diaryEntries = diaryEntries
        self.lists = lists
        self.libraryItems = libraryItems
        self.reviews = reviews
        self.plannedItems = plannedItems
        self.likedItems = likedItems
        self.tags = tags
        self.activity = activity
    }

    enum CodingKeys: String, CodingKey {
        case followers
        case following
        case diaryEntries
        case lists
        case libraryItems
        case reviews
        case plannedItems
        case likedItems
        case tags
        case activity
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        followers = try container.decodeIfPresent(Int.self, forKey: .followers) ?? 0
        following = try container.decodeIfPresent(Int.self, forKey: .following) ?? 0
        diaryEntries = try container.decodeIfPresent(Int.self, forKey: .diaryEntries) ?? 0
        lists = try container.decodeIfPresent(Int.self, forKey: .lists) ?? 0
        libraryItems = try container.decodeIfPresent(Int.self, forKey: .libraryItems) ?? 0
        reviews = try container.decodeIfPresent(Int.self, forKey: .reviews) ?? 0
        plannedItems = try container.decodeIfPresent(Int.self, forKey: .plannedItems) ?? 0
        likedItems = try container.decodeIfPresent(Int.self, forKey: .likedItems) ?? 0
        tags = try container.decodeIfPresent(Int.self, forKey: .tags) ?? 0
        activity = try container.decodeIfPresent(Int.self, forKey: .activity)
    }
}

struct UserPreferences: Codable {
    let enabledMediaTypes: [String]
    let dateFormat: String?
    let timeFormat: String?
    let weekStartDay: String?
    let quickWatchDate: String?
    let releaseNotificationsEnabled: Bool
    let dailyDigestEnabled: Bool
    /// The AI chat is on: its tab takes the center. Nil from servers before it.
    var aiEnabled: Bool? = nil
}

struct ProfileUpdateRequest: Encodable, Equatable {
    var username: String?
    var displayName: String?
    var bio: String?
    var pronouns: String?
    var location: String?
    var isPrivate: Bool?
}

struct PreferencesUpdateRequest: Encodable, Equatable {
    var enabledMediaTypes: [String]?
    var dateFormat: String?
    var timeFormat: String?
    var weekStartDay: String?
    var quickWatchDate: String?
    var releaseNotificationsEnabled: Bool?
    var dailyDigestEnabled: Bool?
    var aiEnabled: Bool?
}

struct AvatarUploadResponse: Decodable {
    let avatarUrl: String?
}

/// A log's share link (`POST diary/<id>/share/`): its address and the title its preview shows.
struct ShareLinkResponse: Decodable, Equatable {
    let url: String
    let title: String
}

/// Which season or episode of a show a title's share link is for (`POST media/.../share/`); nil for the rest.
struct TitleSharePlace: Encodable, Equatable {
    let seasonNumber: Int?
    let episodeNumber: Int?
}

/// What a share link the app was opened with shows (`GET share/resolve/`): a profile; or a log, when you may see it
/// in the app, else the card the link was sent with.
struct ShareLinkResolution: Decodable, Equatable {
    /// A profile's link: whose profile it opens.
    var profile: String? = nil
    /// A title's link: the media page it opens.
    var media: MediaRef? = nil
    /// A list's link, when you may see the list in the app.
    var listId: Int? = nil
    var entryId: Int? = nil
    var canView: Bool? = nil
    var title: String? = nil
    var user: UserSummary? = nil
    var pictureUrl: String? = nil
}

struct ProfileBackdropSaveRequest: Codable, Equatable {
    let ref: MediaRef
    let backdropUrl: String
}

struct ProfileBackdropSaveResponse: Codable, Equatable {
    let profileBackdropUrl: String?
    let profileBackdropItem: MediaSummary?
}

struct PasswordChangeRequest: Encodable, Equatable {
    let oldPassword: String
    let newPassword: String
    let newPasswordConfirm: String
}

struct PreferenceChoice: Decodable, Identifiable, Equatable {
    let value: String
    let label: String

    var id: String { value }
}

struct SettingsOptions: Decodable, Equatable {
    let dateFormats: [PreferenceChoice]
    let timeFormats: [PreferenceChoice]
    let weekStartDays: [PreferenceChoice]
    let quickWatchDates: [PreferenceChoice]
}

extension Notification.Name {
    static let profileDidUpdate = Notification.Name("profileDidUpdate")
}
