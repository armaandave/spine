import Foundation
import Observation
import SwiftUI
import UIKit

/// One exchange as the stage shows it: what they said, his line, what he holds, and what they can answer.
struct GuidePage: Identifiable {
    enum Phase: Equatable {
        /// Sent; he is working on it and nothing has come back yet.
        case thinking
        /// Part of his answer is in.
        case arriving
        case settled
        /// Nothing came of it; this is what he says instead.
        case failed(String)
    }

    /// What "try again" does on a page that failed.
    enum Retry {
        case load
        case send(GuideRequest)
    }

    /// Never changes, even when the server's id for the exchange arrives or the page is made again.
    let key: Int
    /// The server's id: 0 for the opening page, nil until it is told.
    var turnID: Int?
    var said: String
    var line: String
    var offer: GuideOffer?
    var replies: [GuideReply]
    var state: GuideTurn.State
    var phase: Phase
    /// His line has been said out loud once; from now on it shows whole.
    var spoken: Bool
    /// The replies came early, to steer his answer: his own set replaces them when he is done.
    var repliesSteer = false
    var retry: Retry?

    var id: Int { key }
    var isOpening: Bool { turnID == 0 }

    init(
        key: Int, turnID: Int? = nil, said: String = "", line: String = "", offer: GuideOffer? = nil,
        replies: [GuideReply] = [], state: GuideTurn.State = .answered, phase: Phase = .settled, spoken: Bool = true
    ) {
        self.key = key
        self.turnID = turnID
        self.said = said
        self.line = line
        self.offer = offer
        self.replies = replies
        self.state = state
        self.phase = phase
        self.spoken = spoken
    }

    init(key: Int, turn: GuideTurn, spoken: Bool) {
        self.init(
            key: key, turnID: turn.id, said: turn.said, line: turn.line, offer: turn.view, replies: turn.replies,
            state: turn.state, phase: .settled, spoken: spoken
        )
    }

    var isFailed: Bool {
        if case .failed = phase { true } else { false }
    }

    var isPending: Bool {
        phase == .thinking || phase == .arriving
    }

    /// His line has been said, or he has none: what he offers to answer can show.
    var isSaid: Bool {
        spoken || line.isEmpty
    }

    /// What he holds on this page. A change that was dropped has nothing in his hands any more, whatever the server still
    /// sends with it: he has his words and empty hands.
    var held: GuideOffer? {
        state == .dropped ? nil : offer
    }

    /// A change that waits for the check. The server says so when the exchange ends; before that, the replies it sends ahead
    /// say so, for only a change that waits has a "never mind" to offer: its card is drawn pale from the first moment.
    var waits: Bool {
        state == .waiting || (isPending && replies.contains { $0.drop == true })
    }
}

/// The words he says when something goes wrong: in the first person, lowercase and short like everything he says, and
/// each one says plainly what to do.
enum GuideCopy {
    static let offline = "can't get through. check your connection and say that again?"
    static let broke = "oh shoot, i dropped that. say it again in a sec?"
    /// The same two for the opening, where nothing was said yet: there is nothing to say again, only the opening to try.
    static let openingOffline = "can't get through. check your connection and try again?"
    static let openingBroke = "oh shoot, i lost my place. try again in a sec?"
    static let cutOff = "lost my train of thought. say that again?"
    static let notSaved = "couldn't save that. tap the check again?"
    static let aiOff = "i'm off right now. turn me on in settings."
    static let retry = "try again"
    /// Shown when the server has no opening to send.
    static let fallbackOpening = "i'm here. say anything."

    /// What the field says while it is empty: in his voice, and it follows what he waits for.
    static let placeholder = "i'm listening"
    static let placeholderWaiting = "or say what's different"
    static let placeholderFailed = "say that again"

    /// What the field says while a type is chosen: what he is limited to, "games only".
    static func placeholder(limitedTo type: String) -> String {
        "\(MediaTypeTheme.theme(for: type).displayName.lowercased()) only"
    }

    /// What he says for a request that failed. Only his own words are used, never the server's: a status line is not how he
    /// talks. An answer that broke off brings his words with it (`GuideEvent.error`).
    static func message(for error: Error, opening: Bool = false) -> String {
        switch error {
        case APIError.httpStatus(403, _):
            aiOff
        case APIError.network, is URLError:
            opening ? openingOffline : offline
        default:
            opening ? openingBroke : broke
        }
    }
}

/// The soft taps that go with him: the beats of a send, a save and a page change.
@MainActor
enum GuideHaptics {
    private static let beat = UIImpactFeedbackGenerator(style: .light)
    private static let notify = UINotificationFeedbackGenerator()
    private static let select = UISelectionFeedbackGenerator()

    static func sent() { beat.impactOccurred(intensity: 0.7) }
    static func saved() { notify.notificationOccurred(.success) }
    static func failed() { notify.notificationOccurred(.error) }
    static func changedPage() { select.selectionChanged() }
    static func poked() { beat.impactOccurred(intensity: 0.5) }
}

/// The AI tab's one screen: what is on it, what he is doing, and every rule about what gets saved. The views only draw
/// this and report where things are.
@MainActor
@Observable
final class GuideStageModel {
    // MARK: What is on the screen

    /// Every exchange, oldest first: the earlier ones from the server, this session's opening, and what is said now.
    private(set) var pages: [GuidePage] = []
    /// The page on screen.
    private(set) var currentKey: Int?
    /// What they are typing.
    var draft = ""
    /// The type the tab searches, "" for all of them. It goes with every message and lasts the session.
    var mediaType = ""
    /// A change is being saved or dropped right now.
    private(set) var isChecking = false
    /// The green check was tapped and the save is on its way.
    private(set) var isAccepting = false
    /// An earlier page is being fetched.
    private(set) var isLoadingEarlier = false
    /// The server has exchanges older than the first one here.
    private(set) var hasEarlier = false
    /// The first moments are over: he has come down and his line may begin.
    private(set) var hasArrived = false
    /// Counted up each time he is tapped and each time a mood's one-shot should play again without the mood changing: the
    /// figure plays them.
    private(set) var pokes = 0
    private(set) var beats = 0
    /// His line is not finished: it is being said. His replies stay back until it is.
    var isSpeaking = false

    /// Letters are coming out right now, which is when he speaks.
    var isTalking = false

    /// How many times something was sent or picked: the screen takes the keyboard down for each.
    private(set) var sends = 0

    /// The keyboard is up.
    var isKeyboardUp = false {
        didSet { if isKeyboardUp != oldValue { refreshMood() } }
    }

    /// Coming back after a long time away: nothing of the old page shows while the new opening is fetched.
    private(set) var isRefreshing = false
    /// His line about the poster in front of the open carousel, once it has settled: it takes the place of the page's own
    /// line until the carousel closes or settles on another. Nil: the page's own line.
    private(set) var carouselLine: String?
    /// The words are fading out, to make way for another line.
    private(set) var isLineFading = false

    /// The clock, so a long time away can be tried without waiting for it.
    var now: () -> Date = { Date() }
    /// How long an empty stage waits for the new opening before the old page comes back.
    var refreshPatience: TimeInterval = 2.5
    /// Waits `seconds`: what every short pacing here (the carousel settling, a mood's moment) is counted on. A test swaps
    /// it, so nothing is waited for.
    @ObservationIgnored var pause: (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }

    private let repository: AIRepository
    private let onUnauthorized: () -> Void
    private var nextKey = 0
    private var stream: Task<Void, Never>?
    /// Which send's events count: a stream that was dropped can still deliver a last piece, and it is ignored.
    private var generation = 0
    /// What he is doing for a moment: a mood that ends by itself.
    private var pleasedUntil: Date = .distantPast
    private var presentingUntil: Date = .distantPast
    private var listeningUntil: Date = .distantPast
    /// His mood, which the stage draws him in.
    private(set) var mood: GuideMood = .resting
    private var moodTimer: Task<Void, Never>?
    private var awaySince: Date?
    @ObservationIgnored private var carouselTask: Task<Void, Never>?
    /// The poster the open carousel is on, as the views last said: his reasons can come after the carousel is open.
    @ObservationIgnored private var carouselFront: (id: String, isMoving: Bool)?
    @ObservationIgnored private var openingTask: Task<Void, Never>?
    /// The opening for each type, as it was fetched: choosing a type again, or clearing it, is at once.
    @ObservationIgnored private var openings: [String: GuideTurn] = [:]

    /// How long away counts as a long time: coming back after it opens a new opening page.
    static let longAway: TimeInterval = 30 * 60
    /// Earlier pages are asked for when this few are left behind the one on screen.
    private static let earlierMargin = 4
    /// How long the carousel stands still before he talks about the poster in front, and how long the words he said before
    /// take to fade out.
    static let settleDelay: TimeInterval = 0.25
    static let lineFade: TimeInterval = 0.12
    /// How long the saved spark lasts, how long he listens before he thinks, and how long he presents what he found.
    static let pleasedDuration: TimeInterval = 1.6
    static let listeningDuration: TimeInterval = 0.5
    static let presentingDuration: TimeInterval = 0.9

    init(repository: AIRepository, onUnauthorized: @escaping () -> Void) {
        self.repository = repository
        self.onUnauthorized = onUnauthorized
    }

    /// One page of everything behind a grid's "+N", counting from 1.
    func titles(turn: Int, page: Int) async throws -> GuideTitlesPage {
        do {
            return try await repository.guideTitles(turn: turn, page: page)
        } catch APIError.unauthorized {
            onUnauthorized()
            throw APIError.unauthorized
        }
    }

    // MARK: Reading the state

    /// The page on screen: the one they left until a new opening has come in to take its place.
    var current: GuidePage? {
        pages.first { $0.key == currentKey }
    }

    var currentIndex: Int? {
        pages.firstIndex { $0.key == currentKey }
    }

    /// The page on screen is the latest one: the field, the replies and the check belong to it.
    var isNewest: Bool {
        currentKey != nil && currentKey == pages.last?.key
    }

    var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canSend: Bool {
        !trimmedDraft.isEmpty
    }

    /// A change waits for their check, he holds it in his hands, and nothing they typed is in the way. A change whose card
    /// couldn't be read is never saved unseen: with nothing held there is no check.
    var showsCheck: Bool {
        guard isNewest, let page = current, page.state == .waiting, page.turnID != nil, page.offer != nil else { return false }
        return trimmedDraft.isEmpty
    }

    /// The answers he offers under his line.
    var replies: [GuideReply] {
        guard isNewest, let page = current else { return [] }
        switch page.phase {
        case .thinking, .arriving:
            return page.repliesSteer ? page.replies : []
        case .settled:
            return isSpeaking || !page.isSaid ? [] : page.replies
        case .failed:
            return page.retry != nil && !isSpeaking && page.isSaid ? [GuideReply(text: GuideCopy.retry)] : []
        }
    }

    // MARK: Opening the tab

    /// The tab was opened: fetches the latest exchanges and the opening page.
    func start() async {
        guard pages.isEmpty else { return }
        await load()
    }

    private func load() async {
        do {
            let thread = try await repository.guideThread(before: nil, mediaType: mediaTypeToSend)
            hasEarlier = thread.hasMore
            var loaded = thread.turns.map { GuidePage(key: makeKey(), turn: $0, spoken: true) }
            loaded.append(opening(of: thread))
            pages = loaded
            currentKey = loaded.last?.key
        } catch {
            // A load that was cancelled (the tab was left before it came back) is no failure: the next visit loads again.
            if error is CancellationError { return }
            if case APIError.unauthorized = error {
                onUnauthorized()
                return
            }
            // Nothing was said yet, so there is nothing to "say again": the opening has its own words, and trying again
            // fetches it.
            let message = GuideCopy.message(for: error, opening: true)
            var page = GuidePage(
                key: makeKey(), turnID: 0, line: message, phase: .failed(message), spoken: false
            )
            page.retry = .load
            pages = [page]
            currentKey = page.key
        }
        refreshMood()
        if !hasArrived {
            // Nothing comes down with less motion: he is there from the start.
            Task {
                await pause(UIAccessibility.isReduceMotionEnabled ? 0 : 0.7)
                hasArrived = true
            }
        }
    }

    /// The opening page of a thread just fetched, which is for the chosen type: it is kept as that type's opening, and every
    /// other type's is out of date.
    private func opening(of thread: GuideThread) -> GuidePage {
        let turn = thread.opening ?? GuideTurn(id: 0, line: GuideCopy.fallbackOpening)
        openings = [mediaType: turn]
        return opening(turn)
    }

    private func opening(_ turn: GuideTurn) -> GuidePage {
        var page = GuidePage(key: makeKey(), turn: turn, spoken: false)
        page.turnID = 0
        return page
    }

    // MARK: Choosing a type

    /// A type was chosen, or cleared ("" is every type). On the opening page, before anything is said, he swaps what he holds
    /// and says for what he has in that type, and clearing goes back.
    func choseType(_ type: String) {
        openingTask?.cancel()
        guard let page = current, page.isOpening, !page.isFailed, isNewest else { return }
        openingTask = Task {
            let turn: GuideTurn
            if let known = openings[type] {
                turn = known
            } else if let thread = try? await repository.guideThread(before: nil, mediaType: type.isEmpty ? nil : type) {
                turn = thread.opening ?? GuideTurn(id: 0, line: GuideCopy.fallbackOpening)
                openings[type] = turn
            } else {
                // It can't be had now: what he holds stays.
                return
            }
            // The choice or the page moved on while it was fetched.
            guard !Task.isCancelled, mediaType == type, current?.key == page.key else { return }
            swapOpening(to: turn)
        }
    }

    /// The opening on screen is let go of like any page, and his hands take hold of the other.
    private func swapOpening(to turn: GuideTurn) {
        guard let old = pages.last, old.isOpening, old.key == currentKey else { return }
        // The same words and things: a type he has nothing else for, or a server that doesn't tell the types apart yet.
        guard turn.line != old.line || Self.titles(in: turn.view) != Self.titles(in: old.offer) else { return }
        let page = opening(turn)
        pages.append(page)
        show(page.key, haptic: false)
        pages.removeAll { $0.key == old.key }
    }

    /// The tab went off screen or the app went to the background.
    func leave() {
        if awaySince == nil { awaySince = now() }
    }

    /// The tab is back. After a long time away he opens the way he does on a first visit: the old page is gone the moment
    /// they are back, and the new opening takes its place when it is in. Before that, it is where they left it.
    func returned() async {
        guard let since = awaySince else { return }
        awaySince = nil
        guard now().timeIntervalSince(since) >= Self.longAway, !pages.isEmpty else { return }
        isRefreshing = true
        let sendsBefore = sends
        // A fetch that takes longer than this gives the old page back: an empty stage is no answer to being offline.
        let fetch = Task { try? await repository.guideThread(before: nil, mediaType: mediaTypeToSend) }
        let patience = Task {
            try? await Task.sleep(for: .seconds(refreshPatience))
            fetch.cancel()
        }
        let thread = await fetch.value
        patience.cancel()
        isRefreshing = false
        // Something sent meanwhile is the exchange now: a new opening would bury its answer.
        guard let thread, sends == sendsBefore else { return }
        // An opening nobody answered is out of date by now: the new one takes its place.
        if let last = pages.last, last.isOpening { pages.removeLast() }
        let page = opening(of: thread)
        pages.append(page)
        show(page.key)
    }

    // MARK: Going through the exchanges

    /// Shows the page with `key`.
    func show(_ key: Int, haptic: Bool = true) {
        guard key != currentKey, pages.contains(where: { $0.key == key }) else { return }
        finishSpeaking(of: currentKey)
        resetCarousel()
        currentKey = key
        isSpeaking = false
        isTalking = false
        if haptic { GuideHaptics.changedPage() }
        refreshMood()
        loadEarlierIfNeeded()
    }

    func goBack() {
        guard let index = currentIndex, index > 0 else { return }
        show(pages[index - 1].key)
    }

    func goForward() {
        guard let index = currentIndex, index < pages.count - 1 else { return }
        show(pages[index + 1].key)
    }

    func goToNewest() {
        guard let key = pages.last?.key else { return }
        show(key)
    }

    var canGoBack: Bool {
        (currentIndex ?? 0) > 0
    }

    var canGoForward: Bool {
        currentIndex.map { $0 < pages.count - 1 } ?? false
    }

    /// Asks for the exchanges before the first one here, when the person is close to it.
    func loadEarlierIfNeeded() {
        guard hasEarlier, !isLoadingEarlier, let index = currentIndex, index <= Self.earlierMargin,
              let oldest = pages.first(where: { ($0.turnID ?? 0) > 0 })?.turnID else { return }
        isLoadingEarlier = true
        Task {
            defer { isLoadingEarlier = false }
            guard let thread = try? await repository.guideThread(before: oldest, mediaType: nil) else { return }
            hasEarlier = thread.hasMore
            let earlier = thread.turns.map { GuidePage(key: makeKey(), turn: $0, spoken: true) }
            pages.insert(contentsOf: earlier, at: 0)
        }
    }

    /// The titles he holds on the page on screen, by the names his line may use for them.
    var heldTitles: [GuideNamedTitle] {
        Self.titles(in: current?.held)
    }

    static func titles(in offer: GuideOffer?) -> [GuideNamedTitle] {
        let media: [MediaSummary]
        switch offer {
        case let .posts(posts)?: media = posts.compactMap { $0.item.media }
        case let .title(held)?: media = [held.media]
        case let .titles(group)?: media = group.titles.map(\.media)
        case let .list(list)?: media = list.list.previewItems ?? []
        case let .choice(choices)?: media = choices.map(\.media)
        case let .suggest(suggestions)?: media = suggestions.map(\.media)
        case nil: media = []
        }
        return media.map { GuideNamedTitle(name: $0.displayTitle, ref: $0.ref) }
    }

    /// What the check will save, for the one who can't see it: "Save Dune", "Save Dune and Arrival".
    var saveLabel: String {
        var names: [String] = []
        for title in heldTitles where !names.contains(title.name) { names.append(title.name) }
        switch names.count {
        case 0: return "Save"
        case 1: return "Save \(names[0])"
        case 2: return "Save \(names[0]) and \(names[1])"
        default: return "Save \(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }

    // MARK: Saying something

    /// Their typing, pasting or deleting changed what the field holds (a change made here is not heard).
    func heard(_ text: String) {
        draft = text
        refreshMood()
    }

    /// The draft changed. Return sends it, and a pasted text's lines become one.
    func typed(after old: String) {
        guard draft.contains(where: \.isNewline) else { return }
        if draft.filter({ !$0.isNewline }) == old {
            draft = old
            send()
        } else {
            draft = draft.split(whereSeparator: \.isNewline).joined(separator: " ")
        }
    }

    /// Sends what they typed.
    func send() {
        let text = trimmedDraft
        guard !text.isEmpty else { return }
        draft = ""
        begin(GuideRequest(message: text, mediaType: mediaTypeToSend), said: text, typed: true)
    }

    /// A reply was tapped: it says its words, takes its pick, drops the waiting change, or tries again.
    func tap(_ reply: GuideReply) {
        if reply.drop == true {
            neverMind()
        } else if let page = current, page.isFailed, let retry = page.retry, reply.text == GuideCopy.retry {
            tryAgain(retry, said: page.said)
        } else if let pick = reply.pick, let id = current?.turnID, id > 0 {
            begin(GuideRequest(turn: id, pick: pick, mediaType: mediaTypeToSend), said: reply.text, typed: false)
        } else {
            begin(GuideRequest(message: reply.text, mediaType: mediaTypeToSend), said: reply.text, typed: false)
        }
    }

    /// A poster he offered was tapped: the pick goes to him.
    func pick(_ choice: GuideChoice) {
        guard let id = current?.turnID, id > 0 else { return }
        begin(
            GuideRequest(turn: id, pick: choice.pick, mediaType: mediaTypeToSend),
            said: choice.media.displayTitle, typed: false
        )
    }

    private func tryAgain(_ retry: GuidePage.Retry, said: String) {
        switch retry {
        case .load:
            pages = []
            currentKey = nil
            Task { await load() }
        case let .send(request):
            // Their words were put back in the field to be changed; sending them again empties it.
            if draft == said { draft = "" }
            begin(request, said: said, typed: false)
        }
    }

    private var mediaTypeToSend: String? {
        mediaType.isEmpty ? nil : mediaType
    }

    /// Starts an exchange: a new page opens with their words, he listens and then thinks, and the answer streams in.
    private func begin(_ request: GuideRequest, said: String, typed: Bool) {
        stream?.cancel()
        generation += 1
        sends += 1
        resetCarousel()
        // The running exchange ends here: what has come of it stays, and a page with nothing in it goes.
        retireRunningPage()
        // A change that was waiting is dropped by the next thing said, as the server does it.
        if let last = pages.last, last.state == .waiting {
            update(last.key) { $0.state = .dropped; $0.replies = [] }
        }
        // A page that only said something went wrong is replaced by the next try.
        if let last = pages.last, last.isFailed, !last.isOpening {
            pages.removeLast()
        }

        var page = GuidePage(key: makeKey(), said: said, phase: .thinking, spoken: false)
        page.retry = .send(request)
        pages.append(page)
        finishSpeaking(of: currentKey)
        currentKey = page.key
        isSpeaking = false
        isTalking = false
        GuideHaptics.sent()
        listeningUntil = Date().addingTimeInterval(Self.listeningDuration)
        refreshMood()
        run(request, for: page.key, giveBack: typed ? said : "")
    }

    private func retireRunningPage() {
        guard let last = pages.last, last.isPending else { return }
        if last.line.isEmpty, last.offer == nil {
            pages.removeLast()
        } else {
            update(last.key) { $0.phase = .settled; $0.spoken = true; $0.replies = [] }
        }
    }

    private func run(_ request: GuideRequest, for key: Int, giveBack said: String) {
        let generation = generation
        stream = Task { [weak self] in
            guard let self else { return }
            var ended = false
            do {
                for try await event in repository.guide(request) {
                    guard generation == self.generation else { return }
                    ended = apply(event, to: key, giveBack: said) || ended
                }
                guard generation == self.generation else { return }
                if !ended { fail(key, with: GuideCopy.cutOff, giveBack: said) }
            } catch is CancellationError {
                return
            } catch {
                guard generation == self.generation else { return }
                if case APIError.unauthorized = error {
                    onUnauthorized()
                } else {
                    fail(key, with: GuideCopy.message(for: error), giveBack: said)
                }
            }
        }
    }

    /// Shows one piece of his answer; returns true once the answer has ended.
    private func apply(_ event: GuideEvent, to key: Int, giveBack said: String) -> Bool {
        switch event {
        case let .turn(id):
            update(key) { $0.turnID = id }
        case let .replies(replies, steer):
            update(key) { $0.replies = replies; $0.repliesSteer = steer }
        case let .view(offer):
            update(key) { $0.offer = Self.merged(offer, into: $0.offer); if $0.phase == .thinking { $0.phase = .arriving } }
            if offer != nil { markPresenting() }
            // Suggestions come again with his reasons, a moment after the posters: the one in front has its own now.
            if case .suggest? = offer, key == currentKey, let front = carouselFront {
                carousel(front: front.id, isMoving: front.isMoving)
            }
        case let .line(piece):
            update(key) { $0.line += piece; $0.spoken = false; if $0.phase == .thinking { $0.phase = .arriving } }
        case let .done(turn):
            finish(key, with: turn)
            return true
        case let .error(message):
            fail(key, with: message ?? GuideCopy.cutOff, giveBack: said)
            return true
        }
        refreshMood()
        return false
    }

    /// Suggestions that come again are the same suggestions, now with his reasons: only what he says about each changes, matched
    /// by title, so the carousel that is drawn from them is not made again.
    private static func merged(_ new: GuideOffer?, into old: GuideOffer?) -> GuideOffer? {
        guard case let .suggest(fresh)? = new, case let .suggest(before)? = old, before.count == fresh.count else { return new }
        let reasons = Dictionary(fresh.map { ($0.media.ref, $0.why) }, uniquingKeysWith: { first, _ in first })
        guard before.allSatisfy({ reasons[$0.media.ref] != nil }) else { return new }
        return .suggest(before.map { GuideSuggestion(media: $0.media, why: reasons[$0.media.ref] ?? nil) })
    }

    /// The exchange as the server saved it wins over the pieces.
    private func finish(_ key: Int, with turn: GuideTurn) {
        update(key) { page in
            let streamed = page.line
            page.turnID = turn.id
            if !turn.said.isEmpty { page.said = turn.said }
            page.line = turn.line
            page.offer = turn.view
            page.replies = turn.replies
            page.repliesSteer = false
            page.state = turn.state
            page.phase = .settled
            page.retry = nil
            // The same words, or the pieces were the start of them: whatever was said stays said.
            if turn.line != streamed, !turn.line.hasPrefix(streamed) { page.spoken = false }
        }
        announce(turn.line)
        refreshMood()
    }

    /// He couldn't answer: what he says instead, and their words back in the field.
    private func fail(_ key: Int, with message: String, giveBack said: String) {
        update(key) { page in
            page.phase = .failed(message)
            page.line = message
            page.offer = nil
            page.replies = []
            page.spoken = false
        }
        if draft.isEmpty, !said.isEmpty { draft = said }
        if mood == .puzzled { beats += 1 }
        refreshMood()
    }

    // MARK: The carousel's line

    /// The open carousel is on `front` (a suggestion's id) and is still moving or not; nil when it is closed. He talks about the
    /// poster in front only once it stays: while a finger moves it, or a flick passes five posters, he says nothing on the way.
    func carousel(front: String?, isMoving: Bool) {
        carouselTask?.cancel()
        isLineFading = false
        let last = carouselFront?.id
        carouselFront = front.map { ($0, isMoving) }
        guard let front else {
            // Closed: the row stands on the poster that was in front, and his line stays about it. Back on the first one, his
            // first line comes back, already said.
            let line = last == firstSuggestion ? nil : last.flatMap(aside)
            carouselTask = Task { await swapLine(to: line) }
            return
        }
        guard !isMoving else { return }
        carouselTask = Task {
            await pause(Self.settleDelay)
            guard !Task.isCancelled else { return }
            await swapLine(to: aside(for: front))
        }
    }

    private var firstSuggestion: String? {
        guard case let .suggest(suggestions)? = current?.held else { return nil }
        return suggestions.first?.id
    }

    /// His reason for the suggestion `id` on the page on screen, when he has one.
    private func aside(for id: String) -> String? {
        guard case let .suggest(suggestions)? = current?.held,
              let why = suggestions.first(where: { $0.id == id })?.why?.trimmingCharacters(in: .whitespacesAndNewlines),
              !why.isEmpty
        else { return nil }
        return why
    }

    /// The words fade out, then the new ones are said. The page's own line (nil) shows whole: it was said before.
    private func swapLine(to line: String?) async {
        guard line != carouselLine else { return }
        isLineFading = true
        await pause(Self.lineFade)
        guard !Task.isCancelled else { return }
        // The first line is not cut off to be said again when it comes back.
        if line != nil { finishSpeaking(of: currentKey) }
        carouselLine = line
        isLineFading = false
    }

    private func resetCarousel() {
        carouselTask?.cancel()
        carouselTask = nil
        carouselFront = nil
        carouselLine = nil
        isLineFading = false
    }

    // MARK: The check

    /// The green check: the change that waits is saved.
    func confirm() {
        resolve(yes: true)
    }

    /// "Never mind": the change that waits is dropped.
    func neverMind() {
        resolve(yes: false)
    }

    /// The change that waits is saved (`yes`) or dropped.
    private func resolve(yes: Bool) {
        guard isNewest, let page = current, page.state == .waiting, let id = page.turnID, !isChecking else { return }
        isChecking = true
        isAccepting = yes
        refreshMood()
        let key = page.key
        Task {
            var answer: GuideTurn?
            var failure: Error?
            do {
                answer = try await repository.checkGuideTurn(id: id, yes: yes)
            } catch {
                failure = error
            }
            isChecking = false
            isAccepting = false
            if let answer {
                settle(key, with: answer)
            } else if let failure {
                if case APIError.unauthorized = failure {
                    onUnauthorized()
                } else {
                    // The same line again is not said again, so what was said stays said and the replies stay.
                    update(key) { if $0.line != GuideCopy.notSaved { $0.line = GuideCopy.notSaved; $0.spoken = false } }
                    GuideHaptics.failed()
                }
            }
            refreshMood()
        }
    }

    /// The server answered the check with the exchange as it stands now.
    private func settle(_ key: Int, with turn: GuideTurn) {
        let before = pages.first { $0.key == key }?.state
        update(key) { page in
            page.turnID = turn.id
            if page.line != turn.line { page.spoken = false }
            page.line = turn.line
            page.offer = turn.view
            page.replies = turn.replies
            page.state = turn.state
        }
        // A message sent while the save was on its way dropped the page here, but the server saved it all the same.
        guard before == .waiting || before == .dropped else { return }
        switch turn.state {
        case .saved:
            if mood == .pleased { beats += 1 }
            pleasedUntil = Date().addingTimeInterval(Self.pleasedDuration)
            GuideHaptics.saved()
            for ref in Self.refs(in: turn.view) { MediaStateChange.post(ref: ref) }
            if case let .list(held)? = turn.view {
                CustomListChange.post(listId: held.list.id, listType: held.list.listType)
            }
        case .waiting:
            // The server could not save it either: the change waits on.
            GuideHaptics.failed()
        case .dropped, .answered:
            break
        }
    }

    /// The title whose art is behind the page on screen: the first he holds.
    var backgroundMedia: MediaSummary? {
        switch current?.held {
        case let .posts(posts)?: posts.first?.item.media
        case let .title(held)?: held.media
        case let .titles(group)?: group.titles.first?.media
        case let .list(list)?: list.list.previewItems?.first
        case let .choice(choices)?: choices.first?.media
        case let .suggest(suggestions)?: suggestions.first?.media
        case nil: nil
        }
    }

    /// The titles a saved change touched, so the rest of the app reloads what shows them.
    static func refs(in offer: GuideOffer?) -> [MediaRef] {
        switch offer {
        case let .posts(posts)?: posts.compactMap { $0.item.media?.ref }
        case let .title(held)?: [held.media.ref]
        case let .titles(group)?: group.titles.map(\.media.ref)
        default: []
        }
    }

    // MARK: Him

    /// What he is doing now, from what is happening on the screen: the one place that decides it.
    private func currentMood() -> GuideMood {
        let now = Date()
        if let page = current, page.isFailed { return .puzzled }
        if pleasedUntil > now { return .pleased }
        if isChecking, !isAccepting { return .working }
        if let last = pages.last, last.phase == .thinking { return listeningUntil > now ? .listening : .thinking }
        if isKeyboardUp, !trimmedDraft.isEmpty { return .listening }
        if presentingUntil > now { return .presenting }
        return .resting
    }

    func refreshMood() {
        let next = currentMood()
        if next != mood { mood = next }
        scheduleMoodChange()
    }

    /// A mood that lasts a moment (`.presenting`, `.pleased`, the listening before thinking) ends by itself: the mood is
    /// worked out again then.
    private func scheduleMoodChange() {
        moodTimer?.cancel()
        let now = Date()
        guard let next = [pleasedUntil, presentingUntil, listeningUntil].filter({ $0 > now }).min() else { return }
        moodTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(next.timeIntervalSince(now) + 0.02))
            guard !Task.isCancelled else { return }
            self?.refreshMood()
        }
    }

    private func markPresenting() {
        // A second answer while he still presents the first plays his nod again.
        if mood == .presenting { beats += 1 }
        presentingUntil = Date().addingTimeInterval(Self.presentingDuration)
        refreshMood()
    }

    /// A tap on him: the soft tap that goes with it.
    func poke() {
        pokes += 1
        GuideHaptics.poked()
    }

    // MARK: Small things

    private func update(_ key: Int, _ change: (inout GuidePage) -> Void) {
        guard let index = pages.firstIndex(where: { $0.key == key }) else { return }
        change(&pages[index])
    }

    private func finishSpeaking(of key: Int?) {
        guard let key else { return }
        update(key) { $0.spoken = true }
    }

    /// His line has been said out loud.
    func spoke(_ key: Int) {
        update(key) { $0.spoken = true }
    }

    private func makeKey() -> Int {
        defer { nextKey += 1 }
        return nextKey
    }

    private func announce(_ line: String) {
        guard UIAccessibility.isVoiceOverRunning, !line.isEmpty else { return }
        UIAccessibility.post(notification: .announcement, argument: line)
    }
}
