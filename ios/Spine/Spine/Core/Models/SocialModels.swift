import Foundation

/// A person in search results or a followers list, with how the viewer is connected to them.
struct SocialUser: Codable, Identifiable, Hashable {
    let id: Int
    let username: String
    let displayName: String
    let avatarUrl: String?
    let isPrivate: Bool
    var viewerRelationship: SocialRelationship?

    var summary: UserSummary {
        UserSummary(id: id, username: username, displayName: displayName, avatarUrl: avatarUrl)
    }

    var followState: FollowState {
        FollowState(relationship: viewerRelationship)
    }
}

struct SocialRelationship: Codable, Hashable {
    var following: Bool
    var requested: Bool
    var followedBy: Bool
}

struct FollowRequest: Codable, Identifiable, Hashable {
    let id: Int
    let fromUser: UserSummary
}

struct FollowRequestsResponse: Decodable {
    let results: [FollowRequest]
}

struct UserSearchResponse: Decodable {
    let results: [SocialUser]
}

struct FollowStateResponse: Decodable {
    let state: String
}

/// What the Follow button on someone's profile or row says.
enum FollowState: Equatable {
    case none
    case requested
    case following

    init(relationship: SocialRelationship?) {
        if relationship?.following == true {
            self = .following
        } else if relationship?.requested == true {
            self = .requested
        } else {
            self = .none
        }
    }

    init(relationship: ViewerRelationship) {
        self.init(relationship: SocialRelationship(
            following: relationship.following,
            requested: relationship.requested,
            followedBy: relationship.followedBy
        ))
    }

    init(apiState: String) {
        switch apiState {
        case "following": self = .following
        case "requested": self = .requested
        default: self = .none
        }
    }

    func title(followedBy: Bool) -> String {
        switch self {
        case .none: followedBy ? "Follow Back" : "Follow"
        case .requested: "Requested"
        case .following: "Following"
        }
    }
}

/// Where tapping a push or a line on the notifications page opens, from the `route` the backend sends with it, or a
/// share link the app was opened with.
enum PushRoute: Equatable {
    case profile(username: String)
    case followRequests
    /// A log you can see: a shared one, or one a notification is about.
    case log(entryId: Int)
    /// A shared log you can't see in the app: the card its link was sent with.
    case sharedLog(ShareLinkResolution)
    /// A day's progress, by the address the feed opens it with.
    case progress(id: Int)
    /// A list, with its comments open over it when a notification is about one of them.
    case list(id: Int, showsComments: Bool = false)
    /// A shared title's media page.
    case media(MediaRef)
    /// The screen an import finished on, from the push that says it's done.
    case importRun(id: Int)

    nonisolated init?(userInfo: [AnyHashable: Any]) {
        guard let route = userInfo["route"] as? [String: Any], let kind = route["kind"] as? String else { return nil }
        self.init(
            kind: kind,
            username: route["username"] as? String,
            id: (route["id"] as? NSNumber)?.intValue,
            comments: route["comments"] as? Bool
        )
    }

    nonisolated init?(kind: String, username: String?, id: Int?, comments: Bool? = nil) {
        switch (kind, username, id) {
        case let ("profile", username?, _) where !username.isEmpty:
            self = .profile(username: username)
        case ("follow_requests", _, _):
            self = .followRequests
        case let ("log", _, id?):
            self = .log(entryId: id)
        case let ("progress", _, id?):
            self = .progress(id: id)
        case let ("list", _, id?):
            self = .list(id: id, showsComments: comments == true)
        case let ("import", _, id?):
            self = .importRun(id: id)
        default:
            return nil
        }
    }
}

/// One line on the notifications page. The backend writes the sentence; `bold` names the parts drawn in bold.
struct AppNotification: Decodable, Identifiable, Equatable {
    struct Route: Decodable, Equatable {
        let kind: String
        let username: String?
        let id: Int?
        let comments: Bool?
    }

    let id: Int
    let kind: String
    let text: String
    let bold: [String]
    let actors: [UserSummary]
    let actorCount: Int
    let posterUrl: String?
    let route: Route
    let seen: Bool
    let createdAt: String?

    var pushRoute: PushRoute? {
        PushRoute(kind: route.kind, username: route.username, id: route.id, comments: route.comments)
    }
}

struct UnseenNotificationsResponse: Decodable {
    let count: Int
}

/// Which pushes come to this phone. The notifications page lists everything either way.
struct NotificationSettings: Codable, Equatable {
    var follows: Bool
    var comments: Bool
    var likes: Bool
}

extension Notification.Name {
    /// Something new may be on the notifications page (a push came in), or it was just seen.
    static let notificationsDidChange = Notification.Name("notificationsDidChange")
}

extension Notification.Name {
    /// Who the signed-in user follows changed (a follow, unfollow or block), so Home's activity is out of date.
    static let followsDidChange = Notification.Name("followsDidChange")
}

struct PushDeviceRegistration: Encodable {
    let token: String
    let bundleId: String
    let environment: String
}
