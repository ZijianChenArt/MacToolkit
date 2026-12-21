import AppKit

// No event tap, posting to the window server or access to the user's general pasteboard.
// The test drives tracking callbacks directly on the test application's views.
@MainActor
private enum ShelfTestInput {
    static var mouseLocation = NSPoint.zero
    nonisolated static let pressedMouseButtons = 0
    static func addGlobalMonitorForEvents(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? {
        NSObject()
    }
    static func addLocalMonitorForEvents(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any? {
        NSObject()
    }
    static func removeMonitor(_ token: Any) {}
}

@MainActor
private final class TestDrag: NSObject, @preconcurrency NSDraggingInfo {
    var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation = [.copy, .move, .generic]
    var draggingLocation = NSPoint.zero
    var draggedImageLocation = NSPoint.zero
    var draggedImage: NSImage? { nil }
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingSource: Any? { nil }
    var draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .stack
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight = .none
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
        classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}

    func position(at window: NSWindow, screenPoint point: NSPoint) {
        draggingDestinationWindow = window
        draggingLocation = window.convertPoint(fromScreen: point)
        draggedImageLocation = draggingLocation
    }

    func load(_ files: [URL]) -> Bool {
        draggingSequenceNumber += 1
        numberOfValidItemsForDrop = files.count
        draggingPasteboard.clearContents()
        return draggingPasteboard.writeObjects(files as [NSURL])
    }
}
