import Cocoa

/// Transparent view laid over the status item button so folders can be dropped
/// on the menu bar icon. Clicks are forwarded to the button underneath.
final class StatusItemDropView: NSView {

    var onDrop: (([URL]) -> Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .URL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    // Drag destinations are found via hit-testing, so stay hit-testable and
    // hand clicks to the button instead (it opens the menu).
    override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedURLs(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDrop?(droppedURLs(sender)) ?? false
    }

    private func droppedURLs(_ info: NSDraggingInfo) -> [URL] {
        let objs = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil)
        return (objs as? [URL]) ?? []
    }
}
