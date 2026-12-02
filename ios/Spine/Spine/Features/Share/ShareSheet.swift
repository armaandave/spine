import LinkPresentation
import SwiftUI
import UIKit

/// The sheet a share button opens (a log's, a profile's), over its page's own blurred picture: ✕, Link or Image,
/// and Share in the bar, and between them the picture that goes. Link sends the link alone ("the link is the text");
/// Messages shows the link card the app hands it, and every other app reads the same card from the link's page,
/// which the sheet sends as it opens. Image hands the Story picture to the iOS share sheet (Instagram Stories, Save
/// Image).
struct ShareSheet: View {
    enum Mode: Hashable {
        case link
        case image
    }

    /// What's shared, for VoiceOver: "armaan's log of Dune: Part Two".
    let subject: String
    /// The iOS share sheet's header over the image: "Dune: Part Two · armaan's log".
    let imageTitle: String
    /// The page's art and tint, so the sheet sits on the same blurred picture.
    let backdropURL: URL?
    let accentHex: String?
    /// Draws the link card (1200 x 630) and the Story picture (1080 x 1920).
    let draw: () async -> (link: UIImage?, story: UIImage?)
    /// Gets the link, sending the link card (a JPEG) with it.
    let makeLinkRequest: (Data?) async throws -> ShareLinkResponse

    @Environment(\.dismiss) private var dismiss
    @State private var mode = Mode.link
    @State private var linkCard: UIImage?
    @State private var story: UIImage?
    @State private var link: ShareLinkResponse?
    @State private var isDrawing = true
    @State private var isMakingLink = false
    @State private var linkFailed = false

    var body: some View {
        NavigationStack {
            ZStack {
                PostPageBackground(url: backdropURL, accentHex: accentHex)
                if mode == .link {
                    // The short link card sits in the middle of the whole sheet, not of the space under its bar.
                    preview
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea()
                } else {
                    preview
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .principal) {
                    Picker("Share as", selection: $mode) {
                        Text("Link").tag(Mode.link)
                        Text("Image").tag(Mode.image)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: share) {
                        if mode == .link, isMakingLink {
                            ProgressView()
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .disabled(!canShare)
                    .accessibilityLabel(mode == .link ? "Send Link" : "Share Image")
                }
            }
        }
        .preferredColorScheme(.dark)
        .sensoryFeedback(.selection, trigger: mode)
        .alert("Couldn't make the link", isPresented: $linkFailed) {
            Button("Try Again") { Task { await makeLink() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Check your connection and try again.")
        }
        .task {
            (linkCard, story) = await draw()
            isDrawing = false
            // The link and its card go up as the sheet opens, so Send Link opens the share sheet at once.
            await makeLink(alertOnFailure: false)
        }
    }

    @ViewBuilder
    private var preview: some View {
        let picture = mode == .link ? linkCard : story
        if let picture {
            Image(uiImage: picture)
                .resizable()
                .scaledToFit()
                .clipShape(.rect(cornerRadius: mode == .link ? 16 : 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: mode == .link ? 16 : 20, style: .continuous)
                        .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
                .padding(.horizontal, mode == .link ? 20 : 32)
                .padding(.top, mode == .link ? 0 : 8)
                .padding(.bottom, mode == .link ? 0 : 24)
                .id(mode)
                .transition(.opacity)
                .animation(.easeOut(duration: 0.2), value: mode)
                .accessibilityLabel("The \(mode == .link ? "link" : "picture") for \(subject)")
        } else if isDrawing {
            ProgressView()
                .tint(.white)
        } else {
            ContentUnavailableView("Couldn't make the picture", systemImage: "photo")
                .foregroundStyle(.white)
        }
    }

    private var canShare: Bool {
        switch mode {
        case .link: linkCard != nil && !isMakingLink
        case .image: story != nil
        }
    }

    private func share() {
        switch mode {
        case .link:
            if let link, let url = URL(string: link.url) {
                LogSharePicture.present([LogShareLinkItem(url: url, title: link.title, card: linkCard)])
            } else {
                Task { await makeLink(thenShare: true) }
            }
        case .image:
            guard let story else { return }
            LogSharePicture.present([LogShareImageItem(image: story, title: imageTitle)])
        }
    }

    /// Gets the link, sending the link card with it.
    private func makeLink(alertOnFailure: Bool = true, thenShare: Bool = false) async {
        guard !isMakingLink else { return }
        isMakingLink = true
        defer { isMakingLink = false }
        do {
            link = try await makeLinkRequest(linkCard.flatMap(LogSharePicture.jpeg))
            if thenShare { share() }
        } catch {
            if alertOnFailure { linkFailed = true }
        }
    }
}

/// The link for the iOS share sheet, alone: Messages draws its bubble from this card and title instead of looking the
/// link up.
final class LogShareLinkItem: NSObject, UIActivityItemSource {
    private let url: URL
    private let title: String
    private let card: UIImage?

    init(url: URL, title: String, card: UIImage?) {
        self.url = url
        self.title = title
        self.card = card
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        url
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? {
        url
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.originalURL = url
        metadata.url = url
        metadata.title = title
        if let card {
            metadata.imageProvider = NSItemProvider(object: card)
        }
        return metadata
    }
}

/// The picture for the iOS share sheet, with a title for the sheet's header in place of "PNG Image".
final class LogShareImageItem: NSObject, UIActivityItemSource {
    private let image: UIImage
    private let title: String

    init(image: UIImage, title: String) {
        self.image = image
        self.title = title
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        image
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? {
        image
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = title
        metadata.imageProvider = NSItemProvider(object: image)
        return metadata
    }
}
