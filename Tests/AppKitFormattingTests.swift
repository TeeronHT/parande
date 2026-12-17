import AppKit

@main
@MainActor
struct AppKitFormattingTests {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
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
        precondition(typed == "First line\nSecond 😀 line")
        let undo = editor.undoManager!
        let selection = NSRange(location: 2, length: 0)
        editor.setSelectedRange(selection)
        let range = NoteFormattingRange.lines(in: typed, selection: selection)!
        func format(_ attrs: [NSAttributedString.Key: Any], _ action: String) {
            let replacement = NSAttributedString(string: (typed as NSString).substring(with: range), attributes: attrs)
            editor.applyNoteFormatting(range: range, replacement: replacement, selection: selection, typing: attrs, action: action)
        }
        func size(_ offset: Int) -> CGFloat {
            (editor.textStorage!.attribute(.font, at: offset, effectiveRange: nil) as! NSFont).pointSize
        }
        func isBold() -> Bool {
            let font = editor.textStorage!.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
            return NSFontManager.shared.traits(of: font).contains(.boldFontMask)
        }
        format(larger, "Text Size")
        precondition(size(0) == 20 && size(range.length) == 16)
        format(bold, "Bold")
        precondition(isBold() && editor.string == typed)
        undo.undo()
        precondition(!isBold() && size(0) == 20 && editor.string == typed)
        undo.undo()
        precondition(size(0) == 16 && size(range.length) == 16 && editor.string == typed)
        undo.redo()
        precondition(size(0) == 20 && editor.string == typed)
        undo.redo()
        precondition(isBold() && editor.string == typed)
        undo.undo(); undo.undo(); undo.undo()
        precondition(editor.string.isEmpty, "Typing should be undone only after formatting")
        window.orderOut(nil)
        print("Native AppKit formatting and undo/redo tests passed")
    }
}
