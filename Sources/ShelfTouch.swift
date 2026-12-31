import AppKit

// Keep trackpad and pointer input on the existing mouse path. A tap on a
// child control must never also paste its row or open the containing group.
@MainActor
final class ShelfTouch: NSObject, NSGestureRecognizerDelegate {
    static let shared = ShelfTouch()

    static func install(_ gesture: NSGestureRecognizer, on view: NSView) {
        guard #available(macOS 27, *) else { return }
        gesture.allowedTouchTypes = .direct
        gesture.delegate = shared
        gesture.isCancellableByScrollGesture = true
        view.addGestureRecognizer(gesture)
    }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        event.type == .directTouch
    }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldReceive touch: NSTouch) -> Bool {
        guard touch.type == .direct, let view = gestureRecognizer.view else { return false }
        let point = touch.location(in: view)
        guard view.hitTest(view.convert(point, to: view.superview)) === view else { return false }
        (gestureRecognizer as? ShelfTap)?.onContact?()
        return true
    }
}

@MainActor
final class ShelfTap: NSClickGestureRecognizer {
    var onContact: (() -> Void)?
}
