import SwiftUI

/// A share link the app was opened with (`/@armaan`, `/@armaan/film/dune-part-two`, `/film/dune-part-two`), kept until someone is signed in to open it,
/// the way a tapped push waits in `PushNotifications.pendingRoute`.
@MainActor
@Observable
final class ShareLinkInbox {
    var pendingURL: URL?

    func receive(_ url: URL?) {
        guard let url, Self.isShareLink(url) else { return }
        pendingURL = url
    }

    /// The first part of a title's link: /film/dune-part-two.
    nonisolated static let titleKinds: Set<String> = [
        "film", "show", "album", "anime", "manga", "book", "comic", "game", "boardgame",
    ]

    /// A share link's path is /@user (a profile), /@user/kind/slug (a log or a list) or /kind/slug (a title).
    nonisolated static func isShareLink(_ url: URL) -> Bool {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let first = parts.first else { return false }
        if parts.count == 2 {
            return titleKinds.contains(first) && !parts[1].isEmpty
        }
        return (parts.count == 1 || parts.count == 3) && first.hasPrefix("@") && first.count > 1
    }

    #if DEBUG
    /// A Debug build launched with `--open-link <url>` opens it as if tapped, so a simulator can test links: Spine
    /// Dev's test backend sits on a port, which iOS won't open in an app.
    func receiveLaunchArgument() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--open-link"), arguments.indices.contains(index + 1) else { return }
        receive(URL(string: arguments[index + 1]))
    }
    #endif
}

/// What a share link opens when you can't see the log in the app (someone's private log, sent to you): the card it
/// was sent with, who shared it, and their profile.
struct SharedLogPictureView: View {
    @Environment(\.dismiss) private var dismiss

    let resolution: ShareLinkResolution

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 22) {
                SpineAsyncImage(url: URL(string: resolution.pictureUrl ?? ""), thumbnailSize: nil) { phase in
                    if case let .success(image) = phase {
                        image
                            .resizable()
                            .scaledToFit()
                            .clipShape(.rect(cornerRadius: 16, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                            }
                            .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
                    } else {
                        ProgressView()
                            .tint(.white)
                            .frame(maxWidth: .infinity, minHeight: 200)
                    }
                }
                .accessibilityLabel(resolution.title ?? "Shared log")

                if let user = resolution.user {
                    NavigationLink {
                        UserProfileDestination(username: user.username)
                    } label: {
                        HStack(spacing: 8) {
                            UserAvatar(urlString: user.avatarUrl, size: 26)
                            Text("Shared by \(user.username)")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .padding(.leading, 6)
                        .padding(.trailing, 14)
                        .frame(height: 38)
                        .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .contentShape(.capsule)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }
            .padding(.horizontal, 20)
        }
        .foregroundStyle(.white)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(role: .close) {
                    dismiss()
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
