import AppKit

#if !PARANDE_XCTEST
    @main
#endif
@MainActor
struct AppKitFormattingTests {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.close()
        }
        let editor = NoteTextView(frame: window.contentView!.bounds)
        editor.isRichText = true
        editor.allowsUndo = true
        editor.isEditable = true
        window.contentView = editor
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(editor)
        let normal: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 16)]
        let larger: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20)]
        let bold: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 20)]
        editor.typingAttributes = normal
        editor.insertText("First line\nSecond 😀 line", replacementRange: NSRange(location: 0, length: 0))
        let typed = editor.string
        try expect(typed == "First line\nSecond 😀 line")
        let undo = editor.undoManager!
        try expect(undo.groupsByEvent, "Expected AppKit event-based grouping")
        // Each simulated user action must finish its run-loop turn. Do not
        // close automatic undo groups manually, including in the test.
        func finishEvent() throws {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            try expect(undo.groupingLevel == 0, "Undo group did not close at the event boundary")
        }
        try finishEvent()
        let selection = NSRange(location: 2, length: 0)
        editor.setSelectedRange(selection)
        let range = NoteFormattingRange.lines(in: typed, selection: selection)!
        func format(_ attrs: [NSAttributedString.Key: Any], _ action: String) {
            let replacement = NSAttributedString(string: (typed as NSString).substring(with: range), attributes: attrs)
            editor.applyNoteFormatting(
                range: range, replacement: replacement, selection: selection, typing: attrs, action: action)
        }
        func size(_ offset: Int) -> CGFloat {
            (editor.textStorage!.attribute(.font, at: offset, effectiveRange: nil) as! NSFont).pointSize
        }
        func isBold() -> Bool {
            let font = editor.textStorage!.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
            return NSFontManager.shared.traits(of: font).contains(.boldFontMask)
        }
        format(larger, "Text Size")
        try finishEvent()
        try expect(size(0) == 20 && size(range.length) == 16)
        format(bold, "Bold")
        try finishEvent()
        try expect(isBold() && editor.string == typed)
        undo.undo()
        try finishEvent()
        try expect(!isBold() && size(0) == 20 && editor.string == typed)
        undo.undo()
        try finishEvent()
        try expect(size(0) == 16 && size(range.length) == 16 && editor.string == typed)
        undo.redo()
        try finishEvent()
        try expect(size(0) == 20 && editor.string == typed)
        undo.redo()
        try finishEvent()
        try expect(isBold() && editor.string == typed)
        undo.undo()
        try finishEvent()
        undo.undo()
        try finishEvent()
        undo.undo()
        try finishEvent()
        try expect(editor.string.isEmpty, "Typing should be undone only after formatting")
        // Drain deferred callbacks while the editor and undo manager are alive.
        try finishEvent()
        print("Native AppKit formatting and undo/redo tests passed")
    }

    static func testDocumentSessions() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 220),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.close()
        }
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        scroll.hasVerticalScroller = true
        window.contentView = scroll
        let a = DocumentSession(kind: .note)
        let b = DocumentSession(kind: .plainText)
        func attach(_ session: DocumentSession) {
            scroll.documentView = session.view
            session.view.frame = NSRect(x: 0, y: 0, width: 380, height: 1800)
            session.view.minSize = NSSize(width: 380, height: 1800)
            session.view.allowsUndo = true
            session.view.isEditable = true
            window.makeFirstResponder(session.view)
        }
        func finish(_ view: NoteTextView) throws {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            try expect(view.undoManager?.groupingLevel == 0)
        }
        attach(a)
        window.makeKeyAndOrderFront(nil)
        a.view.insertText("alpha", replacementRange: NSRange(location: 0, length: 0))
        try finish(a.view)
        a.view.setSelectedRange(NSRange(location: 1, length: 2))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        a.capture(in: scroll)
        try expect(a.scrollOrigin.y > 0, "Expected a nonzero viewport")
        attach(b)
        b.view.insertText("beta", replacementRange: NSRange(location: 0, length: 0))
        try finish(b.view)
        try expect(a.view.undoManager !== b.view.undoManager)
        b.capture(in: scroll)
        attach(a)
        a.restoreSelection()
        a.restoreScroll(in: scroll)
        try expect(a.view.selectedRange() == NSRange(location: 1, length: 2))
        try expect(abs(scroll.contentView.bounds.origin.y - a.scrollOrigin.y) < 1)
        a.view.undoManager?.undo()
        try finish(a.view)
        try expect(a.view.string.isEmpty && b.view.string == "beta")
        a.view.undoManager?.redo()
        try finish(a.view)
        try expect(a.view.string == "alpha")
        attach(b)
        b.restoreSelection()
        b.view.undoManager?.undo()
        try finish(b.view)
        try expect(b.view.string.isEmpty && a.view.string == "alpha")
        print("Native document session and independent undo tests passed")
    }

}
