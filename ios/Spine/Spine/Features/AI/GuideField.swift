import SwiftUI

/// The glass field and its round button, at Ask Spine's proportions. In the field's leading edge is the media type he is limited
/// to, a menu. The button is the arrow that sends; when a change waits and nothing is typed it becomes the green check, the one
/// saturated control in the app, and tapping it saves.
struct GuideField: View {
    @Bindable var model: GuideStageModel
    let mediaTypes: [String]
    var focused: FocusState<Bool>.Binding

    @Namespace private var glass

    private var placeholder: String {
        // The opening that failed has nothing to "say again": it says what it always says.
        if let page = model.current, page.isFailed, !page.isOpening { return GuideCopy.placeholderFailed }
        if model.showsCheck { return GuideCopy.placeholderWaiting }
        return model.mediaType.isEmpty ? GuideCopy.placeholder : GuideCopy.placeholder(limitedTo: model.mediaType)
    }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                HStack(alignment: .bottom, spacing: 0) {
                    GuideTypeMenu(selection: typeBinding, types: mediaTypes)
                    TextField(
                        // What they type is heard by him; what the model puts in is not.
                        "", text: Binding(get: { model.draft }, set: { model.heard($0) }),
                        prompt: Text(placeholder).foregroundStyle(HomePlastinate.Ink.ink3),
                        axis: .vertical
                    )
                    .lineLimit(1 ... 5)
                    .focused(focused)
                    // As in Search: a title is never "corrected".
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    // A field that grows takes Return as a new line and never submits.
                    .onChange(of: model.draft) { old, _ in model.typed(after: old) }
                    .accessibilityLabel("Message")
                    .padding(.trailing, 20)
                    .padding(.vertical, 16)
                }
                .frame(minHeight: RailPull.circleSize)
                // A tap anywhere on the glass starts typing, not only one on the words.
                .contentShape(.rect(cornerRadius: RailPull.circleSize / 2))
                .onTapGesture { focused.wrappedValue = true }
                .glassEffect(.regular, in: .rect(cornerRadius: RailPull.circleSize / 2))
                .glassEffectID("field", in: glass)

                GuideSendButton(
                    showsCheck: model.showsCheck, isAccepting: model.isAccepting, saveLabel: model.saveLabel,
                    isEnabled: model.canSend || model.showsCheck
                ) {
                    if model.showsCheck { model.confirm() } else { model.send() }
                }
                .glassEffectID("send", in: glass)
            }
        }
    }

    private var typeBinding: Binding<String> {
        Binding(get: { model.mediaType }, set: { type in
            model.mediaType = type
            model.choseType(type)
        })
    }
}

/// The media type he is limited to, in the field's leading edge: its icon in secondary ink, 28 pt on screen and 44 pt to the
/// finger, and the types in a menu with a checkmark on the chosen one.
private struct GuideTypeMenu: View {
    @Binding var selection: String
    let types: [String]

    var body: some View {
        Menu {
            Picker("Media type", selection: $selection) {
                Label("Everything", systemImage: Self.allSymbol).tag("")
                ForEach(types, id: \.self) { type in
                    let theme = MediaTypeTheme.theme(for: type)
                    Label(theme.displayName, systemImage: theme.symbolName).tag(type)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: selection.isEmpty ? Self.allSymbol : MediaTypeTheme.theme(for: selection).symbolName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .padding(.leading, 8)
        .padding(.bottom, 7)
        .accessibilityLabel("Media type")
        .accessibilityValue(selection.isEmpty ? "Everything" : MediaTypeTheme.theme(for: selection).displayName)
    }

    private static let allSymbol = "square.grid.2x2"
}

/// The round button: an arrow while there is something to send, a bright green check while a change waits for you. Tapping the
/// check hands its green to him: the button swells and is at its brightest, then the green leaves it for him; a save that
/// fails gives it back.
struct GuideSendButton: View {
    let showsCheck: Bool
    /// The check was tapped and the save is on its way.
    let isAccepting: Bool
    /// What the check saves, in words: "Save Dune".
    let saveLabel: String
    let isEnabled: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The tap's flash, 0 to 1: the check at its brightest, as the light leaves it.
    @State private var flash = 0.0

    private static let green = HomeDesign.Palette.rewatchGreen
    /// How long the green takes to leave the button: the light's flight to his eye.
    private static let leaving = 0.25

    /// The green is on the button: a check nobody has taken yet.
    private var hasGreen: Bool {
        showsCheck && !isAccepting
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Self.green)
                    .overlay {
                        Circle()
                            .strokeBorder(
                                LinearGradient(colors: [.white.opacity(0.55), .clear], startPoint: .top, endPoint: .center),
                                lineWidth: 1
                            )
                    }
                    .overlay { Circle().fill(.white).opacity(0.4 * flash) }
                    .shadow(color: Self.green.opacity(0.4 + 0.5 * flash), radius: 10 + 8 * flash)
                    .scaleEffect(showsCheck ? 1 : 0.4)
                    .opacity(hasGreen ? 1 : 0)
                    .animation(hasGreen ? .easeOut(duration: 0.25) : .easeIn(duration: Self.leaving), value: hasGreen)
                Image(systemName: showsCheck ? "checkmark" : "arrow.up")
                    .font(.system(size: 17, weight: .bold))
                    // Its own dimness, not the system's: the primary colour of a disabled button was drawn full bright for
                    // the first half second the screen was up, and only then dimmed. The check is black on its green and
                    // white once the green has gone.
                    .foregroundStyle(glyph)
                    .animation(.easeIn(duration: Self.leaving), value: hasGreen)
                    .contentTransition(.symbolEffect(.replace))
            }
            // Swells on the tap. Only the disc: a scaled glass drew its edge off to one side of the button.
            .scaleEffect(isAccepting && !reduceMotion ? 1.12 : 1)
            .animation(.spring(duration: 0.3, bounce: 0.4), value: isAccepting)
            .frame(width: RailPull.circleSize, height: RailPull.circleSize)
            .contentShape(Circle())
        }
        .buttonStyle(GuideSendButtonStyle())
        .glassEffect(showsCheck ? .clear : .regular.interactive(), in: .circle)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.42, bounce: 0.38), value: showsCheck)
        .task(id: isAccepting) {
            guard isAccepting else { return }
            withAnimation(.easeOut(duration: 0.08)) { flash = 1 }
            try? await Task.sleep(for: .milliseconds(80))
            withAnimation(.easeIn(duration: Self.leaving)) { flash = 0 }
        }
        .disabled(!isEnabled)
        .accessibilityLabel(showsCheck ? saveLabel : "Send")
        .accessibilityHint(showsCheck ? "Saves what he is holding" : "")
    }

    private var glyph: Color {
        if hasGreen { return .black }
        return showsCheck ? .white : Color.white.opacity(isEnabled ? 1 : 0.55)
    }
}

/// A press does not dim the button: the check answers a touch with its swell and its light, never with a dimmer one.
private struct GuideSendButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
