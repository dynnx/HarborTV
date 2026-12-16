import SwiftUI
import UIKit

enum LiveRemoteMove { case up, down, left, right }

/// A transparent focusable surface that turns the Siri Remote into cursor moves for a custom grid (the TV guide).
///
/// SwiftUI's focus engine cannot drive a virtualised two-dimensional timeline: it would need every programme
/// block to exist as a focusable view. Instead this one view holds focus while the guide moves its own cursor.
/// A move the grid cannot make (up from the first row, left at the start of the guide) is handed back to the
/// focus engine, so focus leaves to the chips above or the sidebar exactly as it would from a real control.
struct LiveRemotePad: UIViewRepresentable {
    var canMove: (LiveRemoteMove) -> Bool
    var move: (LiveRemoteMove) -> Void
    var onSelect: () -> Void
    /// Select held for a moment.
    var onHoldSelect: () -> Void
    var onPlayPause: () -> Void
    var onFocusChange: (Bool) -> Void

    func makeUIView(context: Context) -> LiveRemotePadView { LiveRemotePadView() }

    func updateUIView(_ view: LiveRemotePadView, context: Context) {
        view.canMove = canMove
        view.move = move
        view.onSelect = onSelect
        view.onHoldSelect = onHoldSelect
        view.onPlayPause = onPlayPause
        view.onFocusChange = onFocusChange
    }

    static func dismantleUIView(_ view: LiveRemotePadView, coordinator: ()) {
        view.stopRepeating()
        view.canMove = { _ in false }
        view.move = { _ in }
        view.onSelect = {}
        view.onHoldSelect = {}
        view.onPlayPause = {}
        view.onFocusChange = { _ in }
    }
}

final class LiveRemotePadView: UIView {
    var canMove: (LiveRemoteMove) -> Bool = { _ in false }
    var move: (LiveRemoteMove) -> Void = { _ in }
    var onSelect: () -> Void = {}
    var onHoldSelect: () -> Void = {}
    var onPlayPause: () -> Void = {}
    var onFocusChange: (Bool) -> Void = { _ in }

    private var handled: Set<UIPress.PressType> = []
    private var repeatTimer: Timer?
    private var selectTimer: Timer?
    private var selectHeld = false
    private var claimedInitialFocus = false
    private var panOrigin = CGPoint.zero

    /// Travel on the touch surface that counts as one step.
    private static let horizontalStep: CGFloat = 240
    private static let verticalStep: CGFloat = 190

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        pan.cancelsTouchesInView = false
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var canBecomeFocused: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !claimedInitialFocus else {
            if window == nil { stopRepeating() }
            return
        }
        claimedInitialFocus = true
        // A pushed screen gives focus to its first SwiftUI control; the guide wants it on the grid.
        for delay in [0.05, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.window != nil, !self.isFocused, let system = UIFocusSystem.focusSystem(for: self) else { return }
                system.requestFocusUpdate(to: self)
                system.updateFocusIfNeeded()
            }
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedItem === self
        if !focused { stopRepeating() }
        onFocusChange(focused)
    }

    /// Swipes on the touch surface reach the focus engine directly. Keep focus here while the grid can still
    /// move that way; the pan recogniser below turns the same swipe into cursor steps.
    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        guard context.previouslyFocusedItem === self, let direction = Self.direction(of: context.focusHeading) else { return true }
        return !canMove(direction)
    }

    private static func direction(of heading: UIFocusHeading) -> LiveRemoteMove? {
        if heading.contains(.up) { return .up }
        if heading.contains(.down) { return .down }
        if heading.contains(.left) { return .left }
        if heading.contains(.right) { return .right }
        return nil
    }

    private static func direction(of press: UIPress.PressType) -> LiveRemoteMove? {
        switch press {
        case .upArrow: return .up
        case .downArrow: return .down
        case .leftArrow: return .left
        case .rightArrow: return .right
        default: return nil
        }
    }

    // MARK: Presses

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            if let direction = Self.direction(of: press.type) {
                guard canMove(direction) else {
                    unhandled.insert(press)
                    continue
                }
                handled.insert(press.type)
                move(direction)
                startRepeating(direction)
            } else if press.type == .select || press.type == .playPause {
                handled.insert(press.type)
                if press.type == .select { beginSelectHold() }
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            guard handled.remove(press.type) != nil else {
                unhandled.insert(press)
                continue
            }
            switch press.type {
            case .select: endSelectHold(clicked: true)
            case .playPause: onPlayPause()
            default: stopRepeating()
            }
        }
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            if press.type == .select { endSelectHold(clicked: false) }
            if handled.remove(press.type) == nil { unhandled.insert(press) } else if Self.direction(of: press.type) != nil { stopRepeating() }
        }
        if !unhandled.isEmpty { super.pressesCancelled(unhandled, with: event) }
    }

    /// Select acts when it is let go, unless it was held long enough for the details.
    private func beginSelectHold() {
        selectTimer?.invalidate()
        selectHeld = false
        selectTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            self?.selectHeld = true
            self?.onHoldSelect()
        }
    }

    private func endSelectHold(clicked: Bool) {
        selectTimer?.invalidate()
        selectTimer = nil
        if clicked, !selectHeld { onSelect() }
        selectHeld = false
    }

    /// Holding a direction keeps stepping, a little faster than the focus engine's own repeat.
    private func startRepeating(_ direction: LiveRemoteMove) {
        stopRepeating()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
            self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.11, repeats: true) { [weak self] _ in
                guard let self else { return }
                if self.canMove(direction) { self.move(direction) } else { self.stopRepeating() }
            }
        }
    }

    func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    // MARK: Touch surface

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
        guard isFocused else { return }
        let point = recognizer.translation(in: self)
        switch recognizer.state {
        case .began:
            panOrigin = point
        case .changed:
            let dx = point.x - panOrigin.x, dy = point.y - panOrigin.y
            if abs(dx) >= Self.horizontalStep, abs(dx) > abs(dy) {
                step(dx > 0 ? .right : .left)
                panOrigin = point
            } else if abs(dy) >= Self.verticalStep, abs(dy) >= abs(dx) {
                step(dy > 0 ? .down : .up)
                panOrigin = point
            }
        default:
            break
        }
    }

    private func step(_ direction: LiveRemoteMove) {
        if canMove(direction) { move(direction) }
    }
}
