import SwiftUI
import UIKit

/// The pages tapped pushes and share links open. Each has a window of its own over the app, because a cover or an alert
/// on the app's root makes iOS close whatever is open first, and a half-written log goes with it. Nothing under a page
/// changes, so closing it goes back to what was there, another such page included.
@MainActor
@Observable
final class OpenedPages {
    /// The app's own scene phase, for the pages: iOS tells a window made by hand that it's always in the background.
    var scenePhase = ScenePhase.active
    @ObservationIgnored private var windows: [UIWindow] = []
    @ObservationIgnored private weak var appWindow: UIWindow?

    /// Opens a page over everything that's open. Its own `dismiss()` closes it.
    func open<Content: View>(@ViewBuilder _ content: @escaping () -> Content) {
        guard let window = addWindow() else { return }
        // A song preview's stop button is under the page now.
        SongPreviewPlayer.shared.stop()

        let root = PageWindowRoot(pages: self, content: content) { [weak self, weak window] in
            guard let window else { return }
            self?.close(window)
        }
        let controller = UIHostingController(rootView: root)
        controller.view.backgroundColor = .clear
        window.rootViewController = controller
        window.makeKeyAndVisible()
    }

    /// Says something over everything that's open.
    func say(_ message: String) {
        let alert = UIAlertController(title: message, message: nil, preferredStyle: .alert)
        // Dark over a dark page, as if the page showed it.
        if let under = UIApplication.shared.topViewController {
            alert.overrideUserInterfaceStyle = under.traitCollection.userInterfaceStyle
        }

        guard let window = addWindow() else { return }
        alert.addAction(UIAlertAction(title: "OK", style: .cancel) { [weak self] _ in self?.close(window) })
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.present(alert, animated: true)
    }

    /// Takes every page away at once.
    func closeAll() {
        windows.reversed().forEach(close)
    }

    private func addWindow() -> UIWindow? {
        guard let scene = UIApplication.shared.windowScene else { return nil }
        if windows.isEmpty {
            appWindow = scene.keyWindow
        }
        // The keyboard belongs to what's under the window.
        scene.keyWindow?.endEditing(true)

        let window = PageWindow(windowScene: scene)
        window.accessibilityViewIsModal = true
        windows.append(window)
        return window
    }

    private func close(_ window: UIWindow) {
        windows.removeAll { $0 === window }
        window.isHidden = true
        // iOS can keep a closed window for good (one whose page had a bar at the bottom, once the keyboard has been up).
        window.rootViewController = nil
        // Typing goes to what's on top now.
        (windows.last ?? appWindow)?.makeKey()
    }
}

/// Clear but for its page or message, and lets touches through to the app until that is up.
private final class PageWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        rootViewController?.presentedViewController == nil ? nil : super.hitTest(point, with: event)
    }
}

private struct PageWindowRoot<Content: View>: View {
    @State private var isShown = true

    let pages: OpenedPages
    let content: () -> Content
    let onClose: () -> Void

    var body: some View {
        // Made here, not in the cover, so the page follows changes to what it's made from.
        let page = content()
        Color.clear
            .fullScreenCover(isPresented: $isShown, onDismiss: onClose) { page }
            .environment(\.scenePhase, pages.scenePhase)
    }
}

extension UIApplication {
    /// The app's window scene: an iPhone app has one.
    var windowScene: UIWindowScene? {
        connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    /// Whatever is on top of the screen: a sheet or a cover, or the app itself.
    var topViewController: UIViewController? {
        var top = windowScene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
