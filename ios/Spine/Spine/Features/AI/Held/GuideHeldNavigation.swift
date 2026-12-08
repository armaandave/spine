import SwiftUI

/// Where a tap on something he holds leads.
enum GuideDestination: Identifiable {
    /// A log's or a day's progress page, or a list's: what the app's own pushes open.
    case route(PushRoute)
    /// A title's page.
    case title(MediaRef)
    /// The full page behind a grid's "+N".
    case titles(GuideTitlesRoute)

    var id: String {
        switch self {
        case let .route(route): "route:\(route)"
        case let .title(ref): "title:\(ref.id)"
        case let .titles(route): "titles:\(route.turnID)"
        }
    }
}

/// What the page behind a grid's "+N" needs: whose titles, how many, and how to ask the server for a page of them.
struct GuideTitlesRoute {
    let turnID: Int
    let heading: String?
    let total: Int
    /// One page of everything behind the grid, counting from 1.
    let loadPage: (Int) async throws -> GuideTitlesPage

    /// What VoiceOver says for the grid or the wall: the page's name, then how many.
    var spoken: String {
        [heading, "\(total.formatted()) \(total == 1 ? "title" : "titles")"].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Whether a finger has just been dragging the stage, so that what it was over is not tapped: a drag moves between exchanges and
/// never opens anything. It is set by the stage's drag and read by everything he holds that a tap opens.
@MainActor
final class GuideTouchGate {
    private var isDragging = false
    private var endedAt = Date.distantPast

    /// A tap that comes at the end of a drag, or just after one, is not a tap.
    var blocks: Bool {
        isDragging || Date().timeIntervalSince(endedAt) < 0.3
    }

    func begin() {
        isDragging = true
    }

    func end() {
        guard isDragging else { return }
        isDragging = false
        endedAt = Date()
    }
}

extension EnvironmentValues {
    @Entry var guideGate = GuideTouchGate()
    /// Opens the page a tap on something he holds leads to.
    @Entry var guideOpen: (GuideDestination) -> Void = { _ in }
    /// The namespace what he holds opens its pages out of: the app's native zoom, from the poster or card that was tapped.
    @Entry var guideZoom: Namespace.ID?
}

extension View {
    /// Marks this as what a page opens out of, so it opens with the app's zoom and closes back into this.
    func guideZoomSource(_ destination: GuideDestination?) -> some View {
        modifier(GuideZoomSource(destination: destination))
    }
}

private struct GuideZoomSource: ViewModifier {
    let destination: GuideDestination?

    @Environment(\.guideZoom) private var zoom

    func body(content: Content) -> some View {
        if let destination, let zoom {
            content.matchedTransitionSource(id: destination.id, in: zoom)
        } else {
            content
        }
    }
}

/// Opens the pages what he holds leads to, through the page's own navigation, so they come up as the same pages Home's
/// and Stats' taps do.
private struct GuideOpensPages: ViewModifier {
    let onOpen: () -> Void

    @Environment(\.pushRouteBuilder) private var routes
    @Environment(\.titlePageBuilder) private var titlePages
    @Environment(\.guideZoom) private var zoom
    @Environment(\.guideGate) private var gate
    @State private var opened: GuideDestination?

    func body(content: Content) -> some View {
        content
            .environment(\.guideOpen, {
                guard !gate.blocks else { return }
                onOpen()
                opened = $0
            })
            .pushDestination(item: $opened) { destination in
                Group {
                    switch destination {
                    case let .route(route):
                        if let routes { routes.build(route) }
                    case let .title(ref):
                        if let titlePages { titlePages.build(ref, nil) }
                    case let .titles(route):
                        GuideTitlesScreen(route: route)
                    }
                }
                .zoomOut(of: destination, in: zoom)
            }
    }
}

extension View {
    /// Lets what he holds open pages, saying so first. Apply it once, above everything he holds, inside the page the stage
    /// draws.
    func guideOpensPages(onOpen: @escaping () -> Void) -> some View {
        modifier(GuideOpensPages(onOpen: onOpen))
    }
}

private extension View {
    /// The page opens out of what was tapped, when that is on the stage.
    @ViewBuilder
    func zoomOut(of destination: GuideDestination, in zoom: Namespace.ID?) -> some View {
        if let zoom {
            navigationTransition(.zoom(sourceID: destination.id, in: zoom))
        } else {
            self
        }
    }
}
