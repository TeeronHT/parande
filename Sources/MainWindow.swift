import AppKit

@MainActor
final class MainWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSWindowDelegate {
    let window: NSWindow
    private let store: NoteStore
    private let table = NSTableView()
    private let editor = NSTextView()
    private let status = NSTextField(labelWithString: "")
    private var selectedID: UUID?
    private var loadingNote = false

    init(store: NoteStore) {
        self.store = store
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Yadegar"
        window.isReleasedWhenClosed = false
        window.delegate = self
        buildInterface()
        window.contentMinSize = NSSize(width: 600, height: 400)
        window.setContentSize(NSSize(width: 1000, height: 650))
        window.center()
        table.reloadData()
        selectNote(at: 0)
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

        let sidebar = NSScrollView()
        sidebar.hasVerticalScroller = true
        sidebar.autohidesScrollers = true
        sidebar.documentView = table
        table.headerView = nil
        table.rowHeight = 40
        table.allowsEmptySelection = false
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
        editor.font = .systemFont(ofSize: 22)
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
        status.frame = NSRect(x: 134, y: height - 31, width: width - 148, height: 20)
        status.autoresizingMask = [.width, .minYMargin]
        horizontal.frame = NSRect(x: 0, y: bodyHeight, width: width, height: 1)
        horizontal.autoresizingMask = [.width, .minYMargin]
        sidebar.frame = NSRect(x: 0, y: 0, width: sidebarWidth, height: bodyHeight)
        sidebar.autoresizingMask = [.height]
        vertical.frame = NSRect(x: sidebarWidth, y: 0, width: 1, height: bodyHeight)
        vertical.autoresizingMask = [.height]
        writing.frame = NSRect(x: sidebarWidth + 1, y: 0,
                               width: width - sidebarWidth - 1, height: bodyHeight)
        writing.autoresizingMask = [.width, .height]

        for view in [newButton, status, horizontal, sidebar, vertical, writing] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            root.addSubview(view)
        }
        table.frame = NSRect(origin: .zero, size: sidebar.contentSize)
        table.autoresizingMask = [.width]
        column.width = sidebar.contentSize.width
        editor.frame = NSRect(origin: .zero, size: writing.contentSize)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { store.notes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard store.notes.indices.contains(row) else { return nil }
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: store.notes[row].title)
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
        loadNote(at: table.selectedRow)
    }

    private func selectNote(at row: Int) {
        guard store.notes.indices.contains(row) else { return }
        loadingNote = true
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        loadingNote = false
        loadNote(at: row)
    }

    private func loadNote(at row: Int) {
        guard store.notes.indices.contains(row) else { return }
        let note = store.notes[row]
        guard selectedID != note.id else { return }
        loadingNote = true
        selectedID = note.id
        editor.string = note.text
        editor.undoManager?.removeAllActions()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
        loadingNote = false
    }

    @objc func newNote(_ sender: Any?) {
        if !saveNotes() { return }
        store.createNote()
        loadingNote = true
        table.reloadData()
        loadingNote = false
        selectNote(at: 0)
        _ = saveNotes()
        window.makeFirstResponder(editor)
    }

    func textDidChange(_ notification: Notification) {
        guard !loadingNote, let id = selectedID else { return }
        store.update(id: id, text: editor.string)
        if let row = store.notes.firstIndex(where: { $0.id == id }),
           let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView {
            cell.textField?.stringValue = store.notes[row].title
        }
        _ = saveNotes()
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
