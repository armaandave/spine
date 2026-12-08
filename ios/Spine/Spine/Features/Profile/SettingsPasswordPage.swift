import SwiftUI

/// Settings › Password: your current password, then the new one twice. The two checks under the fields tick as they come
/// true, and the ✓ saves once both have.
struct SettingsPasswordPage: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: ProfileSettingsViewModel
    @FocusState private var focus: Field?
    @State private var savedCount = 0

    private enum Field {
        case current, new, verify
    }

    var body: some View {
        SettingsPage(title: "Password") {
            SettingsMenuGroup {
                SettingsFieldRow(title: "Current", text: $viewModel.oldPassword, prompt: "Required", isSecure: true)
                    .focused($focus, equals: .current)
                    .textContentType(.password)
                    .submitLabel(.next)
                    .onSubmit { focus = .new }
                SettingsFieldRow(title: "New", text: $viewModel.newPassword, prompt: "Required", isSecure: true)
                    .focused($focus, equals: .new)
                    .textContentType(.newPassword)
                    .submitLabel(.next)
                    .onSubmit { focus = .verify }
                SettingsFieldRow(
                    title: "Verify",
                    text: $viewModel.newPasswordConfirm,
                    prompt: "Required",
                    isSecure: true,
                    showsDivider: false
                )
                .focused($focus, equals: .verify)
                .textContentType(.newPassword)
                .submitLabel(.done)
                .onSubmit { Task { await save() } }
            }

            SettingsErrorNote(message: viewModel.errorMessage)

            VStack(alignment: .leading, spacing: 9) {
                PasswordCheck(title: "8 or more characters", isMet: isLongEnough)
                PasswordCheck(title: "Both new ones match", isMet: matches)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toolbar {
            SettingsConfirmToolbar(isSaving: viewModel.isSavingPassword, canSave: canSave) {
                await save()
            }
        }
        .sensoryFeedback(.success, trigger: savedCount)
        .animation(.easeOut(duration: 0.18), value: viewModel.errorMessage)
        .onAppear {
            viewModel.errorMessage = nil
            viewModel.fieldErrors = [:]
            focus = .current
        }
    }

    private var isLongEnough: Bool {
        viewModel.newPassword.count >= 8
    }

    private var matches: Bool {
        !viewModel.newPassword.isEmpty && viewModel.newPassword == viewModel.newPasswordConfirm
    }

    private var canSave: Bool {
        !viewModel.oldPassword.isEmpty && isLongEnough && matches
    }

    private func save() async {
        guard canSave, !viewModel.isSavingPassword else { return }
        if await viewModel.changePassword() {
            savedCount += 1
            dismiss()
        }
    }
}

/// One of the password page's checks: an empty ring, then a green tick once it's true.
private struct PasswordCheck: View {
    let title: String
    let isMet: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isMet ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isMet ? Color.green : Color.white.opacity(0.28))
                .contentTransition(.symbolEffect(.replace))
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(isMet ? 0.78 : 0.46))
        }
        .animation(.easeOut(duration: 0.18), value: isMet)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isMet ? "Done" : "Not yet")
    }
}
