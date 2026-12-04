import SwiftUI

/// Settings › AI: the switch for the AI chat. On, its tab takes the center and Library opens from your profile.
struct AISettingsView: View {
    @Bindable var viewModel: ProfileSettingsViewModel
    let onProfileUpdated: (UserProfile) -> Void

    var body: some View {
        ZStack {
            SpinePageBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsCard {
                        Toggle(isOn: Binding(
                            get: { viewModel.aiEnabled },
                            set: { enabled in
                                Task {
                                    if let updated = await viewModel.setAIEnabled(enabled) {
                                        onProfileUpdated(updated)
                                    }
                                }
                            }
                        )) {
                            SettingsControlLabel(
                                title: "AI chat",
                                detail: "Log, rate and find things by asking. It takes the center tab; Library moves to your profile.",
                                systemName: "sparkles"
                            )
                        }
                        .tint(.green)
                        .padding(16)
                    }
                    Text("What you send, and what it reads from your Spine to answer (your diary, library, lists and the names of people you follow), goes to AI models through OpenRouter.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.46))
                        .padding(.horizontal, 3)
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 36)
            }
        }
        .navigationTitle("AI")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn't save", isPresented: Binding(
            get: { viewModel.aiSaveError != nil },
            set: { if !$0 { viewModel.aiSaveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.aiSaveError ?? "")
        }
    }
}
