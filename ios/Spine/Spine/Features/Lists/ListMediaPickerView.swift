import SwiftUI

/// A list's Add Titles: the Search tab's own search, in a full sheet over the editor. Tapping a title adds it to the
/// list or takes it back out (the circle at the row's end says which), and ✓ closes.
struct ListMediaPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mediaLensStore = MediaLensStore(
        defaults: UserDefaults(suiteName: "ListTitlesSearch") ?? .standard
    )

    let viewModel: ListComposerViewModel
    let mediaRepository: MediaRepository
    let onUnauthorized: () -> Void

    var body: some View {
        SearchViewContent(
            mediaRepository: mediaRepository,
            mediaLensStore: mediaLensStore,
            title: "Add Titles",
            onDone: { dismiss() },
            isPicked: { viewModel.contains($0) },
            onUnauthorized: onUnauthorized,
            onSelect: { viewModel.toggleSelection($0) }
        )
        .preferredColorScheme(.dark)
    }
}
