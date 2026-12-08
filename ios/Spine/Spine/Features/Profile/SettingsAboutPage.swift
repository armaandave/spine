import SwiftUI

struct SettingsAboutPage: View {
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
    }

    var body: some View {
        ZStack {
            SpinePageBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(spacing: 10) {
                        SpineWordmark()
                            .frame(maxWidth: .infinity)

                        Text("One home for everything you watch, read, play, and hear.")
                            .font(.title3.bold())
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.vertical, 12)

                    SettingsGroup(title: "App") {
                        SettingsCard {
                            VStack(spacing: 0) {
                                SettingsValueRow(title: "Version", value: "\(version) (\(build))")
                                SettingsDivider()
                                SettingsValueRow(title: "API Service", value: AppConfig.apiBaseURL.host() ?? AppConfig.apiBaseURL.absoluteString)
                                SettingsDivider()
                                SettingsValueRow(title: "API Path", value: AppConfig.apiPrefix)
                            }
                        }
                    }

                    SettingsGroup(title: "Data sources") {
                        SettingsCard {
                            VStack(spacing: 0) {
                                SettingsCreditLink(
                                    title: "Apple Music",
                                    detail: "Music metadata and album artwork",
                                    url: URL(string: "https://music.apple.com/")!
                                )
                                SettingsDivider()
                                SettingsCreditLink(
                                    title: "MusicBrainz",
                                    detail: "Music metadata",
                                    url: URL(string: "https://musicbrainz.org/")!
                                )
                                SettingsDivider()
                                SettingsCreditLink(
                                    title: "Cover Art Archive",
                                    detail: "Album artwork",
                                    url: URL(string: "https://coverartarchive.org/")!
                                )
                                SettingsDivider()
                                SettingsCreditLink(
                                    title: "Steam",
                                    detail: "Game review data",
                                    url: URL(string: "https://store.steampowered.com/")!
                                )
                                SettingsDivider()
                                SettingsCreditLink(
                                    title: "TMDB",
                                    detail: "This product uses the TMDB API but is not endorsed or certified by TMDB.",
                                    url: URL(string: "https://www.themoviedb.org/")!
                                )
                                SettingsDivider()
                                SettingsCreditLink(
                                    title: "JustWatch",
                                    detail: "Where to watch data",
                                    url: URL(string: "https://www.justwatch.com")!
                                )
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Apple and Apple Music are trademarks of Apple Inc., registered in the U.S. and other countries.")
                        Text("©2026 Valve Corporation. Steam and the Steam logo are trademarks or registered trademarks of Valve Corporation.")
                    }
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.38))
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 36)
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}
