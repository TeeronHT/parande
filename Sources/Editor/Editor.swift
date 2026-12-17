import AppKit

@MainActor
extension MainWindow {
    func naturalParagraph() -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = isTextFile ? .left : .natural
        paragraph.baseWritingDirection = isTextFile ? .leftToRight : .natural
        if isTextFile {
            let font = baseFont()
            let height = ceil(font.ascender - font.descender + font.leading) + 3
            paragraph.minimumLineHeight = height
            paragraph.maximumLineHeight = height
            paragraph.lineBreakMode = .byClipping
        }
        return paragraph
    }

    func baseFont(bold: Bool = false, size: CGFloat? = nil) -> NSFont {
        if isTextFile { return .monospacedSystemFont(ofSize: codeFontSize, weight: .regular) }
        let points = size ?? fontSize
        if monospaced { return .monospacedSystemFont(ofSize: points, weight: bold ? .bold : .regular) }
        return bold ? .boldSystemFont(ofSize: points) : .systemFont(ofSize: points)
    }

    func attributes(bold: Bool = false, italic: Bool = false, underline: Bool = false, size: CGFloat? = nil) -> [NSAttributedString.Key: Any] {
        var font = baseFont(bold: bold, size: size)
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return [.font: font, .foregroundColor: NSColor.textColor,
                .paragraphStyle: naturalParagraph(), .underlineStyle: underline ? NSUnderlineStyle.single.rawValue : 0]
    }

    func traits(_ attrs: [NSAttributedString.Key: Any]) -> (Bool, Bool, Bool) {
        let font = attrs[.font] as? NSFont ?? .systemFont(ofSize: fontSize)
        let mask = NSFontManager.shared.traits(of: font)
        return (mask.contains(.boldFontMask), mask.contains(.italicFontMask), (attrs[.underlineStyle] as? Int ?? 0) != 0)
    }

    func styledText(_ note: Note) -> NSAttributedString {
        let text = NSMutableAttributedString(string: note.text, attributes: attributes())
        for run in (isTextFile ? [] : note.styles ?? []) {
            text.addAttributes(attributes(bold: run.bold, italic: run.italic, underline: run.underline, size: CGFloat(run.pointSize ?? 16)),
                range: NSRange(location: run.location, length: run.length))
        }
        return text
    }

    func extractStyles() -> [TextStyleRun] {
        guard !isTextFile, let storage = editor.textStorage else { return [] }
        var runs: [TextStyleRun] = []
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, range, _ in
            let (b, i, u) = self.traits(attrs)
            let size = self.notePointSize(attrs)
            let storedSize: Int? = size == 16 ? nil : size
            guard b || i || u || storedSize != nil else { return }
            if let last = runs.last, last.location + last.length == range.location,
               last.bold == b, last.italic == i, last.underline == u, last.pointSize == storedSize {
                runs[runs.count - 1] = TextStyleRun(location: last.location, length: last.length + range.length, bold: b, italic: i, underline: u, pointSize: storedSize)
            } else { runs.append(TextStyleRun(location: range.location, length: range.length, bold: b, italic: i, underline: u, pointSize: storedSize)) }
        }
        return runs
    }

    func loadNote(_ id: UUID, in parent: Scope) {
        guard let note = note(for: id, in: parent) else { clearEditor(); return }
        guard selectedID != note.id else { updateControls(); return }
        loadingNote = true
        activeFile = nil; diskSelection = nil
        selectedID = note.id
        noteDirty = false
        configureEditor(for: note.documentKind)
        if parent != .trash && !openTabs.contains(.note(id)) { openTabs.append(.note(id)) }
        editor.isEditable = parent != .trash
        editor.textStorage?.setAttributedString(styledText(note))
        editor.undoManager?.removeAllActions()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        if let storage = editor.textStorage, storage.length > 0 {
            editor.typingAttributes = storage.attributes(at: 0, effectiveRange: nil)
        } else { editor.typingAttributes = attributes() }
        editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
        loadingNote = false
        status.stringValue = "Saved"; status.textColor = .secondaryLabelColor; status.toolTip = nil
        rebuildLineIndex()
        updateControls()
    }

    func clearEditor() {
        loadingNote = true; selectedID = nil; activeFile = nil; diskSelection = nil; noteDirty = false
        configureEditor(for: .note)
        editor.string = ""; editor.undoManager?.removeAllActions(); editor.isEditable = false
        editor.typingAttributes = attributes()
        loadingNote = false; rebuildLineIndex(); updateControls()
    }

    // One editor; its presentation changes with the persistent document kind.
    func configureEditor(for kind: DocumentKind) {
        currentKind = kind
        editor.isRichText = !isTextFile
        writing.hasHorizontalScroller = isTextFile
        editor.isHorizontallyResizable = isTextFile
        editor.autoresizingMask = isTextFile ? [] : [.width]
        editor.textContainer?.widthTracksTextView = !isTextFile
        editor.minSize = NSSize(width: writing.contentSize.width, height: 0)
        editor.frame = NSRect(origin: .zero, size: writing.contentSize)
        editor.textContainer?.containerSize = NSSize(
            width: isTextFile ? CGFloat.greatestFiniteMagnitude : writing.contentSize.width,
            height: CGFloat.greatestFiniteMagnitude)
        editor.defaultParagraphStyle = naturalParagraph()
        editor.font = baseFont()
        editor.typingAttributes = attributes()
        writing.contentView.scroll(to: .zero)
        writing.reflectScrolledClipView(writing.contentView)
    }

    func textDidChange(_ notification: Notification) {
        guard !loadingNote, !showingTrash, hasDocument, editor.isEditable else { return }
        if let url = activeFile {
            workspace.files[url]?.text = editor.string
            updateDiskStatus()
            rebuildLineIndex()
            refreshTabs()
            return
        }

        noteDirty = true
        status.stringValue = "Saving…"
        status.textColor = .secondaryLabelColor
        status.toolTip = nil
        status.isHidden = false

        rebuildLineIndex()

        if autosaveTimer == nil {
            autosaveTimer = Timer.scheduledTimer(
                timeInterval: 0.25,
                target: self,
                selector: #selector(flushAutosave(_:)),
                userInfo: nil,
                repeats: false
            )
        }
    }

    @objc func flushAutosave(_ timer: Timer) {
        guard autosaveTimer === timer else { return }
        saveAction(nil)
    }

    @objc func smallerText(_ sender: Any?) { changeFontSize(by: -2) }
    @objc func largerText(_ sender: Any?) { changeFontSize(by: 2) }
    func notePointSize(_ attrs: [NSAttributedString.Key: Any]) -> Int {
        let value = (attrs[.font] as? NSFont)?.pointSize ?? fontSize
        return value.isFinite ? Int(max(16, min(44, value)).rounded()) : 16
    }

    func changeFontSize(by delta: CGFloat) {
        guard !isTextFile, editor.isEditable,
              let range = NoteFormattingRange.lines(in: editor.string, selection: editor.selectedRange()) else { return }
        formatNote(range: range, action: "Text Size") { attrs in
            let (b, i, u) = self.traits(attrs)
            let size = max(16, min(44, CGFloat(self.notePointSize(attrs)) + delta))
            return self.attributes(bold: b, italic: i, underline: u, size: size)
        }
    }

    // Changing the display font family does not change persisted point sizes.
    func normalizeDisplayFonts(forceFamily: Bool = false) {
        guard !isTextFile, forceFamily else { return }
        let wasLoading = loadingNote
        loadingNote = true
        defer { loadingNote = wasLoading }
        if let storage = editor.textStorage {
            var changes: [(NSRange, [NSAttributedString.Key: Any])] = []
            storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, range, _ in
                let (b, i, u) = self.traits(attrs)
                changes.append((range, self.attributes(bold: b, italic: i, underline: u, size: CGFloat(self.notePointSize(attrs)))))
            }
            storage.beginEditing()
            for (range, attrs) in changes { storage.setAttributes(attrs, range: range) }
            storage.endEditing()
        }
        let attrs = editor.typingAttributes
        let (b, i, u) = traits(attrs)
        editor.typingAttributes = attributes(bold: b, italic: i, underline: u, size: CGFloat(notePointSize(attrs)))
        // The old undo entries contain font attributes from the former family.
        // Don't replay them into a different presentation configuration.
        editor.breakUndoCoalescing()
        editor.undoManager?.removeAllActions()
    }

    @objc func toggleLineNumbers(_ sender: Any?) {
        lineNumbers.toggle()
        UserDefaults.standard.set(lineNumbers, forKey: "editorLineNumbers")
        layoutBody()
    }

    @objc func toggleMonospaced(_ sender: Any?) {
        guard !isTextFile else { return }
        monospaced.toggle()
        UserDefaults.standard.set(monospaced, forKey: "noteMonospaced")
        normalizeDisplayFonts(forceFamily: true)
        gutter.needsDisplay = true
    }

    func rebuildLineIndex() {
        lineIndex.reset(editor.string)
        gutter.index = lineIndex
        updatePosition()
    }

    func updatePosition() {
        guard hasDocument else { positionLabel.stringValue = ""; return }
        if !isTextFile {
            positionLabel.stringValue = "Note" + (showingTrash ? "    Read only" : "")
            return
        }
        let position = lineIndex.location(at: editor.selectedRange().location)
        positionLabel.stringValue = "Text    Ln \(position.line), Col \(position.column)    UTF-8" + (showingTrash ? "    Read only" : "")
        gutter.needsDisplay = true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if !loadingNote { updatePosition() }
    }

    @objc func editorScrolled(_ notification: Notification) { gutter.needsDisplay = true }

    @objc func boldText(_ sender: Any?) { toggleFormat(.bold) }
    @objc func italicText(_ sender: Any?) { toggleFormat(.italic) }
    @objc func underlineText(_ sender: Any?) { toggleFormat(.underline) }
    func has(_ format: Format, _ attrs: [NSAttributedString.Key: Any]) -> Bool {
        let (b, i, u) = traits(attrs)
        switch format { case .bold: return b; case .italic: return i; case .underline: return u }
    }
    func applying(_ format: Format, enabled: Bool, to attrs: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var (b, i, u) = traits(attrs)
        switch format { case .bold: b = enabled; case .italic: i = enabled; case .underline: u = enabled }
        return attributes(bold: b, italic: i, underline: u, size: CGFloat(notePointSize(attrs)))
    }
    func toggleFormat(_ format: Format) {
        guard !isTextFile, editor.isEditable, let storage = editor.textStorage else { return }
        let selection = editor.selectedRange()
        // With no selection, apply to the current logical line; on an empty
        // line, set the attributes for subsequent typing instead.
        guard let range = selection.length > 0 ? (editor.string as NSString).rangeOfComposedCharacterSequences(for: selection) : NoteFormattingRange.lines(in: editor.string, selection: selection),
              range.location <= storage.length, range.length <= storage.length - range.location else { return }
        var allEnabled = has(format, editor.typingAttributes)
        if range.length > 0 {
            allEnabled = true
            storage.enumerateAttributes(in: range) { attrs, _, _ in if !self.has(format, attrs) { allEnabled = false } }
        }
        let action: String
        switch format { case .bold: action = "Bold"; case .italic: action = "Italic"; case .underline: action = "Underline" }
        formatNote(range: range, action: action) { self.applying(format, enabled: !allEnabled, to: $0) }
    }

    func formatNote(range: NSRange, action: String, transform: ([NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any]) {
        guard !isTextFile, editor.isEditable, let storage = editor.textStorage,
              range.location <= storage.length, range.length <= storage.length - range.location else { return }
        let selection = editor.selectedRange()
        let before = storage.attributedSubstring(from: range)
        let after = NSMutableAttributedString(attributedString: before)
        before.enumerateAttributes(in: NSRange(location: 0, length: before.length)) { attrs, part, _ in
            after.setAttributes(transform(attrs), range: part)
        }
        let typing = after.length > 0
            ? after.attributes(at: min(after.length - 1, max(0, selection.location - range.location)), effectiveRange: nil)
            : transform(editor.typingAttributes)
        window.makeFirstResponder(editor)
        editor.applyNoteFormatting(range: range, replacement: after, selection: selection, typing: typing, action: action)
    }
}
