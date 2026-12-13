import XCTest
@testable import Spine

@MainActor
final class SettingsPrivateSwitchTests: XCTestCase {
    func testThePrivateSwitchSavesOnlyItself() async {
        // Settings › Profile's switch saves as it moves: it sends nothing else, and what's typed waits for its field to be left.
        let profiles = PrivateSwitchProfileRepository(profile: TVTrackingSurfacesTests.profile(enabled: ["movie"]))
        let viewModel = ProfileSettingsViewModel(
            profileRepository: profiles,
            mediaRepository: SurfacesMediaRepository(),
            onUnauthorized: {}
        )
        viewModel.load(profile: profiles.profile)
        viewModel.displayName = "Typed, not saved"

        let updated = await viewModel.setPrivate(true)

        XCTAssertEqual(profiles.requests, [ProfileUpdateRequest(isPrivate: true)])
        XCTAssertEqual(updated?.isPrivate, true)
        XCTAssertTrue(viewModel.isPrivate)
        XCTAssertEqual(viewModel.profile?.isPrivate, true)
        XCTAssertEqual(viewModel.displayName, "Typed, not saved")
    }

    func testAFailedSaveTurnsThePrivateSwitchBack() async {
        let profiles = PrivateSwitchProfileRepository(
            profile: TVTrackingSurfacesTests.profile(enabled: ["movie"]),
            failure: URLError(.notConnectedToInternet)
        )
        let viewModel = ProfileSettingsViewModel(
            profileRepository: profiles,
            mediaRepository: SurfacesMediaRepository(),
            onUnauthorized: {}
        )
        viewModel.load(profile: profiles.profile)

        let updated = await viewModel.setPrivate(true)

        XCTAssertNil(updated)
        XCTAssertFalse(viewModel.isPrivate)
        XCTAssertEqual(viewModel.profile?.isPrivate, false)
        XCTAssertNotNil(viewModel.errorMessage, "The page's alert says why")
    }
}

/// Answers the profile saves the private switch makes, or fails them.
private final class PrivateSwitchProfileRepository: ProfileRepository {
    let profile: UserProfile
    let failure: Error?
    private(set) var requests: [ProfileUpdateRequest] = []

    init(profile: UserProfile, failure: Error? = nil) {
        self.profile = profile
        self.failure = failure
    }

    func me() async throws -> UserProfile { profile }

    func updateProfile(_ request: ProfileUpdateRequest) async throws -> UserProfile {
        requests.append(request)
        if let failure {
            throw failure
        }
        return UserProfile(
            id: profile.id,
            username: request.username ?? profile.username,
            displayName: request.displayName ?? profile.displayName,
            email: profile.email,
            bio: request.bio ?? profile.bio,
            pronouns: request.pronouns ?? profile.pronouns,
            location: request.location ?? profile.location,
            avatarUrl: profile.avatarUrl,
            profileBackdropUrl: profile.profileBackdropUrl,
            profileBackdropItem: profile.profileBackdropItem,
            isPrivate: request.isPrivate ?? profile.isPrivate,
            viewerRelationship: profile.viewerRelationship,
            counts: profile.counts,
            hallOfFame: profile.hallOfFame,
            preferences: profile.preferences
        )
    }

    func uploadAvatar(imageData: Data, fileName: String, mimeType: String) async throws -> String? { fatalError("Not used") }
    func deleteAvatar() async throws -> String? { fatalError("Not used") }
    func saveProfileBackdrop(ref: MediaRef, backdropURL: String) async throws -> ProfileBackdropSaveResponse { fatalError("Not used") }
    func clearProfileBackdrop() async throws -> ProfileBackdropSaveResponse { fatalError("Not used") }
    func updatePreferences(_ request: PreferencesUpdateRequest) async throws -> UserPreferences { fatalError("Not used") }
    func changePassword(_ request: PasswordChangeRequest) async throws { fatalError("Not used") }
    func saveHallOfFame(refs: [MediaRef]) async throws -> [MediaSummary] { fatalError("Not used") }
}
