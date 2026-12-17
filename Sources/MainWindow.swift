import AppKit
import QuartzCore

// Keep pasted content within the supported formatting model (no attachments,
// arbitrary fonts, colors or sizes). Rich formatting can be applied in Yadegar.
@MainActor
private final class NoteTextView: NSTextView {
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}

// The palette affects the window, navigation, editor and selections, not note data.
private struct NotebookPalette {
    let chrome: NSColor
    let navigation: NSColor
    let paper: NSColor
    let strip: NSColor
    let selection: NSColor
    let accent: NSColor

    private static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    init(_ chrome: UInt32, _ navigation: UInt32, _ paper: UInt32,
         _ strip: UInt32, _ selection: UInt32, _ accent: UInt32) {
        self.chrome = Self.color(chrome); self.navigation = Self.color(navigation)
        self.paper = Self.color(paper); self.strip = Self.color(strip)
        self.selection = Self.color(selection); self.accent = Self.color(accent)
    }
}

private enum NotebookTheme: String, CaseIterable {
    case violet = "Violet", graphite = "Graphite", ocean = "Ocean", forest = "Forest"

    var palette: NotebookPalette {
        switch self {
        case .violet: return NotebookPalette(0x30283D, 0x272132, 0x211C2B, 0x533C71, 0x594375, 0xD8C5F5)
        case .graphite: return NotebookPalette(0x303030, 0x292929, 0x202020, 0x414141, 0x494949, 0xE2E2E2)
        case .ocean: return NotebookPalette(0x243343, 0x202D3B, 0x19232F, 0x31536F, 0x3D5874, 0xBEDDF5)
        case .forest: return NotebookPalette(0x29382F, 0x222F28, 0x1B2820, 0x3B5945, 0x42644E, 0xC5E4CC)
        }
    }
}

@MainActor
private final class NotebookRowView: NSTableRowView {
    var selectionColor: NSColor = .selectedContentBackgroundColor

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let color = isEmphasized ? selectionColor : selectionColor.withAlphaComponent(0.65)
        color.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 2), xRadius: 5, yRadius: 5).fill()
    }
}

@MainActor
final class MainWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSWindowDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    let window: NSWindow
    private let store: NoteStore
    private let table = NSTableView()
    private let editor = NoteTextView()
    private let search = NSSearchField()
    private let folderTable = NSTableView()
    private let folderScroll = NSScrollView()
    private let folderDivider = NSBox()
    private let purgeButton = NSButton(title: "Delete…", target: nil, action: nil)
    private let emptyTrashButton = NSButton(title: "Empty Trash…", target: nil, action: nil)
    private let navigationBar = NSView()
    private var theme = NotebookTheme.violet
    private let themeKey = "notebookTheme"
    private var saveFailed = false
    private let sidebar = NSScrollView()
    private let writing = NSScrollView()
    private let vertical = NSBox()
    private let status = NSTextField(labelWithString: "")
    private let trashAction = NSButton(title: "Move to Trash", target: nil, action: nil)
    private let focusButton = NSButton(title: "−", target: nil, action: nil)
    private let folderButton = NSButton(title: "+", target: nil, action: nil)
    private var formatButtons: [NSButton] = []
    private enum Scope: Equatable { case all, folder(UUID), trash }
    private var scope: Scope = .all
    private var scopes: [Scope] = []
    private var showingTrash: Bool { scope == .trash }
    private var focused = false
    private var selectedID: UUID?
    private var loadingNote = false
    private var visibleNotes: [Note] = []
    private var fontSize: CGFloat = 22
    private let fontSizeKey = "editorFontSize"
    private let folderWidth: CGFloat = 175
    private let sidebarWidth: CGFloat = 245
    private var navigationWidth: CGFloat { folderWidth + sidebarWidth + 2 }
    private let toolbarHeight: CGFloat = 47
    private let navigationBarHeight: CGFloat = 22
    private enum Format { case bold, italic, underline }

    init(store: NoteStore) {
        self.store = store
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Yadegar"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.delegate = self
        let savedSize = UserDefaults.standard.double(forKey: fontSizeKey)
        if savedSize >= 16 && savedSize <= 44 { fontSize = CGFloat(savedSize) }
        if let value = UserDefaults.standard.string(forKey: themeKey),
           let storedTheme = NotebookTheme(rawValue: value) { theme = storedTheme }
        buildInterface()
        applyTheme()
        window.contentMinSize = NSSize(width: 850, height: 400)
        window.setContentSize(NSSize(width: 1000, height: 650))
        window.center()
        refreshScopes()
        refreshNotes(preferredID: nil)
        window.makeFirstResponder(editor)
    }

    private func button(_ title: String, _ action: Selector, hint: String? = nil) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        style(button, hint: hint)
        return button
    }

    private func style(_ button: NSButton, hint: String? = nil) {
        button.bezelStyle = .rounded
        button.font = .systemFont(ofSize: 14)
        if let hint = hint { button.toolTip = hint; button.setAccessibilityLabel(hint) }
    }

    private func buildInterface() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 650))
        root.autoresizesSubviews = true
        window.contentView = root
        let newButton = button("New Note", #selector(newNote(_:)))
        let smaller = button("A−", #selector(smallerText(_:)), hint: "Decrease text size")
        let larger = button("A+", #selector(largerText(_:)), hint: "Increase text size")
        let bold = button("B", #selector(boldText(_:)), hint: "Bold")
        bold.font = .boldSystemFont(ofSize: 14)
        let italic = button("I", #selector(italicText(_:)), hint: "Italic")
        italic.font = NSFontManager.shared.convert(.systemFont(ofSize: 14), toHaveTrait: .italicFontMask)
        let underline = button("U", #selector(underlineText(_:)), hint: "Underline")
        underline.attributedTitle = NSAttributedString(string: "U", attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue])
        formatButtons = [smaller, larger, bold, italic, underline]
        trashAction.target = self; trashAction.action = #selector(changeTrashState(_:)); style(trashAction)
        focusButton.target = self; focusButton.action = #selector(toggleFocus(_:))
        focusButton.isBordered = false
        focusButton.font = .systemFont(ofSize: 15, weight: .semibold)
        focusButton.toolTip = "Hide folders and notes"
        focusButton.setAccessibilityLabel("Hide folders and notes")
        folderButton.target = self; folderButton.action = #selector(newFolder(_:)); style(folderButton, hint: "New folder")
        status.stringValue = "Saved"
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.alignment = .right
        status.lineBreakMode = .byTruncatingTail

        purgeButton.target = self; purgeButton.action = #selector(deletePermanently(_:)); style(purgeButton, hint: "Permanently delete selected note")
        emptyTrashButton.target = self; emptyTrashButton.action = #selector(emptyTrash(_:))
        style(emptyTrashButton, hint: "Permanently delete all notes in Trash")
        folderScroll.hasVerticalScroller = true; folderScroll.autohidesScrollers = true
        folderScroll.documentView = folderTable
        folderTable.headerView = nil; folderTable.rowHeight = 33
        folderTable.allowsEmptySelection = false
        folderTable.backgroundColor = .controlBackgroundColor
        folderTable.setAccessibilityLabel("Folders")
        let folderColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("folder"))
        folderColumn.resizingMask = .autoresizingMask
        folderTable.addTableColumn(folderColumn)
        folderTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        folderTable.dataSource = self; folderTable.delegate = self
        search.placeholderString = "Search notes"
        search.font = .systemFont(ofSize: 14)
        search.sendsSearchStringImmediately = true
        search.delegate = self; search.target = self; search.action = #selector(searchChanged(_:))
        sidebar.hasVerticalScroller = true; sidebar.autohidesScrollers = true
        sidebar.documentView = table
        table.headerView = nil; table.rowHeight = 42
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .controlBackgroundColor
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self; table.delegate = self
        table.target = self; table.doubleAction = #selector(renameNote(_:))

        writing.hasVerticalScroller = true; writing.autohidesScrollers = true
        writing.borderType = .noBorder; writing.documentView = editor
        editor.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 25, height: 22)
        editor.isRichText = true; editor.importsGraphics = false; editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = .systemFont(ofSize: fontSize); editor.textColor = .textColor
        editor.backgroundColor = .textBackgroundColor
        editor.defaultParagraphStyle = naturalParagraph()
        editor.typingAttributes = attributes()
        editor.delegate = self

        let height = root.bounds.height, width = root.bounds.width
        // Two note actions on the left. Text controls stay anchored to the right.
        let leftControls: [(NSButton, CGFloat, CGFloat)] = [(newButton, 12, 100), (trashAction, 120, 125)]
        for (control, x, w) in leftControls {
            control.frame = NSRect(x: x, y: height - 38, width: w, height: 30)
            control.autoresizingMask = [.maxXMargin, .minYMargin]
        }
        var rightEdge = width - 12
        for (control, w) in [(underline, CGFloat(34)), (italic, 34), (bold, 34), (larger, 43), (smaller, 43)] {
            control.frame = NSRect(x: rightEdge - w, y: height - 38, width: w, height: 30)
            control.autoresizingMask = [.minXMargin, .minYMargin]
            rightEdge -= w + 4
        }
        status.frame = NSRect(x: rightEdge - 164, y: height - 31, width: 158, height: 20)
        status.autoresizingMask = [.minXMargin, .minYMargin]
        navigationBar.frame = NSRect(x: 0, y: height - toolbarHeight - navigationBarHeight,
                                     width: width, height: navigationBarHeight)
        navigationBar.autoresizingMask = [.width, .minYMargin]
        focusButton.frame = NSRect(x: 8, y: 0, width: 30, height: navigationBarHeight)
        navigationBar.addSubview(focusButton)
        folderDivider.boxType = .separator; vertical.boxType = .separator
        folderButton.title = "+ Folder"
        for view in [folderButton, search, folderScroll, folderDivider, sidebar, vertical, writing, purgeButton, emptyTrashButton] as [NSView] {
            // Body frames are managed together, so the Trash footer and focus mode
            // cannot compete with the native autoresizing masks.
            view.autoresizingMask = []
        }
        let views: [NSView] = leftControls.map { $0.0 as NSView } + formatButtons.map { $0 as NSView }
            + [status, navigationBar, folderButton, folderScroll, folderDivider, search, sidebar, vertical, writing, purgeButton, emptyTrashButton]
        for view in views { view.translatesAutoresizingMaskIntoConstraints = true; root.addSubview(view) }
        layoutBody()
        folderTable.frame = NSRect(origin: .zero, size: folderScroll.contentSize)
        folderTable.autoresizingMask = [.width]; folderColumn.width = folderScroll.contentSize.width
        table.frame = NSRect(origin: .zero, size: sidebar.contentSize)
        table.autoresizingMask = [.width]; column.width = sidebar.contentSize.width
        editor.frame = NSRect(origin: .zero, size: writing.contentSize)
    }

    private func layoutBody() {
        guard let root = window.contentView else { return }
        let height = max(0, root.bounds.height - toolbarHeight - navigationBarHeight)
        let footer: CGFloat = showingTrash ? 38 : 0
        func place(_ view: NSView, _ rect: NSRect) {
            if view.frame != rect { view.frame = rect }
        }
        place(folderButton, NSRect(x: 10, y: height - 34, width: folderWidth - 20, height: 26))
        place(search, NSRect(x: folderWidth + 11, y: height - 34, width: sidebarWidth - 20, height: 26))
        place(folderScroll, NSRect(x: 0, y: 0, width: folderWidth, height: max(0, height - 42)))
        place(folderDivider, NSRect(x: folderWidth, y: 0, width: 1, height: height))
        place(sidebar, NSRect(x: folderWidth + 1, y: footer, width: sidebarWidth, height: max(0, height - 42 - footer)))
        place(vertical, NSRect(x: folderWidth + sidebarWidth + 1, y: 0, width: 1, height: height))
        let x: CGFloat = focused ? 0 : navigationWidth
        place(writing, NSRect(x: x, y: 0, width: max(0, root.bounds.width - x), height: height))
        place(purgeButton, NSRect(x: folderWidth + 8, y: 6, width: 105, height: 26))
        place(emptyTrashButton, NSRect(x: folderWidth + 119, y: 6, width: sidebarWidth - 126, height: 26))
    }

    func windowDidResize(_ notification: Notification) { layoutBody() }

    private func paint(_ view: NSView, _ color: NSColor) {
        view.wantsLayer = true
        view.layer?.backgroundColor = color.cgColor
    }

    private func applyTheme() {
        let palette = theme.palette
        window.backgroundColor = palette.chrome
        if let root = window.contentView { paint(root, palette.chrome) }
        paint(navigationBar, palette.strip)
        for scroll in [folderScroll, sidebar] {
            scroll.drawsBackground = true; scroll.backgroundColor = palette.navigation
        }
        folderTable.backgroundColor = palette.navigation
        table.backgroundColor = palette.navigation
        writing.drawsBackground = true; writing.backgroundColor = palette.paper
        editor.backgroundColor = palette.paper
        editor.insertionPointColor = palette.accent
        editor.selectedTextAttributes = [.backgroundColor: palette.selection, .foregroundColor: NSColor.textColor]
        updateFocusGlyph()
        // Change only row decoration; do not reload the editor or its undo state.
        for list in [folderTable, table] {
            list.enumerateAvailableRowViews { row, _ in
                if let row = row as? NotebookRowView {
                    row.selectionColor = palette.selection; row.needsDisplay = true
                }
            }
        }
    }

    private func updateFocusGlyph() {
        let glyph = focused ? "+" : "−"
        focusButton.attributedTitle = NSAttributedString(string: glyph, attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: theme.palette.accent])
        focusButton.toolTip = focused ? "Show folders and notes" : "Hide folders and notes"
        focusButton.setAccessibilityLabel(focusButton.toolTip ?? "Toggle navigation")
    }

    @objc func changeTheme(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let selected = NotebookTheme(rawValue: name) else { return }
        theme = selected
        UserDefaults.standard.set(name, forKey: themeKey)
        applyTheme()
    }

    func makeThemeMenu() -> NSMenu {
        let menu = NSMenu(title: "Theme")
        for theme in NotebookTheme.allCases {
            let item = menu.addItem(withTitle: theme.rawValue, action: #selector(changeTheme(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = theme.rawValue
        }
        return menu
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = NotebookRowView()
        view.selectionColor = theme.palette.selection
        return view
    }

    private func naturalParagraph() -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .natural; paragraph.baseWritingDirection = .natural
        return paragraph
    }

    private func attributes(bold: Bool = false, italic: Bool = false, underline: Bool = false) -> [NSAttributedString.Key: Any] {
        var font = bold ? NSFont.boldSystemFont(ofSize: fontSize) : NSFont.systemFont(ofSize: fontSize)
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return [.font: font, .foregroundColor: NSColor.textColor,
                .paragraphStyle: naturalParagraph(), .underlineStyle: underline ? NSUnderlineStyle.single.rawValue : 0]
    }

    private func traits(_ attrs: [NSAttributedString.Key: Any]) -> (Bool, Bool, Bool) {
        let font = attrs[.font] as? NSFont ?? .systemFont(ofSize: fontSize)
        let mask = NSFontManager.shared.traits(of: font)
        return (mask.contains(.boldFontMask), mask.contains(.italicFontMask), (attrs[.underlineStyle] as? Int ?? 0) != 0)
    }

    private func styledText(_ note: Note) -> NSAttributedString {
        let text = NSMutableAttributedString(string: note.text, attributes: attributes())
        for run in note.styles ?? [] {
            text.addAttributes(attributes(bold: run.bold, italic: run.italic, underline: run.underline),
                range: NSRange(location: run.location, length: run.length))
        }
        return text
    }

    private func extractStyles() -> [TextStyleRun] {
        guard let storage = editor.textStorage else { return [] }
        var runs: [TextStyleRun] = []
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, range, _ in
            let (b, i, u) = self.traits(attrs)
            guard b || i || u else { return }
            if let last = runs.last, last.location + last.length == range.location,
               last.bold == b, last.italic == i, last.underline == u {
                runs[runs.count - 1] = TextStyleRun(location: last.location, length: last.length + range.length, bold: b, italic: i, underline: u)
            } else { runs.append(TextStyleRun(location: range.location, length: range.length, bold: b, italic: i, underline: u)) }
        }
        return runs
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === folderTable ? scopes.count : visibleNotes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === folderTable {
            guard scopes.indices.contains(row) else { return nil }
            let name: String, symbol: String
            switch scopes[row] {
            case .all: name = "All Notes"; symbol = "note.text"
            case .trash: name = "Trash"; symbol = "trash"
            case .folder(let id): name = store.folders.first { $0.id == id }?.name ?? ""; symbol = "folder"
            }
            let cell = NSTableCellView()
            let image = NSImageView()
            image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            image.contentTintColor = .secondaryLabelColor
            let label = NSTextField(labelWithString: name)
            label.font = .systemFont(ofSize: 14); label.lineBreakMode = .byTruncatingTail
            for view in [image, label] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(view) }
            cell.textField = label
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 17), image.heightAnchor.constraint(equalToConstant: 17),
                label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }
        guard visibleNotes.indices.contains(row) else { return nil }
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: visibleNotes[row].title)
        label.font = .systemFont(ofSize: 15); label.alignment = .natural; label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label); cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !loadingNote else { return }
        if let source = notification.object as? NSTableView, source === folderTable {
            let row = folderTable.selectedRow
            guard scopes.indices.contains(row), saveNotes() else { refreshScopes(); return }
            scope = scopes[row]; search.stringValue = ""
            refreshNotes(preferredID: selectedID)
            return
        }
        let row = table.selectedRow
        guard saveNotes() else {
            if let id = selectedID, let old = visibleNotes.firstIndex(where: { $0.id == id }) { selectNote(at: old) }
            return
        }
        if row >= 0 { loadNote(at: row) } else { clearEditor() }
    }

    private func selectNote(at row: Int) {
        guard visibleNotes.indices.contains(row) else { return }
        loadingNote = true
        if table.selectedRow != row {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        loadingNote = false
        loadNote(at: row)
    }

    private func loadNote(at row: Int) {
        guard visibleNotes.indices.contains(row) else { return }
        let note = visibleNotes[row]
        guard selectedID != note.id else { updateControls(); return }
        loadingNote = true
        selectedID = note.id
        editor.isEditable = !showingTrash
        editor.textStorage?.setAttributedString(styledText(note))
        editor.undoManager?.removeAllActions()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.typingAttributes = attributes()
        editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
        loadingNote = false
        updateControls()
    }

    private func clearEditor() {
        loadingNote = true; selectedID = nil
        editor.string = ""; editor.undoManager?.removeAllActions(); editor.isEditable = false
        editor.typingAttributes = attributes()
        loadingNote = false; updateControls()
    }

    private func refreshScopes() {
        let previous = loadingNote
        loadingNote = true
        scopes = [.all] + store.folders.map { .folder($0.id) } + [.trash]
        folderTable.reloadData()
        folderTable.selectRowIndexes(IndexSet(integer: scopes.firstIndex(of: scope) ?? 0), byExtendingSelection: false)
        loadingNote = previous
    }

    private func refreshNotes(preferredID: UUID?, keepEditedMatch: Bool = false) {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let source: [Note]
        switch scope {
        case .all: source = store.notes
        case .folder(let id): source = store.notes.filter { $0.folderID == id }
        case .trash: source = store.trashedNotes
        }
        let newRows = source.filter { note in
            query.isEmpty || note.text.localizedCaseInsensitiveContains(query) || note.title.localizedCaseInsensitiveContains(query)
                || (keepEditedMatch && note.id == preferredID)
        }
        let sameOrder = newRows.map(\.id) == visibleNotes.map(\.id)
        visibleNotes = newRows
        loadingNote = true
        if sameOrder {
            for (row, note) in visibleNotes.enumerated() {
                (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView)?.textField?.stringValue = note.title
            }
        } else { table.reloadData() }
        loadingNote = false
        if let id = preferredID, let row = visibleNotes.firstIndex(where: { $0.id == id }) { selectNote(at: row) }
        else if !visibleNotes.isEmpty { selectNote(at: 0) }
        else { loadingNote = true; table.deselectAll(nil); loadingNote = false; clearEditor() }
        updateControls()
    }

    @objc func newNote(_ sender: Any?) {
        guard saveNotes() else { return }
        if showingTrash { scope = .all; refreshScopes() }
        let folderID: UUID?
        if case .folder(let id) = scope { folderID = id } else { folderID = nil }
        let id = store.createNote(folderID: folderID)
        search.stringValue = ""
        refreshNotes(preferredID: id)
        _ = saveNotes(); window.makeFirstResponder(editor)
    }

    func textDidChange(_ notification: Notification) {
        guard !loadingNote, !showingTrash, let id = selectedID else { return }
        normalizeDisplayFonts()
        _ = saveNotes()
        refreshNotes(preferredID: id, keepEditedMatch: true)
    }

    private func updateControls() {
        trashAction.title = showingTrash ? "Restore" : "Move to Trash"
        trashAction.isEnabled = selectedID != nil
        purgeButton.isHidden = !showingTrash || focused
        purgeButton.isEnabled = showingTrash && selectedID != nil
        emptyTrashButton.isHidden = !showingTrash || focused
        emptyTrashButton.isEnabled = !store.trashedNotes.isEmpty
        search.placeholderString = showingTrash ? "Search trash" : "Search notes"
        let editing = selectedID != nil && !showingTrash
        for button in formatButtons { button.isHidden = !editing; button.isEnabled = editing }
        status.isHidden = !editing && !saveFailed
        layoutBody()
    }

    @objc func changeTrashState(_ sender: Any?) {
        guard let id = selectedID, saveNotes() else { return }
        do {
            if showingTrash { try store.restore(id: id) } else { try store.moveToTrash(id: id) }
            search.stringValue = ""
            // Do not try to save the old editor into a newly restored note.
            selectedID = nil
            refreshNotes(preferredID: nil)
            _ = saveNotes()
        } catch { show(error) }
    }

    @objc func deletePermanently(_ sender: Any?) {
        guard showingTrash, let id = selectedID else { return }
        purge([id])
    }

    @objc func emptyTrash(_ sender: Any?) {
        purge(Set(store.trashedNotes.map(\.id)))
    }

    private func purge(_ ids: Set<UUID>) {
        guard !ids.isEmpty, saveNotes() else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = ids.count == 1 ? "Permanently delete this note?" : "Permanently delete \(ids.count) notes?"
        alert.informativeText = "These notes and their revisions in Yadegar’s local backups will be removed. This cannot be undone. External copies are not affected."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete Permanently")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do {
            try store.purgeTrash(ids: ids)
            clearEditor()
            refreshNotes(preferredID: nil)
            _ = saveNotes()
        } catch { show(error) }
    }

    private func prompt(title: String, detail: String = "", initial: String = "") -> String? {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = initial; alert.accessoryView = field
        alert.addButton(withTitle: "Save"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    @objc func newFolder(_ sender: Any?) {
        guard saveNotes(), let name = prompt(title: "New Folder") else { return }
        do {
            let id = try store.createFolder(name: name)
            scope = .folder(id); search.stringValue = ""; refreshScopes(); refreshNotes(preferredID: nil)
        } catch { show(error) }
    }

    @objc func renameFolder(_ sender: Any?) {
        guard case .folder(let id) = scope, let folder = store.folders.first(where: { $0.id == id }),
              saveNotes(), let name = prompt(title: "Rename Folder", initial: folder.name) else { return }
        do { try store.renameFolder(id: id, name: name); refreshScopes() } catch { show(error) }
    }

    @objc func renameNote(_ sender: Any?) {
        guard !showingTrash, let id = selectedID, let note = store.notes.first(where: { $0.id == id }),
              saveNotes(), let title = prompt(title: "Rename Note", detail: "Leave blank to use the first line of the note.", initial: note.title) else { return }
        do { try store.renameNote(id: id, title: title); refreshNotes(preferredID: id, keepEditedMatch: true) } catch { show(error) }
    }

    @objc func moveNote(_ sender: Any?) {
        guard !showingTrash, let id = selectedID, let note = store.notes.first(where: { $0.id == id }), saveNotes() else { return }
        let folders = store.folders
        let alert = NSAlert(); alert.messageText = "Move Note"; alert.informativeText = "Choose a folder."
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 28), pullsDown: false)
        picker.addItem(withTitle: "No Folder")
        for folder in folders { picker.addItem(withTitle: folder.name) }
        if let folderID = note.folderID, let index = folders.firstIndex(where: { $0.id == folderID }) { picker.selectItem(at: index + 1) }
        alert.accessoryView = picker; alert.addButton(withTitle: "Move"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let index = picker.indexOfSelectedItem
        guard index >= 0, index <= folders.count else { return }
        let destination: UUID? = index == 0 ? nil : folders[index - 1].id
        do {
            try store.moveNote(id: id, to: destination)
            scope = destination.map { .folder($0) } ?? .all
            search.stringValue = ""; refreshScopes(); refreshNotes(preferredID: id)
        } catch { show(error) }
    }

    @objc private func searchChanged(_ sender: Any?) {
        guard saveNotes() else { return }
        refreshNotes(preferredID: selectedID)
    }
    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSSearchField, field === search { searchChanged(field) }
    }
    @objc func findNotes(_ sender: Any?) {
        if focused { toggleFocus(nil) }
        window.makeFirstResponder(search)
    }

    @objc func toggleFocus(_ sender: Any?) {
        focused.toggle()
        for view in [sidebar, vertical, search, folderScroll, folderDivider, folderButton] as [NSView] { view.isHidden = focused }
        updateFocusGlyph()
        updateControls()
        window.makeFirstResponder(editor)
    }

    @objc func smallerText(_ sender: Any?) { changeFontSize(by: -2) }
    @objc func largerText(_ sender: Any?) { changeFontSize(by: 2) }
    private func changeFontSize(by delta: CGFloat) {
        let old = fontSize
        fontSize = max(16, min(44, fontSize + delta))
        guard fontSize != old else { return }
        normalizeDisplayFonts()
        UserDefaults.standard.set(Double(fontSize), forKey: fontSizeKey)
    }

    // A native undo can reinsert text carrying the former display font size.
    // Normalize sizes without changing stored formatting or creating undo steps.
    private func normalizeDisplayFonts() {
        let wasLoading = loadingNote
        loadingNote = true
        defer { loadingNote = wasLoading }
        if let storage = editor.textStorage {
            var replacements: [(NSRange, NSFont)] = []
            storage.enumerateAttribute(.font, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                let font = value as? NSFont ?? .systemFont(ofSize: self.fontSize)
                if value == nil || font.pointSize != self.fontSize {
                    replacements.append((range, NSFontManager.shared.convert(font, toSize: self.fontSize)))
                }
            }
            if !replacements.isEmpty {
                storage.beginEditing()
                for (range, font) in replacements { storage.addAttribute(.font, value: font, range: range) }
                storage.endEditing()
            }
        }
        let (b, i, u) = traits(editor.typingAttributes)
        if (editor.typingAttributes[.font] as? NSFont)?.pointSize != fontSize {
            editor.typingAttributes = attributes(bold: b, italic: i, underline: u)
        }
    }

    @objc func boldText(_ sender: Any?) { toggleFormat(.bold) }
    @objc func italicText(_ sender: Any?) { toggleFormat(.italic) }
    @objc func underlineText(_ sender: Any?) { toggleFormat(.underline) }
    private func has(_ format: Format, _ attrs: [NSAttributedString.Key: Any]) -> Bool {
        let (b, i, u) = traits(attrs)
        switch format { case .bold: return b; case .italic: return i; case .underline: return u }
    }
    private func applying(_ format: Format, enabled: Bool, to attrs: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var (b, i, u) = traits(attrs)
        switch format { case .bold: b = enabled; case .italic: i = enabled; case .underline: u = enabled }
        return attributes(bold: b, italic: i, underline: u)
    }
    private func toggleFormat(_ format: Format) {
        guard editor.isEditable, let storage = editor.textStorage else { return }
        let range = editor.selectedRange()
        window.makeFirstResponder(editor)
        if range.length == 0 {
            let attrs = editor.typingAttributes
            editor.typingAttributes = applying(format, enabled: !has(format, attrs), to: attrs)
            return
        }
        guard NSMaxRange(range) <= storage.length else { return }
        var allEnabled = true
        storage.enumerateAttributes(in: range) { attrs, _, _ in if !self.has(format, attrs) { allEnabled = false } }
        let before = storage.attributedSubstring(from: range)
        let after = NSMutableAttributedString(attributedString: before)
        var changes: [(NSRange, [NSAttributedString.Key: Any])] = []
        before.enumerateAttributes(in: NSRange(location: 0, length: before.length)) { attrs, part, _ in
            changes.append((part, self.applying(format, enabled: !allEnabled, to: attrs)))
        }
        for (part, attrs) in changes { after.addAttributes(attrs, range: part) }
        replaceFormatting(range: range, with: after)
    }
    private func replaceFormatting(range: NSRange, with replacement: NSAttributedString) {
        guard let storage = editor.textStorage, NSMaxRange(range) <= storage.length else { return }
        let old = storage.attributedSubstring(from: range)
        editor.breakUndoCoalescing()
        editor.undoManager?.registerUndo(withTarget: self) { target in target.replaceFormatting(range: range, with: old) }
        editor.undoManager?.setActionName("Formatting")
        storage.replaceCharacters(in: range, with: replacement)
        editor.setSelectedRange(range)
        editor.didChangeText()
    }

    private func show(_ error: Error) { NSAlert(error: error).runModal() }

    @discardableResult
    func saveNotes() -> Bool {
        do {
            if !loadingNote, !showingTrash, let id = selectedID {
                try store.update(id: id, text: editor.string, styles: extractStyles())
            }
            try store.save()
            saveFailed = false
            status.stringValue = "Saved"; status.textColor = .secondaryLabelColor; status.toolTip = nil
            status.isHidden = selectedID == nil || showingTrash
            return true
        } catch {
            saveFailed = true; status.isHidden = false
            status.stringValue = "Not saved — ⌘S"; status.textColor = .systemRed; status.toolTip = error.localizedDescription
            return false
        }
    }
    @objc func saveAction(_ sender: Any?) { _ = saveNotes() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { saveNotes() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(changeTheme(_:)):
            menuItem.state = (menuItem.representedObject as? String) == theme.rawValue ? .on : .off
            return true
        case #selector(renameNote(_:)), #selector(moveNote(_:)), #selector(boldText(_:)), #selector(italicText(_:)), #selector(underlineText(_:)), #selector(smallerText(_:)), #selector(largerText(_:)):
            return selectedID != nil && !showingTrash
        case #selector(renameFolder(_:)):
            if case .folder = scope { return true }; return false
        case #selector(deletePermanently(_:)):
            return showingTrash && selectedID != nil
        case #selector(emptyTrash(_:)):
            return !store.trashedNotes.isEmpty
        case #selector(changeTrashState(_:)):
            menuItem.title = showingTrash ? "Restore Note" : "Move Note to Trash"
            return selectedID != nil
        default: return true
        }
    }
}
