import CoreGraphics
import Foundation
import QuartzCore

/// How far the spine has slid through him as the exchanges are climbed: it eases toward where the page on screen says it
/// should be, so a page turning never makes the bones jump. The creature takes `climb` as it is given, so the easing is
/// done here.
@MainActor
final class GuideClimb {
    private(set) var value: CGFloat = 0
    private(set) var target: CGFloat = 0
    private var velocity: CGFloat = 0
    private var omega: CGFloat = 12
    private var runner: Task<Void, Never>?
    /// Told the value each time it changes.
    var onChange: (CGFloat) -> Void = { _ in }

    var isSettled: Bool {
        value == target && velocity == 0
    }

    /// Eases toward `target`. `omega` is how briskly, in radians a second: about 12 settles in a third of a second, and
    /// 30 follows a finger closely.
    func move(to target: CGFloat, omega: CGFloat) {
        self.target = target
        self.omega = omega
        guard !isSettled else { return }
        run()
    }

    /// Goes to `target` at once.
    func snap(to target: CGFloat) {
        runner?.cancel()
        runner = nil
        self.target = target
        value = target
        velocity = 0
        onChange(value)
    }

    /// Moves on by `seconds`: a critically damped spring, which comes to `target` without passing it.
    func step(_ seconds: TimeInterval) {
        let dt = CGFloat(min(seconds, 1.0 / 30))
        let acceleration = -omega * omega * (value - target) - 2 * omega * velocity
        velocity += acceleration * dt
        value += velocity * dt
        if abs(value - target) < 0.02, abs(velocity) < 0.05 {
            value = target
            velocity = 0
        }
        onChange(value)
    }

    private func run() {
        guard runner == nil else { return }
        runner = Task { [weak self] in
            var last = CACurrentMediaTime()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(8))
                guard !Task.isCancelled, let self else { return }
                let now = CACurrentMediaTime()
                step(now - last)
                last = now
                if isSettled {
                    runner = nil
                    return
                }
            }
        }
    }
}
