import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// What the Siri Remote did while the transport (not a panel) has focus.
enum PlayerRemoteCommand: Equatable {
    case select
    case playPause
    case menu
    case up
    case down
    /// A short left (-1) or right (+1) click.
    case step(Int)
    /// Left or right is being held; `tick` counts repeats from zero.
    case hold(direction: Int, tick: Int)
    case holdEnded
    /// Play/Pause has been held past a click. Whoever handles this decides whether it speeds playback up.
    case speedHoldBegan
    /// Play/Pause was let go after `speedHoldBegan`. `cancelled` when the press was taken away instead of released.
    case speedHoldEnded(cancelled: Bool)
    case panBegan
    /// Horizontal travel on the touch surface as a fraction of its width.
    case panChanged(CGFloat)
    case panEnded
    case swipeUp
    case swipeDown
}

/// The focusable UIKit view under the player chrome. It hosts the Metal layer and turns presses and
/// touch-surface gestures into `PlayerRemoteCommand`s. UIKit is used here because SwiftUI's move commands
/// cannot tell a click from a hold and never see the touch surface.
final class PlayerRemoteInputView: UIView {
    var onCommand: ((PlayerRemoteCommand) -> Void)?
    /// Back was pressed while a SwiftUI panel has focus.
    var onBack: (() -> Void)?
    /// Play/Pause was pressed while a SwiftUI panel has focus.
    var onPlayPause: (() -> Void)?
    /// Any press, touch or move of focus, whoever has the remote.
    var onActivity: (() -> Void)?

    var acceptsInput = true {
        didSet {
            guard acceptsInput != oldValue else { return }
            if !acceptsInput {
                endHold(notify: holdTicks >= 0)
                endSpeedHold(cancelled: true)
            }
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
            if acceptsInput {
                // The SwiftUI control that had focus may already be gone, leaving nothing focused and nobody
                // asking for an update; claim focus explicitly, now and once more after the transition settles.
                claimFocus(after: 0)
                claimFocus(after: 0.35)
            }
        }
    }

    private func claimFocus(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.acceptsInput, self.window != nil, !self.isFocused,
                  let system = UIFocusSystem.focusSystem(for: self) else { return }
            system.requestFocusUpdate(to: self)
            system.updateFocusIfNeeded()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, acceptsInput { claimFocus(after: 0.05) }
        for recognizer in [backRecognizer, playPauseRecognizer, activityRecognizer] {
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
        }
        NotificationCenter.default.removeObserver(self, name: UIFocusSystem.didUpdateNotification, object: nil)
        if window != nil {
            NotificationCenter.default.addObserver(self, selector: #selector(focusMoved), name: UIFocusSystem.didUpdateNotification, object: nil)
        }
    }

    @objc private func focusMoved() { onActivity?() }

    private lazy var activityRecognizer: UIGestureRecognizer = {
        let recognizer = PlayerActivityRecognizer(target: nil, action: nil)
        recognizer.onActivity = { [weak self] in self?.onActivity?() }
        return recognizer
    }()

    /// Play/Pause for the menu row and the panels, also taken on the window. SwiftUI's `onPlayPauseCommand` only tells
    /// when the button is let go; by then the system's own command for the same press could have paused already, and the
    /// second toggle started the film again. Knowing when the button goes down keeps the two apart.
    private lazy var playPauseRecognizer: UILongPressGestureRecognizer = {
        let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(playPausePressed(_:)))
        recognizer.minimumPressDuration = 0
        recognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = self
        return recognizer
    }()

    @objc private func playPausePressed(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            LocalPlayPause.pressBegan()
            if !LocalPlayPause.isRepeat { onPlayPause?() }
        case .ended, .cancelled, .failed: LocalPlayPause.pressEnded()
        default: break
        }
    }

    /// Back is taken on the window, before UIKit can answer it by closing the whole cover (`onExitCommand` in the
    /// panels came too late for that). The Siri Remote sends Menu; a keyboard, and the simulator, send Escape.
    private lazy var backRecognizer: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(backTapped))
        recognizer.allowedPressTypes = [UIPress.PressType.menu, PlayerRemoteInputView.escape].map { NSNumber(value: $0.rawValue) }
        return recognizer
    }()
    /// Keyboard keys arrive as press types numbered from 2000.
    private static let escape = UIPress.PressType(rawValue: 2000 + UIKeyboardHIDUsage.keyboardEscape.rawValue)!
    private var lastBack = 0.0

    @objc private func backTapped() {
        let now = CACurrentMediaTime()
        // One press can arrive both as Escape and as Menu.
        guard now - lastBack > 0.15 else { return }
        lastBack = now
        if acceptsInput { onCommand?(.menu) } else { onBack?() }
    }

    private var videoLayer: CALayer?
    private var holdDirection = 0
    private var holdTicks = -1
    private var holdTimer: Timer?
    private var speedHoldTimer: Timer?
    private var speedHolding = false
    private var handledPresses: Set<UIPress.PressType> = []
    private var panIsHorizontal: Bool?

    private static let handled: Set<UIPress.PressType> = [.select, .playPause, .menu, .upArrow, .downArrow, .leftArrow, .rightArrow]

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        pan.cancelsTouchesInView = false
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var canBecomeFocused: Bool { acceptsInput }

    func setVideoLayer(_ layer: CALayer?) {
        guard layer !== videoLayer else { return }
        videoLayer?.removeFromSuperlayer()
        videoLayer = layer
        if let layer {
            layer.frame = bounds
            self.layer.addSublayer(layer)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer?.frame = bounds
        CATransaction.commit()
    }

    // MARK: Presses

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses where press.type != PlayerRemoteInputView.escape {
            guard acceptsInput, PlayerRemoteInputView.handled.contains(press.type) else {
                unhandled.insert(press)
                continue
            }
            handledPresses.insert(press.type)
            if press.type == .leftArrow || press.type == .rightArrow {
                beginHold(direction: press.type == .leftArrow ? -1 : 1)
            } else if press.type == .playPause {
                LocalPlayPause.pressBegan()
                beginSpeedHold()
            }
        }
        // Menu is swallowed on purpose: passing it on would leave the player before it could save the position.
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses where press.type != PlayerRemoteInputView.escape {
            guard handledPresses.remove(press.type) != nil else {
                // A press that began on a SwiftUI control and ended here (focus moved mid-press) is dropped rather
                // than forwarded: a stray Menu release reaching the system would close the player.
                if !(acceptsInput && PlayerRemoteInputView.handled.contains(press.type)) { unhandled.insert(press) }
                continue
            }
            if press.type == .playPause { LocalPlayPause.pressEnded() }
            guard acceptsInput else { continue }
            switch press.type {
            case .select: onCommand?(.select)
            case .playPause:
                // A click toggles playback; a hold was a speed boost and only ends it.
                let wasHolding = speedHolding
                endSpeedHold(cancelled: false)
                if !wasHolding, !LocalPlayPause.isRepeat { onCommand?(.playPause) }
            case .menu: break // `backRecognizer` has it.
            case .upArrow: onCommand?(.up)
            case .downArrow: onCommand?(.down)
            case .leftArrow, .rightArrow:
                let direction = press.type == .leftArrow ? -1 : 1
                let wasHolding = holdTicks >= 0
                endHold(notify: wasHolding)
                if !wasHolding { onCommand?(.step(direction)) }
            default: break
            }
        }
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses where press.type != PlayerRemoteInputView.escape {
            if handledPresses.remove(press.type) == nil, !(acceptsInput && PlayerRemoteInputView.handled.contains(press.type)) {
                unhandled.insert(press)
            }
            if press.type == .leftArrow || press.type == .rightArrow { endHold(notify: holdTicks >= 0) }
            if press.type == .playPause {
                LocalPlayPause.pressEnded()
                endSpeedHold(cancelled: true)
            }
        }
        if !unhandled.isEmpty { super.pressesCancelled(unhandled, with: event) }
    }

    private func beginHold(direction: Int) {
        holdTimer?.invalidate()
        holdDirection = direction
        holdTicks = -1
        // A press shorter than this is a single step; longer starts an accelerating scrub.
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.holdTicks = 0
            self.onCommand?(.hold(direction: self.holdDirection, tick: 0))
            self.holdTimer = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.holdTicks += 1
                self.onCommand?(.hold(direction: self.holdDirection, tick: self.holdTicks))
            }
        }
    }

    private func endHold(notify: Bool) {
        holdTimer?.invalidate()
        holdTimer = nil
        holdTicks = -1
        holdDirection = 0
        if notify { onCommand?(.holdEnded) }
    }

    private func beginSpeedHold() {
        speedHoldTimer?.invalidate()
        speedHolding = false
        // Longer than the scrub hold: an unhurried press must still pause.
        speedHoldTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.speedHoldTimer = nil
            self.speedHolding = true
            self.onCommand?(.speedHoldBegan)
        }
    }

    private func endSpeedHold(cancelled: Bool) {
        speedHoldTimer?.invalidate()
        speedHoldTimer = nil
        guard speedHolding else { return }
        speedHolding = false
        onCommand?(.speedHoldEnded(cancelled: cancelled))
    }

    // MARK: Touch surface

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
        guard acceptsInput else { return }
        let translation = recognizer.translation(in: self)
        switch recognizer.state {
        case .began:
            panIsHorizontal = nil
        case .changed:
            if panIsHorizontal == nil, max(abs(translation.x), abs(translation.y)) > 40 {
                panIsHorizontal = abs(translation.x) > abs(translation.y)
                if panIsHorizontal == true { onCommand?(.panBegan) }
            }
            if panIsHorizontal == true {
                onCommand?(.panChanged(translation.x / max(1, bounds.width)))
            }
        case .ended:
            if panIsHorizontal == true {
                onCommand?(.panEnded)
            } else if panIsHorizontal == false, abs(translation.y) > 160 {
                onCommand?(translation.y > 0 ? .swipeDown : .swipeUp)
            }
            panIsHorizontal = nil
        case .cancelled, .failed:
            if panIsHorizontal == true { onCommand?(.panEnded) }
            panIsHorizontal = nil
        default:
            break
        }
    }
}

extension PlayerRemoteInputView: UIGestureRecognizerDelegate {
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        // With focus here, `pressesBegan` and `pressesEnded` have the button.
        recognizer === playPauseRecognizer ? !acceptsInput : super.gestureRecognizerShouldBegin(recognizer)
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        recognizer === playPauseRecognizer
    }
}

/// Reports every press and touch, and never recognizes anything, so it takes none of them from anyone.
private final class PlayerActivityRecognizer: UIGestureRecognizer {
    var onActivity: (() -> Void)?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) { note() }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { note() }

    private func note() {
        onActivity?()
        state = .failed
    }
}

final class PlayerSurfaceController: UIViewController {
    let surface = PlayerRemoteInputView()

    override func loadView() { view = surface }
    override var preferredFocusEnvironments: [UIFocusEnvironment] { [surface] }
}

/// The video picture plus remote input. Place it full-screen behind the chrome.
struct PlayerSurface: UIViewControllerRepresentable {
    var videoLayer: CALayer?
    /// False while a SwiftUI panel owns focus.
    var acceptsInput: Bool
    var onBack: () -> Void
    var onPlayPause: () -> Void
    var onActivity: () -> Void
    var onCommand: (PlayerRemoteCommand) -> Void

    func makeUIViewController(context: Context) -> PlayerSurfaceController {
        PlayerSurfaceController()
    }

    func updateUIViewController(_ controller: PlayerSurfaceController, context: Context) {
        controller.surface.onCommand = onCommand
        controller.surface.onBack = onBack
        controller.surface.onPlayPause = onPlayPause
        controller.surface.onActivity = onActivity
        controller.surface.setVideoLayer(videoLayer)
        controller.surface.acceptsInput = acceptsInput
    }

    static func dismantleUIViewController(_ controller: PlayerSurfaceController, coordinator: ()) {
        controller.surface.onCommand = nil
        controller.surface.onBack = nil
        controller.surface.onPlayPause = nil
        controller.surface.onActivity = nil
        controller.surface.setVideoLayer(nil)
    }
}
