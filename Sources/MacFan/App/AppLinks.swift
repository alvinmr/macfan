import Foundation

/// MacFan's pages on GitHub. Opened in the browser; MacFan itself never goes online for them.
enum AppLinks {
    static let repository = URL(string: "https://github.com/alvinmr/macfan")!
    /// GitHub's template chooser: a bug report or a report of how MacFan runs on a Mac.
    static let newIssue = URL(string: "https://github.com/alvinmr/macfan/issues/new/choose")!
    static let compatibility = URL(string: "https://github.com/alvinmr/macfan/blob/main/docs/COMPATIBILITY.md")!
    static let releases = URL(string: "https://github.com/alvinmr/macfan/releases")!
}
