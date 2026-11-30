import SwiftUI
import UIKit

/// The picture a log's link shows in Messages, WhatsApp and the rest, 1200 x 630 once drawn: the art on the left,
/// then who logged it and when, the title, who made it and the year, the marks, two lines of the review (or "Contains
/// spoilers"), and the Spine mark in the corner. The share canvas's "Log cards" page, link format.
struct LogShareLinkCard: View {
    static let size = CGSize(width: 600, height: 315)

    let content: LogShareContent
    let art: LogShareArt

    private static let wordsFont = UIFont.systemFont(ofSize: 18.5)
    private static let wordsSpacing: CGFloat = 3

    var body: some View {
        let artHeight: CGFloat = content.shape == .square ? 214 : 226
        let ratio = LogShareArtView.aspectRatio(of: art.poster, shape: content.shape)
        let artWidth = artHeight * ratio
        let columnWidth = Self.size.width - 52 - artWidth - 34 - 46

        ZStack(alignment: .topTrailing) {
            LogShareBackdrop(image: art.poster, dim: art.dim, blur: 36, size: Self.size)
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.06), location: 0),
                    .init(color: .black.opacity(0.3), location: 0.4),
                    .init(color: .black.opacity(0.55), location: 1),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

            HStack(spacing: 34) {
                LogShareArtView(image: art.poster, shape: content.shape, aspectRatio: ratio)
                    .frame(width: artWidth, height: artHeight)
                column(width: columnWidth)
                    .frame(width: columnWidth, alignment: .leading)
            }
            .padding(.leading, 52)
            .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)

            LogShareSpineMark(iconSize: 20, fontSize: 14)
                .padding(.top, 18)
                .padding(.trailing, 22)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private func column(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                LogShareAvatar(image: art.avatar, size: 30)
                Text(content.username)
                    .font(.system(size: 19, weight: .semibold))
                if let date = content.date {
                    Text(date)
                        .font(.system(size: 19))
                        .foregroundStyle(.white.opacity(0.62))
                }
            }
            .lineLimit(1)

            Text(content.title)
                .font(.system(size: content.titleSize(short: 34, medium: 29, long: 25), weight: .bold))
                .tracking(-0.45)
                .lineSpacing(-3)
                .lineLimit(2)
                .padding(.top, 14)

            if let subtitle = content.subtitle {
                Text(subtitle)
                    .font(.system(size: 17))
                    .foregroundStyle(.white.opacity(0.66))
                    .lineLimit(1)
                    .padding(.top, 6)
            }

            if content.hasMarks {
                LogShareMarks(content: content, starSize: 24, iconSize: 22)
                    .padding(.top, 16)
            }

            if let words = content.words {
                Text(ShareTextFit.fit(words, font: Self.wordsFont, lineSpacing: Self.wordsSpacing, width: width, lines: 2).text)
                    .font(.system(size: 18.5))
                    .lineSpacing(Self.wordsSpacing)
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(2)
                    .padding(.top, 16)
            } else if content.hidesSpoilers {
                LogShareSpoilerLine(fontSize: 18.5)
                    .padding(.top, 16)
            }
        }
    }
}
