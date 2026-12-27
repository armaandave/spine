import PhotosUI
import SwiftUI

/// Settings › Profile: how you appear, as your profile's top shows it (your backdrop, your picture on its edge, your
/// name and @username following what you type), then your name, username and location, your bio, and your account.
/// Everything saves on its own: the picture, the backdrop and the private switch as they change, what's typed when you
/// leave its field or the page.
struct SettingsProfilePage: View {
    @Bindable var viewModel: ProfileSettingsViewModel
    @State private var selectedPhotoItem: PhotosPickerItem?
    /// The photo in the crop editor.
    @State private var pickedPhoto: PickedAvatarPhoto?
    @State private var isPhotoPickerPresented = false
    @State private var isPhotoOptionsPresented = false
    @State private var isBackdropSearchPresented = false
    @State private var isBackdropOptionsPresented = false
    @State private var savedCount = 0
    @FocusState private var focus: Field?
    @Environment(\.scenePhase) private var scenePhase

    let fallbackProfile: UserProfile
    let profileRepository: ProfileRepository
    let mediaRepository: MediaRepository
    let onProfileUpdated: (UserProfile) -> Void
    let onUnauthorized: () -> Void

    private enum Field {
        case name, username, location, bio
    }

    /// The longest bio the server keeps, counted as it counts (Unicode scalars).
    private static let bioLimit = 500
    private static let backdropHeight: CGFloat = 176
    private static let avatarSize: CGFloat = 96
    private static let avatarRing: CGFloat = 3
    /// The server's error keys for the name, username and location, in the order their rows show.
    private static let identityErrorKeys = [["display_name", "displayName"], ["username"], ["location"]]
    /// Errors about what's typed here show under their groups; any other reason a save failed is the alert's.
    private static let typedErrorKeys = identityErrorKeys.flatMap { $0 } + ["bio"]

    private var profile: UserProfile {
        viewModel.profile ?? fallbackProfile
    }

    var body: some View {
        SettingsPage(title: "Profile") {
            appearance
            SettingsGroupGap()

            identityGroup
            SettingsErrorNote(message: identityError)
            SettingsGroupGap()

            SettingsMenuHeading(title: "Bio")
            bioGroup
            SettingsErrorNote(message: viewModel.fieldErrors["bio"])
            SettingsGroupGap()

            SettingsMenuHeading(title: "Account")
            accountGroup
        }
        .sensoryFeedback(.success, trigger: savedCount)
        .sensoryFeedback(.selection, trigger: viewModel.isPrivate)
        .sensoryFeedback(trigger: viewModel.errorMessage) { _, message in
            message == nil ? nil : SensoryFeedback.error
        }
        .animation(.easeOut(duration: 0.18), value: viewModel.fieldErrors)
        .onAppear {
            viewModel.isProfilePageShown = true
            viewModel.unsavedProfileMessage = nil
            viewModel.loadIfNeeded(profile: fallbackProfile)
            // Typing that couldn't save as you left keeps its note, so coming back says why.
            guard !viewModel.hasProfileChanges else { return }
            viewModel.errorMessage = nil
            viewModel.fieldErrors = [:]
        }
        .onChange(of: focus) { left, _ in
            guard left != nil else { return }
            Task { await saveTyped() }
        }
        .onDisappear {
            viewModel.isProfilePageShown = false
            Task { await saveTyped() }
        }
        // Leaving the app with a field still being typed in saves it too.
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active else { return }
            Task { await saveTyped() }
        }
        .onChange(of: viewModel.bio) { _, bio in
            guard bio.unicodeScalars.count > Self.bioLimit else { return }
            // Cut on the next turn: cut in the same update, the box goes on showing what was typed past the limit.
            Task { viewModel.bio = Self.clamped(viewModel.bio) }
        }
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            pickedPhoto = PickedAvatarPhoto(item: item)
            selectedPhotoItem = nil
        }
        .photosPicker(
            isPresented: $isPhotoPickerPresented,
            selection: $selectedPhotoItem,
            matching: .images,
            preferredItemEncoding: .current
        )
        .fullScreenCover(item: $pickedPhoto) { picked in
            AvatarCropEditor(
                picked: picked,
                viewModel: viewModel,
                name: previewName,
                username: previewUsername
            ) { updated in
                savedCount += 1
                onProfileUpdated(updated)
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
        .alert("Couldn't save", isPresented: alertBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: How you appear

    /// Your profile's top: the backdrop, your picture on its bottom edge, and your names under it.
    private var appearance: some View {
        ZStack(alignment: .top) {
            backdropButton
            VStack(spacing: 10) {
                avatarButton
                nameLines
            }
            .padding(.top, Self.backdropHeight - Self.ringedAvatarSize / 2)
        }
    }

    private static var ringedAvatarSize: CGFloat {
        avatarSize + avatarRing * 2
    }

    private var backdropURL: URL? {
        URL(string: profile.profileBackdropUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }

    // The pictures are plain buttons, not menus: a menu lifts its picture above everything while it opens and closes,
    // so the backdrop showed over your photo and then dropped back under it.
    private var backdropButton: some View {
        let url = backdropURL
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        return Button {
            if url == nil {
                isBackdropSearchPresented = true
            } else {
                isBackdropOptionsPresented = true
            }
        } label: {
            // The picture fills an overlay, so its width never becomes the page's.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: Self.backdropHeight)
                .overlay {
                    if let url {
                        backdropPicture(url)
                            .transition(.opacity)
                    } else {
                        emptyBackdrop(shape)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.25), value: url)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5) }
                .overlay(alignment: .topTrailing) {
                    GlassBadge(systemName: "photo")
                        // The choices open from the badge, clear of your photo on the bottom edge.
                        .confirmationDialog("Backdrop", isPresented: $isBackdropOptionsPresented, titleVisibility: .hidden) {
                            Button("Choose backdrop") {
                                isBackdropSearchPresented = true
                            }
                            Button("Remove backdrop", role: .destructive) {
                                Task { await removeBackdrop() }
                            }
                        }
                        .padding(12)
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(url == nil ? "Add a backdrop" : "Backdrop")
    }

    private func backdropPicture(_ url: URL) -> some View {
        SpineAsyncImage(url: url) { phase in
            if case let .success(image) = phase {
                image.resizable().scaledToFill()
            } else {
                Color.white.opacity(0.06)
            }
        }
        .overlay(alignment: .bottom) {
            // A soft dark fade over the bottom third, where your picture sits on the edge.
            LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom)
                .frame(height: Self.backdropHeight / 3)
        }
    }

    private func emptyBackdrop(_ shape: RoundedRectangle) -> some View {
        Color.clear
            .modifier(ProfileMenuGroupSurface(shape: shape))
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.system(size: 22, weight: .medium))
                    Text("Add a backdrop")
                        .font(.system(size: 15, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.58))
                // Centred in the part your picture leaves clear.
                .padding(.bottom, Self.ringedAvatarSize / 2)
            }
    }

    private var avatarButton: some View {
        Button {
            if viewModel.pickedAvatar == nil, profile.avatarUrl?.isEmpty != false {
                isPhotoPickerPresented = true
            } else {
                isPhotoOptionsPresented = true
            }
        } label: {
            SettingsAvatar(profile: profile, size: Self.avatarSize, picked: viewModel.pickedAvatar)
                .overlay {
                    if viewModel.isSavingAvatar {
                        ZStack {
                            Circle().fill(.black.opacity(0.35))
                            ProgressView().tint(.white)
                        }
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.18), value: viewModel.isSavingAvatar)
                .padding(Self.avatarRing)
                .background(SpinePalette.pageBackground, in: Circle())
                .contentShape(Circle())
                .overlay(alignment: .bottomTrailing) {
                    GlassBadge(systemName: "camera.fill")
                }
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isSavingAvatar)
        .confirmationDialog("Profile photo", isPresented: $isPhotoOptionsPresented, titleVisibility: .hidden) {
            Button("Choose photo") {
                isPhotoPickerPresented = true
            }
            Button("Remove photo", role: .destructive) {
                Task { await removePhoto() }
            }
        }
        .accessibilityLabel("Profile photo")
    }

    private var nameLines: some View {
        VStack(spacing: 3) {
            Text(previewName)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
            Text("@" + previewUsername)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.58))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }

    /// The name your profile shows: what's typed, else your username, as the server shows an empty name.
    private var previewName: String {
        let name = viewModel.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? previewUsername : name
    }

    private var previewUsername: String {
        viewModel.username.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Typed

    private var identityGroup: some View {
        SettingsMenuGroup {
            SettingsFieldRow(title: "Name", text: $viewModel.displayName, prompt: "Your name")
                .focused($focus, equals: .name)
                .textContentType(.name)
                .submitLabel(.next)
                .onSubmit { focus = .username }
            UsernameFieldRow(text: $viewModel.username)
                .focused($focus, equals: .username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .onSubmit { focus = .location }
            SettingsFieldRow(title: "Location", text: $viewModel.location, prompt: "Optional", showsDivider: false)
                .focused($focus, equals: .location)
                .submitLabel(.next)
                .onSubmit { focus = .bio }
        }
    }

    /// The server's notes on the name, username and location, in the order of their rows.
    private var identityError: String? {
        let messages = Self.identityErrorKeys.compactMap { keys in
            keys.lazy.compactMap { viewModel.fieldErrors[$0] }.first
        }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }

    private var bioGroup: some View {
        let count = viewModel.bio.unicodeScalars.count

        return SettingsMenuGroup {
            VStack(alignment: .trailing, spacing: 8) {
                TextField(
                    "Bio",
                    text: $viewModel.bio,
                    prompt: Text("A line or two about you").foregroundStyle(.white.opacity(0.3)),
                    axis: .vertical
                )
                .lineLimit(3...8)
                .font(.system(size: 16))
                .foregroundStyle(.white.opacity(0.82))
                .focused($focus, equals: .bio)
                .frame(maxWidth: .infinity, alignment: .leading)

                Text("\(count)/\(Self.bioLimit)")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.4))
                    .accessibilityLabel("\(count) of \(Self.bioLimit) characters")
            }
            .padding(16)
        }
    }

    /// The bio cut at the server's limit.
    private static func clamped(_ bio: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: bio.unicodeScalars.prefix(bioLimit))
        return String(scalars)
    }

    // MARK: Account

    private var accountGroup: some View {
        SettingsMenuGroup {
            if let email {
                SettingsInfoRow(title: "Email", value: email)
            }
            SettingsToggleRow(
                title: "Private account",
                detail: "You approve each new follower.",
                isOn: Binding(
                    get: { viewModel.isPrivate },
                    set: { value in
                        Task {
                            if let updated = await viewModel.setPrivate(value) {
                                onProfileUpdated(updated)
                            }
                        }
                    }
                ),
                showsDivider: false
            )
        }
    }

    private var email: String? {
        guard let email = profile.email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty else {
            return nil
        }
        return email
    }

    // MARK: Saving

    /// What's typed saves when you leave its field or the page; a field's note says if it couldn't.
    private func saveTyped() async {
        if let updated = await viewModel.saveTypedChanges() {
            onProfileUpdated(updated)
        }
    }

    /// A save that failed for a reason no field's note gives: offline, the server, the switch, a picture. The crop
    /// editor says its own while it's open.
    private var alertMessage: String? {
        guard pickedPhoto == nil, let message = viewModel.errorMessage, !message.isEmpty,
              !Self.typedErrorKeys.contains(where: { viewModel.fieldErrors[$0] != nil }) else {
            return nil
        }
        return message
    }

    private var alertBinding: Binding<Bool> {
        Binding(
            get: { alertMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }

    private func removePhoto() async {
        if let updated = await viewModel.removeAvatar() {
            savedCount += 1
            onProfileUpdated(updated)
        }
    }

    /// A backdrop chosen or removed saves on its own; what you've typed and not saved yet stays.
    private func applyBackdrop(_ response: ProfileBackdropSaveResponse) {
        let updated = profile.replacingProfileBackdrop(response)
        viewModel.profile = updated
        savedCount += 1
        onProfileUpdated(updated)
    }

    private func removeBackdrop() async {
        do {
            applyBackdrop(try await profileRepository.clearProfileBackdrop())
        } catch {
            if case APIError.unauthorized = error {
                onUnauthorized()
            } else if !(error is CancellationError) {
                viewModel.fieldErrors = [:]
                viewModel.errorMessage = error.localizedDescription
            }
        }
    }
}

/// A small glass circle on a picture, saying it can be changed.
private struct GlassBadge: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 13, weight: .semibold))
            .frame(width: 30, height: 30)
            .glassEffect(.regular, in: .circle)
            .accessibilityHidden(true)
    }
}

/// The username row: a `SettingsFieldRow` with a small "@" just left of what you type.
private struct UsernameFieldRow: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 12) {
            Text("Username")
                .font(SettingsRowText.title)
                .foregroundStyle(SettingsRowText.titleColor)
                .lineLimit(1)
                .layoutPriority(1)

            HandleFieldLayout {
                Text(verbatim: "@")
                    .font(SettingsRowText.value)
                    .foregroundStyle(SettingsRowText.valueColor)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                TextField("Username", text: $text, prompt: Text(verbatim: "username").foregroundStyle(.white.opacity(0.3)))
                    .font(SettingsRowText.value)
                    .foregroundStyle(.white.opacity(0.82))
                    .multilineTextAlignment(.trailing)
                // What the field shows, measured, so the "@" can sit just left of it.
                Text(verbatim: text.isEmpty ? "username" : text)
                    .font(SettingsRowText.value)
                    .lineLimit(1)
                    .hidden()
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
        .settingsRowDivider(true)
    }
}

/// The "@", the field and a hidden copy of what the field shows: the field takes the row's room as the other rows'
/// fields do, and the "@" sits where the copy says the right-aligned text starts.
private struct HandleFieldLayout: Layout {
    private static let gap: CGFloat = 1

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let natural = sizes.first.map { $0.width + Self.gap + (sizes.last?.width ?? 0) } ?? 0
        return CGSize(width: proposal.width ?? natural, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let mark = subviews[0]
        let field = subviews[1]
        let shown = subviews[2]
        let markSize = mark.dimensions(in: .unspecified)
        let fieldWidth = max(0, bounds.width - markSize.width - Self.gap)
        let fieldSize = field.dimensions(in: ProposedViewSize(width: fieldWidth, height: nil))
        let fieldOrigin = CGPoint(x: bounds.maxX - fieldWidth, y: bounds.midY - fieldSize.height / 2)
        field.place(at: fieldOrigin, proposal: ProposedViewSize(width: fieldWidth, height: fieldSize.height))
        shown.place(at: fieldOrigin, proposal: .unspecified)

        // Just left of the text, on its baseline; a name longer than the room keeps the "@" at the left.
        let textWidth = min(shown.sizeThatFits(.unspecified).width, fieldWidth)
        let baseline = fieldOrigin.y + fieldSize[VerticalAlignment.firstTextBaseline]
        mark.place(
            at: CGPoint(x: bounds.maxX - textWidth - Self.gap, y: baseline - markSize[VerticalAlignment.firstTextBaseline]),
            anchor: .topTrailing,
            proposal: .unspecified
        )
    }
}
