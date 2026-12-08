import ActivityKit
import Foundation

/// A running import on the Lock Screen and in the Dynamic Island. This one file is built into both the app, which
/// starts it, and the SpineWidgets extension, which draws it. The server moves it along with pushes while the app is
/// closed, sending `ContentState`'s keys exactly as they're spelled here.
nonisolated struct ImportActivityAttributes: ActivityAttributes {
    nonisolated struct ContentState: Codable, Hashable {
        var matched: Int
        var total: Int
        var minutesLeft: Int?
        /// "running", "done" or "failed".
        var phase: String
    }

    /// The server's key for the source ("letterboxd").
    var source: String
    var sourceName: String
    /// What one title is called ("film"), and more than one ("films").
    var singularNoun: String
    var pluralNoun: String
    var taskId: String

    func noun(for count: Int) -> String { count == 1 ? singularNoun : pluralNoun }
}
