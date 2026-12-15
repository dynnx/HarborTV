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

    /// libmpv's audio output turns on mixing with other apps once it starts, and a real Apple TV never lets a
    /// mixable app be the Now Playing app, so the video would never reach a nearby iPhone's Lock Screen or Control
    /// Center. Called while video plays; puts the session back to plain movie playback when that happened.
    static func reclaimIfMixing() {
        let session = AVAudioSession.sharedInstance()
        guard session.categoryOptions.contains(.mixWithOthers) || session.category != .playback else { return }
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        #if DEBUG
        print("[NowPlaying] audio session was mixable; reclaimed (options now \(session.categoryOptions.rawValue))")
        #endif
    }

    /// "5.1" style description of what the current route can take.
    static var outputDescription: String {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute.outputs.first?.portName ?? "Unknown output"
        return "\(route) · \(session.maximumOutputNumberOfChannels) ch"
    }
}
