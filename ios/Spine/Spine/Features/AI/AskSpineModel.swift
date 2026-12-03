import Foundation
import Observation

/// The Spine chat on a title's page: which title it's about, and where its opening or closing has got to. The page's bar
/// (`SpineDock`) and the chat over it (`AskSpineView`) each move by `phase`, so the creature one lets go of is the one
/// the other takes over.
@MainActor
@Observable
final class AskSpineModel {
    enum Phase {
        case closed
        /// Spine reels the rail's buttons into its circle.
        case pulling
        /// The chat is up, or coming up: Spine is out of its circle.
        case open
        /// Spine flies back to its circle. When it's there the chat goes and the buttons come out.
        case leaving
    }

    /// How long Spine takes to fly back.
    static let leavingDuration = 0.42

    private(set) var phase = Phase.closed
    /// Apart from `phase`, so the page under the chat changes twice, not at every step.
    private(set) var isPresented = false
    private(set) var subject: SpineSubject?
    private(set) var chat: AIChatViewModel?
    /// Each title's chat stays while its page does: closing it to look at the page doesn't end it.
    @ObservationIgnored private var chats: [MediaRef.ID: AIChatViewModel] = [:]

    func open(
        _ subject: SpineSubject,
        repository: AIRepository,
        reduceMotion: Bool,
        onUnauthorized: @escaping () -> Void
    ) {
        guard phase == .closed else { return }
        let chat = chats[subject.ref.id]
            ?? AIChatViewModel(repository: repository, subject: subject, onUnauthorized: onUnauthorized)
        chats[subject.ref.id] = chat
        self.chat = chat
        self.subject = subject
        isPresented = true
        step(to: .pulling, then: .open, after: reduceMotion ? 0 : RailPull.duration)
    }

    func close(reduceMotion: Bool) {
        guard phase == .open else { return }
        step(to: .leaving, then: .closed, after: reduceMotion ? 0.2 : Self.leavingDuration)
    }

    /// Whether this title's buttons are inside Spine's circle.
    func holdsRail(of refID: MediaRef.ID) -> Bool {
        phase != .closed && subject?.ref.id == refID
    }

    /// Whether Spine is out of this title's circle, drawn by the chat instead.
    func isOut(of refID: MediaRef.ID) -> Bool {
        (phase == .open || phase == .leaving) && subject?.ref.id == refID
    }

    private func step(to first: Phase, then second: Phase, after seconds: Double) {
        phase = first
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            phase = second
            if second == .closed {
                isPresented = false
            }
        }
    }
}
