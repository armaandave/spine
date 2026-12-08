import PhotosUI
import SwiftUI

struct SettingsProfilePage: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: ProfileSettingsViewModel
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isBackdropSearchPresented = false

    let fallbackProfile: UserProfile
    let profileRepository: ProfileRepository
    let mediaRepository: MediaRepository
    let onProfileUpdated: (UserProfile) -> Void
    let onUnauthorized: () -> Void

    private var profile: UserProfile {
        viewModel.profile ?? fallbackProfile
    }

    var body: some View {
        ZStack {
            SpinePageBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    profilePhotoSection
                    identitySection
                    privacySection
                    SettingsStatusMessage(viewModel: viewModel)

                    SettingsSaveButton(
                        title: "Save Profile",
                        isSaving: viewModel.isSavingProfile,
                        isDisabled: !viewModel.hasProfileChanges
                    ) {
                        if let updated = await viewModel.saveProfile() {
                            onProfileUpdated(updated)
                            dismiss()
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 36)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: selectedPhotoItem) { _, item in
            Task {
                if let updated = await viewModel.saveAvatar(from: item) {
                    onProfileUpdated(updated)
                }
                selectedPhotoItem = nil
            }
        }
        .fullScreenCover(isPresented: $isBackdropSearchPresented) {
            ProfileBackdropSearchView(
                mediaRepository: mediaRepository,
                profileRepository: profileRepository,
                currentBackdropURL: profile.profileBackdropUrl,
                onUnauthorized: onUnauthorized
            ) { response in
                applyBackdrop(response)
            }
        }
    }

    private var profilePhotoSection: some View {
        let isSavingAvatar = viewModel.isSavingAvatar

        return SettingsGroup(title: "How you appear") {
            SettingsCard {
                VStack(spacing: 18) {
                    HStack(spacing: 16) {
                        SettingsAvatar(profile: profile, size: 82)

                        VStack(alignment: .leading, spacing: 10) {
                            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                Label(isSavingAvatar ? "Uploading" : "Change Photo", systemImage: "camera.fill")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .disabled(viewModel.isSavingAvatar)

                            if profile.avatarUrl != nil {
                                Button("Remove Photo", role: .destructive) {
                                    Task {
                                        if let updated = await viewModel.removeAvatar() {
                                            onProfileUpdated(updated)
                                        }
                                    }
                                }
                                .font(.subheadline.weight(.semibold))
                                .disabled(viewModel.isSavingAvatar)
                            }
                        }

                        Spacer(minLength: 0)
                    }

                    SettingsDivider()

                    Button {
                        isBackdropSearchPresented = true
                    } label: {
                        SettingsActionRow(
                            title: "Choose Profile Backdrop",
                            systemName: "photo.on.rectangle.angled"
                        )
                    }
                    .buttonStyle(.plain)

                    if profile.profileBackdropUrl != nil {
                        SettingsDivider()

                        Button(role: .destructive) {
                            Task { await removeBackdrop() }
                        } label: {
                            SettingsActionRow(
                                title: "Remove Profile Backdrop",
                                systemName: "trash.fill",
                                tint: .red
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
        }
    }

    private var identitySection: some View {
        SettingsGroup(title: "Identity") {
            SettingsCard {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsTextField(title: "Display name", text: $viewModel.displayName)
                        SettingsFieldError(viewModel: viewModel, keys: ["display_name", "displayName"])
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsTextField(title: "Username", text: $viewModel.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SettingsFieldError(viewModel: viewModel, keys: ["username"])
                    }
                    if let email = profile.email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
                        SettingsReadOnlyField(title: "Email", value: email)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsTextField(title: "Location", text: $viewModel.location)
                        SettingsFieldError(viewModel: viewModel, keys: ["location"])
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsTextField(title: "Bio", text: $viewModel.bio, axis: .vertical)
                        SettingsFieldError(viewModel: viewModel, keys: ["bio"])
                    }
                }
                .padding(16)
            }
        }
    }

    private var privacySection: some View {
        SettingsGroup(title: "Privacy") {
            SettingsCard {
                Toggle(isOn: $viewModel.isPrivate) {
                    SettingsControlLabel(
                        title: "Private Account",
                        detail: "You approve new followers.",
                        systemName: "lock.fill"
                    )
                }
                .tint(.green)
                .padding(16)

                SettingsFieldError(viewModel: viewModel, keys: ["is_private", "profile_private"])
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
    }

    private func applyBackdrop(_ response: ProfileBackdropSaveResponse) {
        let updated = profile.replacingProfileBackdrop(response)
        viewModel.load(profile: updated)
        onProfileUpdated(updated)
    }

    private func removeBackdrop() async {
        do {
            applyBackdrop(try await profileRepository.clearProfileBackdrop())
        } catch {
            viewModel.errorMessage = error.localizedDescription
        }
    }
}
