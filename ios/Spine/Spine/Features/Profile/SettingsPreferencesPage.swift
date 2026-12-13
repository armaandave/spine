import SwiftUI

/// Settings › Media & preferences: the kinds of media you track. Each switch saves as it moves. A type that's off leaves
/// Spine's pages and nothing of it is deleted; the last one on stays on.
struct SettingsPreferencesPage: View {
    @Bindable var viewModel: ProfileSettingsViewModel
    let onProfileUpdated: (UserProfile) -> Void

    var body: some View {
        SettingsPage(title: "Media & preferences") {
            SettingsMenuHeading(title: "What you track")

            SettingsMenuGroup {
                if viewModel.mediaTypes.isEmpty {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    ForEach(viewModel.mediaTypes, id: \.self) { mediaType in
                        row(mediaType)
                    }
                }
            }

            SettingsFootnote(text: "Types you turn off are hidden around Spine. Nothing you logged is deleted.")
        }
        .sensoryFeedback(.selection, trigger: viewModel.enabledMediaTypes)
        .alert("Couldn't save", isPresented: saveErrorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.mediaTypeSaveError ?? "")
        }
    }

    private func row(_ mediaType: String) -> some View {
        let theme = MediaTypeTheme.theme(for: mediaType)
        let isOn = viewModel.enabledMediaTypes.contains(mediaType)

        return SettingsToggleRow(
            title: theme.displayName,
            isOn: Binding(
                get: { viewModel.enabledMediaTypes.contains(mediaType) },
                set: { enabled in
                    Task {
                        if let updated = await viewModel.setMediaType(mediaType, enabled: enabled) {
                            onProfileUpdated(updated)
                        }
                    }
                }
            ),
            showsDivider: mediaType != viewModel.mediaTypes.last
        ) {
            MediaTypeGlyph(theme: theme, size: 16)
                .frame(width: 26, height: 26)
                .opacity(isOn ? 0.92 : 0.38)
                .animation(.easeOut(duration: 0.18), value: isOn)
                .accessibilityHidden(true)
        }
        // The last type on stays on, so its switch can't move.
        .disabled(isOn && viewModel.enabledMediaTypes.count == 1)
    }

    private var saveErrorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.mediaTypeSaveError != nil },
            set: { if !$0 { viewModel.mediaTypeSaveError = nil } }
        )
    }
}
