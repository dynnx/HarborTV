import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// Picture in picture for Harbor's own player (ported from Harbor for iOS).
///
/// libmpv has no video output that draws into an `AVSampleBufferDisplayLayer`, and picture in picture
/// accepts nothing else. So while PiP is up the engine switches from its Metal output to mpv's software
/// renderer (`MPVEngine.setFrameOutput`) and the frames are enqueued on a sample-buffer layer. Leaving
/// PiP switches back. Sound, subtitles, tracks and the position are untouched by either switch.
///
/// On Apple TV the point of PiP is browsing the app while the video plays in a corner, so once the
/// window is up the full-screen player is dismissed and this object keeps the `PlayerSession` alive
/// ("detached"). Expanding the window presents the player again around the same session; closing the
/// window stops the session like leaving the player would.
@MainActor
final class PlayerPiP: NSObject {
    static let shared = PlayerPiP()
    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    static var verboseLogging = UserDefaults.standard.bool(forKey: "pipLog")

    private enum Phase { case idle, starting, active }

    private let displayLayer: AVSampleBufferDisplayLayer
    /// The layer's renderer. Frames are enqueued on it from the engine's render queue.
    nonisolated(unsafe) private let videoRenderer: AVSampleBufferVideoRenderer
    private let host = PlayerPiPLayerHostView()
    private var controller: AVPictureInPictureController?
    private var timebase: CMTimebase?

    /// The session whose picture is (about to be) in the PiP window, or that is waiting to be taken back.
    private var session: PlayerSession?
    private var phase = Phase.idle
    /// The full-screen player is gone and this object alone keeps `session` alive.
    private var detached = false
    /// The viewer asked for the full player (as opposed to closing the PiP window).
    private var restoring = false
    /// The session that was allowed to keep playing when the app went to the background.
    private var backgroundPass: ObjectIdentifier?
    private var syncTask: Task<Void, Never>?
    private var orphanTask: Task<Void, Never>?
    private var lastPaused: Bool?

    /// Runs once, on the main thread, when the next frame has been enqueued.
    private var onNextFrame: (() -> Void)?
    private let frameLock = NSLock()
    nonisolated(unsafe) private var wantsFrameCallback = false
    /// What the PiP window asks about, readable from whatever thread AVKit calls on (under `frameLock`).
    nonisolated(unsafe) private var snapshot = (duration: 0.0, paused: true)

    private override init() {
        let layer = AVSampleBufferDisplayLayer()
        displayLayer = layer
        videoRenderer = layer.sampleBufferRenderer
        super.init()
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
        var created: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(),
                                        timebaseOut: &created)
        timebase = created
        displayLayer.controlTimebase = created
        host.attach(displayLayer)
    }

    private func log(_ text: @autoclosure () -> String) {
        if Self.verboseLogging { NSLog("[pip] %@", text()) }
    }

    // MARK: What the player asks

    /// True while PiP owns `session`: the player view going away must not stop it.
    func isHolding(_ session: PlayerSession) -> Bool {
        detached && self.session === session
    }

    /// The player is about to appear for `request`. Returns the session PiP kept alive for it, if any;
    /// anything else PiP was playing stops, because a second video is about to start.
    func takeSession(for request: PlaybackRequest) -> PlayerSession? {
        guard let held = session, detached else { return nil }
        guard held.request.id == request.id, !held.stopped else {
            log("another request is starting; closing")
            held.stop(.closing)
            return nil
        }
        log("player took the session back")
        detached = false
        orphanTask?.cancel()
        switch phase {
        case .idle: session = nil
        case .active:
            // Presented by something other than the PiP window's own button: bring the picture back.
            if !restoring {
                restoring = true
                controller?.stopPictureInPicture()
            }
        case .starting: break
        }
        return held
    }

    /// `session` stopped (player closed, the stream ended, another one replaces it).
    func sessionStopped(_ stopped: PlayerSession) {
        guard session === stopped else { return }
        log("session stopped")
        reset()
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        videoRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    /// True while the PiP window carries `session`'s picture: going to the Home Screen must not pause it.
    func carriesInBackground(_ session: PlayerSession) -> Bool {
        guard phase == .active, self.session === session else { return false }
        backgroundPass = ObjectIdentifier(session)
        return true
    }

    /// True (once) when `session` kept playing through the last trip to the background.
    func consumeBackgroundPass(_ session: PlayerSession) -> Bool {
        guard backgroundPass == ObjectIdentifier(session) else { return false }
        backgroundPass = nil
        return true
    }

    // MARK: Start

    /// The Picture in Picture button. Frames are switched to the software renderer first, so the window
    /// opens on a moving picture instead of a black one.
    func start(from session: PlayerSession) {
        guard Self.isSupported, phase == .idle, self.session == nil, session.phase == .playing, !session.stopped,
              let video = session.state.video, video.width > 1, video.height > 1,
              let engine = session.engine as? MPVEngine else {
            session.show(notice: "Picture in picture isn't available right now")
            return
        }
        log("start requested")
        self.session = session
        phase = .starting
        detached = false
        restoring = false
        lastPaused = nil
        attachHost()
        makeControllerIfNeeded()
        sync()
        startSyncLoop()
        session.show(notice: "Starting picture in picture…")
        engine.setFrameOutput(true, fallbackSize: CGSize(width: video.width, height: video.height),
                              handler: Self.frameHandler(for: self),
                              onFailure: { [weak self] in MainActor.assumeIsolated { self?.failedToStart() } })
        whenNextFrame(timeout: 2.5) { [weak self] in
            guard let self, self.phase == .starting else { return }
            self.startController(attempt: 0)
        }
    }

    /// Built outside the main actor: the engine calls it on its render queue.
    nonisolated private static func frameHandler(for pip: PlayerPiP) -> (CVPixelBuffer) -> Void {
        { [weak pip] buffer in pip?.enqueue(buffer) }
    }

    private func makeControllerIfNeeded() {
        guard controller == nil else { return }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        self.controller = controller
    }

    /// The layer has to sit in a window for PiP to start and to animate back. It goes behind everything
    /// else in the app's window, so it outlives the full-screen player.
    private func attachHost() {
        guard let window = PlayerWindow.main else { return }
        guard host.superview !== window else { return }
        host.removeFromSuperview()
        host.frame = window.bounds
        host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.insertSubview(host, at: 0)
    }

    /// Opens the window. A freshly fed layer needs a moment before PiP is possible, so this retries for
    /// up to 2 s before giving up.
    private func startController(attempt: Int) {
        guard phase == .starting, let controller else { return }
        // "Active" here can only be the previous session's window still closing.
        guard controller.isPictureInPicturePossible, !controller.isPictureInPictureActive else {
            guard attempt < 20 else {
                log("start refused: not possible")
                failedToStart()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                MainActor.assumeIsolated { self?.startController(attempt: attempt + 1) }
            }
            return
        }
        controller.startPictureInPicture()
    }

    private func failedToStart() {
        guard phase != .idle || session != nil else { return }
        let failed = session
        let wasDetached = detached
        reset()
        guard let failed, !failed.stopped else { return }
        endFrameOutput(failed)
        if wasDetached {
            // Cannot happen in practice (the player only leaves once the window is up), but never leave a
            // session playing with nothing on screen.
            failed.stop(.closing)
        } else {
            failed.show(notice: "Picture in picture couldn't start")
        }
    }

    // MARK: State

    private func reset() {
        session = nil
        phase = .idle
        detached = false
        restoring = false
        onNextFrame = nil
        syncTask?.cancel()
        syncTask = nil
        orphanTask?.cancel()
        orphanTask = nil
        frameLock.lock()
        wantsFrameCallback = false
        frameLock.unlock()
    }

    private func startSyncLoop() {
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, self.session != nil else { return }
                self.sync()
            }
        }
    }

    /// Mirrors position, rate and pause state for the PiP window.
    private func sync() {
        guard let session else { return }
        let state = session.state
        let paused = state.paused || state.eofReached
        frameLock.lock()
        snapshot = (session.isLive ? 0 : state.duration, paused)
        frameLock.unlock()
        if let timebase {
            CMTimebaseSetTime(timebase, time: CMTime(seconds: max(state.position, 0), preferredTimescale: 600))
            CMTimebaseSetRate(timebase, rate: paused ? 0 : state.speed)
        }
        if lastPaused != paused {
            lastPaused = paused
            controller?.invalidatePlaybackState()
        }
    }

    private func endFrameOutput(_ session: PlayerSession) {
        guard let engine = session.engine as? MPVEngine, engine.isFrameOutput else { return }
        engine.setFrameOutput(false)
        // The Metal layer still holds the frame from before PiP; keep it dark until mpv's Metal output draws again.
        let layer = engine.videoLayer
        layer.opacity = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { layer.opacity = 1 }
    }

    // MARK: Frames

    /// Called by the engine on its render queue for every frame while PiP is up.
    nonisolated private func enqueue(_ buffer: CVPixelBuffer) {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                     formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                 formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        // mpv already did the timing: show each frame the moment it arrives.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        let renderer = videoRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)

        frameLock.lock()
        let notify = wantsFrameCallback
        wantsFrameCallback = false
        frameLock.unlock()
        if notify {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let callback = self.onNextFrame
                    self.onNextFrame = nil
                    callback?()
                }
            }
        }
    }

    /// Calls back once the next real frame is on the layer, or after `timeout` at the latest.
    private func whenNextFrame(timeout: Double, _ action: @escaping () -> Void) {
        onNextFrame = action
        frameLock.lock()
        wantsFrameCallback = true
        frameLock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let callback = self.onNextFrame else { return }
                self.onNextFrame = nil
                callback()
            }
        }
    }

    // MARK: Window events

    fileprivate func windowWillStart() {
        guard session != nil, phase == .starting else {
            // The session went away while the window was opening.
            controller?.stopPictureInPicture()
            return
        }
        log("will start")
        phase = .active
        restoring = false
        controller?.invalidatePlaybackState()
    }

    fileprivate func windowDidStart() {
        guard let session, phase == .active else { return }
        log("did start; leaving the player")
        // The picture is in the corner now: step out of the full-screen player and keep the session here.
        detached = true
        (session.engine as? MPVEngine)?.videoLayer.opacity = 0
        session.onClose()
    }

    /// The viewer chose full screen in the PiP window.
    fileprivate func windowWantsRestore(_ completion: @escaping (Bool) -> Void) {
        guard let session, phase == .active, !session.stopped else {
            completion(true)
            return
        }
        log("restore")
        restoring = true
        if detached { PlayerPresenter.shared.play(session.request) }
        // Give the player a moment to come up, so the window animates back onto it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { completion(true) }
    }

    fileprivate func windowDidStop() {
        // Anything else is the tail of a window whose session already went away.
        guard let session, phase == .active else { return }
        log("did stop (restoring=\(restoring), detached=\(detached))")
        phase = .idle
        syncTask?.cancel()
        syncTask = nil
        if restoring || !detached {
            restoring = false
            endFrameOutput(session)
            if detached {
                // The player has been asked to come back; if it never does, do not play on unseen.
                orphanTask?.cancel()
                orphanTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(6))
                    guard !Task.isCancelled, let self, self.detached, self.phase == .idle, let orphan = self.session else { return }
                    self.log("player never came back; stopping")
                    orphan.stop(.closing)
                }
            } else {
                self.session = nil
            }
        } else {
            // The little window was closed: that means "stop watching".
            session.stop(.closing)
        }
    }

    fileprivate func setPlaying(_ playing: Bool) {
        session?.setPaused(!playing)
    }

    fileprivate func skip(by seconds: Double) {
        session?.seek(by: seconds)
    }
}

extension PlayerPiP: AVPictureInPictureControllerDelegate {
    /// AVKit calls its delegates on the main thread in practice, but does not promise to.
    nonisolated private func onMain(_ work: @escaping @MainActor (PlayerPiP) -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work(self) }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { work(self) } }
        }
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        onMain { $0.windowWillStart() }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        onMain { $0.windowDidStart() }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        let reason = error.localizedDescription
        onMain {
            $0.log("failed to start: \(reason)")
            $0.failedToStart()
        }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler
                                                completionHandler: @escaping (Bool) -> Void) {
        onMain { $0.windowWantsRestore(completionHandler) }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        onMain { $0.windowDidStop() }
    }
}

extension PlayerPiP: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        onMain { $0.setPlaying(playing) }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        frameLock.lock()
        let duration = snapshot.duration
        frameLock.unlock()
        guard duration > 0 else {
            // An unbounded range makes the window show its live layout (no skip buttons, no bar).
            return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
        }
        return CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        frameLock.lock()
        defer { frameLock.unlock() }
        return snapshot.paused
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) {
        let seconds = skipInterval.seconds
        onMain {
            $0.skip(by: seconds)
            completionHandler()
        }
    }

    nonisolated func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ controller: AVPictureInPictureController) -> Bool {
        false
    }
}

/// Hosts the sample-buffer layer PiP is attached to. It sits at the very back of the app's window.
final class PlayerPiPLayerHostView: UIView {
    private weak var hosted: CALayer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var canBecomeFocused: Bool { false }

    func attach(_ layer: CALayer) {
        guard hosted !== layer else { return }
        hosted?.removeFromSuperlayer()
        hosted = layer
        self.layer.addSublayer(layer)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hosted?.frame = bounds
        CATransaction.commit()
    }
}

/// The Video panel's picture-in-picture rows. Hidden where the system has no PiP.
struct PlayerPiPRows: View {
    let session: PlayerSession
    let scope: Namespace.ID

    var body: some View {
        if PlayerPiP.isSupported {
            PlayerPanelHeader(title: "Picture in picture")
            PlayerPanelRow(symbol: "pip.enter", title: "Picture in Picture",
                           detail: "Keep watching in a corner while you browse Harbor", scope: scope) {
                PlayerPiP.shared.start(from: session)
            }
        }
    }
}
