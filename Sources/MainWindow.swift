import AppKit

@MainActor
final class MainWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSWindowDelegate, NSSearchFieldDelegate {
    let window: NSWindow
    private let store: NoteStore
    private let table = NSTableView()
    private let editor = NSTextView()
    private let search = NSSearchField()
    private let status = NSTextField(labelWithString: "")
    private let trashToggle = NSButton(title: "Trash", target: nil, action: nil)
    private let trashAction = NSButton(title: "Move to Trash", target: nil, action: nil)
    private var showingTrash = false
    private var selectedID: UUID?
    private var loadingNote = false
    private var visibleNotes: [Note] = []
    private var fontSize: CGFloat = 22
    private let fontSizeKey = "editorFontSize"

    init(store: NoteStore) {
        self.store = store
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Yadegar"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.delegate = self
        let savedSize = UserDefaults.standard.double(forKey: fontSizeKey)
        if savedSize >= 16 && savedSize <= 44 { fontSize = CGFloat(savedSize) }
        visibleNotes = store.notes
        buildInterface()
        window.contentMinSize = NSSize(width: 600, height: 400)
        window.setContentSize(NSSize(width: 1000, height: 650))
        window.center()
        table.reloadData()
        selectNote(at: 0)
        updateTrashControls()
        window.makeFirstResponder(editor)
    }

    private func buildInterface() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 650))
        root.autoresizesSubviews = true
        window.contentView = root

        let newButton = NSButton(title: "New Note", target: self, action: #selector(newNote(_:)))
        newButton.bezelStyle = .rounded
        newButton.font = .systemFont(ofSize: 14)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.alignment = .right
        status.lineBreakMode = .byTruncatingTail

        let smaller = NSButton(title: "A−", target: self, action: #selector(smallerText(_:)))
        let larger = NSButton(title: "A+", target: self, action: #selector(largerText(_:)))
        for button in [smaller, larger] {
            button.bezelStyle = .rounded
            button.font = .systemFont(ofSize: 14)
        }
        smaller.toolTip = "Decrease text size"
        larger.toolTip = "Increase text size"
        smaller.setAccessibilityLabel("Decrease text size")
        larger.setAccessibilityLabel("Increase text size")
        trashToggle.target = self
        trashToggle.action = #selector(toggleTrash(_:))
        trashAction.target = self
        trashAction.action = #selector(changeTrashState(_:))
        for button in [trashToggle, trashAction] {
            button.bezelStyle = .rounded
            button.font = .systemFont(ofSize: 14)
        }
        search.placeholderString = "Search notes"
        search.font = .systemFont(ofSize: 14)
        search.sendsSearchStringImmediately = true
        search.delegate = self
        search.target = self
        search.action = #selector(searchChanged(_:))

        let sidebar = NSScrollView()
        sidebar.hasVerticalScroller = true
        sidebar.autohidesScrollers = true
        sidebar.documentView = table
        table.headerView = nil
        table.rowHeight = 40
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .controlBackgroundColor
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self

        let writing = NSScrollView()
        writing.hasVerticalScroller = true
        writing.autohidesScrollers = true
        writing.borderType = .noBorder
        writing.documentView = editor
        editor.frame = NSRect(origin: .zero, size: NSSize(width: 700, height: 600))
        editor.minSize = NSSize(width: 0, height: 0)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 25, height: 22)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = .systemFont(ofSize: fontSize)
        editor.textColor = .textColor
        editor.backgroundColor = .textBackgroundColor
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .natural
        paragraph.baseWritingDirection = .natural
        editor.defaultParagraphStyle = paragraph
        editor.delegate = self

        let horizontal = NSBox()
        horizontal.boxType = .separator
        let vertical = NSBox()
        vertical.boxType = .separator
        // Use explicit initial frames and AppKit's autoresizing masks.
        // Coordinates are measured from the bottom-left of the content view.
        let width = root.bounds.width
        let height = root.bounds.height
        let toolbarHeight: CGFloat = 47
        let sidebarWidth: CGFloat = 225
        let bodyHeight = height - toolbarHeight

        newButton.frame = NSRect(x: 12, y: height - 38, width: 110, height: 30)
        newButton.autoresizingMask = [.maxXMargin, .minYMargin]
        smaller.frame = NSRect(x: 134, y: height - 38, width: 46, height: 30)
        larger.frame = NSRect(x: 184, y: height - 38, width: 46, height: 30)
        for button in [smaller, larger] { button.autoresizingMask = [.maxXMargin, .minYMargin] }
        trashToggle.frame = NSRect(x: 238, y: height - 38, width: 84, height: 30)
        trashAction.frame = NSRect(x: 330, y: height - 38, width: 125, height: 30)
        for button in [trashToggle, trashAction] { button.autoresizingMask = [.maxXMargin, .minYMargin] }
        status.frame = NSRect(x: 465, y: height - 31, width: width - 477, height: 20)
        status.autoresizingMask = [.width, .minYMargin]
        horizontal.frame = NSRect(x: 0, y: bodyHeight, width: width, height: 1)
        horizontal.autoresizingMask = [.width, .minYMargin]
        search.frame = NSRect(x: 10, y: bodyHeight - 34, width: sidebarWidth - 20, height: 26)
        search.autoresizingMask = [.maxXMargin, .minYMargin]
        sidebar.frame = NSRect(x: 0, y: 0, width: sidebarWidth, height: bodyHeight - 42)
        sidebar.autoresizingMask = [.height]
        vertical.frame = NSRect(x: sidebarWidth, y: 0, width: 1, height: bodyHeight)
        vertical.autoresizingMask = [.height]
        writing.frame = NSRect(x: sidebarWidth + 1, y: 0,
                               width: width - sidebarWidth - 1, height: bodyHeight)
        writing.autoresizingMask = [.width, .height]

        for view in [newButton, smaller, larger, trashToggle, trashAction, status, horizontal, search, sidebar, vertical, writing] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            root.addSubview(view)
        }
        table.frame = NSRect(origin: .zero, size: sidebar.contentSize)
        table.autoresizingMask = [.width]
        column.width = sidebar.contentSize.width
        editor.frame = NSRect(origin: .zero, size: writing.contentSize)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visibleNotes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visibleNotes.indices.contains(row) else { return nil }
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: visibleNotes[row].title)
        label.font = .systemFont(ofSize: 15)
        label.alignment = .natural
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !loadingNote else { return }
        if table.selectedRow >= 0 {
            loadNote(at: table.selectedRow)
        } else {
            clearEditor()
        }
    }

    private func selectNote(at row: Int) {
        guard visibleNotes.indices.contains(row) else { return }
        loadingNote = true
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        loadingNote = false
        loadNote(at: row)
    }

    private func loadNote(at row: Int) {
        guard visibleNotes.indices.contains(row) else { return }
        let note = visibleNotes[row]
        guard selectedID != note.id else { return }
        loadingNote = true
        selectedID = note.id
        editor.isEditable = !showingTrash
        editor.string = note.text
        editor.undoManager?.removeAllActions()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
        loadingNote = false
        updateTrashControls()
    }

    @objc func newNote(_ sender: Any?) {
        if !saveNotes() { return }
        let id = store.createNote()
        showingTrash = false
        search.stringValue = ""
        refreshNotes(preferredID: id)
        _ = saveNotes()
        window.makeFirstResponder(editor)
    }

    func textDidChange(_ notification: Notification) {
        guard !loadingNote, !showingTrash, let id = selectedID else { return }
        store.update(id: id, text: editor.string)
        if let updated = store.notes.first(where: { $0.id == id }),
           let row = visibleNotes.firstIndex(where: { $0.id == id }) {
            visibleNotes[row] = updated
            if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView {
                cell.textField?.stringValue = updated.title
            }
        }
        _ = saveNotes()
    }

    // Keep the current editor stable while typing. Reapply the filter when
    // the search query changes, rather than hiding the note mid-edit.
    private func refreshNotes(preferredID: UUID?) {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = showingTrash ? store.trashedNotes : store.notes
        visibleNotes = source.filter { note in
            query.isEmpty || note.text.localizedCaseInsensitiveContains(query)
                || note.title.localizedCaseInsensitiveContains(query)
        }
        loadingNote = true
        table.reloadData()
        loadingNote = false
        if let id = preferredID, let row = visibleNotes.firstIndex(where: { $0.id == id }) {
            selectNote(at: row)
        } else if !visibleNotes.isEmpty {
            selectNote(at: 0)
        } else {
            loadingNote = true
            table.deselectAll(nil)
            loadingNote = false
            clearEditor()
        }
        updateTrashControls()
    }

    private func clearEditor() {
        loadingNote = true
        selectedID = nil
        editor.string = ""
        editor.undoManager?.removeAllActions()
        editor.isEditable = false
        loadingNote = false
        updateTrashControls()
    }

    private func updateTrashControls() {
        trashToggle.title = showingTrash ? "Notes" : "Trash"
        trashAction.title = showingTrash ? "Restore" : "Move to Trash"
        trashAction.isEnabled = selectedID != nil
        search.placeholderString = showingTrash ? "Search trash" : "Search notes"
        if showingTrash && selectedID == nil { status.stringValue = "Trash is empty or no match" }
        else if status.stringValue == "Trash is empty or no match" { status.stringValue = "" }
    }

    @objc private func toggleTrash(_ sender: Any?) {
        guard saveNotes() else { return }
        showingTrash.toggle()
        search.stringValue = ""
        refreshNotes(preferredID: nil)
    }

    @objc private func changeTrashState(_ sender: Any?) {
        guard let id = selectedID, saveNotes() else { return }
        do {
            if showingTrash { try store.restore(id: id) }
            else { try store.moveToTrash(id: id) }
            search.stringValue = ""
            refreshNotes(preferredID: nil)
            _ = saveNotes()
            updateTrashControls()
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    @objc private func searchChanged(_ sender: Any?) {
        refreshNotes(preferredID: selectedID)
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSSearchField, field === search {
            refreshNotes(preferredID: selectedID)
        }
    }

    @objc private func smallerText(_ sender: Any?) { changeFontSize(by: -2) }
    @objc private func largerText(_ sender: Any?) { changeFontSize(by: 2) }

    private func changeFontSize(by delta: CGFloat) {
        fontSize = max(16, min(44, fontSize + delta))
        editor.font = .systemFont(ofSize: fontSize)
        UserDefaults.standard.set(Double(fontSize), forKey: fontSizeKey)
    }

    @discardableResult
    func saveNotes() -> Bool {
        do {
            try store.save()
            status.stringValue = "Saved"
            status.textColor = .secondaryLabelColor
            status.toolTip = nil
            return true
        } catch {
            status.stringValue = "Not saved — press ⌘S to retry"
            status.textColor = .systemRed
            status.toolTip = error.localizedDescription
            return false
        }
    }

    @objc func saveAction(_ sender: Any?) { _ = saveNotes() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        saveNotes()
    }
}
