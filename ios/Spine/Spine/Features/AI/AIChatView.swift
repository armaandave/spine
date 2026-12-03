import SwiftUI

/// The AI tab: a creature made of the app's logo, one exchange at a time. You say something; he answers with a line and
/// at most one thing in his hands, made of pieces of the app you already know; nothing is saved until you tap the check.
struct AIChatView: View {
    @State private var model: GuideStageModel
    private let repository: AIRepository
    private let enabledMediaTypes: [String]?
    private let selectedTab: AppTab

    init(
        repository: AIRepository,
        enabledMediaTypes: [String]? = nil,
        selectedTab: AppTab = .ai,
        onUnauthorized: @escaping () -> Void
    ) {
        self.repository = repository
        self.enabledMediaTypes = enabledMediaTypes
        self.selectedTab = selectedTab
        _model = State(initialValue: GuideStageModel(repository: repository, onUnauthorized: onUnauthorized))
    }

    /// The types the person has on, as every type picker lists them.
    private var mediaTypes: [String] {
        enabledMediaTypes.map(APIConstants.pickerMediaTypes(enabled:)) ?? APIConstants.fallbackMediaTypes
    }

    var body: some View {
        NavigationStack {
            GuideStageView(model: model, mediaTypes: mediaTypes, isOnScreen: selectedTab == .ai)
                .toolbar(.hidden, for: .navigationBar)
                .navigationPage(.root)
        }
        // The page is black whatever the phone's setting: grey words and glass have to read on it.
        .environment(\.colorScheme, .dark)
        // The tab bar's glass is made for the black too, from the first frame: on a phone in light mode it starts light and
        // takes most of a second to notice the black behind it. Only while this tab is the one on screen: the page stays
        // loaded once opened, and the other tabs are not dark.
        .preferredColorScheme(selectedTab == .ai ? .dark : nil)
        .environment(\.guideRepository, repository)
    }
}
