import SwiftUI
import UIKit

/// Settings › About: the Spine logo with its glow and the app's version, then every service Spine's titles come from,
/// each opening its site. Debug builds also name the server they talk to.
struct SettingsAboutPage: View {
    @Environment(\.openURL) private var openURL
    /// Taps on a source, for the tick as its site opens.
    @State private var openings = 0

    var body: some View {
        SettingsPage(title: "About") {
            AboutHeader(version: Self.version)
                .padding(.top, 20)

            SettingsGroupGap()
            SettingsMenuHeading(title: "Data from")
            SettingsMenuGroup {
                ForEach(DataSource.all) { source in
                    Button {
                        openings += 1
                        openURL(source.url)
                    } label: {
                        DataSourceRow(source: source, showsDivider: source.id != DataSource.all.last?.id)
                    }
                    .accessibilityHint("Opens their website")
                }
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
            SettingsFootnote(text: "This product uses the TMDB API but is not endorsed or certified by TMDB.")

            #if DEBUG
            SettingsGroupGap()
            SettingsMenuGroup {
                SettingsInfoRow(title: "Server", value: Self.server, showsDivider: false)
            }
            #endif

            SettingsGroupGap()
            AboutLegalNote()
        }
        .sensoryFeedback(.selection, trigger: openings)
    }

    /// "Version 1.0 (199)": the version and the build.
    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? "Version \(short)" : "Version \(short) (\(build))"
    }

    #if DEBUG
    /// The server this build talks to, with its port: a branch's own backend differs from the always-on one only there.
    private static var server: String {
        let url = AppConfig.apiBaseURL
        guard let host = url.host() else { return url.absoluteString }
        return url.port.map { "\(host):\($0)" } ?? host
    }
    #endif
}

/// The top of the page: the logo with its soft glow, the name, the version, and what Spine is for. No card behind it.
private struct AboutHeader: View {
    let version: String

    var body: some View {
        VStack(spacing: 0) {
            AboutLogo()

            Text("Spine")
                .font(HomePlastinate.Display.font(size: 30))
                .tracking(-0.8)
                .foregroundStyle(LaunchLogo.milk.color)
                .padding(.top, 16)
                .accessibilityAddTraits(.isHeader)

            Text(version)
                .font(.system(size: 15, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.58))
                .padding(.top, 4)

            // One line on every phone: a narrow one sets it a little smaller.
            Text("One home for everything you watch, read, play and hear.")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.top, 12)
        }
        .frame(maxWidth: .infinity)
    }
}

/// The launch screen's logo at 88 points: milk, with its rim and its warm glow, drawn from the same images.
private struct AboutLogo: View {
    private static let markHeight: CGFloat = 88
    /// The glow image's size: it reaches well past the logo's.
    private static let glowSize = UIImage(named: "LaunchLogoGlow")?.size ?? CGSize(width: 330, height: 350)

    var body: some View {
        let scale = Self.markHeight / LaunchLogo.markHeight
        let logo = LaunchLogo.launchImageSize

        // The glow sits behind a frame the logo's size, so only the logo takes room on the page.
        Color.clear
            .frame(width: logo.width * scale, height: logo.height * scale)
            .background {
                Image("LaunchLogoGlow")
                    .renderingMode(.template)
                    .resizable()
                    .foregroundStyle(LaunchLogo.milkGlow.color)
                    .opacity(LaunchLogo.headerGlowOpacity(for: LaunchLogo.milkGlow))
                    .frame(width: Self.glowSize.width * scale, height: Self.glowSize.height * scale)
            }
            .overlay {
                Image("LaunchLogoShape")
                    .renderingMode(.template)
                    .resizable()
                    .foregroundStyle(LaunchLogo.milk.color)
                Image("LaunchLogoRim")
                    .resizable()
            }
            .accessibilityHidden(true)
    }
}

/// A service Spine reads titles from: its name, what it gives, its site, and its logo when the app has one.
private struct DataSource: Identifiable {
    enum Logo {
        /// A square logo that fills its tile.
        case tile(String)
        /// A logo on a clear background, on the neutral square.
        case onSquare(String)
        /// No logo in the app: the name's first letter on the neutral square.
        case letter
    }

    let name: String
    let detail: String
    let logo: Logo
    let url: URL

    var id: String { name }

    init(_ name: String, _ detail: String, _ logo: Logo, _ url: String) {
        self.name = name
        self.detail = detail
        self.logo = logo
        self.url = URL(string: url)!
    }

    /// Every service the server reads for titles, by media type: movies and TV, anime and manga, games, books, comics,
    /// music, then where to watch.
    static let all: [DataSource] = [
        DataSource("TMDB", "Films, shows, people and artwork", .onSquare("RatingTMDB"), "https://www.themoviedb.org/"),
        DataSource("MDBList", "IMDb, Letterboxd and Rotten Tomatoes ratings", .letter, "https://mdblist.com/"),
        DataSource("MyAnimeList", "Anime, manga and their scores", .tile("RatingMAL"), "https://myanimelist.net/"),
        DataSource("AniList", "Episode titles, scores and reviews", .onSquare("RatingAniList"), "https://anilist.co/"),
        DataSource("MangaUpdates", "Manga, manhwa and their scores", .letter, "https://www.mangaupdates.com/"),
        DataSource("IGDB", "Games, studios and platforms", .tile("RatingIGDB"), "https://www.igdb.com/"),
        DataSource("Steam", "Player reviews and Metacritic scores", .onSquare("RatingSteam"), "https://store.steampowered.com/"),
        DataSource("SteamGridDB", "Game artwork and logos", .letter, "https://www.steamgriddb.com/"),
        DataSource("Hardcover", "Books, authors and series", .onSquare("RatingHardcover"), "https://hardcover.app/"),
        DataSource("Open Library", "Books, covers and authors", .letter, "https://openlibrary.org/"),
        DataSource("Comic Vine", "Comics and their issues", .letter, "https://comicvine.gamespot.com/"),
        DataSource("Apple Music", "Albums, artists and artwork", .tile("AppleMusicIcon"), "https://music.apple.com/"),
        DataSource("MusicBrainz", "Genres, release dates and links", .letter, "https://musicbrainz.org/"),
        DataSource("Cover Art Archive", "Album covers", .letter, "https://coverartarchive.org/"),
        DataSource("JustWatch", "Where to stream, rent or buy", .letter, "https://www.justwatch.com/"),
    ]
}

/// A source's row: its logo, its name and what it gives, and the arrow out to its site.
private struct DataSourceRow: View {
    let source: DataSource
    let showsDivider: Bool

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 14) {
                DataSourceLogo(source: source)

                VStack(alignment: .leading, spacing: 3) {
                    Text(source.name)
                        .font(SettingsRowText.title)
                        .foregroundStyle(SettingsRowText.titleColor)
                        .lineLimit(1)
                    Text(source.detail)
                        .font(SettingsRowText.detail)
                        .foregroundStyle(SettingsRowText.detailColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.up.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white.opacity(0.3))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
        .settingsRowDivider(showsDivider)
        .accessibilityElement(children: .combine)
    }
}

/// A source's logo at 26 points with continuous corners, or its first letter on a neutral square when the app has no
/// logo for it.
private struct DataSourceLogo: View {
    let source: DataSource

    private static let size: CGFloat = 26
    private static let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

    var body: some View {
        // Each picture fills an overlay of a fixed square, so no logo sets the row's size.
        Color.clear
            .frame(width: Self.size, height: Self.size)
            .background {
                switch source.logo {
                case .tile:
                    EmptyView()
                case .onSquare, .letter:
                    Self.shape.fill(.white.opacity(0.1))
                }
            }
            .overlay {
                switch source.logo {
                case let .tile(asset):
                    Image(asset)
                        .resizable()
                        .scaledToFill()
                case let .onSquare(asset):
                    Image(asset)
                        .resizable()
                        .scaledToFit()
                        .padding(3)
                case .letter:
                    Text(String(source.name.prefix(1)))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .clipShape(Self.shape)
            .overlay {
                Self.shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}

/// The trademark lines at the foot of the page, quieter than a group's footnote.
private struct AboutLegalNote: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Apple and Apple Music are trademarks of Apple Inc., registered in the U.S. and other countries.")
            Text("©2026 Valve Corporation. Steam and the Steam logo are trademarks or registered trademarks of Valve Corporation.")
        }
        .font(.system(size: 12))
        .foregroundStyle(.white.opacity(0.38))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
