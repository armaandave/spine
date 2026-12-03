import Foundation
import Observation
import QuartzCore
import UIKit

/// Says one line a page at a time: the pace and breaths of `GuideSpeech`, a soft tick for each word, and a stop at the
/// end of a full page of a long line, where a tap goes on.
@MainActor
@Observable
final class GuideTypist {
    /// The whole line so far.
    private(set) var text = ""
    /// The characters each page of the line covers.
    private(set) var pages: [Range<Int>] = [0 ..< 0]
    private(set) var pageIndex = 0
    /// How much of the page is said, 0 to 1.
    private(set) var progress: Double = 0
    /// Letters are coming out right now.
    private(set) var isTalking = false
    /// The line is not finished: more is on its way in, a page waits behind a tap, or letters are coming out.
    private(set) var isOpen = false
    /// The page is said and another waits behind a tap.
    private(set) var isWaitingForTap = false

    /// A word began: the soft tick.
    @ObservationIgnored var onWord: () -> Void = {}
    /// The line is finished.
    @ObservationIgnored var onFinish: () -> Void = {}

    @ObservationIgnored private var speech = GuideSpeech()
    @ObservationIgnored private var characters: [Character] = []
    @ObservationIgnored private var isComplete = true
    /// The line was said before, or the person asked for less motion: it shows whole, with no typing.
    @ObservationIgnored private var isSilent = false
    @ObservationIgnored private var font = UIFont.systemFont(ofSize: 20)
    @ObservationIgnored private var width: CGFloat = 0
    @ObservationIgnored private var maxLines = 3
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var lastTick: CFTimeInterval = 0
    @ObservationIgnored private var hasFinished = false

    /// Which characters of the line the page that shows now covers.
    var pageRange: Range<Int> {
        guard pages.indices.contains(pageIndex), !characters.isEmpty else { return 0 ..< 0 }
        return pages[pageIndex].clamped(to: 0 ..< characters.count)
    }

    /// The words on the page that shows now.
    var pageText: String {
        String(characters[pageRange])
    }

    /// Sets the type the pages are cut for; a change cuts them again.
    func configure(font: UIFont, width: CGFloat, maxLines: Int) {
        guard font != self.font || width != self.width || maxLines != self.maxLines else { return }
        self.font = font
        self.width = width
        self.maxLines = maxLines
        repaginate(keepingPosition: true)
        sync()
    }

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
                repaginate(keepingPosition: true)
            } else {
                pageIndex = 0
                hasFinished = false
                repaginate(keepingPosition: false)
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

    /// A tap: what is being said is said at once; at the end of a page, the next one starts.
    func tap() {
        if !speech.isAtLimit {
            speech.finishNow()
            sync()
            return
        }
        guard pageIndex < pages.count - 1 else { return }
        pageIndex += 1
        speech = GuideSpeech(text: pageText)
        if isSilent { speech.finishNow() } else { run() }
        sync()
    }

    func stop() {
        runner?.cancel()
        runner = nil
    }

    private func repaginate(keepingPosition: Bool) {
        pages = width > 0
            ? GuideLinePager.pages(of: text, font: font, width: width, maxLines: maxLines)
            : [0 ..< characters.count]
        pageIndex = min(pageIndex, pages.count - 1)
        if keepingPosition {
            speech.replace(with: pageText)
        } else {
            speech = GuideSpeech(text: pageText)
        }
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
                step(min(now - last, 0.1), at: now)
                last = now
                if speech.isAtLimit {
                    runner = nil
                    return
                }
            }
        }
    }

    private func step(_ seconds: TimeInterval, at now: CFTimeInterval) {
        if speech.advance(seconds) > 0, now - lastTick >= 0.085 {
            lastTick = now
            onWord()
        }
        sync()
    }

    private func sync() {
        let count = speech.characters.count
        progress = count == 0 ? 0 : min(speech.position / Double(count), 1)
        let atEnd = speech.isAtLimit
        let isLastPage = pageIndex >= pages.count - 1
        isTalking = !atEnd && count > 0
        isWaitingForTap = atEnd && !isLastPage && count > 0
        let isFinished = isComplete && isLastPage && atEnd
        isOpen = !isFinished
        if isFinished, !hasFinished, !characters.isEmpty {
            hasFinished = true
            onFinish()
        }
    }
}
