import Foundation
import Observation
import QuartzCore

/// Says one line a letter at a time: the pace and breaths of `GuideSpeech`. A line is one page, never split.
@MainActor
@Observable
final class GuideTypist {
    /// The whole line so far.
    private(set) var text = ""
    /// How much of the line is said, 0 to 1.
    private(set) var progress: Double = 0
    /// Letters are coming out right now.
    private(set) var isTalking = false
    /// The line is not finished: more is on its way in, or letters are coming out.
    private(set) var isOpen = false

    /// The line is finished.
    @ObservationIgnored var onFinish: () -> Void = {}

    @ObservationIgnored private var speech = GuideSpeech()
    @ObservationIgnored private var characters: [Character] = []
    @ObservationIgnored private var isComplete = true
    /// The line was said before, or the person asked for less motion: it shows whole, with no typing.
    @ObservationIgnored private var isSilent = false
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var hasFinished = false

    /// The line as it stands. `canSpeak` is whether he may begin; `silent` is a line to show whole.
    func update(line new: String, isComplete: Bool, silent: Bool, canSpeak: Bool) {
        self.isComplete = isComplete
        isSilent = silent
        if new != text {
            let old = text
            text = new
            characters = Array(new)
            if !old.isEmpty, new.hasPrefix(old), !silent {
                // More of the same line came in: he goes on from where he was.
                speech.replace(with: new)
            } else {
                hasFinished = false
                speech = GuideSpeech(text: new)
            }
        }
        if silent {
            speech.finishNow()
        } else if canSpeak {
            run()
        } else {
            // He may not speak now (the tab is off screen): he stops where he is and goes on from there.
            stop()
        }
        sync()
    }

    /// A tap: what is being said is said at once.
    func tap() {
        guard !speech.isAtLimit else { return }
        speech.finishNow()
        sync()
    }

    func stop() {
        runner?.cancel()
        runner = nil
    }

    private func run() {
        guard runner == nil, !speech.isAtLimit else { return }
        runner = Task { [weak self] in
            var last = CACurrentMediaTime()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                // Stopped while it slept: not one more step.
                guard !Task.isCancelled, let self else { return }
                let now = CACurrentMediaTime()
                step(min(now - last, 0.1))
                last = now
                if speech.isAtLimit {
                    runner = nil
                    return
                }
            }
        }
    }

    private func step(_ seconds: TimeInterval) {
        speech.advance(seconds)
        sync()
    }

    private func sync() {
        let count = speech.characters.count
        progress = count == 0 ? 0 : min(speech.position / Double(count), 1)
        let atEnd = speech.isAtLimit
        isTalking = !atEnd && count > 0
        let isFinished = isComplete && atEnd
        isOpen = !isFinished
        if isFinished, !hasFinished, !characters.isEmpty {
            hasFinished = true
            onFinish()
        }
    }
}
