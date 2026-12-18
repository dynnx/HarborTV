import Foundation

/// Kick channels reach the Apple TV the same way YouTube and Twitch do: Harbor hands off. There is no Kick app
/// for tvOS, so the hand-off shows a code to scan and the stream opens in Kick's own page on the phone.
/// Kick's data API needs a registered app, so Harbor can only open channels a source names, not list who is live.
enum SportsKick {
    static func isChannel(_ s: String) -> Bool {
        (1...25).contains(s.count) && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }
    static func url(_ channel: String) -> String { "https://kick.com/\(channel)" }
}
