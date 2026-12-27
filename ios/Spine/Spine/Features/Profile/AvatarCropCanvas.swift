import SwiftUI
import UIKit

/// What the crop canvas shows right now, for the preview, the shade and the buttons around it.
@MainActor
@Observable
final class AvatarCropLive {
    /// The crop on screen this frame, mid-spring and mid-glide included. Only the small preview reads it.
    fileprivate(set) var crop: AvatarCrop?
    /// A finger is on the photo, or it's still gliding.
    fileprivate(set) var isMoving = false
    /// The photo is zoomed in or off its middle.
    fileprivate(set) var isMoved = false
    /// Counts each time the photo runs into its edge or a zoom limit, for the tap you feel.
    fileprivate(set) var stops = 0
    /// Counts each double tap that zoomed in or went back.
    fileprivate(set) var doubleTaps = 0

    @ObservationIgnored fileprivate weak var view: AvatarCropCanvasView?

    /// The crop to save: a photo still gliding stops where it is, and one on its way back gets there.
    func settle() -> AvatarCrop? { view?.settle() }

    /// Back to the whole photo, centered.
    func fit() { view?.fit() }

    /// Ready for another photo.
    func clear() {
        view = nil
        crop = nil
        isMoving = false
        isMoved = false
    }
}

/// The photo under the crop circle, filling the screen around it: drag to move, pinch to zoom, double tap to zoom in or
/// go back.
struct AvatarCropCanvas: UIViewRepresentable {
    let photo: AvatarPhoto
    /// The circle, in the canvas's own space.
    let circle: CGRect
    /// Clockwise. A change made in `withAnimation` turns the photo with that animation.
    let angle: Angle
    let live: AvatarCropLive

    func makeUIView(context: Context) -> AvatarCropCanvasView {
        AvatarCropCanvasView(photo: photo, live: live)
    }

    func updateUIView(_ view: AvatarCropCanvasView, context: Context) {
        view.place(circle)
        guard view.angle != angle else { return }
        context.animate { view.angle = angle }
    }
}

/// A scroll view the size of the circle's square, showing past its edges, turned with the photo. The system's own
/// scrolling does the moving and zooming, and it keeps the photo over that square; a circle takes the same room at any
/// turn, so nothing empty can ever come into it.
final class AvatarCropCanvasView: UIView, UIScrollViewDelegate {
    private let photo: AvatarPhoto
    private let live: AvatarCropLive
    private let scrollView = UIScrollView()
    private let photoView: UIImageView
    private var circle = CGRect.zero
    private var link: CADisplayLink?
    private var isAtEdge = false
    private var isAtZoomLimit = true

    var angle = Angle.zero {
        didSet { scrollView.transform = CGAffineTransform(rotationAngle: angle.radians) }
    }

    init(photo: AvatarPhoto, live: AvatarCropLive) {
        self.photo = photo
        self.live = live
        photoView = UIImageView(image: photo.image)
        super.init(frame: .zero)
        clipsToBounds = true

        scrollView.delegate = self
        scrollView.clipsToBounds = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.scrollsToTop = false
        // It stops at the photo's edge: a bounce would pull empty space into the circle.
        scrollView.bounces = false
        scrollView.bouncesZoom = false
        // A large photo drawn small stays smooth as it moves.
        photoView.layer.minificationFilter = .trilinear
        scrollView.addSubview(photoView)
        // It only sets its own as the zoom changes, and a photo as wide as the circle opens at the zoom it has.
        scrollView.contentSize = photo.size
        addSubview(scrollView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        isAccessibilityElement = true
        accessibilityLabel = "Photo"
        accessibilityTraits = [.image, .adjustable]
        live.view = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The whole canvas moves the photo, not only the circle.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        super.hitTest(point, with: event) == nil ? nil : scrollView
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    // MARK: Placing

    /// Puts the circle at `circle`, keeping what's in it.
    func place(_ circle: CGRect) {
        guard circle.width > 0, circle != self.circle else { return }
        let crop = settledCrop ?? .fitting(photo.size)
        self.circle = circle
        scrollView.bounds.size = circle.size
        scrollView.center = CGPoint(x: circle.midX, y: circle.midY)
        let fill = circle.width / min(photo.size.width, photo.size.height)
        scrollView.minimumZoomScale = fill
        scrollView.maximumZoomScale = fill * AvatarCrop.maximumZoom
        show(crop)
    }

    /// Where the photo is, or where its animation ends.
    var settledCrop: AvatarCrop? {
        guard circle.width > 0 else { return nil }
        let zoom = scrollView.zoomScale
        return AvatarCrop(
            center: CGPoint(
                x: (scrollView.contentOffset.x + circle.width / 2) / zoom,
                y: (scrollView.contentOffset.y + circle.height / 2) / zoom
            ),
            diameter: circle.width / zoom,
            angle: angle
        )
        .clamped(to: photo.size)
    }

    func settle() -> AvatarCrop? {
        stopGliding()
        return settledCrop
    }

    func fit() {
        animate { self.show(.fitting(self.photo.size)) }
    }

    private func stopGliding() {
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
    }

    private func show(_ crop: AvatarCrop) {
        let zoom = circle.width / crop.diameter
        scrollView.zoomScale = zoom
        scrollView.contentOffset = CGPoint(
            x: crop.center.x * zoom - circle.width / 2,
            y: crop.center.y * zoom - circle.height / 2
        )
    }

    private func animate(_ changes: @escaping () -> Void) {
        // A glide still running would carry on over the new place.
        stopGliding()
        guard !UIAccessibility.isReduceMotionEnabled else { return changes() }
        UIView.animate(springDuration: 0.42, bounce: 0.08, options: .allowUserInteraction, animations: changes)
    }

    // MARK: Zooming by tap and by VoiceOver

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        guard let crop = settledCrop else { return }
        live.doubleTaps += 1
        if isMoved(crop) {
            fit()
        } else {
            let closer = crop.zoomed(by: 2.5, at: tap.location(in: photoView), in: photo.size)
            animate { self.show(closer) }
        }
    }

    override var accessibilityValue: String? {
        get { settledCrop.map { "Zoom \(Int((min(photo.size.width, photo.size.height) / $0.diameter * 100).rounded())) percent" } }
        set {}
    }

    override func accessibilityIncrement() { zoomInPlace(by: 1.25) }
    override func accessibilityDecrement() { zoomInPlace(by: 0.8) }

    private func zoomInPlace(by factor: CGFloat) {
        guard let crop = settledCrop else { return }
        let next = crop.zoomed(by: factor, at: crop.center, in: photo.size)
        animate { self.show(next) }
    }

    // MARK: What's on screen

    private func isMoved(_ crop: AvatarCrop) -> Bool {
        !crop.isClose(to: .fitting(photo.size, angle: crop.angle))
    }

    /// Each frame, the crop as drawn: the layers in flight, so the preview follows springs as it follows a finger.
    @objc private func frame(_ link: CADisplayLink) {
        // The canvas of a photo you've replaced says nothing more as it fades out.
        guard live.view === self,
              circle.width > 0,
              let turned = scrollView.layer.presentation(),
              let drawn = photoView.layer.presentation() else { return }
        let turn = turned.affineTransform()
        let zoom = drawn.affineTransform().a
        guard zoom > 0 else { return }
        let crop = AvatarCrop(
            center: CGPoint(
                x: (turned.bounds.midX - drawn.frame.minX) / zoom,
                y: (turned.bounds.midY - drawn.frame.minY) / zoom
            ),
            diameter: circle.width / zoom,
            angle: .radians(atan2(turn.b, turn.a))
        )
        if crop != live.crop { live.crop = crop }
        let isMoving = scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating || scrollView.isZooming
        if isMoving != live.isMoving { live.isMoving = isMoving }
        if let settled = settledCrop {
            let isMoved = isMoved(settled)
            if isMoved != live.isMoved { live.isMoved = isMoved }
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { photoView }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let room = CGSize(
            width: scrollView.contentSize.width - scrollView.bounds.width,
            height: scrollView.contentSize.height - scrollView.bounds.height
        )
        let offset = scrollView.contentOffset
        // Only along a side with room to move: the other one is always at its edge.
        let isAtEdge = (room.width > 1 && (offset.x <= 0.5 || offset.x >= room.width - 0.5))
            || (room.height > 1 && (offset.y <= 0.5 || offset.y >= room.height - 0.5))
        if isAtEdge, !self.isAtEdge, scrollView.isDragging, !scrollView.isZooming { live.stops += 1 }
        self.isAtEdge = isAtEdge
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let isAtLimit = scrollView.zoomScale <= scrollView.minimumZoomScale * 1.001
            || scrollView.zoomScale >= scrollView.maximumZoomScale * 0.999
        if isAtLimit, !isAtZoomLimit, scrollView.isZooming { live.stops += 1 }
        isAtZoomLimit = isAtLimit
    }
}
