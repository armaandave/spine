import SwiftUI

/// The AI tab: a plain chat. Answers stream in, a grey line says what it's doing, and when it isn't sure which title,
/// episode or list you mean it shows them with their posters for you to tap.
struct AIChatView: View {
    @State private var viewModel: AIChatViewModel
    @FocusState private var isComposing: Bool
    @Namespace private var glass

    init(repository: AIRepository, onUnauthorized: @escaping () -> Void) {
        _viewModel = State(initialValue: AIChatViewModel(repository: repository, onUnauthorized: onUnauthorized))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(viewModel.entries) { entry in
                        row(entry)
                    }
                    if viewModel.isAnswering, !isStreamingWords {
                        ProgressView()
                            .tint(.secondary)
                            .padding(.vertical, 4)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .overlay {
                if viewModel.entries.isEmpty {
                    emptyState
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                composer
            }
            .background(HomeDesign.Palette.pageBackground.ignoresSafeArea())
            .navigationTitle("Spine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        viewModel.newChat()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .disabled(viewModel.entries.isEmpty)
                    .accessibilityLabel("New chat")
                }
            }
            .navigationPage(.root)
        }
        // The page is black whatever the phone's setting: grey words and glass have to read on it.
        .environment(\.colorScheme, .dark)
    }

    /// Answers should be plain text, but a model sometimes writes **bold** anyway: show it bold, not as asterisks.
    private static func styled(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    /// Words are arriving: the answer shows them, so the spinner steps aside.
    private var isStreamingWords: Bool {
        if case .answer = viewModel.entries.last?.line { true } else { false }
    }

    @ViewBuilder
    private func row(_ entry: AIChatViewModel.Entry) -> some View {
        switch entry.line {
        case let .mine(text):
            Text(text)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 48)
                .textSelection(.enabled)
        case let .answer(text):
            Text(Self.styled(text))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        case let .step(title):
            Label(title, systemImage: viewModel.isAnswering && entry.id == viewModel.entries.last?.id
                ? "ellipsis" : "checkmark")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .symbolEffect(.variableColor.iterative, isActive: viewModel.isAnswering && entry.id == viewModel.entries.last?.id)
        case let .question(question, picked):
            AIQuestionView(
                question: question,
                picked: picked,
                isOpen: viewModel.openQuestionID == entry.id && !viewModel.isAnswering
            ) { index in
                viewModel.pick(index, in: entry.id)
            }
        case let .problem(message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image("HomeLogoShape")
                .renderingMode(.template)
                .foregroundStyle(.white.opacity(0.9))
            Text("Ask Spine")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            Text("Log something, rate it, update where you are, add it to a list, or ask about your diary.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 40)
        .allowsHitTesting(false)
    }

    private var composer: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask Spine", text: $viewModel.draft, axis: .vertical)
                    .lineLimit(1 ... 5)
                    .focused($isComposing)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .frame(minHeight: 44)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                    .glassEffectID("field", in: glass)

                Button {
                    viewModel.send()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .bold))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID("send", in: glass)
                .disabled(!viewModel.canSend)
                .opacity(viewModel.canSend ? 1 : 0.5)
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

/// "Which one?": each option with its poster, best guess first. A tap answers it; after that the one picked stays lit.
private struct AIQuestionView: View {
    let question: AIQuestion
    let picked: Int?
    let isOpen: Bool
    let onPick: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(question.question)
                .foregroundStyle(.white)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                        Button {
                            onPick(index)
                        } label: {
                            AIOptionTile(option: option)
                                .opacity(picked == nil || picked == index ? 1 : 0.35)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!isOpen)
                    }
                }
            }
            .scrollClipDisabled()
        }
        .sensoryFeedback(.selection, trigger: picked)
    }
}

private struct AIOptionTile: View {
    let option: AIOption

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PosterImage(
                urlString: option.image,
                title: option.title ?? "",
                slot: .carousel,
                mediaType: option.listId == nil ? option.type : nil
            )
            Text(option.title ?? "Untitled")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(width: 100, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// The episode, or what kind it is, its year and who made it; a list's size.
    private var detail: String? {
        if option.listId != nil {
            return option.titles.map { $0 == 1 ? "List · 1 title" : "List · \($0) titles" } ?? "List"
        }
        if let episode = option.episode {
            let number = option.season.map { "S\($0) E\(episode)" } ?? "Episode \(episode)"
            return [number, option.episodeTitle].compactMap { $0 }.joined(separator: " · ")
        }
        let parts = [option.type.flatMap { TrendingTileModel.kind(of: $0) }, option.year, option.by].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
