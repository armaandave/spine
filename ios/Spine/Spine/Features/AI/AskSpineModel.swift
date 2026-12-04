import CoreGraphics
import Foundation
import Observation

/// The Spine chat on a title's page: which title it's about, and whether it's up. The page's bar (`SpineDock`), its poster
/// and the chat over it (`AskSpineView`) each follow `phase`, so the chat takes over Spine and the poster exactly where
/// the page has them, and gives them back there.
@MainActor
@Observable
final class AskSpineModel {
    enum Phase {
        case closed
        case open
        /// Spine and the poster are on their way back to their places on the page.
        case leaving
    }

    /// Until both are back, to the point.
    static let leavingDuration = 0.52

    private(set) var phase = Phase.closed
    /// Apart from `phase`, so the page under the chat changes twice, not at every step.
    private(set) var isPresented = false
    private(set) var subject: SpineSubject?
    private(set) var chat: AIChatViewModel?
    /// Where each page's poster is on the screen.
    @ObservationIgnored var posterFrames: [MediaRef.ID: CGRect] = [:]
    /// With Reduce Motion the chat fades over the page, which keeps its own Spine and poster.
    @ObservationIgnored private var flies = true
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
        flies = !reduceMotion
        phase = .open
        isPresented = true
    }

    func close() {
        guard phase == .open else { return }
        phase = .leaving
        Task {
            try? await Task.sleep(for: .seconds(flies ? Self.leavingDuration : 0.3))
            phase = .closed
            isPresented = false
        }
    }

    /// Whether this title's buttons are inside Spine's circle.
    func holdsRail(of refID: MediaRef.ID) -> Bool {
        phase == .open && subject?.ref.id == refID
    }

    /// Whether the chat has this title's Spine and poster.
    func isOut(of refID: MediaRef.ID) -> Bool {
        phase != .closed && flies && subject?.ref.id == refID
    }
}
