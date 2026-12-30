import AppKit

@MainActor
final class SearchPanel: NSObject, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    enum Mode: String {
        case find = "Find"
        case replace = "Find and Replace"
        case workspace = "Search Workspace"
        case quick = "Quick Open"
        var local: Bool { self == .find || self == .replace }
    }

    private unowned let owner: MainWindow
    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 580, height: 106), styleMask: [.titled, .closable, .utilityWindow],
        backing: .buffered, defer: false)
    private let query = NSTextField()
    private let replacement = NSTextField()
    private let status = NSTextField(labelWithString: "")
    private let matchCase = NSButton(checkboxWithTitle: "Match case", target: nil, action: nil)
    private let words = NSButton(checkboxWithTitle: "Whole words", target: nil, action: nil)
    private let regex = NSButton(checkboxWithTitle: "Regular expression", target: nil, action: nil)
    private let table = NSTableView()
    private let scroll = NSScrollView.workspaceScrollView()
    private let queue = OperationQueue()
    private var mode = Mode.find
    private(set) var rows: [SearchHit] = []
    private var generation = 0
    private(set) var matches: Matches?
    private var snapshot = ""
    private var savedFind = ""
    private var pendingDirection: Bool?
    private weak var marked: NoteTextView?

    init(owner: MainWindow) {
        self.owner = owner
        super.init()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = true
        panel.delegate = self
        panel.appearance = owner.window.appearance
        query.delegate = self
        replacement.delegate = self
        replacement.placeholderString = "Replace with"
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        for toggle in [matchCase, words, regex] {
            toggle.target = self
            toggle.action = #selector(changed)
        }
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
        column.width = 535
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 24
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(openResult)
        scroll.hasVerticalScroller = true
        scroll.documentView = table
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }

    func show(_ requested: Mode, direction: Bool? = nil) {
        if mode.local { savedFind = query.stringValue }
        mode = requested
        let h: CGFloat = mode == .quick ? 380 : mode == .workspace ? 410 : mode == .replace ? 138 : 106
        // AppKit resizes a newly installed content view to the previous window size.
        // Keep the requested dimensions independent of that view when switching modes.
        let size = NSSize(width: 580, height: h)
        let content = NSView(frame: NSRect(origin: .zero, size: size))
        func add(_ view: NSView, _ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat = 24) {
            view.frame = NSRect(x: x, y: h - top - height, width: width, height: height)
            content.addSubview(view)
        }
        panel.makeFirstResponder(nil)
        panel.title = requested.rawValue
        panel.setContentSize(size)
        panel.contentView = content
        if !mode.local { query.placeholderString = mode == .quick ? "File name or note title" : "Search files and notes" }
        query.stringValue = mode.local ? savedFind : ""
        let selection = owner.editor.selectedRange()
        if direction == nil && mode != .quick && selection.length > 0 && selection.length < 256 {
            let text = (owner.editor.string as NSString).substring(with: selection)
            if !text.contains(where: { $0.isNewline }) { query.stringValue = text }
        }
        add(query, 12, 12, mode.local ? 360 : 468)
        if mode.local {
            add(button("Previous", #selector(previous)), 378, 9, 96, 30)
            add(button("Next", #selector(next)), 476, 9, 94, 30)
        } else {
            add(button("Open", #selector(openResult)), 482, 9, 88, 30)
        }
        if mode == .replace {
            add(replacement, 12, 44, 360)
            add(button("Replace", #selector(replaceOne)), 378, 41, 96, 30)
            add(button("Replace All", #selector(replaceAll)), 476, 41, 94, 30)
        }
        if mode != .quick {
            let y: CGFloat = mode == .replace ? 74 : 42
            add(matchCase, 12, y, 115)
            add(words, 138, y, 132)
            add(regex, 282, y, 195)
        }
        if !mode.local { add(scroll, 12, mode == .quick ? 44 : 74, 556, 300) }
        add(status, 12, h - 30, 556, 21)
        let frame = owner.window.frame
        var target = panel.frame
        target.origin = NSPoint(x: frame.midX - target.width / 2, y: frame.maxY - 65 - target.height)
        if let screen = owner.window.screen {
            let visible = screen.visibleFrame
            target.origin.x = max(visible.minX, min(target.minX, visible.maxX - target.width))
            target.origin.y = max(visible.minY, min(target.minY, visible.maxY - target.height))
        }
        panel.setFrame(target, display: true)
        panel.initialFirstResponder = query
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(query)
        query.selectText(nil)
        changed()
        pendingDirection = direction
    }

    private func clear() {
        generation += 1
        queue.cancelAllOperations()
        matches = nil
        snapshot = ""
        marked?.markSearchResults([])
        marked = nil
        pendingDirection = nil
        rows = []
        table.reloadData()
    }

    func dismiss() {
        if panel.isVisible { panel.close() }
    }

    func windowWillClose(_ notification: Notification) { clear() }

    func documentChanged() {
        guard panel.isVisible, mode.local else { return }
        changed()
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSTextField === query { changed() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): panel.close()
        case #selector(NSResponder.insertNewline(_:)):
            if control === replacement {
                replaceOne()
            } else if mode.local {
                step(backwards: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
            } else {
                openResult()
            }
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard !mode.local, !rows.isEmpty else { return false }
            let delta = command == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            let row = min(rows.count - 1, max(0, table.selectedRow + delta))
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        default: return false
        }
        return true
    }

    @objc private func changed() {
        clear()
        let token = generation
        let quick = mode == .quick
        let local = mode.local
        if local {
            let name = owner.activeFile?.lastPathComponent ?? "this note"
            query.placeholderString = owner.hasDocument ? "Find in " + name : "No open document"
            panel.title = owner.hasDocument ? mode.rawValue + " — " + name : mode.rawValue
        }
        let request = SearchQuery(
            text: query.stringValue, matchCase: !quick && matchCase.state == .on,
            wholeWord: !quick && words.state == .on, regex: !quick && regex.state == .on)
        guard quick || !request.text.isEmpty else {
            status.stringValue = ""
            return
        }
        guard !local || owner.hasDocument else {
            status.stringValue = "No open document"
            return
        }
        let text = local ? owner.editor.string : ""
        var scope: WorkspaceSearch?
        if !local {
            var notes = owner.store.notes
            if let id = owner.selectedID, let index = notes.firstIndex(where: { $0.id == id }) {
                notes[index].text = owner.editor.string
            }
            let buffers = owner.workspace.files.mapValues(\.text)
            var roots = owner.workspace.state.roots
            for tab in owner.openTabs {
                if case .file(let url) = tab, buffers[url] == nil { roots.append(url) }
            }
            scope = WorkspaceSearch(
                roots: roots, notes: notes, buffers: buffers,
                fs: owner.fileSystem, exclusions: owner.searchExclusions)
        }
        status.stringValue = "Searching…"
        let operation = BlockOperation()
        let workspace = scope
        operation.addExecutionBlock { [weak operation, weak self] in
            let cancelled = { [weak operation] in operation?.isCancelled != false }
            Thread.sleep(forTimeInterval: 0.10)
            guard !cancelled() else { return }
            do {
                let hits = local ? try request.find(in: text, cancelled: cancelled) : nil
                let files = try workspace?.run(request, namesOnly: quick, cancelled: cancelled)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.generation == token else { return }
                    if let hits = hits { self.display(hits, source: text) }
                    if let files = files { self.display(files) }
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.generation == token else { return }
                    self.status.stringValue = "Invalid search expression"
                }
            }
        }
        queue.addOperation(operation)
    }

    private func display(_ hits: Matches, source: String) {
        guard source.utf8.elementsEqual(owner.editor.string.utf8) else {
            changed()
            return
        }
        matches = hits
        snapshot = source
        marked = owner.editor
        owner.editor.markSearchResults(hits.hits.map(\.range))
        let count = hits.hits.count
        status.stringValue = hits.incomplete ? "Search incomplete" : (count == 1 ? "1 match" : "\(count) matches")
        if let backwards = pendingDirection {
            pendingDirection = nil
            step(backwards: backwards)
        }
    }

    private func display(_ result: SearchResults) {
        rows = result.rows
        table.reloadData()
        if !rows.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
        status.stringValue =
            "\(rows.count) results" + (result.limited ? " · limited" : "")
            + (result.skipped > 0 ? " · \(result.skipped) unreadable or unsupported" : "")
    }

    func step(backwards: Bool) {
        guard panel.isVisible && mode.local else {
            show(.find, direction: backwards)
            return
        }
        guard let matches = matches else {
            pendingDirection = backwards
            return
        }
        guard let i = matches.index(from: owner.editor.selectedRange(), backwards: backwards) else { return }
        owner.selectMatch(matches.hits[i].range)
        status.stringValue = "\(i + 1) of \(matches.hits.count)" + (matches.incomplete ? " · limited" : "")
    }

    @objc private func previous() { step(backwards: true) }
    @objc private func next() { step(backwards: false) }
    @objc private func replaceOne() { replace(all: false) }
    @objc private func replaceAll() { replace(all: true) }

    private func replace(all: Bool) {
        let view = owner.editor
        guard view === marked, view.isEditable, !view.hasMarkedText(), let matches = matches,
            snapshot.utf8.elementsEqual(view.string.utf8), let storage = view.textStorage,
            let i = matches.index(from: view.selectedRange(), includeCurrent: true)
        else {
            NSSound.beep()
            return
        }
        guard let edit = matches.replacement(in: storage, template: replacement.stringValue, only: all ? nil : i) else {
            status.stringValue = "Replacement too large, invalid or search incomplete"
            return
        }
        view.applyReplacement(edit)
        changed()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        let path: String
        switch item.ref {
        case .file(let url): path = owner.relativePath(url)
        case .note: path = "Notes / " + item.title
        }
        let label = NSTextField(labelWithString: "")
        if let line = item.line {
            let first = row == 0 || rows[row - 1].ref != item.ref
            label.stringValue = (first ? path : "    ") + "   \(line)    " + item.preview
        } else {
            label.stringValue = path
        }
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = path
        return label
    }

    @objc private func openResult() {
        guard rows.indices.contains(table.selectedRow) else { return }
        let item = rows[table.selectedRow]
        owner.activateTab(item.ref)
        guard owner.activeReference == item.ref else { return }
        if let range = item.range, let match = item.matched {
            let source = owner.editor.string as NSString
            guard CodeEditing.valid(range, in: source), source.substring(with: range).utf8.elementsEqual(match.utf8)
            else {
                changed()
                return
            }
            owner.selectMatch(range)
        }
        if mode == .quick { panel.close() }
        owner.window.makeKeyAndOrderFront(nil)
        owner.window.makeFirstResponder(owner.editor)
    }
}
