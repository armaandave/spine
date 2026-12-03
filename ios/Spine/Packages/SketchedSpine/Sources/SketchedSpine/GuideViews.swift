import SwiftUI

/// The spine, the arms and the head with his eye: draw it behind the things he holds. It fills the stage (the space
/// `place` and `hold` speak in), is never hit-tested and is hidden from VoiceOver. It ticks every frame while he moves and
/// at 30 fps while he only breathes; not at all while `isActive` is false.
public struct GuideBack: View {
    private let guide: Guide

    public init(guide: Guide) {
        self.guide = guide
    }

    public var body: some View {
        let mark = guide.mark
        TimelineView(.animation(minimumInterval: guide.isCalm ? 1.0 / 30 : nil, paused: !guide.isActive)) { context in
            let frame = guide.tick(context.date)
            Canvas(rendersAsynchronously: false) { ctx, size in
                var c = ctx
                GuideDraw.back(frame, mark: mark, size: size, &c)
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear.onChange(of: proxy.size, initial: true) { _, size in guide.stageSize = size }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Only what laps over what he holds: his fingertips on its top edge, and the light flying from a tapped check to his eye.
/// Put it over the things (above their views).
public struct GuideFront: View {
    private let guide: Guide

    public init(guide: Guide) {
        self.guide = guide
    }

    public var body: some View {
        // Nothing to lay over while he holds nothing and no check is being taken: no canvas, no timeline.
        if !guide.heldIDs.isEmpty || guide.isAccepting {
            TimelineView(.animation(minimumInterval: guide.isCalm ? 1.0 / 30 : nil, paused: !guide.isActive)) { context in
                let frame = guide.tick(context.date)
                Canvas(rendersAsynchronously: false) { ctx, _ in
                    var c = ctx
                    GuideDraw.front(frame, &c)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// One thing he holds, moved by his hands: lay `content` out at the `rest` its `Guide.Hold` gave and this view carries
/// it where he has it (scale and turn about where it hangs from, then offset), fading it in and out. It only updates
/// while this thing moves, takes no taps once he has let go of it, and has no cost when it is at rest.
public struct GuideHeld<Content: View>: View {
    private let guide: Guide
    private let id: String
    private let content: Content

    public init(guide: Guide, id: String, @ViewBuilder content: () -> Content) {
        self.guide = guide
        self.id = id
        self.content = content()
    }

    public var body: some View {
        let moving = guide.movingIDs.contains(id)
        TimelineView(.animation(minimumInterval: nil, paused: !guide.isActive || !moving)) { context in
            let pose = guide.pose(id, at: context.date)
            content
                .scaleEffect(pose.scale, anchor: pose.anchor)
                .rotationEffect(pose.angle, anchor: pose.anchor)
                .offset(pose.offset)
                .opacity(pose.opacity)
                .allowsHitTesting(!pose.isLeaving)
        }
    }
}
