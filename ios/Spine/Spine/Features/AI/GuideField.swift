import SketchedSpine
import SwiftUI

/// The glass field and its round button. The button is the arrow that sends; when a change waits and nothing is typed it
/// becomes the green check, the one saturated control in the app, and tapping it saves.
struct GuideField: View {
    @Bindable var model: GuideStageModel
    var focused: FocusState<Bool>.Binding

    @Namespace private var glass

    private var placeholder: String {
        // The opening that failed has nothing to "say again": it says what it always says.
        if let page = model.current, page.isFailed, !page.isOpening { return GuideCopy.placeholderFailed }
        if model.showsCheck { return GuideCopy.placeholderWaiting }
        return model.mediaType.isEmpty ? GuideCopy.placeholder : GuideCopy.placeholder(limitedTo: model.mediaType)
    }

    var body: some View {
        // Read here, on the main actor: the closures that measure are not isolated.
        let space = CoordinateSpace.named(GuideStageSpace.name)
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    // What they type is heard by him; what the model puts in is not.
                    "", text: Binding(get: { model.draft }, set: { model.heard($0) }),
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
                .padding(.horizontal, GuideStageModel.fieldInset)
                .padding(.vertical, GuideStageModel.fieldPadding)
                .frame(minHeight: 44)
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
                .glassEffectID("field", in: glass)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: space) } action: { model.fieldFrame = $0 }

                GuideSendButton(
                    showsCheck: model.showsCheck, isAccepting: model.isAccepting, saveLabel: model.saveLabel,
                    isEnabled: model.canSend || model.showsCheck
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
            .frame(width: 44, height: 44)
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
