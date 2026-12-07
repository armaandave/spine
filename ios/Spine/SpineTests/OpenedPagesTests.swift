import SwiftUI
import XCTest
@testable import Spine

/// Pages tapped pushes and share links open, over a log being written.
@MainActor
final class OpenedPagesTests: XCTestCase {
    private var app: UIWindow!
    private let editor = UIViewController()
    private let review = UITextField()
    private let pages = OpenedPages()

    override func setUp() async throws {
        app = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.windowScene))
        app.rootViewController = UIViewController()
        app.makeKeyAndVisible()
        editor.view.addSubview(review)
        editor.modalPresentationStyle = .fullScreen
        app.rootViewController?.present(editor, animated: false)
        try await wait("typing starts in the editor") { self.review.becomeFirstResponder() }
    }

    override func tearDown() async throws {
        pages.closeAll()
        app.isHidden = true
    }

    func testAPageOpensOnTopAndGoesBackToTheEditor() async throws {
        let page = try await openPage()
        XCTAssertIdentical(editorOnScreen, editor)
        XCTAssertFalse(app.isKeyWindow)

        page.pressBack = true
        try await wait("the page closes") { !page.isOpen }
        XCTAssertIdentical(editorOnScreen, editor)
        try await wait("typing goes to the editor again") { self.app.isKeyWindow }
    }

    func testPagesCloseOneAtATime() async throws {
        let first = try await openPage()
        let second = try await openPage()
        XCTAssertTrue(first.isOpen)

        second.pressBack = true
        try await wait("the second page closes") { !second.isOpen }
        XCTAssertTrue(first.isOpen)

        first.pressBack = true
        try await wait("the first page closes") { !first.isOpen }
        XCTAssertIdentical(editorOnScreen, editor)
    }

    /// Song previews stop when the app leaves the screen.
    func testAPageKnowsWhenTheAppIsInTheBackground() async throws {
        let page = try await openPage()
        XCTAssertEqual(page.scenePhase, .active)

        pages.scenePhase = .background
        try await wait("the page hears it") { page.scenePhase == .background }
    }

    func testSigningOutTakesEveryPageAwayEvenOneStillOpening() async throws {
        let page = try await openPage()
        pages.open { Color.black }
        pages.closeAll()

        XCTAssertTrue(app.isKeyWindow)
        let center = CGPoint(x: app.bounds.midX, y: app.bounds.midY)
        let touched = app.windowScene?.windows.last { !$0.isHidden && $0.hitTest(center, with: nil) != nil }
        XCTAssertIdentical(touched, app)
        try await wait("the page is gone") { !page.isOpen }
    }

    /// The keyboard has been up and the page has a bar at the bottom, as a log's page has: iOS keeps the window of such a
    /// page after it closes.
    func testAClosedPageIsLetGo() async throws {
        weak var page: Page?
        page = try await openPage()
        page?.pressBack = true
        try await wait("the page is let go") { page == nil }
    }

    /// Its stop button is out of reach under the page.
    func testASongUnderAPageStops() {
        let song = URL(fileURLWithPath: "/song.m4a")
        SongPreviewPlayer.shared.toggle(song)
        XCTAssertEqual(SongPreviewPlayer.shared.currentURL, song)

        pages.open { Color.black }
        XCTAssertNil(SongPreviewPlayer.shared.currentURL)
    }

    /// A message shown on the editor would go away with it.
    func testAMessageStaysWhenWhatsUnderItCloses() async throws {
        editor.dismiss(animated: true)
        pages.say("This log was deleted.")

        try await wait("the editor closes") { self.editorOnScreen == nil }
        let front = app.windowScene?.keyWindow?.rootViewController?.presentedViewController
        XCTAssertEqual((front as? UIAlertController)?.title, "This log was deleted.")
    }

    // MARK: The pieces

    private var editorOnScreen: UIViewController? { app.rootViewController?.presentedViewController }

    private func openPage() async throws -> Page {
        let page = Page()
        pages.open { PageView(page: page) }
        try await wait("a page opens") { page.isOpen }
        // Back does nothing while the page is still sliding in.
        try await Task.sleep(for: .seconds(1))
        return page
    }

    private func wait(_ what: String, until isSo: () -> Bool) async throws {
        for _ in 0..<100 where !isSo() {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(isSo(), what)
    }

    @Observable
    fileprivate final class Page {
        var isOpen = false
        var scenePhase: ScenePhase?
        var pressBack = false
    }

    private struct PageView: View {
        @Environment(\.dismiss) private var dismiss
        @Environment(\.scenePhase) private var scenePhase

        let page: Page

        var body: some View {
            ScrollView { Text("Log") }
                .safeAreaBar(edge: .bottom) { Text("Add a comment") }
                .onAppear { page.isOpen = true }
                .onDisappear { page.isOpen = false }
                .onChange(of: page.pressBack) { dismiss() }
                .onChange(of: scenePhase, initial: true) { page.scenePhase = scenePhase }
        }
    }
}
