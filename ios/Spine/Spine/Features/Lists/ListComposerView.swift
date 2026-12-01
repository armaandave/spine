import SwiftUI

/// Making or editing a list, as the log sheet's sibling: a full-screen sheet with the log's ✕ and ✓, made of the list
/// itself (its first posters blur into the background and stack beside its name) and its titles in one card. Hold a
/// title anywhere to pick it up and drag it (the numbers follow it), let go without moving for its actions, or swipe
/// it left to remove it. Add Titles opens the Search tab's search at half height, so the list stays in view and each
/// pick lands where you can see it.
struct ListComposerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: ListComposerViewModel
    @State private var presentedSheet: ListComposerSheet?
    @State private var showsDiscardConfirmation = false
    /// The row being held: picked up, and being dragged if the finger moves.
    @State private var lift: ListComposerLift?
    /// The row whose actions are showing, after a hold that didn't move.
    @State private var actionsEntryID: String?
    @FocusState private var focusedField: Field?

    private let mediaRepository: MediaRepository
    private let peopleRepository: PeopleRepository
    private let onUnauthorized: () -> Void
    private let onSaved: (Int, ListComposerDraft) -> Void

    private enum Field: Hashable {
        case name
        case description
        case tags
    }

    private static let addRowID = "list-composer-add"
    /// While the search sheet is up, the editor's safe area ends at the half-height sheet's top (it rises to about
    /// mid-screen), so the list's end scrolls to just above the sheet and even a short new list can scroll that far.
    private static let sheetRoom: CGFloat = 470

    init(
        mode: ListComposerMode,
        initialItems: [MediaSummary] = [],
        listRepository: ListRepository,
        mediaRepository: MediaRepository,
        peopleRepository: PeopleRepository,
        currentUserId: Int? = nil,
        onUnauthorized: @escaping () -> Void,
        onSaved: @escaping (Int, ListComposerDraft) -> Void
    ) {
        _viewModel = State(initialValue: ListComposerViewModel(
            mode: mode,
            initialItems: initialItems,
            listRepository: listRepository,
            currentUserId: currentUserId,
            onUnauthorized: onUnauthorized
        ))
        self.mediaRepository = mediaRepository
        self.peopleRepository = peopleRepository
        self.onUnauthorized = onUnauthorized
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    // A section header, not a row: rows clip to the card's corners (as the log sheet's header).
                    Section {
                    } header: {
                        header
                            .textCase(nil)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                    }

                    Section {
                        TextField("Add a description…", text: $viewModel.draft.description, axis: .vertical)
                            .lineLimit(1...6)
                            .focused($focusedField, equals: .description)
                            .accessibilityIdentifier("list-composer.description")
                    }
                    .logRowBackground()

                    Section {
                        Toggle("Ranked", isOn: $viewModel.draft.isRanked)
                            .tint(.green)
                        Picker("Visibility", selection: $viewModel.draft.visibility) {
                            Text("Public").tag("public")
                            Text("Private").tag("private")
                        }
                    }
                    .logRowBackground()

                    if viewModel.canEditTags {
                        LogTagsSection(
                            draft: viewModel.tagDraft,
                            focus: $focusedField,
                            focusValue: .tags,
                            scrollProxy: proxy,
                            suggestions: viewModel.tagSuggestions,
                            footer: viewModel.showsTopTagHint
                                ? "Tag it \(viewModel.topTags[0]) or topalltime to show it as your Top in Stats."
                                : nil
                        )
                    }

                    if isPeople {
                        peopleSection
                    } else {
                        titlesSection
                    }
                }
                .listSectionSpacing(.compact)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .safeAreaPadding(.bottom, presentedSheet == nil ? 0 : Self.sheetRoom)
                .disabled(viewModel.isSaving)
                .onChange(of: presentedSheet) { _, sheet in
                    if sheet != nil {
                        // Once the sheet has risen: scrolling while it presents doesn't stick.
                        revealEnd(proxy, after: .milliseconds(500))
                    }
                }
                .onChange(of: entryCount) { oldCount, newCount in
                    if presentedSheet != nil, newCount > oldCount {
                        revealEnd(proxy)
                    }
                }
            }
            .background(alignment: .top) {
                ListComposerGround(urls: viewModel.artURLs(limit: 4))
            }
            .navigationTitle(viewModel.mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        requestClose()
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                    .disabled(viewModel.isSaving)
                    .accessibilityLabel("Close list editor")
                }

                ToolbarItem(placement: .confirmationAction) {
                    if viewModel.isSaving {
                        ProgressView()
                    } else {
                        Button(role: .confirm) {
                            Task { await save() }
                        } label: {
                            Label(viewModel.primaryActionTitle, systemImage: "checkmark")
                        }
                        .disabled(!viewModel.canSave)
                        .accessibilityLabel(viewModel.primaryActionTitle)
                        .accessibilityIdentifier("list-composer.save")
                    }
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        focusedField = nil
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                statusBanner
            }
            .overlay(alignment: .bottom) {
                undoToast
            }
            .animation(.easeInOut(duration: 0.2), value: removedEntryID)
        }
        .preferredColorScheme(.dark)
        .task {
            await viewModel.loadTagLibrary()
        }
        .onChange(of: viewModel.suggestsTopTags) {
            viewModel.refreshTagSuggestions()
        }
        .sheet(item: $presentedSheet) { sheet in
            picker(for: sheet)
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationContentInteraction(.scrolls)
        }
        .sensoryFeedback(trigger: entryCount) { oldCount, newCount in
            newCount > oldCount ? SensoryFeedback.impact(weight: .light) : .selection
        }
        .interactiveDismissDisabled(viewModel.requiresDiscardConfirmation || viewModel.isSaving)
        .alert("Discard Changes?", isPresented: $showsDiscardConfirmation) {
            Button("Discard Changes", role: .destructive) {
                dismiss()
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text(viewModel.discardConfirmationMessage)
        }
    }

    // MARK: - Header

    /// The log sheet's poster and title, for a list: its first three titles as the cover, its name, and its count.
    private var header: some View {
        HStack(alignment: .bottom, spacing: 16) {
            ListComposerCover(entries: coverEntries, isPeople: isPeople, onAdd: presentPicker)

            VStack(alignment: .leading, spacing: 4) {
                // Explicit colors: the header sits in a section header, which dims .primary.
                TextField(
                    "List name",
                    text: $viewModel.draft.name,
                    prompt: Text("List name").foregroundStyle(.white.opacity(0.32))
                )
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .focused($focusedField, equals: .name)
                .submitLabel(.next)
                .onSubmit { focusedField = .description }
                .accessibilityIdentifier("list-composer.name")

                Text(viewModel.countLine)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                    .contentTransition(.numericText())
                    .animation(.snappy, value: viewModel.countLine)
            }
            .padding(.bottom, 4)

            Spacer(minLength: 0)
        }
    }

    private var coverEntries: [ListComposerCoverEntry] {
        if isPeople {
            return viewModel.draft.people.prefix(3).map { person in
                ListComposerCoverEntry(
                    id: "person-\(person.entryId)",
                    url: person.profileUrl,
                    title: person.name,
                    mediaType: nil,
                    orientation: nil
                )
            }
        }
        return viewModel.draft.items.prefix(3).map { item in
            ListComposerCoverEntry(
                id: item.id,
                url: item.displayPosterURL,
                title: item.title,
                mediaType: item.ref.mediaType,
                orientation: item.posterOrientation
            )
        }
    }

    // MARK: - Titles

    private var titlesSection: some View {
        let items = viewModel.draft.items
        return Section {
            Button(action: presentMediaPicker) {
                ListComposerAddRow(title: "Add Titles")
            }
            .id(Self.addRowID)
            .accessibilityIdentifier("list-composer.add-titles")

            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                ListComposerTitleRow(item: item, rank: viewModel.draft.isRanked ? index + 1 : nil)
                    .id(item.id)
                    .modifier(entryControls(
                        id: item.id,
                        title: item.title,
                        index: index,
                        count: items.count,
                        toTop: { viewModel.moveItemToTop(id: item.id) },
                        toBottom: { viewModel.moveItemToBottom(id: item.id) },
                        remove: { viewModel.removeItem(id: item.id) }
                    ))
            }
        } footer: {
            if items.isEmpty {
                Text("Add a title to save the list.")
            }
        }
        .logRowBackground()
    }

    // MARK: - People

    private var peopleSection: some View {
        let people = viewModel.draft.people
        return Section {
            Button(action: presentPeoplePicker) {
                ListComposerAddRow(title: "Add People")
            }
            .id(Self.addRowID)
            .accessibilityIdentifier("list-composer.add-people")

            ForEach(Array(people.enumerated()), id: \.element.entryId) { index, person in
                ListComposerPersonRow(person: person, rank: viewModel.draft.isRanked ? index + 1 : nil)
                    .id("person-\(person.entryId)")
                    .modifier(entryControls(
                        id: "person-\(person.entryId)",
                        title: person.name,
                        index: index,
                        count: people.count,
                        toTop: { viewModel.movePersonToTop(entryId: person.entryId) },
                        toBottom: { viewModel.movePersonToBottom(entryId: person.entryId) },
                        remove: { viewModel.removePerson(entryId: person.entryId) }
                    ))
            }
        }
        .logRowBackground()
    }

    /// Everything a title or person row does: hold it to pick it up and drag it, let go without moving for its
    /// actions, swipe it left to remove it. VoiceOver gets the same moves as actions.
    private func entryControls(
        id: String,
        title: String,
        index: Int,
        count: Int,
        toTop: @escaping () -> Void,
        toBottom: @escaping () -> Void,
        remove: @escaping () -> Void
    ) -> ListComposerEntryControls {
        ListComposerEntryControls(
            title: title,
            isLifted: lift?.id == id,
            showsActions: Binding(
                get: { actionsEntryID == id },
                set: { if !$0, actionsEntryID == id { actionsEntryID = nil } }
            ),
            canMoveUp: index > 0,
            canMoveDown: index < count - 1,
            hold: ListComposerRowHold(
                onLift: { liftEntry(id: id) },
                onMove: { travel in dragEntry(id: id, travel: travel) },
                onDrop: { moved in dropEntry(id: id, moved: moved) }
            ),
            moveUp: { moveEntry(id: id, by: -1) },
            moveDown: { moveEntry(id: id, by: 1) },
            toTop: {
                withAnimation(.snappy) { toTop() }
                UISelectionFeedbackGenerator().selectionChanged()
            },
            toBottom: {
                withAnimation(.snappy) { toBottom() }
                UISelectionFeedbackGenerator().selectionChanged()
            },
            remove: {
                withAnimation { remove() }
            }
        )
    }

    // MARK: - Holding and dragging

    private func liftEntry(id: String) {
        guard let index = entryIndex(of: id) else { return }
        lift = ListComposerLift(id: id, startIndex: index)
        focusedField = nil
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// The held row moves a place each time the finger travels a row's height, counting from where it was lifted.
    private func dragEntry(id: String, travel: CGFloat) {
        guard let lift, lift.id == id, let current = entryIndex(of: id) else { return }
        let steps = Int((travel / ListComposerRowMetrics.height).rounded())
        let target = min(max(lift.startIndex + steps, 0), entryCount - 1)
        guard target != current else { return }
        withAnimation(.snappy(duration: 0.22)) {
            placeEntry(id: id, from: current, at: target)
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func dropEntry(id: String, moved: Bool) {
        guard lift?.id == id else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            lift = nil
        }
        if moved {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } else {
            // Held without moving: the row's actions.
            actionsEntryID = id
        }
    }

    private func moveEntry(id: String, by offset: Int) {
        guard let current = entryIndex(of: id) else { return }
        let target = min(max(current + offset, 0), entryCount - 1)
        guard target != current else { return }
        withAnimation(.snappy) {
            placeEntry(id: id, from: current, at: target)
        }
    }

    /// Moves an entry so it ends up at `target` (the view model takes SwiftUI's move destinations).
    private func placeEntry(id: String, from current: Int, at target: Int) {
        let destination = target > current ? target + 1 : target
        if isPeople {
            viewModel.movePerson(from: current, to: destination)
        } else {
            viewModel.moveItem(from: current, to: destination)
        }
    }

    private func entryIndex(of id: String) -> Int? {
        if isPeople {
            return viewModel.draft.people.firstIndex { "person-\($0.entryId)" == id }
        }
        return viewModel.draft.items.firstIndex { $0.id == id }
    }

    // MARK: - Bottom: saving, errors, undo

    @ViewBuilder
    private var statusBanner: some View {
        if let error = viewModel.errorMessage {
            VStack(alignment: .leading, spacing: 4) {
                Text(error)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.red)
                if !viewModel.failedItemTitles.isEmpty {
                    Text(viewModel.failedItemTitles.joined(separator: ", "))
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.64))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .accessibilityIdentifier("list-composer.save-error")
        } else if viewModel.isSaving, !viewModel.phaseLabel.isEmpty {
            Text(viewModel.phaseLabel)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 36)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private var undoToast: some View {
        if let removedItem = viewModel.removedItem {
            ListComposerUndoToast(text: "Removed \(removedItem.item.title)") {
                withAnimation { viewModel.undoRemoval() }
            }
            .task(id: removedItem.id) {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                viewModel.clearUndo()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let removedPerson = viewModel.removedPerson {
            ListComposerUndoToast(text: "Removed \(removedPerson.person.name)") {
                withAnimation { viewModel.undoPersonRemoval() }
            }
            .task(id: removedPerson.id) {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                viewModel.clearUndo()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - Pickers

    @ViewBuilder
    private func picker(for sheet: ListComposerSheet) -> some View {
        switch sheet {
        case .mediaPicker:
            ListMediaPickerView(
                viewModel: viewModel,
                mediaRepository: mediaRepository,
                onUnauthorized: onUnauthorized
            )
        case .peoplePicker:
            ListPeoplePickerView(
                viewModel: viewModel,
                peopleRepository: peopleRepository,
                onUnauthorized: onUnauthorized
            )
        }
    }

    // MARK: - Helpers

    private var isPeople: Bool {
        viewModel.draft.listType == .people
    }

    private var entryCount: Int {
        isPeople ? viewModel.draft.people.count : viewModel.draft.items.count
    }

    private var removedEntryID: UUID? {
        viewModel.removedItem?.id ?? viewModel.removedPerson?.id
    }

    /// Scrolls the list's last entry to just above the half-height sheet, so a new pick shows where it landed.
    private func revealEnd(_ proxy: ScrollViewProxy, after delay: Duration = .milliseconds(150)) {
        let target: String = if isPeople {
            viewModel.draft.people.last.map { "person-\($0.entryId)" } ?? Self.addRowID
        } else {
            viewModel.draft.items.last?.id ?? Self.addRowID
        }
        Task { @MainActor in
            // After the sheet's room is added under the list.
            try? await Task.sleep(for: delay)
            withAnimation(.easeOut(duration: 0.3)) {
                proxy.scrollTo(target, anchor: .bottom)
            }
        }
    }

    private func requestClose() {
        guard !viewModel.isSaving else { return }
        if viewModel.requiresDiscardConfirmation {
            showsDiscardConfirmation = true
        } else {
            dismiss()
        }
    }

    private func save() async {
        focusedField = nil
        if let listID = await viewModel.save() {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onSaved(listID, viewModel.draft)
            dismiss()
        } else if viewModel.errorMessage != nil {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private func presentPicker() {
        if isPeople {
            presentPeoplePicker()
        } else {
            presentMediaPicker()
        }
    }

    private func presentMediaPicker() {
        focusedField = nil
        presentedSheet = .mediaPicker
    }

    private func presentPeoplePicker() {
        focusedField = nil
        presentedSheet = .peoplePicker
    }
}

private enum ListComposerSheet: Identifiable {
    case mediaPicker
    case peoplePicker

    var id: String {
        switch self {
        case .mediaPicker: "media-picker"
        case .peoplePicker: "people-picker"
        }
    }
}
