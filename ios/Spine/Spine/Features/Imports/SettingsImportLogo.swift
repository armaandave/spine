import SwiftUI

/// A source's logo, on the Imports rows and pages.
struct SettingsImportLogo: View {
    let source: String
    var size: CGFloat = 24

    var body: some View {
        Group {
            if source == "Letterboxd" {
                Image("RatingLetterboxd")
                    .resizable()
                    .scaledToFit()
            } else if source == "MyAnimeList" {
                Image("RatingMAL")
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            } else if source == "Margins" {
                Image("MarginsIcon")
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            } else if source == "Goodreads" {
                Image("RatingGoodreads")
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            } else if source == "StoryGraph" {
                // StoryGraph's own App Store icon.
                Image("StoryGraphIcon")
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            } else {
                Text(String(source.prefix(1)))
                    .font(.system(size: size * 0.65, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
