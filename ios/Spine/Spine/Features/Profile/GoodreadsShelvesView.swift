import SwiftUI

/// Asks what the books on someone's own Goodreads shelves are, each shelf set to our guess.
struct GoodreadsShelvesView: View {
    @Bindable var coordinator: GoodreadsImportCoordinator
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach($coordinator.shelves) { $shelf in
                        Picker(selection: $shelf.status) {
                            ForEach(GoodreadsShelf.statuses, id: \.self) { status in
                                Text(status == "In progress" ? MediaRef.inProgressWord(mediaType: "book") : status)
                                    .tag(status)
                            }
                        } label: {
                            Text(shelf.name)
                            Text(shelf.count == 1 ? "1 book" : "\(shelf.count) books")
                        }
                    }
                } header: {
                    Text("Goodreads doesn't say if you finished these. Check our guesses.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                        .textCase(nil)
                        .padding(.bottom, 6)
                }
                .logRowBackground()
            }
            .scrollContentBackground(.hidden)
            .background(SpinePageBackground())
            .navigationTitle("Your Shelves")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close, action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import", action: coordinator.importSortedShelves)
                }
            }
        }
        .tint(.white)
    }
}

/// What to check after an import, such as a book it couldn't find, a line each.
struct GoodreadsProblemList: View {
    @Environment(\.dismiss) private var dismiss

    let problems: [String]

    var body: some View {
        NavigationStack {
            List(Array(problems.enumerated()), id: \.offset) { _, problem in
                Text(problem)
                    .font(.subheadline)
                    .logRowBackground()
            }
            .scrollContentBackground(.hidden)
            .background(SpinePageBackground())
            .navigationTitle("To Check")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
