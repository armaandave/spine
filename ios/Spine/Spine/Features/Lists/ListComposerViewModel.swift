import Foundation
import Observation

enum ListComposerMode: Identifiable {
    case create(CustomListType)
    case edit(CustomListDetail)

    var id: String {
        switch self {
        case let .create(type):
            "create-\(type.rawValue)"
        case let .edit(list):
            "edit-\(list.id)"
        }
    }

    var title: String {
        switch self {
        case let .create(type): type == .people ? "New People List" : "New List"
        case .edit: "Edit List"
        }
    }

    var listType: CustomListType {
        switch self {
        case let .create(type): type
        case let .edit(list): list.listType
        }
    }
}

struct ListComposerDraft: Equatable {
    var listType: CustomListType
    var name: String
    var description: String
    var visibility: String
    var isRanked: Bool
    var items: [MediaSummary]
    var people: [PersonListEntry]

    static func empty(type: CustomListType) -> ListComposerDraft {
        ListComposerDraft(
            listType: type,
            name: "",
            description: "",
            visibility: "private",
            isRanked: false,
            items: [],
            people: []
        )
    }
}

enum ListComposerSavePhase: Equatable {
    case idle
    case reconciling
    case savingDetails
    case adding(current: Int, total: Int)
    case removing(current: Int, total: Int)
    case savingOrder
    case reloading
    case failed

    var label: String {
        switch self {
        case .idle:
            ""
        case .reconciling:
            "Checking saved changes…"
        case .savingDetails:
            "Saving list details…"
        case let .adding(current, total):
            "Adding \(current) of \(total)…"
        case let .removing(current, total):
            "Removing \(current) of \(total)…"
        case .savingOrder:
            "Saving item order…"
        case .reloading:
            "Finishing up…"
        case .failed:
            "Retry Save"
        }
    }
}

struct RemovedListComposerItem: Identifiable {
    let id = UUID()
    let item: MediaSummary
    let index: Int
}

struct RemovedListComposerPerson: Identifiable {
    let id = UUID()
    let person: PersonListEntry
    let index: Int
}

@MainActor
@Observable
final class ListComposerViewModel {
    var draft: ListComposerDraft
    var phase: ListComposerSavePhase = .idle
    var errorMessage: String?
    var failedItemTitles: [String] = []
    var removedItem: RemovedListComposerItem?
    var removedPerson: RemovedListComposerPerson?
    /// The list's tags, edited with the log sheet's tag pieces.
    let tagDraft: LogTagDraft
    /// Only the list's owner writes its tags (STAT-402); collaborators never see them here.
    let canEditTags: Bool

    let mode: ListComposerMode

    private let initialDraft: ListComposerDraft
    private let initialTags: [String]
    private let currentUserId: Int?
    private let now: () -> Date
    private var listTagLibrary: [DiaryTagSuggestion] = []
    private let listRepository: ListRepository
    private let onUnauthorized: () -> Void
    private var serverListID: Int?
    private var serverItemsByRefID: [String: MediaSummary]
    private var serverPeopleByEntryID: [Int: PersonListEntry]
    /// What was taken out here. Only these leave the server's list: an entry that's merely missing from the draft
    /// is one another editor added.
    private var removedItemRefIDs = Set<String>()
    private var removedPersonRefs = Set<PersonRef>()
    private var needsReconciliation = false
    private var nextTemporaryPersonEntryID = -1

    init(
        mode: ListComposerMode,
        initialItems: [MediaSummary] = [],
        listRepository: ListRepository,
        currentUserId: Int? = nil,
        now: @escaping () -> Date = Date.init,
        onUnauthorized: @escaping () -> Void
    ) {
        self.mode = mode
        self.listRepository = listRepository
        self.currentUserId = currentUserId
        self.now = now
        self.onUnauthorized = onUnauthorized
        canEditTags = ListTagRules.canEditTags(mode: mode, currentUserId: currentUserId)
        switch mode {
        case .create:
            initialTags = []
        case let .edit(list):
            initialTags = ListTagRules.normalized(list.tags)
        }
        tagDraft = LogTagDraft(
            tags: initialTags,
            maximumCount: ListTagRules.maximumCount,
            maximumLength: ListTagRules.maximumLength
        )

        switch mode {
        case let .create(type):
            var draft = ListComposerDraft.empty(type: type)
            if type == .media {
                draft.items = initialItems
            }
            self.draft = draft
            initialDraft = draft
            serverListID = nil
            serverItemsByRefID = [:]
            serverPeopleByEntryID = [:]
        case let .edit(list):
            let draft = ListComposerDraft(
                listType: list.listType,
                name: list.name,
                description: list.description,
                visibility: list.visibility == "public" ? "public" : "private",
                isRanked: list.isRanked,
                items: list.items,
                people: list.people
            )
            self.draft = draft
            initialDraft = draft
            serverListID = list.id
            serverItemsByRefID = Dictionary(uniqueKeysWithValues: list.items.map { ($0.ref.id, $0) })
            serverPeopleByEntryID = Dictionary(uniqueKeysWithValues: list.people.map { ($0.entryId, $0) })
        }
    }

    var isSaving: Bool {
        phase != .idle && phase != .failed
    }

    var isDirty: Bool {
        draft != initialDraft || (canEditTags && ListTagRules.normalized(tagDraft.tags) != initialTags)
    }

    /// A ranked media list can be Stats' Top, so its tags suggest the Top tags. A list with positions
    /// counts as ranked, as Stats counts it (STAT-206).
    var suggestsTopTags: Bool {
        draft.listType == .media && (draft.isRanked || draft.items.contains { $0.position != nil })
    }

    var topTags: [String] {
        ListTagRules.topTags(year: Calendar.current.component(.year, from: now()))
    }

    /// Loads the user's own list tags for suggestions. Without them, only the Top tags are suggested.
    func loadTagLibrary() async {
        guard canEditTags else { return }
        refreshTagSuggestions()
        do {
            let lists = try await listRepository.list()
            listTagLibrary = ListTagRules.counted(lists, ownerId: currentUserId)
        } catch {
            handleUnauthorized(error)
        }
        refreshTagSuggestions()
    }

    /// The suggestions to show: the draft's, less any Top tag the list already has in another
    /// spelling ("TOP all time" already is topalltime).
    var tagSuggestions: [DiaryTagSuggestion] {
        let present = Set(tagDraft.tags.compactMap(ListTagRules.topTag(for:)))
        return tagDraft.suggestions.filter { suggestion in
            ListTagRules.topTag(for: suggestion.name).map { !present.contains($0) } ?? true
        }
    }

    /// The "Tag it top2026 or topalltime" hint, until the list has a Top tag.
    var showsTopTagHint: Bool {
        suggestsTopTags && !tagDraft.tags.contains { ListTagRules.topTag(for: $0) != nil }
    }

    /// Call when Ranked changes, so the Top tags come and go with it.
    func refreshTagSuggestions() {
        guard canEditTags else { return }
        tagDraft.useLibrary(ListTagRules.library(
            listTags: listTagLibrary,
            topTags: suggestsTopTags ? topTags : []
        ))
    }

    var requiresDiscardConfirmation: Bool {
        isDirty || phase == .failed || needsReconciliation
    }

    var canSave: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (draft.listType == .people || !draft.items.isEmpty)
            && !isSaving
    }

    var primaryActionTitle: String {
        if phase == .failed {
            return "Retry Save"
        }
        switch mode {
        case .create: return "Create List"
        case .edit: return "Save Changes"
        }
    }

    var phaseLabel: String {
        if phase == .savingOrder, draft.listType == .people {
            return "Saving people order…"
        }
        return phase.label
    }

    var discardConfirmationMessage: String {
        draft.listType == .people
            ? "Your list details, people changes, and order have not been saved."
            : "Your list details, media selections, and order have not been saved."
    }

    func contains(_ item: MediaSummary) -> Bool {
        draft.items.contains { $0.ref.id == item.ref.id }
    }

    func toggleSelection(_ item: MediaSummary) {
        if let index = draft.items.firstIndex(where: { $0.ref.id == item.ref.id }) {
            draft.items.remove(at: index)
            removedItemRefIDs.insert(item.ref.id)
        } else {
            draft.items.append(item)
            removedItemRefIDs.remove(item.ref.id)
        }
        removedItem = nil
        removedPerson = nil
        clearFailure()
    }

    func removeItem(id: String) {
        guard let index = draft.items.firstIndex(where: { $0.id == id }) else { return }
        let item = draft.items.remove(at: index)
        removedItemRefIDs.insert(item.ref.id)
        removedItem = RemovedListComposerItem(item: item, index: index)
        removedPerson = nil
        clearFailure()
    }

    func undoRemoval() {
        guard let removedItem else { return }
        let index = min(removedItem.index, draft.items.endIndex)
        guard !contains(removedItem.item) else {
            self.removedItem = nil
            return
        }
        draft.items.insert(removedItem.item, at: index)
        removedItemRefIDs.remove(removedItem.item.ref.id)
        self.removedItem = nil
    }

    func clearUndo() {
        removedItem = nil
        removedPerson = nil
    }

    /// Uses SwiftUI's move destination semantics: downward destinations refer to the pre-removal array.
    /// A move keeps a removal's Undo and a failed save's message: a drag moves a row one place at a time.
    func moveItem(from source: Int, to destination: Int) {
        guard draft.items.indices.contains(source), destination >= 0, destination <= draft.items.count else { return }
        let item = draft.items.remove(at: source)
        let insertionIndex = destination > source ? destination - 1 : destination
        draft.items.insert(item, at: min(max(insertionIndex, 0), draft.items.endIndex))
    }

    /// The hold menu's Move to Top: the title becomes the list's first (and its cover).
    func moveItemToTop(id: String) {
        guard let index = draft.items.firstIndex(where: { $0.id == id }) else { return }
        moveItem(from: index, to: 0)
    }

    /// The hold menu's Move to Bottom.
    func moveItemToBottom(id: String) {
        guard let index = draft.items.firstIndex(where: { $0.id == id }) else { return }
        moveItem(from: index, to: draft.items.count)
    }

    func movePersonToTop(entryId: Int) {
        guard let index = draft.people.firstIndex(where: { $0.entryId == entryId }) else { return }
        movePerson(from: index, to: 0)
    }

    func movePersonToBottom(entryId: Int) {
        guard let index = draft.people.firstIndex(where: { $0.entryId == entryId }) else { return }
        movePerson(from: index, to: draft.people.count)
    }

    /// The colors the editor's background is made of: the list's first posters' colors, in order, as one smooth
    /// gradient. A title with no known color, or one already used, is skipped; a people list has none.
    func accentColors(limit: Int) -> [String] {
        guard draft.listType == .media else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        for item in draft.items {
            guard let hex = item.posterAccentColor?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !hex.isEmpty, seen.insert(hex).inserted else { continue }
            result.append(hex)
            if result.count == limit { break }
        }
        return result
    }

    /// The list's first pictures (posters, or photos for people), in order; the first is the background when no
    /// title has a color. A blank or repeated picture is skipped.
    func artURLs(limit: Int) -> [String] {
        let urls: [String?] = draft.listType == .people
            ? draft.people.map(\.profileUrl)
            : draft.items.map(\.displayPosterURL)
        var seen = Set<String>()
        var result: [String] = []
        for url in urls {
            guard let url = url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty,
                  seen.insert(url).inserted else { continue }
            result.append(url)
            if result.count == limit { break }
        }
        return result
    }

    /// "24 films · Ranked", "3 albums", "No titles yet".
    var countLine: String {
        let isPeople = draft.listType == .people
        let count = isPeople ? draft.people.count : draft.items.count
        guard count > 0 else { return isPeople ? "No people yet" : "No titles yet" }
        var mediaTypes: [String] = []
        for item in draft.items {
            // Seasons and episodes count as TV, as a list's type icon counts them.
            let type = ["season", "episode"].contains(item.ref.mediaType) ? "tv" : item.ref.mediaType
            if !mediaTypes.contains(type) { mediaTypes.append(type) }
        }
        let words = ListCountWords.text(count: count, mediaTypes: mediaTypes, isPeople: isPeople)
        return draft.isRanked ? "\(words) · Ranked" : words
    }

    func removePerson(entryId: Int) {
        guard let index = draft.people.firstIndex(where: { $0.entryId == entryId }) else { return }
        let person = draft.people.remove(at: index)
        removedPersonRefs.insert(person.ref)
        removedPerson = RemovedListComposerPerson(person: person, index: index)
        removedItem = nil
        clearFailure()
    }

    func contains(_ person: PersonSearchResult) -> Bool {
        draft.people.contains { $0.ref == person.ref }
    }

    func toggleSelection(_ person: PersonSearchResult) {
        if let index = draft.people.firstIndex(where: { $0.ref == person.ref }) {
            draft.people.remove(at: index)
            removedPersonRefs.insert(person.ref)
        } else {
            removedPersonRefs.remove(person.ref)
            draft.people.append(
                PersonListEntry(
                    entryId: nextTemporaryPersonEntryID,
                    personId: person.ref.id,
                    source: person.ref.source,
                    name: person.name,
                    profileUrl: person.profileUrl,
                    knownForDepartment: person.knownForDepartment,
                    position: nil,
                    dateAdded: ""
                )
            )
            nextTemporaryPersonEntryID -= 1
        }
        removedItem = nil
        removedPerson = nil
        clearFailure()
    }

    func undoPersonRemoval() {
        guard let removedPerson else { return }
        let index = min(removedPerson.index, draft.people.endIndex)
        guard !draft.people.contains(where: { $0.ref == removedPerson.person.ref }) else {
            self.removedPerson = nil
            return
        }
        draft.people.insert(removedPerson.person, at: index)
        removedPersonRefs.remove(removedPerson.person.ref)
        self.removedPerson = nil
    }

    /// Like `moveItem`: keeps a removal's Undo and a failed save's message.
    func movePerson(from source: Int, to destination: Int) {
        guard draft.people.indices.contains(source), destination >= 0, destination <= draft.people.count else { return }
        let person = draft.people.remove(at: source)
        let insertionIndex = destination > source ? destination - 1 : destination
        draft.people.insert(person, at: min(max(insertionIndex, 0), draft.people.endIndex))
    }

    func save() async -> Int? {
        guard canSave else { return nil }
        if canEditTags {
            tagDraft.commitQuery()
        }
        errorMessage = nil
        failedItemTitles = []
        removedItem = nil
        removedPerson = nil

        do {
            if needsReconciliation, let listID = serverListID {
                phase = .reconciling
                try await reconcileServerEntries(listID: listID)
                needsReconciliation = false
            }

            phase = .savingDetails
            let listID = try await saveDetails()
            let saved: Bool
            switch draft.listType {
            case .media:
                saved = await saveMediaEntries(listID: listID)
            case .people:
                saved = await savePeopleEntries(listID: listID)
            }
            guard saved else { return nil }

            phase = .reloading
            try await reconcileServerEntries(listID: listID)
            needsReconciliation = false
            phase = .idle
            CustomListChange.post(listId: listID, listType: draft.listType)
            return listID
        } catch is CancellationError {
            phase = .idle
            return nil
        } catch {
            errorMessage = error.localizedDescription
            phase = .failed
            needsReconciliation = serverListID != nil
            handleUnauthorized(error)
            return nil
        }
    }

    private func saveDetails() async throws -> Int {
        // Tags go only when they changed: a list imported with more tags than the server
        // accepts on a write still saves a rename.
        let tags = ListTagRules.normalized(tagDraft.tags)
        let request = CustomListWriteRequest(
            name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
            description: draft.description.trimmingCharacters(in: .whitespacesAndNewlines),
            visibility: draft.visibility,
            isRanked: draft.isRanked,
            listType: serverListID == nil && draft.listType == .people ? .people : nil,
            tags: canEditTags && tags != initialTags ? tags : nil
        )

        if let serverListID {
            _ = try await listRepository.update(id: serverListID, request)
            CustomListChange.post(listId: serverListID, listType: draft.listType)
            return serverListID
        }

        let list = try await listRepository.create(request)
        serverListID = list.id
        needsReconciliation = true
        CustomListChange.post(listId: list.id, listType: draft.listType)
        return list.id
    }

    private func saveMediaEntries(listID: Int) async -> Bool {
        let additions = draft.items.filter { serverItemsByRefID[$0.ref.id] == nil }
        var addFailures: [String] = []
        for (offset, item) in additions.enumerated() {
            phase = .adding(current: offset + 1, total: additions.count)
            do {
                let savedItem = try await listRepository.addItem(listId: listID, ref: item.ref)
                serverItemsByRefID[savedItem.ref.id] = savedItem
                replaceDraftItem(savedItem)
                CustomListChange.post(listId: listID, listType: .media)
            } catch {
                addFailures.append(item.title)
                handleUnauthorized(error)
            }
        }
        if !addFailures.isEmpty {
            fail(
                message: "Some media could not be added. Your list was kept so you can retry.",
                itemTitles: addFailures
            )
            return false
        }

        let removals = serverItemsByRefID.values.filter { removedItemRefIDs.contains($0.ref.id) }
        var removeFailures: [String] = []
        for (offset, item) in removals.enumerated() {
            phase = .removing(current: offset + 1, total: removals.count)
            guard let itemID = item.ref.itemId else {
                removeFailures.append(item.title)
                continue
            }
            do {
                try await listRepository.removeItem(listId: listID, itemId: itemID)
                serverItemsByRefID[item.ref.id] = nil
                removedItemRefIDs.remove(item.ref.id)
                CustomListChange.post(listId: listID, listType: .media)
            } catch {
                removeFailures.append(item.title)
                handleUnauthorized(error)
            }
        }
        if !removeFailures.isEmpty {
            fail(
                message: "Some media could not be removed. Retry to finish saving this list.",
                itemTitles: removeFailures
            )
            return false
        }

        let orderedItemIDs = draft.items.compactMap { serverItemsByRefID[$0.ref.id]?.ref.itemId }
        guard orderedItemIDs.count == draft.items.count else {
            fail(message: "Spine could not determine the saved order. Retry to reconcile the list.")
            return false
        }

        phase = .savingOrder
        do {
            _ = try await listRepository.reorderItems(listId: listID, itemIds: orderedItemIDs)
            CustomListChange.post(listId: listID, listType: .media)
            return true
        } catch {
            fail(message: error.localizedDescription)
            handleUnauthorized(error)
            return false
        }
    }

    private func savePeopleEntries(listID: Int) async -> Bool {
        let savedPeopleByRef = peopleByRef(serverPeopleByEntryID.values)
        let additions = draft.people.filter { savedPeopleByRef[$0.ref] == nil }
        var addFailures: [String] = []
        for (offset, person) in additions.enumerated() {
            phase = .adding(current: offset + 1, total: additions.count)
            do {
                let savedPerson = try await listRepository.addPerson(listId: listID, ref: person.ref)
                serverPeopleByEntryID[savedPerson.entryId] = savedPerson
                replaceDraftPerson(selectedRef: person.ref, with: savedPerson)
                CustomListChange.post(listId: listID, listType: .people)
            } catch {
                addFailures.append(person.name)
                handleUnauthorized(error)
            }
        }
        if !addFailures.isEmpty {
            fail(
                message: "Some people could not be added. Your list was kept so you can retry.",
                itemTitles: addFailures
            )
            return false
        }

        let removals = serverPeopleByEntryID.values.filter { removedPersonRefs.contains($0.ref) }
        var removeFailures: [String] = []
        for (offset, person) in removals.enumerated() {
            phase = .removing(current: offset + 1, total: removals.count)
            do {
                try await listRepository.removePerson(listId: listID, entryId: person.entryId)
                serverPeopleByEntryID[person.entryId] = nil
                removedPersonRefs.remove(person.ref)
                CustomListChange.post(listId: listID, listType: .people)
            } catch {
                removeFailures.append(person.name)
                handleUnauthorized(error)
            }
        }
        if !removeFailures.isEmpty {
            fail(
                message: "Some people could not be removed. Retry to finish saving this list.",
                itemTitles: removeFailures
            )
            return false
        }

        let currentPeopleByRef = peopleByRef(serverPeopleByEntryID.values)
        let entryIDs = draft.people.compactMap { currentPeopleByRef[$0.ref]?.entryId }
        guard entryIDs.count == draft.people.count else {
            fail(message: "Spine could not determine the saved people order. Retry to reconcile the list.")
            return false
        }
        phase = .savingOrder
        do {
            _ = try await listRepository.reorderPeople(listId: listID, entryIds: entryIDs)
            CustomListChange.post(listId: listID, listType: .people)
            return true
        } catch {
            fail(message: error.localizedDescription)
            handleUnauthorized(error)
            return false
        }
    }

    private func reconcileServerEntries(listID: Int) async throws {
        switch draft.listType {
        case .media:
            try await reconcileServerItems(listID: listID)
        case .people:
            try await reconcileServerPeople(listID: listID)
        }
    }

    private func reconcileServerItems(listID: Int) async throws {
        _ = try await listRepository.detail(id: listID)
        var items: [MediaSummary] = []
        var page: String?
        repeat {
            let response = try await listRepository.items(
                listId: listID,
                page: page,
                filter: MediaFilterState()
            )
            let existingIDs = Set(items.map(\.ref.id))
            items += response.results.filter { !existingIDs.contains($0.ref.id) }
            page = APIPageCursor.nextPage(from: response.next)
        } while page != nil

        serverItemsByRefID = Dictionary(uniqueKeysWithValues: items.map { ($0.ref.id, $0) })
        draft.items = draft.items.map { serverItemsByRefID[$0.ref.id] ?? $0 }
        // Another editor's additions join the end, so the saved order has them too.
        draft.items += items.filter { !contains($0) && !removedItemRefIDs.contains($0.ref.id) }
    }

    private func reconcileServerPeople(listID: Int) async throws {
        _ = try await listRepository.detail(id: listID)
        var people: [PersonListEntry] = []
        var page: String?
        repeat {
            let response = try await listRepository.people(listId: listID, page: page)
            let existingIDs = Set(people.map(\.entryId))
            people += response.results.filter { !existingIDs.contains($0.entryId) }
            page = APIPageCursor.nextPage(from: response.next)
        } while page != nil

        serverPeopleByEntryID = Dictionary(uniqueKeysWithValues: people.map { ($0.entryId, $0) })
        let serverPeopleByRef = peopleByRef(people)
        draft.people = draft.people.map { serverPeopleByRef[$0.ref] ?? $0 }
        let draftRefs = Set(draft.people.map(\.ref))
        draft.people += people.filter { !draftRefs.contains($0.ref) && !removedPersonRefs.contains($0.ref) }
    }

    private func replaceDraftItem(_ savedItem: MediaSummary) {
        guard let index = draft.items.firstIndex(where: { $0.ref.id == savedItem.ref.id }) else { return }
        draft.items[index] = savedItem
    }

    private func replaceDraftPerson(
        selectedRef: PersonRef,
        with savedPerson: PersonListEntry
    ) {
        guard let index = draft.people.firstIndex(where: { $0.ref == selectedRef }) else { return }
        if draft.people.indices.contains(where: {
            $0 != index && draft.people[$0].ref == savedPerson.ref
        }) {
            draft.people.remove(at: index)
        } else {
            draft.people[index] = savedPerson
        }
    }

    private func peopleByRef<S: Sequence>(_ people: S) -> [PersonRef: PersonListEntry]
    where S.Element == PersonListEntry {
        Dictionary(people.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func fail(message: String, itemTitles: [String] = []) {
        errorMessage = message
        failedItemTitles = itemTitles
        phase = .failed
        needsReconciliation = serverListID != nil
    }

    private func clearFailure() {
        guard phase == .failed else { return }
        phase = .idle
        errorMessage = nil
        failedItemTitles = []
    }

    private func handleUnauthorized(_ error: Error) {
        if case APIError.unauthorized = error {
            onUnauthorized()
        }
    }
}

/// List tags (STAT-402): who writes them, how they're cleaned up, and what's suggested.
enum ListTagRules {
    /// The server takes at most 20 tags of at most 100 characters each, and refuses more.
    static let maximumCount = 20
    static let maximumLength = 100

    /// The owner writes a list's tags. A new list is always the creator's. When the signed-in user isn't
    /// known, a list without collaborators can only be edited by its owner.
    static func canEditTags(mode: ListComposerMode, currentUserId: Int?) -> Bool {
        switch mode {
        case .create:
            true
        case let .edit(list):
            if let currentUserId {
                list.owner.id == currentUserId
            } else {
                list.collaborators.isEmpty
            }
        }
    }

    /// Trimmed, inner spaces collapsed to one, empties dropped, and tags that differ only in case
    /// kept once with their first spelling: the server's own rule, so what's shown is what's saved.
    static func normalized(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for tag in tags {
            let cleaned = tag.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !cleaned.isEmpty, seen.insert(cleaned.lowercased()).inserted else { continue }
            result.append(cleaned)
        }
        return result
    }

    /// The tags Stats reads for Top: this year, last year and all time.
    static func topTags(year: Int) -> [String] {
        ["top\(year)", "top\(year - 1)", "topalltime"]
    }

    /// The Top tag a list tag names, as the server reads it (`top_tag_for`): "Top 2025" and
    /// "top_2025" are top2025, "TOP all time" is topalltime. Nil for any other tag.
    static func topTag(for tag: String) -> String? {
        let text = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let match = text.wholeMatch(of: #/top[\s_-]*(?:(\d{4})|all[\s_-]*time)/#) else { return nil }
        return match.1.map { "top\($0)" } ?? "topalltime"
    }

    /// How often each tag is used across the user's lists, most used first. With an owner, only
    /// that owner's lists count.
    static func counted(_ lists: [CustomListSummary], ownerId: Int?) -> [DiaryTagSuggestion] {
        var counts: [String: (name: String, count: Int)] = [:]
        for list in lists where ownerId == nil || list.owner.id == ownerId {
            for tag in normalized(list.tags) {
                let key = tag.lowercased()
                counts[key] = (counts[key]?.name ?? tag, (counts[key]?.count ?? 0) + 1)
            }
        }
        return counts.values
            .sorted { ($1.count, $0.name.lowercased()) < ($0.count, $1.name.lowercased()) }
            .map { DiaryTagSuggestion(name: $0.name, usageCount: $0.count) }
    }

    /// The Top tags first, in order, then the user's other list tags. A list tag that names one of
    /// those Top tags in another spelling ("Top 2025") adds to its count instead of repeating it.
    static func library(listTags: [DiaryTagSuggestion], topTags: [String]) -> [DiaryTagSuggestion] {
        let topKeys = Set(topTags)
        var usage: [String: Int] = [:]
        for tag in listTags {
            if let key = topTag(for: tag.name), topKeys.contains(key) {
                usage[key, default: 0] += tag.usageCount
            }
        }
        let top = topTags.map { DiaryTagSuggestion(name: $0, usageCount: usage[$0] ?? 0) }
        return top + listTags.filter { tag in
            topTag(for: tag.name).map { !topKeys.contains($0) } ?? true
        }
    }
}
