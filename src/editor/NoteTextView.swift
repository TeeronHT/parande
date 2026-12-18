import AppKit

@MainActor
final class NoteTextView: NSTextView {
    // The native text system must keep its undo targets with their original view.
    private let documentUndo = UndoManager()
    override var undoManager: UndoManager? { documentUndo }

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    /// Attribute-only undo operation. With AppKit's default event grouping,
    /// separate user events form separate undo groups; never close a group
    /// owned by the run loop.
    /// Never replace characters to apply a style, including during undo/redo.
    func applyNoteFormatting(
        range: NSRange, replacement: NSAttributedString,
        selection: NSRange, typing: [NSAttributedString.Key: Any], action: String
    ) {
        guard isEditable, isRichText, let storage = textStorage,
            range.location >= 0, range.location <= storage.length,
            range.length >= 0, range.length <= storage.length - range.location,
            range.length == replacement.length
        else { return }
        let previous = storage.attributedSubstring(from: range)
        guard previous.string.utf8.elementsEqual(replacement.string.utf8) else { return }
        let oldTyping = typingAttributes
        let oldSelection = selectedRange()
        guard !previous.isEqual(to: replacement) || !(oldTyping as NSDictionary).isEqual(typing as NSDictionary) else {
            return
        }
        guard let manager = undoManager else { return }
        let replay = manager.isUndoing || manager.isRedoing
        if !replay { breakUndoCoalescing() }
        // Only balance a group we explicitly own. AppKit normally groups by event.
        let ownsGroup = !replay && !manager.groupsByEvent
        if ownsGroup { manager.beginUndoGrouping() }
        defer {
            if ownsGroup { manager.endUndoGrouping() }
            if !replay { breakUndoCoalescing() }
        }
        manager.registerUndo(withTarget: self) { target in
            target.applyNoteFormatting(
                range: range, replacement: previous,
                selection: oldSelection, typing: oldTyping, action: action)
        }
        manager.setActionName(action)
        storage.beginEditing()
        replacement.enumerateAttributes(in: NSRange(location: 0, length: replacement.length)) { attrs, part, _ in
            storage.setAttributes(attrs, range: NSRange(location: range.location + part.location, length: part.length))
        }
        storage.endEditing()
        if selection.location <= storage.length, selection.length <= storage.length - selection.location {
            setSelectedRange(selection)
        }
        typingAttributes = typing
        // Notify the notebook autosave delegate even though only attributes changed.
        didChangeText()
    }
}
