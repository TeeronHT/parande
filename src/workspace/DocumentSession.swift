import AppKit

// A live document owns its TextKit view, undo history and viewport until its tab closes.
@MainActor
final class DocumentSession {
    let view = NoteTextView()
    let kind: DocumentKind
    private(set) var scrollOrigin = NSPoint.zero
    private var selection = NSRange(location: 0, length: 0)
    private var typing: [NSAttributedString.Key: Any]?
    var monospaced = false
    var noteDirty = false

    init(kind: DocumentKind) {
        self.kind = kind
        if kind == .plainText {
            // Select TextKit 1 before the first drawing pass or storage snapshot.
            _ = view.layoutManager
            view.isRichText = false
        }
    }

    func capture(in scroll: NSScrollView) {
        scrollOrigin = scroll.contentView.bounds.origin
        selection = view.selectedRange()
        typing = view.typingAttributes
        view.breakUndoCoalescing()
    }

    func restoreSelection() {
        let length = (view.string as NSString).length
        let location = min(selection.location, length)
        view.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
        if let typing = typing { view.typingAttributes = typing }
    }

    func restoreScroll(in scroll: NSScrollView) {
        if let container = view.textContainer { view.layoutManager?.ensureLayout(for: container) }
        let clip = scroll.contentView
        let desired = NSRect(origin: scrollOrigin, size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(desired).origin)
        scroll.reflectScrolledClipView(clip)
    }
}
