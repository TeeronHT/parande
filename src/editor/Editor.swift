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
            // The text container controls wrapping. Keep this view default fixed.
            paragraph.lineBreakMode = .byCharWrapping
        }
        return paragraph
    }

    func baseFont(bold: Bool = false, size: CGFloat? = nil) -> NSFont {
        if isTextFile {
            if codeFace != "System Mono", let font = NSFont(name: codeFace, size: codeFontSize), font.isFixedPitch {
                return font
            }
            return .monospacedSystemFont(ofSize: codeFontSize, weight: .regular)
        }
        let points = size ?? fontSize
        if monospaced { return .monospacedSystemFont(ofSize: points, weight: bold ? .bold : .regular) }
        return bold ? .boldSystemFont(ofSize: points) : .systemFont(ofSize: points)
    }

    func attributes(bold: Bool = false, italic: Bool = false, underline: Bool = false, size: CGFloat? = nil)
        -> [NSAttributedString.Key: Any]
    {
        var font = baseFont(bold: bold, size: size)
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return [
            .font: font, .foregroundColor: NSColor.textColor,
            .paragraphStyle: naturalParagraph(), .underlineStyle: underline ? NSUnderlineStyle.single.rawValue : 0,
        ]
    }

    func traits(_ attrs: [NSAttributedString.Key: Any]) -> (Bool, Bool, Bool) {
        let font = attrs[.font] as? NSFont ?? .systemFont(ofSize: fontSize)
        let mask = NSFontManager.shared.traits(of: font)
        return (
            mask.contains(.boldFontMask), mask.contains(.italicFontMask), (attrs[.underlineStyle] as? Int ?? 0) != 0
        )
    }

    func styledText(_ note: Note) -> NSAttributedString {
        let text = NSMutableAttributedString(string: note.text, attributes: attributes())
        for run in (isTextFile ? [] : note.styles ?? []) {
            text.addAttributes(
                attributes(
                    bold: run.bold, italic: run.italic, underline: run.underline, size: CGFloat(run.pointSize ?? 16)),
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
                last.bold == b, last.italic == i, last.underline == u, last.pointSize == storedSize
            {
                runs[runs.count - 1] = TextStyleRun(
                    location: last.location, length: last.length + range.length, bold: b, italic: i, underline: u,
                    pointSize: storedSize)
            } else {
                runs.append(
                    TextStyleRun(
                        location: range.location, length: range.length, bold: b, italic: i, underline: u,
                        pointSize: storedSize))
            }
        }
        return runs
    }

    // Switch whole views, not just strings: native undo entries target their own text storage.
    @discardableResult
    func attachSession(_ ref: DocumentReference?, kind: DocumentKind) -> Bool {
        visited(ref)
        currentSession.capture(in: writing)
        currentSession.view.delegate = nil
        let existing = ref.flatMap { sessions[$0] }
        let next = existing ?? DocumentSession(kind: kind)
        if let ref = ref { sessions[ref] = next }
        currentSession = next
        writing.documentView = editor
        gutter.editor = editor
        if existing == nil {
            initializeEditor()
            configureEditor()
            next.monospaced = monospaced
        } else {
            editor.delegate = self
            next.restoreSelection()
            writing.hasHorizontalScroller = isTextFile && !codePreferences.wrap
            updateEditorColors()
            if !isTextFile && next.monospaced != monospaced {
                normalizeDisplayFonts(forceFamily: true)
                next.monospaced = monospaced
            }
        }
        if isTextFile { configureCodePresentation() }
        return existing == nil
    }

    func restoreViewport() {
        if !isTextFile || codePreferences.wrap {
            editor.setFrameSize(NSSize(width: writing.contentView.bounds.width, height: editor.frame.height))
        }
        currentSession.restoreScroll(in: writing)
    }

    func loadNote(_ id: UUID, in parent: Scope) {
        guard let note = note(for: id, in: parent) else {
            clearEditor()
            return
        }
        guard selectedID != note.id else {
            updateControls()
            return
        }
        loadingNote = true
        activeFile = nil
        diskSelection = nil
        selectedID = note.id
        noteDirty = false
        let ref: DocumentReference? = parent == .trash ? nil : .note(id)
        let fresh = attachSession(ref, kind: note.documentKind)
        if parent != .trash && !openTabs.contains(.note(id)) { openTabs.append(.note(id)) }
        editor.isEditable = parent != .trash
        if fresh {
            editor.textStorage?.setAttributedString(styledText(note))
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            if let storage = editor.textStorage, storage.length > 0 {
                editor.typingAttributes = storage.attributes(at: 0, effectiveRange: nil)
            } else {
                editor.typingAttributes = attributes()
            }
        }
        loadingNote = false
        status.stringValue = "Saved"
        status.textColor = .secondaryLabelColor
        status.toolTip = nil
        rebuildLineIndex()
        updateControls()
        restoreViewport()
    }

    func clearEditor() {
        loadingNote = true
        selectedID = nil
        activeFile = nil
        diskSelection = nil
        noteDirty = false
        attachSession(nil, kind: .note)
        editor.isEditable = false
        loadingNote = false
        rebuildLineIndex()
        updateControls()
    }

    // Configure a new view once, according to the persistent document kind.
    func configureEditor() {
        if !isTextFile { editor.textContainerInset = NSSize(width: 18, height: 16) }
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
        guard notification.object as? NoteTextView === editor, !loadingNote, !showingTrash, hasDocument,
            editor.isEditable
        else { return }
        if let url = activeFile {
            // Presentation-only notifications must never create or remove a draft.
            guard workspace.files[url]?.acceptEditorText(editor.string) == true else { return }
            checkpointDraft(url)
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
            let range = NoteFormattingRange.lines(in: editor.string, selection: editor.selectedRange())
        else { return }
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
                changes.append(
                    (range, self.attributes(bold: b, italic: i, underline: u, size: CGFloat(self.notePointSize(attrs))))
                )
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
        currentSession.monospaced = monospaced
        gutter.needsDisplay = true
    }

    func rebuildLineIndex() {
        if workspaceReady { finder.documentChanged() }
        lineIndex.reset(editor.string)
        gutter.index = lineIndex
        if isTextFile { editor.refreshCodeHighlighting() }
        updatePosition()
    }

    func updatePosition() {
        guard hasDocument else {
            positionLabel.stringValue = ""
            return
        }
        if !isTextFile {
            positionLabel.toolTip = nil
            positionLabel.stringValue = "Note    \(Int((editorScale * 100).rounded()))%"
                + (showingTrash ? "    Read only" : "")
            return
        }
        let position = lineIndex.location(at: editor.selectedRange().location)
        let ending = lineIndex.ending.isEmpty ? "" : " " + lineIndex.ending
        positionLabel.stringValue =
            "\(editor.codeLanguage.rawValue)    Ln \(position.line), Col \(position.column)    "
            + "\(codePreferences.useSpaces ? "Spaces" : "Tabs"): \(codePreferences.width)    UTF-8\(ending)    "
            + "\(Int((editorScale * 100).rounded()))%"
        positionLabel.toolTip = editor.codeCache.isAvailable ? positionLabel.stringValue
            : "Syntax highlighting disabled for large or dense files"
        gutter.needsDisplay = true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if notification.object as? NoteTextView === editor, !loadingNote {
            if isTextFile {
                editor.refreshBracketHighlights()
                editor.needsDisplay = true
            }
            updatePosition()
        }
    }

    @objc func editorScrolled(_ notification: Notification) { gutter.needsDisplay = true }

    @objc func boldText(_ sender: Any?) { toggleFormat(.bold) }
    @objc func italicText(_ sender: Any?) { toggleFormat(.italic) }
    @objc func underlineText(_ sender: Any?) { toggleFormat(.underline) }
    func has(_ format: Format, _ attrs: [NSAttributedString.Key: Any]) -> Bool {
        let (b, i, u) = traits(attrs)
        switch format {
        case .bold: return b
        case .italic: return i
        case .underline: return u
        }
    }
    func applying(_ format: Format, enabled: Bool, to attrs: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key:
        Any]
    {
        var (b, i, u) = traits(attrs)
        switch format {
        case .bold: b = enabled
        case .italic: i = enabled
        case .underline: u = enabled
        }
        return attributes(bold: b, italic: i, underline: u, size: CGFloat(notePointSize(attrs)))
    }
    func toggleFormat(_ format: Format) {
        guard !isTextFile, editor.isEditable, let storage = editor.textStorage else { return }
        let selection = editor.selectedRange()
        // With no selection, apply to the current logical line; on an empty
        // line, set the attributes for subsequent typing instead.
        guard
            let range = selection.length > 0
                ? (editor.string as NSString).rangeOfComposedCharacterSequences(for: selection)
                : NoteFormattingRange.lines(in: editor.string, selection: selection),
            range.location <= storage.length, range.length <= storage.length - range.location
        else { return }
        var allEnabled = has(format, editor.typingAttributes)
        if range.length > 0 {
            allEnabled = true
            storage.enumerateAttributes(in: range) { attrs, _, _ in if !self.has(format, attrs) { allEnabled = false } }
        }
        let action: String
        switch format {
        case .bold: action = "Bold"
        case .italic: action = "Italic"
        case .underline: action = "Underline"
        }
        formatNote(range: range, action: action) { self.applying(format, enabled: !allEnabled, to: $0) }
    }

    func formatNote(
        range: NSRange, action: String, transform: ([NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any]
    ) {
        guard !isTextFile, editor.isEditable, let storage = editor.textStorage,
            range.location <= storage.length, range.length <= storage.length - range.location
        else { return }
        let selection = editor.selectedRange()
        let before = storage.attributedSubstring(from: range)
        let after = NSMutableAttributedString(attributedString: before)
        before.enumerateAttributes(in: NSRange(location: 0, length: before.length)) { attrs, part, _ in
            after.setAttributes(transform(attrs), range: part)
        }
        let typing =
            after.length > 0
            ? after.attributes(
                at: min(after.length - 1, max(0, selection.location - range.location)), effectiveRange: nil)
            : transform(editor.typingAttributes)
        window.makeFirstResponder(editor)
        editor.applyNoteFormatting(
            range: range, replacement: after, selection: selection, typing: typing, action: action)
    }
}
