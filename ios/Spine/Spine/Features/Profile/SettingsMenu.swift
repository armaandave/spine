import SwiftUI

/// A Settings row: its name on the left, today's value on the right, then a chevron. Rows sit in the profile menu's
/// glass groups (`SettingsMenuGroup`).
struct SettingsMenuRow: View {
    let title: String
    var value: String = ""
    var showsDivider = true

    var body: some View {
        HStack(spacing: 0) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 12)
            if !value.isEmpty {
                Text(value)
                    .font(.system(size: 16, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white.opacity(0.3))
                .padding(.leading, 10)
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle()
                    .fill(.white.opacity(0.12))
                    .frame(height: 0.5)
                    .padding(.leading, 16)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The profile menu's glass group, holding Settings rows.
struct SettingsMenuGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ProfileMenuRow.groupCornerRadius, style: .continuous)
        VStack(spacing: 0) {
            content
        }
        .clipShape(shape)
        .modifier(ProfileMenuGroupSurface(shape: shape))
    }
}

/// A group's heading ("Imports").
struct SettingsMenuHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white.opacity(0.58))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The top of Settings: the link card people see when you share your profile, held on the page. Nothing on it edits;
/// the rows under it do.
struct SettingsShareCard: View {
    @State private var art = ProfileShareArt()

    let profile: UserProfile

    var body: some View {
        let content = ProfileShareContent(profile: profile, ratings: nil)
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let size = ProfileShareLinkCard.size

        Color.clear
            .aspectRatio(size.width / size.height, contentMode: .fit)
            .overlay(alignment: .topLeading) {
                GeometryReader { proxy in
                    ProfileShareLinkCard(content: content, art: art)
                        .scaleEffect(proxy.size.width / size.width, anchor: .topLeading)
                }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.2), lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.6), radius: 26, y: 20)
            .background {
                // The card's own picture, glowing softly under it.
                if let backdrop = art.backdrop {
                    Image(uiImage: backdrop)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 34)
                        .saturation(1.9)
                        .brightness(0.2)
                        .opacity(0.9)
                        .scaleEffect(1.06)
                        .offset(y: 10)
                }
            }
            .task(id: artKey(content)) {
                art = await ProfileShareArt.load(for: content)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(content.name), @\(content.username), your profile card")
    }

    private func artKey(_ content: ProfileShareContent) -> String {
        ([content.avatarURL?.absoluteString, content.backdropURL?.absoluteString] + content.picks.map { $0.posterURL?.absoluteString })
            .map { $0 ?? "" }
            .joined(separator: "|")
    }
}

/// The card's picture, washed calmly over the top of the sheet.
struct SettingsBackdropWash: View {
    let url: URL?

    var body: some View {
        // The picture fills an overlay, so its width never becomes the page's: the sheet stays the screen's width.
        Color.clear
            .frame(height: 420)
            .overlay {
                SpineAsyncImage(url: url, thumbnailSize: CGSize(width: 400, height: 280)) { phase in
                    if case let .success(image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        Color.clear
                    }
                }
            }
            .blur(radius: 64)
            .saturation(1.5)
            .brightness(0.15)
            .opacity(0.46)
            .frame(maxWidth: .infinity)
            .frame(height: 620, alignment: .top)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black.opacity(0.55), location: 0.5),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
