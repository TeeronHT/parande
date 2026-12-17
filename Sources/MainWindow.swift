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
        window.minSize = NSSize(width: 600, height: 400)
        window.isReleasedWhenClosed = false
        window.delegate = self
        buildInterface()
        window.center()
        table.reloadData()
        selectNote(at: 0)
        window.makeFirstResponder(editor)
    }

    private func buildInterface() {
        let root = NSView()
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
        for view in [newButton, status, horizontal, sidebar, vertical, writing] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            newButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            newButton.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            newButton.heightAnchor.constraint(equalToConstant: 30),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            status.leadingAnchor.constraint(greaterThanOrEqualTo: newButton.trailingAnchor, constant: 12),
            status.centerYAnchor.constraint(equalTo: newButton.centerYAnchor),
            horizontal.topAnchor.constraint(equalTo: newButton.bottomAnchor, constant: 8),
            horizontal.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            horizontal.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            horizontal.heightAnchor.constraint(equalToConstant: 1),
            sidebar.topAnchor.constraint(equalTo: horizontal.bottomAnchor),
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 225),
            vertical.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            vertical.widthAnchor.constraint(equalToConstant: 1),
            vertical.topAnchor.constraint(equalTo: sidebar.topAnchor),
            vertical.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            writing.leadingAnchor.constraint(equalTo: vertical.trailingAnchor),
            writing.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            writing.topAnchor.constraint(equalTo: sidebar.topAnchor),
            writing.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor)
        ])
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
