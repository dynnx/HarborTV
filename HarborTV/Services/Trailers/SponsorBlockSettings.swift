import Foundation

extension SettingKey where Value == Bool {
    static let playerSponsorBlock = SettingKey("player.sponsorBlock", default: true)
}

extension SponsorBlock {
    static var isOn: Bool { AppSettings.shared[.playerSponsorBlock] }
    static let settingDetail = "Jumps past sponsor spots, self-promotion and like-and-subscribe reminders in videos that play in Harbor. Off means nothing is looked up"
}
