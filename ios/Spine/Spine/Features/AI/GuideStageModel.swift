import Foundation
import Observation
import SketchedSpine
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
}

/// The words he says when something goes wrong: in the first person, lowercase and short like everything he says, and
/// each one says plainly what to do.
enum GuideCopy {
    static let offline = "can't get through. check your connection and say that again?"
    static let broke = "oh shoot, i dropped that. say it again in a sec?"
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

    /// What he says for an error. Only his own words are used, never the server's: a status line is not how he talks.
    static func message(for error: Error) -> String {
        if let error = error as? APIError {
            switch error {
            case .network:
                return offline
            case .httpStatus(403, _):
                return aiOff
            case .httpStatus, .decoding, .invalidResponse, .invalidURL, .unauthorized:
                return broke
            }
        }
        return error is URLError ? offline : broke
    }
}

/// The soft taps that go with him: a tick for each word he says, and the beats of a send, an arrival and a save.
@MainActor
enum GuideHaptics {
    private static let tick = UIImpactFeedbackGenerator(style: .soft)
    private static let beat = UIImpactFeedbackGenerator(style: .light)
    private static let notify = UINotificationFeedbackGenerator()
    private static let select = UISelectionFeedbackGenerator()

    static func word() { tick.impactOccurred(intensity: 0.34) }
    static func sent() { beat.impactOccurred(intensity: 0.7) }
    static func arrived() { beat.impactOccurred(intensity: 0.45) }
    static func saved() { notify.notificationOccurred(.success) }
    static func failed() { notify.notificationOccurred(.error) }
    static func changedPage() { select.selectionChanged() }
    static func poked() { beat.impactOccurred(intensity: 0.5) }
}

/// Their words, from where they were typed to his opening.
struct GuideWordsFlight: Equatable {
    let text: String
    /// The field they were typed in, and the head they go to, in the stage's space.
    let from: CGRect
    let to: CGPoint
}

/// The poster picked from a choice, which stays in his hand while he works on the answer.
struct GuideKeptChoice: Equatable {
    /// The page that offered the choice.
    let key: Int
    /// Which poster of it was picked.
    let pick: Int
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
    /// An earlier page is being fetched.
    private(set) var isLoadingEarlier = false
    /// The server has exchanges older than the first one here.
    private(set) var hasEarlier = false
    /// Their words on their way into his opening, while they travel.
    private(set) var flight: GuideWordsFlight?
    /// The first moments are over: he has come down and his line may begin.
    private(set) var hasArrived = false
    /// His line is not finished: it is being said or waits behind a tap. His replies stay back until it is.
    var isSpeaking = false

    /// Letters are coming out right now, which is when he speaks.
    var isTalking = false {
        didSet { if isTalking != oldValue { refreshMood() } }
    }

    /// How many times something was sent or picked: the screen takes the keyboard down for each.
    private(set) var sends = 0

    /// The keyboard is up.
    var isKeyboardUp = false {
        didSet { if isKeyboardUp != oldValue { refreshMood() } }
    }

    /// Where the field, the send button and his head are, in the stage's space: for his eyes and for the flight of
    /// their words.
    var fieldFrame: CGRect = .zero
    /// Where waiting looks for the check.
    var sendCenter: CGPoint = .zero {
        didSet { if sendCenter != oldValue { guide.sendPoint = sendCenter == .zero ? nil : sendCenter } }
    }
    var headCenter: CGPoint = .zero
    var headHeight: CGFloat = 0

    var fieldCenter: CGPoint { CGPoint(x: fieldFrame.midX, y: fieldFrame.midY) }

    /// The page he has just let go of, kept a moment so its things can be seen going.
    private(set) var leaving: GuidePage?
    /// Which poster of `leaving` was picked, so the ones that were let go of earlier don't come back as it goes.
    private(set) var leavingPick: Int?
    /// A poster he picked from a choice, still in his hand while the answer is worked out: the others have let go.
    private(set) var kept: GuideKeptChoice?
    /// Coming back after a long time away: nothing of the old page shows while the new opening is fetched.
    private(set) var isRefreshing = false

    /// The top of what he holds on the page on screen, in the stage's space: he comes down to meet it. Nil while the page
    /// holds nothing; while a page that holds something has not drawn it yet, the last one stands, so he doesn't swing
    /// back and forth.
    private(set) var heldTop: CGFloat?

    /// Made when first used, so a screen that builds this model again and keeps the first one pays nothing for the rest.
    @ObservationIgnored lazy var guide = Guide(mark: { HomeMarkShape().path(in: $0) })
    /// The spine's slide through him, eased from one place to the next.
    @ObservationIgnored private let climber = GuideClimb()

    /// The clock, so a long time away can be tried without waiting for it.
    var now: () -> Date = { Date() }
    /// How long an empty stage waits for the new opening before the old page comes back.
    var refreshPatience: TimeInterval = 2.5

    private let repository: AIRepository
    private let onUnauthorized: () -> Void
    private var nextKey = 0
    private var stream: Task<Void, Never>?
    /// Which send's events count: a stream that was dropped can still deliver a last piece, and it is ignored.
    private var generation = 0
    private var pleasedUntil: Date = .distantPast
    private var offeringUntil: Date = .distantPast
    private var moodTimer: Task<Void, Never>?
    private var leavingTask: Task<Void, Never>?
    private var awaySince: Date?

    /// How long away counts as a long time: coming back after it opens a new opening page.
    static let longAway: TimeInterval = 30 * 60
    /// Earlier pages are asked for when this few are left behind the one on screen.
    private static let earlierMargin = 4
    /// How long the things he lets go of take to go: the box changes and the next thing arrives after it.
    static let leaveDuration: TimeInterval = 0.34
    /// Points of spine he climbs for each page that is scrolled back.
    static let climbStep: CGFloat = 96

    init(repository: AIRepository, onUnauthorized: @escaping () -> Void, guide: Guide? = nil) {
        self.repository = repository
        self.onUnauthorized = onUnauthorized
        if let guide { self.guide = guide }
        climber.onChange = { [weak self] value in self?.guide.climb = value }
    }

    /// Where the spine is headed: where the page on screen says it should be.
    var climbTarget: CGFloat { climber.target }

    /// Slides the spine to `target` points of climb: eased, so the bones never jump (at once with Reduce Motion).
    private func climb(to target: CGFloat, brisk: Bool = false) {
        if guide.reduceMotion {
            climber.snap(to: target)
        } else {
            climber.move(to: target, omega: brisk ? 30 : 12)
        }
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

    /// The page on screen: none while a new opening is being fetched.
    var current: GuidePage? {
        isRefreshing ? nil : pages.first { $0.key == currentKey }
    }

    /// The page whose posters he picked from, while the poster he picked is still in his hand.
    var keptPage: GuidePage? {
        kept.flatMap { kept in pages.first { $0.key == kept.key } }
    }

    /// Which poster of `page`'s choice was picked and is still in his hand, or was as it let go.
    func picked(on page: GuidePage) -> Int? {
        if kept?.key == page.key { return kept?.pick }
        return leaving?.key == page.key ? leavingPick : nil
    }

    var currentIndex: Int? {
        pages.firstIndex { $0.key == currentKey }
    }

    /// The page on screen is the latest one: the field, the replies and the check belong to it.
    var isNewest: Bool {
        currentKey != nil && currentKey == pages.last?.key
    }

    /// How many exchanges lie between the page on screen and the latest.
    var pagesBack: Int {
        guard let index = currentIndex else { return 0 }
        return pages.count - 1 - index
    }

    var climbDistance: CGFloat {
        CGFloat(pagesBack) * Self.climbStep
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
            let thread = try await repository.guideThread(before: nil)
            hasEarlier = thread.hasMore
            var loaded = thread.turns.map { GuidePage(key: makeKey(), turn: $0, spoken: true) }
            loaded.append(opening(thread.opening))
            pages = loaded
            currentKey = loaded.last?.key
            refreshHeldTop()
        } catch {
            if case APIError.unauthorized = error {
                onUnauthorized()
                return
            }
            let message = GuideCopy.message(for: error)
            var page = GuidePage(
                key: makeKey(), turnID: 0, line: message, phase: .failed(message), spoken: false
            )
            page.retry = .load
            pages = [page]
            currentKey = page.key
            refreshHeldTop()
        }
        climber.snap(to: 0)
        refreshMood()
        if !hasArrived {
            if guide.reduceMotion {
                // Nothing comes down with less motion: he is there from the start.
                hasArrived = true
            } else {
                Task {
                    try? await Task.sleep(for: .seconds(0.9))
                    hasArrived = true
                }
            }
        }
    }

    private func opening(_ turn: GuideTurn?) -> GuidePage {
        var page = GuidePage(key: makeKey(), turn: turn ?? GuideTurn(id: 0, line: GuideCopy.fallbackOpening), spoken: false)
        page.turnID = 0
        return page
    }

    /// The tab went off screen or the app went to the background.
    func leave() {
        cancelPull()
        if awaySince == nil { awaySince = now() }
        // A flight cut short by leaving must not hold the screen: their words are simply where they were going.
        if flight != nil {
            flight = nil
            refreshMood()
        }
    }

    /// The tab is back. After a long time away he opens the way he does on a first visit: the old page is gone the moment
    /// they are back, and the new opening takes its place when it is in. Before that, it is where they left it.
    func returned() async {
        guard let since = awaySince else { return }
        awaySince = nil
        guard now().timeIntervalSince(since) >= Self.longAway, !pages.isEmpty else { return }
        isRefreshing = true
        // A fetch that takes longer than this gives the old page back: an empty stage is no answer to being offline.
        let fetch = Task { try? await repository.guideThread(before: nil) }
        let patience = Task {
            try? await Task.sleep(for: .seconds(refreshPatience))
            fetch.cancel()
        }
        let thread = await fetch.value
        patience.cancel()
        isRefreshing = false
        guard let thread else { return }
        // An opening nobody answered is out of date by now: the new one takes its place.
        if let last = pages.last, last.isOpening { pages.removeLast() }
        let page = opening(thread.opening)
        pages.append(page)
        // The page that was on screen has been gone since they came back: nothing of it is let go of now.
        currentKey = nil
        show(page.key)
    }

    // MARK: Going through the exchanges

    /// Shows the page with `key`. His hands let go of what he held, and take hold of what this page has once it is drawn.
    func show(_ key: Int) {
        guard key != currentKey, pages.contains(where: { $0.key == key }) else { return }
        releaseKept()
        letGo(of: currentKey)
        finishSpeaking(of: currentKey)
        currentKey = key
        refreshHeldTop()
        isSpeaking = false
        isTalking = false
        pullBase = []
        guide.hold([])
        climb(to: climbDistance)
        GuideHaptics.changedPage()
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

    // MARK: Pulling on him

    /// How far what he holds is pulled, in points, down being positive.
    private(set) var pull: CGFloat = 0
    /// How far his words are: they spring back on their own, while what he holds is taken back by him.
    private(set) var boxPull: CGFloat = 0
    /// Which way the page is going while it is pulled and until it has landed: 1 for down (an earlier exchange), -1 for up.
    /// His words slide out and in that way.
    private(set) var pullDirection: CGFloat = 0

    private enum PullAxis { case vertical, horizontal }
    @ObservationIgnored private var pullAxis: PullAxis?
    /// What he holds, where it rests, so his reach can be moved with the page.
    @ObservationIgnored private var pullBase: [Guide.Hold] = []
    @ObservationIgnored private var pullReset: Task<Void, Never>?

    /// A finger is pulling the page up or down. Whatever is under it is not tapped by the same touch: a button gives its
    /// tap to a finger let go within about seventy points of it, which a page's pull stays inside.
    private(set) var isPulling = false

    /// The finger has moved by `translation` since it went down: once it is clearly going up or down, the page goes with
    /// it, what he holds and his words, and the spine slides through his body.
    func pull(by translation: CGSize) {
        if pullAxis == nil {
            guard hypot(translation.width, translation.height) >= GuidePull.slop else { return }
            pullAxis = GuidePull.isVertical(translation) ? .vertical : .horizontal
            if pullAxis == .vertical {
                pullReset?.cancel()
                isPulling = true
            }
        }
        guard pullAxis == .vertical else { return }
        let finger = translation.height
        let hasPage = finger > 0 ? canGoBack : canGoForward
        pull = GuidePull.offset(forFinger: finger, hasPage: hasPage)
        boxPull = pull
        pullDirection = hasPage ? (finger > 0 ? 1 : -1) : 0
        climb(to: climbDistance + GuidePull.climb(forOffset: hasPage ? pull : 0, step: Self.climbStep) * pullDirection, brisk: true)
        // He is given the new places at once, in the same moment the page moves, so what he holds follows it on his own
        // springs and nothing jumps between the two.
        if !pullBase.isEmpty { guide.hold(moved(pullBase, by: pull)) }
    }

    /// The finger lifted, or was taken away: the page goes to the one beyond it, or comes back.
    func endPull(translation: CGSize, predicted: CGSize) {
        guard pullAxis == .vertical else {
            pullAxis = nil
            return
        }
        pullAxis = nil
        isPulling = false
        let finger = translation.height
        let hasPage = finger > 0 ? canGoBack : canGoForward
        // What he holds goes back to where it rests; he takes the difference into his hands first, so he lets go of it
        // from where it is, or springs it back, and nothing pops.
        pull = 0
        if !pullBase.isEmpty { guide.hold(pullBase) }
        if GuidePull.turns(finger: finger, predicted: predicted.height, hasPage: hasPage) {
            if finger > 0 { goBack() } else { goForward() }
            boxPull = 0
            pullReset?.cancel()
            pullReset = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.6))
                guard !Task.isCancelled else { return }
                self?.pullDirection = 0
            }
        } else {
            climb(to: climbDistance)
            pullDirection = 0
            withAnimation(.spring(duration: 0.42, bounce: 0.22)) { boxPull = 0 }
        }
    }

    /// The pull stops where it is: the tab was left, or the system took the finger.
    func cancelPull() {
        guard pullAxis != nil else { return }
        endPull(translation: .zero, predicted: .zero)
    }

    private func moved(_ holds: [Guide.Hold], by offset: CGFloat) -> [Guide.Hold] {
        holds.map { Guide.Hold(id: $0.id, rest: $0.rest.offsetBy(dx: 0, dy: offset), grips: $0.grips) }
    }

    /// Asks for the exchanges before the first one here, when the person is close to it.
    func loadEarlierIfNeeded() {
        guard hasEarlier, !isLoadingEarlier, let index = currentIndex, index <= Self.earlierMargin,
              let oldest = pages.first(where: { ($0.turnID ?? 0) > 0 })?.turnID else { return }
        isLoadingEarlier = true
        Task {
            defer { isLoadingEarlier = false }
            guard let thread = try? await repository.guideThread(before: oldest) else { return }
            hasEarlier = thread.hasMore
            let earlier = thread.turns.map { GuidePage(key: makeKey(), turn: $0, spoken: true) }
            pages.insert(contentsOf: earlier, at: 0)
            climb(to: climbDistance)
        }
    }

    // MARK: Where he holds things

    /// What the page with `key` has drawn and where. His hands take hold of them when it is the page on screen.
    func held(_ places: [Guide.Hold], for key: Int) {
        // While a finger pulls the page the places are moving: they are given to him by `pull(by:)`.
        guard key == currentKey, !isPulling else { return }
        pullBase = places
        guide.hold(places)
        // His reach follows the highest thing; a few points of difference is not worth a move.
        if let top = places.map(\.rest.minY).min(), heldTop.map({ abs($0 - top) > 6 }) ?? true {
            heldTop = top
        }
    }

    /// A page that holds nothing leaves him with only words; a poster he kept, or a page on its way back, leaves him as he is.
    private func refreshHeldTop() {
        if current?.offer == nil, kept == nil, !isRefreshing { heldTop = nil }
    }

    /// The titles he holds on the page on screen, by the names his line may use for them.
    var heldTitles: [GuideNamedTitle] {
        Self.titles(in: current?.offer)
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
            heldTop = nil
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

    /// Starts an exchange: a new page opens with their words, he starts thinking, and the answer streams in.
    private func begin(_ request: GuideRequest, said: String, typed: Bool) {
        stream?.cancel()
        generation += 1
        sends += 1
        // A pick keeps its poster in his hand while he works on it; anything else lets go of what he holds.
        let keeping = keptChoice(for: request)
        releaseKept()
        if keeping == nil { letGo(of: currentKey) }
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
        kept = keeping
        refreshHeldTop()
        isSpeaking = false
        isTalking = false
        pullBase = []
        if keeping == nil { guide.hold([]) }
        climb(to: 0)
        if typed, headCenter != .zero, fieldFrame != .zero {
            flight = GuideWordsFlight(text: said, from: fieldFrame, to: headCenter)
            GuideHaptics.sent()
        } else {
            guide.take(from: fieldCenter)
        }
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
            update(key) { $0.offer = offer; if $0.phase == .thinking { $0.phase = .arriving } }
            if offer != nil {
                releaseKept()
                markOffering()
            }
        case let .line(piece):
            releaseKept()
            update(key) { $0.line += piece; $0.spoken = false; if $0.phase == .thinking { $0.phase = .arriving } }
        case let .done(turn):
            finish(key, with: turn)
            return true
        case .error:
            fail(key, with: GuideCopy.cutOff, giveBack: said)
            return true
        }
        refreshMood()
        return false
    }

    /// The exchange as the server saved it wins over the pieces.
    private func finish(_ key: Int, with turn: GuideTurn) {
        releaseKept()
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
        releaseKept()
        update(key) { page in
            page.phase = .failed(message)
            page.line = message
            page.offer = nil
            page.replies = []
            page.spoken = false
        }
        if draft.isEmpty, !said.isEmpty { draft = said }
        refreshMood()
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

    private func resolve(yes: Bool) {
        guard isNewest, let page = current, page.state == .waiting, let id = page.turnID, !isChecking else { return }
        isChecking = true
        refreshMood()
        let key = page.key
        Task {
            defer {
                isChecking = false
                refreshMood()
            }
            do {
                let turn = try await repository.checkGuideTurn(id: id, yes: yes)
                settle(key, with: turn)
            } catch {
                if case APIError.unauthorized = error {
                    onUnauthorized()
                } else {
                    update(key) { $0.line = GuideCopy.notSaved; $0.spoken = false }
                    guide.shake()
                    GuideHaptics.failed()
                }
            }
        }
    }

    /// The server answered the check with the exchange as it stands now.
    private func settle(_ key: Int, with turn: GuideTurn) {
        let before = pages.first { $0.key == key }?.state
        update(key) { page in
            page.turnID = turn.id
            page.line = turn.line
            page.offer = turn.view
            page.replies = turn.replies
            page.state = turn.state
            page.spoken = false
        }
        guard before == .waiting else { return }
        if turn.state == .saved {
            guide.spark(HomeDesign.Palette.rewatchGreen)
            pleasedUntil = Date().addingTimeInterval(1.6)
            GuideHaptics.saved()
            for ref in Self.refs(in: turn.view) { MediaStateChange.post(ref: ref) }
        } else if turn.state == .dropped {
            guide.shake()
        }
    }

    /// The title that lights the stage behind what he holds: the poster he kept, else the first on the page on screen.
    var glowMedia: MediaSummary? {
        if let kept, case let .choice(choices)? = keptPage?.offer {
            return choices.first { $0.pick == kept.pick }?.media
        }
        return switch current?.offer {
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
        default: []
        }
    }

    // MARK: Him

    /// His mood now, from what is happening on the screen: the one place that decides it.
    var mood: Guide.Mood {
        let now = Date()
        if let page = current, page.isFailed { return .puzzled }
        if pleasedUntil > now { return .pleased }
        if isChecking { return .thinking }
        // Their words are still on their way to him: he takes them in before he starts working on them.
        if flight != nil { return .listening }
        if let last = pages.last, last.phase == .thinking { return .thinking }
        if isKeyboardUp, !trimmedDraft.isEmpty { return .listening }
        if offeringUntil > now { return .offering }
        if isTalking { return .speaking }
        if showsCheck { return .waiting }
        return .resting
    }

    /// Where he looks when it is decided here: at what they are typing, and at them while he speaks, which is a little
    /// below himself. Waiting is his own, glancing between his card and the check (`sendPoint`), and thinking scans inside
    /// his opening.
    private var gaze: CGPoint? {
        if isKeyboardUp, !trimmedDraft.isEmpty, fieldCenter != .zero { return fieldCenter }
        if mood == .speaking, headCenter != .zero, headHeight > 0 {
            return CGPoint(x: headCenter.x, y: headCenter.y + 0.35 * headHeight)
        }
        return nil
    }

    @ObservationIgnored private var lastGaze: CGPoint?

    func refreshMood() {
        guide.mood = mood
        // Only a change is told: giving him nothing to look at again restarts his own glancing.
        let gaze = gaze
        if gaze != lastGaze {
            lastGaze = gaze
            guide.look(at: gaze)
        }
        scheduleMoodChange()
    }

    /// A mood that lasts a moment (`.offering`, `.pleased`) ends by itself: the mood is worked out again then.
    private func scheduleMoodChange() {
        moodTimer?.cancel()
        let now = Date()
        guard let next = [pleasedUntil, offeringUntil].filter({ $0 > now }).min() else { return }
        moodTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(next.timeIntervalSince(now) + 0.02))
            guard !Task.isCancelled else { return }
            self?.refreshMood()
        }
    }

    private func markOffering() {
        offeringUntil = Date().addingTimeInterval(0.9)
        refreshMood()
    }

    /// Their words reached him: the light in his opening flares and the flight is over.
    func wordsArrived() {
        guard let flight else { return }
        guide.take(from: CGPoint(x: flight.from.midX, y: flight.from.midY))
        self.flight = nil
        refreshMood()
    }

    /// A tap on him: the light looks up at them and he settles.
    func poke() {
        guide.poke()
        GuideHaptics.poked()
    }

    // MARK: Small things

    private func update(_ key: Int, _ change: (inout GuidePage) -> Void) {
        guard let index = pages.firstIndex(where: { $0.key == key }) else { return }
        change(&pages[index])
        if key == currentKey { refreshHeldTop() }
    }

    /// Keeps the page he is leaving drawn for the moment its things take to be let go and reeled in.
    private func letGo(of key: Int?) {
        guard let key, let page = pages.first(where: { $0.key == key }), page.offer != nil else { return }
        leaving = page
        leavingPick = nil
        leavingTask?.cancel()
        leavingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.leaveDuration))
            guard !Task.isCancelled else { return }
            self?.leaving = nil
            self?.leavingPick = nil
        }
    }

    /// The poster `request` picks from the choice on the page on screen, if it picks one.
    private func keptChoice(for request: GuideRequest) -> GuideKeptChoice? {
        guard let pick = request.pick, let page = current, page.turnID == request.turn,
              case let .choice(choices)? = page.offer, choices.contains(where: { $0.pick == pick }) else { return nil }
        return GuideKeptChoice(key: page.key, pick: pick)
    }

    /// The poster he kept lets go, the way the things of a page do.
    private func releaseKept() {
        guard let kept else { return }
        self.kept = nil
        letGo(of: kept.key)
        if leaving?.key == kept.key { leavingPick = kept.pick }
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
