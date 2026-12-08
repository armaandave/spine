import SwiftUI

// The pages under Settings share the sheet's look: its dark page with the share card's picture washed over the top, glass
// groups of 50 point rows, names on the left and values on the right. Switches and picks take effect as they move;
// typed profile details save when their field is left, and a new password waits for the page's ✓.

extension EnvironmentValues {
    /// The picture washed over the top of Settings and every page under it (the share card's). Set on the sheet's stack.
    @Entry var settingsBackdropURL: URL? = nil
}

/// A page under Settings: the sheet's dark page and picture wash, then its groups, scrolling.
struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    @Environment(\.settingsBackdropURL) private var backdropURL

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                content
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 56)
        }
        .scrollDismissesKeyboard(.interactively)
        // Behind the page, not beside it: the wash is taller than what the keyboard leaves, and as a sibling it made the
        // page taller than the screen, which then sat centred with its top under the bar.
        .background(alignment: .top) {
            SettingsBackdropWash(url: backdropURL)
                .ignoresSafeArea()
        }
        .background {
            SpinePageBackground()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The 28 points between a page's groups, heading included.
struct SettingsGroupGap: View {
    var body: some View {
        Color.clear.frame(height: 28)
    }
}

/// A row's text, as the Settings rows set it.
enum SettingsRowText {
    static let title = Font.system(size: 17, weight: .semibold)
    static let value = Font.system(size: 16, weight: .medium)
    static let detail = Font.system(size: 13)
    static let titleColor = Color.white.opacity(0.9)
    static let valueColor = Color.white.opacity(0.58)
    static let detailColor = Color.white.opacity(0.5)
    static let red = Color(red: 1, green: 69 / 255, blue: 58 / 255)
}

extension View {
    /// The hairline under a row, starting at its text.
    func settingsRowDivider(_ shows: Bool, leading: CGFloat = 16) -> some View {
        overlay(alignment: .bottom) {
            if shows {
                Rectangle()
                    .fill(.white.opacity(0.12))
                    .frame(height: 0.5)
                    .padding(.leading, leading)
            }
        }
    }
}

/// A switch row: its name, a line on what it does, the switch.
struct SettingsToggleRow<Leading: View>: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool
    var showsDivider = true
    @ViewBuilder let leading: Leading

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 14) {
                leading
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(SettingsRowText.title)
                        .foregroundStyle(SettingsRowText.titleColor)
                    if let detail {
                        Text(detail)
                            .font(SettingsRowText.detail)
                            .foregroundStyle(SettingsRowText.detailColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .tint(.green)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(detail ?? ""))
        .padding(.horizontal, 16)
        .padding(.vertical, detail == nil ? 0 : 12)
        .frame(minHeight: 50)
        .settingsRowDivider(showsDivider)
    }
}

extension SettingsToggleRow where Leading == EmptyView {
    init(title: String, detail: String? = nil, isOn: Binding<Bool>, showsDivider: Bool = true) {
        self.init(title: title, detail: detail, isOn: isOn, showsDivider: showsDivider) { EmptyView() }
    }
}

/// A typed field: its name on the left, what you type on the right, where Settings rows show their values.
struct SettingsFieldRow: View {
    let title: String
    @Binding var text: String
    var prompt = ""
    var isSecure = false
    var showsDivider = true

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(SettingsRowText.title)
                .foregroundStyle(SettingsRowText.titleColor)
                .lineLimit(1)
                .layoutPriority(1)

            Group {
                if isSecure {
                    SecureField(title, text: $text, prompt: promptText)
                } else {
                    TextField(title, text: $text, prompt: promptText)
                }
            }
            .font(SettingsRowText.value)
            .foregroundStyle(.white.opacity(0.82))
            .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
        .settingsRowDivider(showsDivider)
    }

    private var promptText: Text {
        Text(prompt).foregroundStyle(.white.opacity(0.3))
    }
}

/// A row that only shows a value: no chevron, nothing to tap.
struct SettingsInfoRow: View {
    let title: String
    let value: String
    var showsDivider = true

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(SettingsRowText.title)
                .foregroundStyle(SettingsRowText.titleColor)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 12)
            Text(value)
                .font(SettingsRowText.value)
                .monospacedDigit()
                .foregroundStyle(SettingsRowText.valueColor)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
        .settingsRowDivider(showsDivider)
        .accessibilityElement(children: .combine)
    }
}

/// The small grey line under a group, saying what it does.
struct SettingsFootnote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.white.opacity(0.46))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What the server said was wrong, in red under the group it's about.
struct SettingsErrorNote: View {
    let message: String?

    var body: some View {
        if let message, !message.isEmpty {
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(SettingsRowText.red)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
        }
    }
}

/// The page's ✓: saves what you typed, a spinner while it does, and stays dim until there's something to save.
struct SettingsConfirmToolbar: ToolbarContent {
    let isSaving: Bool
    let canSave: Bool
    var label = "Save"
    let save: () async -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            if isSaving {
                ProgressView()
            } else {
                Button(role: .confirm) {
                    Task { await save() }
                } label: {
                    Label(label, systemImage: "checkmark")
                }
                .disabled(!canSave)
                .accessibilityLabel(label)
            }
        }
    }
}
