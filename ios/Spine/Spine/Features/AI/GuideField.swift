import SwiftUI

/// The glass field and its round button. The button is the arrow that sends; when a change waits and nothing is typed it
/// becomes the green check, the one saturated control in the app, and tapping it saves.
struct GuideField: View {
    @Bindable var model: GuideStageModel
    var focused: FocusState<Bool>.Binding

    @Namespace private var glass

    private var placeholder: String {
        if model.current?.isFailed == true { return GuideCopy.placeholderFailed }
        return model.showsCheck ? GuideCopy.placeholderWaiting : GuideCopy.placeholder
    }

    var body: some View {
        // Read here, on the main actor: the closures that measure are not isolated.
        let space = CoordinateSpace.named(GuideStageSpace.name)
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    "", text: $model.draft,
                    // While their words are still leaving, the field stays blank: it says it is listening once they are in.
                    prompt: Text(placeholder).foregroundStyle(model.flight == nil ? HomePlastinate.Ink.ink3 : Color.clear),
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
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(minHeight: 44)
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
                .glassEffectID("field", in: glass)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: space) } action: { model.fieldFrame = $0 }

                GuideSendButton(
                    showsCheck: model.showsCheck, saveLabel: model.saveLabel,
                    isEnabled: model.canSend || model.showsCheck && !model.isChecking
                ) {
                    if model.showsCheck { model.confirm() } else { model.send() }
                }
                .glassEffectID("send", in: glass)
                .onGeometryChange(for: CGPoint.self) {
                    let frame = $0.frame(in: space)
                    return CGPoint(x: frame.midX, y: frame.midY)
                } action: { model.sendCenter = $0 }
            }
        }
    }
}

/// The round button: an arrow while there is something to send, a bright green check while a change waits for you.
struct GuideSendButton: View {
    let showsCheck: Bool
    /// What the check saves, in words: "Save Dune".
    let saveLabel: String
    let isEnabled: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let green = HomeDesign.Palette.rewatchGreen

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
                    .shadow(color: Self.green.opacity(0.4), radius: 10)
                    .scaleEffect(showsCheck ? 1 : 0.4)
                    .opacity(showsCheck ? 1 : 0)
                Image(systemName: showsCheck ? "checkmark" : "arrow.up")
                    .font(.system(size: 17, weight: .bold))
                    // Its own dimness, not the system's: the primary colour of a disabled button was drawn full bright for
                    // the first half second the screen was up, and only then dimmed.
                    .foregroundStyle(showsCheck ? Color.black : Color.white.opacity(isEnabled ? 1 : 0.55))
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(showsCheck ? .clear : .regular.interactive(), in: .circle)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.42, bounce: 0.38), value: showsCheck)
        .disabled(!isEnabled)
        // The check dims while the change is being saved.
        .opacity(showsCheck && !isEnabled ? 0.5 : 1)
        .accessibilityLabel(showsCheck ? saveLabel : "Send")
        .accessibilityHint(showsCheck ? "Saves what he is holding" : "")
    }
}
