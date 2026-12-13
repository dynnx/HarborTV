import AVFoundation

/// The shared audio session, set up for long-form video with multichannel output.
enum PlayerAudioSession {
    /// Called off the main thread before libmpv opens its audio output, so the output sees the real channel count.
    static func activate() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setSupportsMultichannelContent(true)
        try? session.setActive(true)
        let channels = min(8, session.maximumOutputNumberOfChannels)
        if channels > 2 { try? session.setPreferredOutputNumberOfChannels(channels) }
    }

    /// "5.1" style description of what the current route can take.
    static var outputDescription: String {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute.outputs.first?.portName ?? "Unknown output"
        return "\(route) · \(session.maximumOutputNumberOfChannels) ch"
    }
}
