import AppKit

@MainActor
final class NoteTextView: NSTextView {
    // The native text system must keep its undo targets with their original view.
    private let documentUndo = UndoManager()
    override var undoManager: UndoManager? { documentUndo }

    var codeLanguage = CodeLanguage.plain
    var codePreferences = CodePreferences()
    var codeCache = CodeTokenCache()
    var bracketHighlights: [NSRange] = []

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if !isRichText, isEditable, !hasMarkedText(), modifiers.isEmpty,
            codePreferences.autoPairs, codeLanguage != .plain, let character = event.characters,
            ["(", ")", "[", "]", "{", "}", "\"", "'"].contains(character),
            !(character == "'" && (codeLanguage == .json || codeLanguage == .swift)),
            let edit = CodeEditing.pair(character, text: string, selection: selectedRange(),
                                        insideLiteral: codeInsideLiteral()) {
            applyCodeEdit(edit)
            return
        }
        super.keyDown(with: event)
    }

    override func insertNewline(_ sender: Any?) {
        if !isRichText, isEditable, !hasMarkedText(),
            let edit = CodeEditing.newline(string, selection: selectedRange(), preferences: codePreferences,
                                          language: codeLanguage, insideLiteral: codeInsideLiteral()) {
            applyCodeEdit(edit)
        } else { super.insertNewline(sender) }
    }

    override func insertTab(_ sender: Any?) {
        if !isRichText, isEditable, !hasMarkedText(),
            let edit = CodeEditing.tab(string, selection: selectedRange(), preferences: codePreferences) {
            applyCodeEdit(edit)
        } else { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        if !isRichText, isEditable, !hasMarkedText() {
            if let edit = CodeEditing.outdent(string, selection: selectedRange(), preferences: codePreferences) {
                applyCodeEdit(edit)
            }
        } else { super.insertBacktab(sender) }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard !isRichText, selectedRange().length == 0, let layout = layoutManager,
              let container = textContainer else { return }
        let caret = selectedRange().location
        let length = (string as NSString).length
        guard caret <= length else { return }
        var line = NSRect.zero
        if caret == length && layout.extraLineFragmentTextContainer === container {
            line = layout.extraLineFragmentRect
        }
        if line.height == 0 && length > 0 {
            let glyph = layout.glyphIndexForCharacter(at: min(caret, length - 1))
            guard glyph < layout.numberOfGlyphs else { return }
            line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        if line.height == 0 { return }
        let band = NSRect(x: bounds.minX, y: line.minY + textContainerOrigin.y,
                          width: bounds.width, height: line.height).intersection(rect)
        if !band.isEmpty {
            NSColor.white.withAlphaComponent(0.035).setFill()
            NSBezierPath(rect: band).fill()
        }
    }

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    // Attribute-only undo operation. With AppKit's default event grouping,
    // separate user events form separate undo groups; never close a group
    // owned by the run loop.
    // Never replace characters to apply a style, including during undo/redo.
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

extension NoteTextView {
    func markSearchResults(_ ranges: [NSRange]) {
        guard let layout = layoutManager, let length = textStorage?.length, length > 0 else { return }
        let all = NSRange(location: 0, length: length)
        layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: all)
        layout.removeTemporaryAttribute(.underlineColor, forCharacterRange: all)
        for range in ranges where range.length > 0 && NSMaxRange(range) <= length {
            layout.addTemporaryAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue,
                                           .underlineColor: NSColor.systemOrange], forCharacterRange: range)
        }
    }

    func applyReplacement(_ edit: Matches.Replacement) {
        guard isEditable, !hasMarkedText(), CodeEditing.valid(edit.range, in: string as NSString) else { return }
        breakUndoCoalescing()
        if isRichText {
            insertText(edit.value, replacementRange: edit.range)
        } else {
            insertText(edit.value.string, replacementRange: edit.range)
        }
        breakUndoCoalescing()
    }
}
