import AppKit

// Each code layout manager has its own tab stops. Changing their spacing
// invalidates layout without applying a paragraph attribute to the document.
private final class CodeTypesetter: NSATSTypesetter {
    var tabInterval: CGFloat = 0

    override func textTab(
        forGlyphLocation location: CGFloat, writingDirection: NSWritingDirection, maxLocation: CGFloat
    ) -> NSTextTab? {
        guard tabInterval > 0, location.isFinite, writingDirection != .rightToLeft else {
            return super.textTab(
                forGlyphLocation: location, writingDirection: writingDirection, maxLocation: maxLocation)
        }
        let stop = (floor(location / tabInterval) + 1) * tabInterval
        guard stop > location, stop <= maxLocation else { return nil }
        return NSTextTab(textAlignment: .left, location: stop, options: [:])
    }
}

// TextKit temporary attributes are never serialized or added to the undo history.
@MainActor
extension NoteTextView {
    func refreshCodeHighlighting() {
        guard !isRichText, let layout = layoutManager, let storage = textStorage else { return }
        let range = NSRange(location: 0, length: storage.length)
        if range.length > 0 {
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
        }
        bracketHighlights = []
        codeCache.update(string, language: codeLanguage)
        if codePreferences.highlight && codeCache.isAvailable {
            for token in codeCache.tokens() {
                let color: NSColor
                switch token.kind {
                case .keyword: color = Self.syntaxColor(0xC792EA)
                case .string: color = Self.syntaxColor(0xCE9178)
                case .comment: color = Self.syntaxColor(0x91AF85)
                case .number: color = Self.syntaxColor(0xB5CEA8)
                case .directive: color = Self.syntaxColor(0x82AAFF)
                case .bracket: continue
                }
                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: token.range)
            }
        }
        refreshBracketHighlights()
    }

    private static func syntaxColor(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    func refreshBracketHighlights() {
        guard !isRichText, let layout = layoutManager, let storage = textStorage else { return }
        for range in bracketHighlights where NSMaxRange(range) <= storage.length {
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
        }
        bracketHighlights = []
        let caret = selectedRange()
        guard caret.length == 0, codeCache.isAvailable, codeCache.source.count == storage.length else { return }
        bracketHighlights = codeCache.matchingBrackets(at: caret.location)
        for range in bracketHighlights where NSMaxRange(range) <= storage.length {
            layout.addTemporaryAttribute(.backgroundColor, value: NSColor(srgbRed: 0.30, green: 0.34, blue: 0.40, alpha: 1),
                                         forCharacterRange: range)
        }
    }

    // Called once for a fresh disk session. Only the initial string comes from disk.
    func loadPlainSource(_ text: String) {
        guard !isRichText else { return }
        string = text
        isEditable = string.utf8.elementsEqual(text.utf8)
        setSelectedRange(NSRange(location: 0, length: 0))
    }

    func applyCodeLayout(_ preferences: CodePreferences, in scroll: NSScrollView) {
        guard !isRichText, let layout = layoutManager, let container = textContainer else { return }
        // The gutter already supplies the gap after the line number.
        // Keep a single point for the insertion caret at column one.
        if container.lineFragmentPadding != 0 { container.lineFragmentPadding = 0 }
        let inset = NSSize(width: 1, height: 7)
        if textContainerInset != inset { textContainerInset = inset }
        codePreferences = preferences
        let wrap = preferences.wrap
        scroll.hasHorizontalScroller = !wrap
        isHorizontallyResizable = !wrap
        autoresizingMask = wrap ? [.width] : []
        container.widthTracksTextView = wrap
        let width = max(1, scroll.contentView.bounds.width)
        minSize = NSSize(width: width, height: 0)
        if wrap { setFrameSize(NSSize(width: width, height: frame.height)) }
        container.containerSize = NSSize(
            width: wrap ? max(1, width - 2 * textContainerInset.width) : CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude)
        let base = font ?? NSFont.monospacedSystemFont(ofSize: CGFloat(CodePreferences.defaultFontSize), weight: .regular)
        let interval = (" " as NSString).size(withAttributes: [.font: base]).width * CGFloat(preferences.width)
        let typesetter = (layout.typesetter as? CodeTypesetter) ?? CodeTypesetter()
        if typesetter.tabInterval != interval {
            typesetter.tabInterval = interval
            if layout.typesetter !== typesetter { layout.typesetter = typesetter }
            let range = NSRange(location: 0, length: textStorage?.length ?? 0)
            layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
        needsDisplay = true
    }

    // All text edits use NSTextView's insertion path and native undo manager.
    func applyCodeEdit(_ edit: CodeEdit) {
        guard isEditable, !isRichText, !hasMarkedText(),
              CodeEditing.valid(edit.range, in: string as NSString) else { return }
        if edit.range.length == 0 && edit.replacement.isEmpty {
            if CodeEditing.valid(edit.selection, in: string as NSString) { setSelectedRange(edit.selection) }
            return
        }
        breakUndoCoalescing()
        let oldLength = (string as NSString).length
        insertText(edit.replacement, replacementRange: edit.range)
        let result = string as NSString
        let insertedLength = (edit.replacement as NSString).length
        if result.length == oldLength - edit.range.length + insertedLength,
            result.substring(with: NSRange(location: edit.range.location, length: insertedLength))
                .utf8.elementsEqual(edit.replacement.utf8),
            CodeEditing.valid(edit.selection, in: result) {
            setSelectedRange(edit.selection)
        }
        breakUndoCoalescing()
    }

    func toggleCodeComment() {
        if let edit = CodeEditing.comment(string, selection: selectedRange(), language: codeLanguage) {
            applyCodeEdit(edit)
        }
    }

    func codeInsideLiteral() -> Bool {
        guard codeLanguage != .plain else { return false }
        codeCache.update(string, language: codeLanguage)
        // If highlighting is disabled for a large file, avoid speculative delimiter completion.
        return !codeCache.isAvailable || codeCache.isLiteral(at: selectedRange().location)
    }
}
