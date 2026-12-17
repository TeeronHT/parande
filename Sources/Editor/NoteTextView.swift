import AppKit

@MainActor
final class NoteTextView: NSTextView {
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    /// Explicit attribute-only undo transaction. Typing and formatting use the
    /// same undo manager, but must not be in the same top-level undo group.
    /// Never replace characters to apply a style, including during undo/redo.
    func applyNoteFormatting(range: NSRange, replacement: NSAttributedString,
                             selection: NSRange, typing: [NSAttributedString.Key: Any], action: String) {
        guard isEditable, isRichText, let storage = textStorage,
              range.location >= 0, range.location <= storage.length,
              range.length >= 0, range.length <= storage.length - range.location,
              range.length == replacement.length else { return }
        let previous = storage.attributedSubstring(from: range)
        guard previous.string.utf8.elementsEqual(replacement.string.utf8) else { return }
        let oldTyping = typingAttributes
        let oldSelection = selectedRange()
        guard !previous.isEqual(to: replacement) || !(oldTyping as NSDictionary).isEqual(typing as NSDictionary) else { return }
        guard let manager = undoManager else { return }
        let replay = manager.isUndoing || manager.isRedoing
        if !replay {
            breakUndoCoalescing()
            // UndoManager's event group may still contain the previous typing
            // action. Close it before opening our independent style transaction.
            if manager.groupingLevel == 1 { manager.endUndoGrouping() }
            manager.beginUndoGrouping()
        }
        manager.registerUndo(withTarget: self) { target in
            target.applyNoteFormatting(range: range, replacement: previous,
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
        if !replay {
            manager.endUndoGrouping()
            breakUndoCoalescing()
        }
    }
}
