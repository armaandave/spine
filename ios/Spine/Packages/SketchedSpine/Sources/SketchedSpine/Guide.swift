import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// The AI tab's character: the app's logo as a living creature, hanging from the top of the screen on a big hand-sketched
/// spine, with one small light in the logo's opening for an eye and bundles of strands from its two wings for arms, which
/// hold whatever he offers.
///
/// The stage owns him through this object: it sets his `mood`, says where his head is (`place`), which things he holds
/// (`hold`), where to look (`look`), and what just happened (`take`, `shake`, `spark`, `poke`). He does the rest:
/// how he moves, what he does between orders, how the strands trail. Draw him with `GuideBack` behind the things he holds
/// and `GuideFront` over them, and put each thing in a `GuideHeld`; all three read the same simulation, so a strand and
/// the thing it holds never part.
///
/// Everything is in the stage's space: points from its top-left corner, the space `GuideBack` and `GuideFront` fill.
@MainActor @Observable
public final class Guide {
    public enum Mood: Equatable, Sendable {
        case resting, listening, thinking, speaking, offering, waiting, pleased, puzzled
    }

    /// One thing he holds: a poster, a card, a grid's plate.
    public struct Hold: Identifiable, Equatable, Sendable {
        public var id: String
        /// Where it hangs when settled, in the stage's space.
        public var rest: CGRect
        /// Unit points on it his strands hold (default: top centre; a wide card: two, near the top corners).
        public var grips: [CGPoint]
        /// The id of the thing this one hangs from (nil: his strands hold it, as it has always been). It is not held by him;
        /// two short, quiet strands run from the bottom of that thing to its own top edge, at its grips, and follow both as
        /// they move. A stack of cards he can only grip the top one of shows the rest this way. A thing whose `hangsFrom`
        /// is not held (any more) is held by him like any other.
        public var hangsFrom: String?
        /// Its place is moved by something else (a carousel under a finger) and what it carries is already there: when this
        /// is set on the new `Hold` of one he already holds, his strands take hold at the new `rest` and `grips` at once, and
        /// the thing is not displaced from where it is drawn and sprung back (which is what a change of place is for a thing
        /// that is not moved by anything else). Entering and leaving are as they are.
        public var follows: Bool
        /// It has been handed over: it was carried to a place that now belongs to another thing (a poster he picked, carried
        /// to the card that answers it, whose own poster is now there). He lets go of it the moment this is set, though it may
        /// still be listed: it stays where it is, as it is drawn, and the strand that held it opens its fingers and is drawn
        /// straight back up into him in a quarter of a second, with nothing to swing it, curl it, or sweep it across what is in
        /// front of it. Set it once the thing has arrived; what is let go of any other way goes back under him as ever.
        public var handsOver: Bool

        public init(
            id: String, rest: CGRect, grips: [CGPoint] = [CGPoint(x: 0.5, y: 0)], hangsFrom: String? = nil, follows: Bool = false,
            handsOver: Bool = false
        ) {
            self.id = id
            self.rest = rest
            self.grips = grips.isEmpty ? [CGPoint(x: 0.5, y: 0)] : grips
            self.hangsFrom = hangsFrom
            self.follows = follows
            self.handsOver = handsOver
        }
    }

    /// Where a held thing is right now: the item view applies it (`GuideHeld` does), so strand and thing never part. The
    /// item is laid out at its `rest`; scale and angle turn it about `anchor` (where it hangs from), then it is moved by
    /// `offset`.
    public struct Pose: Equatable, Sendable {
        public var offset: CGSize
        public var angle: Angle
        public var scale: CGFloat
        public var opacity: Double
        public var anchor: UnitPoint
        /// He has let go of it: it is on its way back under him and takes no taps.
        public var isLeaving: Bool

        /// A thing he does not hold (any more): nowhere, invisible.
        public static let gone = Pose(offset: .zero, angle: .zero, scale: 1, opacity: 0, anchor: .top, isLeaving: true)
    }

    // MARK: What the stage sets

    /// How he feels; he eases between moods.
    public var mood: Mood = .resting
    /// How far the person has scrolled back, in points: the spine slides through as he climbs it.
    public var climb: CGFloat = 0
    /// False when the tab is off screen: nothing ticks.
    public var isActive = true
    /// No sway, no flights: things fade in place and the eye still changes.
    public var reduceMotion = false
    /// Where waiting looks for the send button (default: the stage's bottom right).
    public var sendPoint: CGPoint?
    /// The rest of his body, far behind the scene: the same bones as his spine, about two and a quarter times the size of
    /// his biggest, out of focus and lit a hair from above, coming round from the top right, behind him and off on the left,
    /// sliding slowly along that curve (faster while he thinks). It is only there while he thinks, in the dark of an empty
    /// stage: it comes up over 0.7 s once he has been thinking for 0.4 s, goes in 0.35 s the moment he stops, and never
    /// shows with anything held or at rest. Each bone is an image made once on a background thread, so it costs nine image
    /// draws a frame. Off: it never shows.
    public var showsFarBody = true

    // MARK: What the views read

    /// False while he is only breathing and glancing: the views then tick at 30 fps instead of every frame.
    public internal(set) var isCalm = false
    /// The things that are still moving (and so need their view ticking).
    public internal(set) var movingIDs: Set<String> = []
    /// The things he holds or is letting go of, in the order they were given.
    public internal(set) var heldIDs: [String] = []

    /// A green check is being taken (`accept(from:)` to the end of `acceptEnded(saved:)`): the front layer shows the light's
    /// flight even when he holds nothing.
    public internal(set) var isAccepting = false

    /// How many times he was carried: the views, which have drawn him by then, draw him again for each.
    private var carried = 0

    /// The stage's size, as `GuideBack` measures it: how wide it is sets how big the spine's bones may grow (nothing of
    /// the spine goes past a fifth of the width from his centre line).
    @ObservationIgnored var stageSize = CGSize(width: 402, height: 874)

    @ObservationIgnored let engine: GuideEngine

    /// `mark` draws the logo into the rectangle it is given (the logo's box, 710 x 803 in proportion): the app's one
    /// definition of it. The Guide works out where the mark's crown, opening, wings and tail are from that path.
    public init(mark: @escaping @Sendable (CGRect) -> Path) {
        engine = GuideEngine(mark: GuideMark(shape: mark))
    }

    // MARK: Orders

    /// The mark's centre and height in the stage's space. He travels there on springs and the spine follows. The first
    /// call also sets where he comes to when he first appears: the first time in a session, a light comes up there in the
    /// dark and he is lowered into it from above the top edge, his spine after him, overshooting a little (under 1.1 s);
    /// after that, and whenever the views have been off screen, a short drop (0.35 s). With Reduce Motion he fades in where
    /// he stands.
    public func place(head: CGPoint, height: CGFloat, animated: Bool) {
        sync()
        if !engine.manual { GuideWarmup.begin(mark: engine.mark) }
        engine.place(centre: V2(head), height: Double(height), animated: animated)
    }

    /// Draw every kind of thing he is made of once, small and off screen, in slices a frame apart, so that none of them costs
    /// a hitch when it first shows during his arrival (the spine, the arms and the fingertips each come in at a different
    /// moment). Ask early (as the app starts, or the tab is prepared): the work is then done before the tab is ever opened.
    /// A `Guide` that is placed asks for itself if nobody has, and its entrance waits for it, a second at most. Once per
    /// process; asking again does nothing.
    public static func prewarm(mark: @escaping @Sendable (CGRect) -> Path) {
        GuideWarmup.begin(mark: GuideMark(shape: mark))
    }

    /// The things he holds from now on: new ones he reaches for, brings out and lets settle; gone ones he lets go of and
    /// reels in.
    public func hold(_ holds: [Hold]) {
        sync()
        engine.hold(holds)
        if heldIDs != engine.heldIDs { heldIDs = engine.heldIDs }
        if movingIDs != engine.movingIDs { movingIDs = engine.movingIDs }
    }

    /// He and what he holds are moved by something else, a frame at a time (the keyboard's ride): he is there at once, his arms
    /// are taken along with him and what they hold, and it is drawn in the very frame it is asked in, so nothing of him trails
    /// behind. The `holds` are those of `hold`, the ones that were moved saying they `follows`; nil: what he holds is where it was.
    public func carry(head: CGPoint, height: CGFloat, holds: [Hold]?) {
        sync()
        engine.carry(centre: V2(head), height: Double(height), holds: holds)
        if heldIDs != engine.heldIDs { heldIDs = engine.heldIDs }
        if movingIDs != engine.movingIDs { movingIDs = engine.movingIDs }
        carried += 1
    }

    /// Where `id` is right now (`.gone` for anything he does not hold).
    public func pose(_ id: String) -> Pose {
        engine.pose(id)
    }

    /// The point he looks at; nil: he looks around by himself.
    public func look(at point: CGPoint?) {
        engine.look(at: point.map(V2.init))
    }

    /// The person's words just rose into his opening: the light flares.
    public func take(from point: CGPoint) {
        engine.take(from: V2(point))
    }

    /// The person touched him: the light looks up at them, he leans back a little and settles in about half a second, never
    /// quite the same way twice running; three in quick succession and he looks at them longer and blinks slowly. No words.
    /// With Reduce Motion only the light answers.
    public func poke() {
        sync()
        engine.poke()
    }

    /// A quick shake of the head: no.
    public func shake() { engine.shake() }
    /// A burst of `color` in the eye (something was saved). While a green check is being taken, and for a moment after it was
    /// saved, the check's own light is that burst, so this one stays quiet rather than doubling it.
    public func spark(_ color: Color) { engine.spark(color) }

    /// How long a check takes to go all the way in: the light's flight (0.25 s) and its run down his arms (0.3 s). The stage
    /// can hold what follows (the answer's own reaction) until then; `acceptEnded` waits for it by itself.
    public nonisolated static let acceptDuration: TimeInterval = 0.55

    /// The green check was tapped at `point` (the stage's space): a light leaves it, flies to his eye the way the person's
    /// words do, the eye takes it, and it runs down every arm that holds something as a thread of green light in the strands
    /// and stays in his fingertips, gently alive, until `acceptEnded`. With Reduce Motion there is no flight: the hands glow.
    public func accept(from point: CGPoint) {
        sync()
        engine.accept(from: V2(point))
        publishNow()
    }

    /// How the save the check asked for went. Saved: the light goes into what he holds, which lifts a little and settles.
    /// Not saved: the light goes out and he shakes his head. Called before the light has arrived, it waits for it; called
    /// seconds later (a slow save), the light has been breathing in his hands until now.
    public func acceptEnded(saved: Bool) {
        sync()
        engine.acceptEnded(saved: saved)
        publishNow()
    }

    /// He hears a letter typed: one small light runs down his spine into his eye (a delete sends one back up) and he is a
    /// little brighter for as long as words keep coming; that brightness is what flares when they arrive (`take`). Fast
    /// typing is rain, not a strobe: only so many lights are alive at once, each a little different. With Reduce Motion
    /// only the brightening.
    public func hear(deleted: Bool) {
        sync()
        engine.hear(deleted: deleted)
    }

    // MARK: The clock

    /// Tests: step the simulation by hand instead of from the views' timelines.
    public var isManual: Bool {
        get { engine.manual }
        set { engine.manual = newValue }
    }

    /// Tests: advance the simulation by `seconds` of fixed steps.
    public func advance(by seconds: Double) {
        sync()
        engine.advance(by: seconds)
    }

    var mark: GuideMark { engine.mark }

    /// The views call this once a frame: bring the simulation to `date` and make the frame.
    func tick(_ date: Date) -> GuideFrame {
        _ = carried
        sync()
        let frame = engine.frame(at: date)
        publish()
        return frame
    }

    /// A held thing's view: bring the simulation to `date` and read where `id` is.
    func pose(_ id: String, at date: Date) -> Pose {
        sync()
        engine.advance(to: date)
        publish()
        return engine.pose(id)
    }

    /// The observed state, now: for the orders that change what is on screen at once.
    private func publishNow() {
        if isAccepting != engine.isAccepting { isAccepting = engine.isAccepting }
        if movingIDs != engine.movingIDs { movingIDs = engine.movingIDs }
        if isCalm != engine.isCalm { isCalm = engine.isCalm }
    }

    private func sync() {
        engine.mood = mood
        engine.reduceMotion = reduceMotion
        engine.climb = Double(climb)
        engine.sendPoint = sendPoint.map(V2.init)
        engine.showsFarBody = showsFarBody
        engine.stage = stageSize
    }

    /// Hand what changed to the observed properties, after the view update that asked for it is done.
    private func publish() {
        guard engine.isCalm != isCalm || engine.movingIDs != movingIDs || engine.heldIDs != heldIDs
            || engine.isAccepting != isAccepting
        else { return }
        // What the engine is by then, not what it was when this was asked: an order in between must not be undone.
        Task { @MainActor [weak self] in
            guard let self else { return }
            let calm = engine.isCalm, moving = engine.movingIDs, held = engine.heldIDs, accepting = engine.isAccepting
            if isCalm != calm { isCalm = calm }
            if movingIDs != moving { movingIDs = moving }
            if heldIDs != held { heldIDs = held }
            if isAccepting != accepting { isAccepting = accepting }
        }
    }
}
