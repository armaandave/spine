import Foundation

struct AuthUser: Codable, Identifiable {
    let id: Int
    let username: String
    let displayName: String
    let isPrivate: Bool
    let avatarUrl: String?
    /// The media types the user has on, remembered with the user so type pickers open on
    /// them. Nil until a profile has loaded.
    var enabledMediaTypes: [String]? = nil
    /// The AI chat is on, remembered so the shell opens with its tab. Nil until a profile has loaded.
    var aiEnabled: Bool? = nil
}

struct AuthTokenResponse: Decodable {
    let access: String
    let refresh: String
    let user: AuthUser

    private enum CodingKeys: String, CodingKey {
        case access, refresh, user
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        access = try container.decode(String.self, forKey: .access)
        refresh = try container.decode(String.self, forKey: .refresh)
        var user = try container.decode(AuthUser.self, forKey: .user)
        // The user here is the whole profile: its AI switch comes along, so a sign-in opens with the AI tab.
        user.aiEnabled = (try? container.decode(SignedInPreferences.self, forKey: .user))?.preferences?.aiEnabled
        self.user = user
    }
}

/// The part of a sign-in's profile that the user above doesn't read on its own.
private struct SignedInPreferences: Decodable {
    struct Preferences: Decodable {
        let aiEnabled: Bool?
    }

    let preferences: Preferences?
}

struct AuthRefreshResponse: Decodable {
    let access: String
    let refresh: String?
}

struct LoginRequest: Encodable {
    let usernameOrEmail: String
    let password: String
}

struct RegisterRequest: Encodable {
    let username: String
    let email: String
    let password: String
    let passwordConfirm: String
}

#if DEBUG
/// The dev sign-in body is empty: a local backend signs in its one dev user.
struct DevSignInRequest: Encodable {}
#endif

struct RefreshRequest: Encodable {
    let refresh: String
}

struct LogoutRequest: Encodable {
    let refresh: String
}
