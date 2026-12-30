import AppKit

@MainActor
final class NotebookRowView: NSTableRowView {
    var selectionColor: NSColor = .selectedContentBackgroundColor

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        selectionColor.setFill()
        NSBezierPath(rect: bounds).fill()
    }
}

@MainActor
final class ExplorerTableView: NSTableView {
    var onContextClick: ((Int) -> Void)?

    override func rightMouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        if index >= 0, let handler = onContextClick { handler(index) } else { super.rightMouseDown(with: event) }
    }
}

@MainActor
extension MainWindow {
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = NotebookRowView()
        view.selectionColor = theme.palette.selection
        return view
    }

    func children(of parent: Scope) -> [Note] {
        switch parent {
        case .folder(let id): return store.notes.filter { $0.folderID == id }
        case .trash: return store.trashedNotes
        }
    }

    func title(of parent: Scope) -> String {
        switch parent {
        case .folder(let id): return store.folders.first { $0.id == id }?.name ?? ""
        case .trash: return "Trash"
        }
    }

    func note(for id: UUID, in parent: Scope) -> Note? {
        children(of: parent).first { $0.id == id }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let cell = NSTableCellView()
        let name: String
        let symbol: String
        let indent: CGFloat
        // Reserve the same disclosure slot for folders and files. Every level
        // moves by one constant step; the outer padding matches the header.
        let depth = min(rowDepths[row], 10)
        let base = CGFloat(4) + CGFloat(depth) * treeIndent
        // Subtle indentation guides, behind the disclosure and label.
        for level in 0..<depth {
            let guide = NSView()
            guide.identifier = NSUserInterfaceItemIdentifier("indentGuide")
            guide.translatesAutoresizingMaskIntoConstraints = false
            paint(guide, theme.palette.strip.withAlphaComponent(0.75))
            cell.addSubview(guide)
            NSLayoutConstraint.activate([
                guide.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 11 + CGFloat(level) * treeIndent),
                guide.topAnchor.constraint(equalTo: cell.topAnchor),
                guide.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
                guide.widthAnchor.constraint(equalToConstant: 1),
            ])
        }
        switch rows[row] {
        case .folder(let parent):
            name = title(of: parent)
            indent = base + 16
            symbol = parent == .trash ? "trash" : "folder"
            let disclosure = NSButton(title: "", target: self, action: #selector(toggleDisclosure(_:)))
            let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let open = query.isEmpty ? expanded.contains(parent) : (parent == .trash) == showingTrash
            disclosure.image = symbolImage(open ? "chevron.down" : "chevron.right", size: 10, weight: .semibold)
            disclosure.imagePosition = .imageOnly
            disclosure.isBordered = false
            disclosure.contentTintColor = .secondaryLabelColor
            disclosure.tag = row
            disclosure.setAccessibilityLabel((open ? "Collapse " : "Expand ") + name)
            disclosure.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(disclosure)
            NSLayoutConstraint.activate([
                disclosure.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: base),
                disclosure.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                disclosure.widthAnchor.constraint(equalToConstant: 16),
                disclosure.heightAnchor.constraint(equalToConstant: 26),
            ])
        case .note(let id, _):
            name = noteTitles[id] ?? ""
            symbol = noteKinds[id] == .plainText ? "doc" : "doc.text"
            indent = base + 16
        case .disk(let url, let directory):
            name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
            symbol = directory ? "folder" : "doc"
            indent = base + 16
            if directory {
                let disclosure = NSButton(title: "", target: self, action: #selector(toggleDisclosure(_:)))
                let open = workspace.state.expandedDirectories.contains(url)
                disclosure.image = symbolImage(open ? "chevron.down" : "chevron.right", size: 10, weight: .semibold)
                disclosure.imagePosition = .imageOnly
                disclosure.isBordered = false
                disclosure.contentTintColor = .secondaryLabelColor
                disclosure.tag = row
                disclosure.setAccessibilityLabel((open ? "Collapse " : "Expand ") + name)
                disclosure.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(disclosure)
                NSLayoutConstraint.activate([
                    disclosure.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: base),
                    disclosure.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    disclosure.widthAnchor.constraint(equalToConstant: 16),
                    disclosure.heightAnchor.constraint(equalToConstant: 26),
                ])
            }
        }
        let image = NSImageView()
        image.image = symbolImage(symbol, size: 14, weight: .regular)
        image.imageScaling = .scaleProportionallyDown
        image.contentTintColor = .secondaryLabelColor
        if case .disk(let url, false) = rows[row] {
            let glyph = fileGlyph(url)
            image.image = glyph.0
            image.contentTintColor = glyph.1
        }
        let label = NSTextField(labelWithString: name)
        if case .disk(let url, _) = rows[row] {
            label.toolTip = url.path
            cell.toolTip = url.path
        } else {
            label.toolTip = "Managed notebook · " + name
        }
        label.font = .systemFont(ofSize: 13, weight: depth == 0 ? .medium : .regular)
        label.lineBreakMode = .byTruncatingTail
        for view in [image, label] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        cell.textField = label
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: indent),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 16), image.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: controlGap),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -edgeInset),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func expandPath(_ target: Scope) {
        expanded.insert(target)
        if case .folder(let id) = target {
            for folder in store.folderPath(id: id) { expanded.insert(.folder(folder.id)) }
        }
    }

    func isInside(_ target: Scope, ancestor: Scope) -> Bool {
        if target == ancestor { return true }
        guard case .folder(let id) = target, case .folder(let parentID) = ancestor else { return false }
        return store.folderPath(id: id).contains { $0.id == parentID }
    }

    @objc func toggleDisclosure(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag), saveNotes() else { return }
        if case .disk(let url, true) = rows[sender.tag] {
            if workspace.state.expandedDirectories.contains(url) {
                workspace.state.expandedDirectories.remove(url)
            } else {
                workspace.state.expandedDirectories.insert(url)
                workspace.invalidateDirectories()
            }
            refreshNotes(preferredID: selectedID)
            return
        }
        guard case .folder(let parent) = rows[sender.tag] else { return }
        // Search temporarily expands matching groups. Leave search to collapse one.
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let wasOpen = query.isEmpty ? expanded.contains(parent) : (parent == .trash) == showingTrash
        search.stringValue = ""
        if wasOpen {
            expanded.remove(parent)
            if diskSelection == nil && activeFile == nil && isInside(scope, ancestor: parent) {
                scope = parent
                clearEditor()
            }
        } else {
            expandPath(parent)
        }
        refreshNotes(preferredID: selectedID)
    }

    @objc func showExplorerMenu(_ sender: Any?) {
        openExplorerMenu(at: table.clickedRow)
    }

    func openExplorerMenu(at index: Int) {
        guard rows.indices.contains(index), saveNotes() else { return }
        let item = rows[index]
        if case .disk(let url, let directory) = item {
            showDiskMenu(url: url, directory: directory, row: index)
            return
        }
        // Resolve the clicked identity before selection can expand/reload the tree.
        if table.selectedRow != index {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
        }
        switch item {
        case .folder(.folder(let id)):
            guard scope == .folder(id), selectedID == nil else { return }
            add("New Note", #selector(newNote(_:)))
            add("New Text File on Disk…", #selector(newTextFile(_:)))
            add("New Subfolder…", #selector(newSubfolder(_:)))
            menu.addItem(.separator())
            if id != store.defaultFolderID {
                add("Rename…", #selector(renameFolder(_:)))
                add("Move Folder…", #selector(moveFolder(_:)))
                menu.addItem(.separator())
                add("Delete Folder…", #selector(deleteFolder(_:)))
            }
        case .folder(.trash), .disk: return
        case .note(let id, let parent):
            guard selectedID == id, scope == parent else { return }
            if parent == .trash {
                add("Restore", #selector(changeTrashState(_:)))
                add("Delete Permanently…", #selector(deletePermanently(_:)))
            } else {
                add("Rename…", #selector(renameNote(_:)))
                add("Move to Folder…", #selector(moveNote(_:)))
                menu.addItem(.separator())
                add("Move to Trash", #selector(changeTrashState(_:)))
            }
        }
        guard let currentRow = rows.firstIndex(of: item) else { return }
        let rect = table.rect(ofRow: currentRow)
        menu.popUp(positioning: nil, at: NSPoint(x: 24, y: rect.maxY), in: table)
    }

    @objc func toggleTrash(_ sender: Any?) {
        guard saveNotes() else { return }
        if focused { toggleFocus(nil) }
        let wasTrash = showingTrash
        if !wasTrash {
            lastFolder = scope
            lastNoteID = selectedID
            lastActiveReference = activeReference
        }
        clearEditor()
        search.stringValue = ""
        if wasTrash {
            scope = lastFolder ?? .folder(store.defaultFolderID)
            expandPath(scope)
            refreshNotes(preferredID: lastNoteID)
            if let ref = lastActiveReference, case .file = ref { activateTab(ref) }
        } else {
            scope = .trash
            refreshNotes(preferredID: nil)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !loadingNote else { return }
        let row = table.selectedRow
        guard saveNotes() else {
            refreshNotes(preferredID: selectedID)
            return
        }
        guard rows.indices.contains(row) else {
            clearEditor()
            return
        }
        switch rows[row] {
        case .folder(let parent):
            if (parent == .trash) != showingTrash { search.stringValue = "" }
            scope = parent
            expandPath(parent)
            clearEditor()
            refreshNotes(preferredID: nil)
        case .note(let id, let parent):
            scope = parent
            expandPath(parent)
            loadNote(id, in: parent)
        case .disk(let url, let directory):
            if directory {
                clearEditor()
                diskSelection = url
                updateControls()
            } else {
                openDiskFile(url)
            }
        }
    }

    func refreshNotes(preferredID: UUID?, keepEditedMatch: Bool = false) {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let active = store.notes
        let trash = store.trashedNotes
        let groups = Dictionary(grouping: active, by: \.folderID)
        let folders = store.folders
        let subfolders = Dictionary(grouping: folders, by: \.parentID)
        noteTitles = Dictionary(uniqueKeysWithValues: (active + trash).map { ($0.id, $0.title) })
        noteKinds = Dictionary(uniqueKeysWithValues: (active + trash).map { ($0.id, $0.documentKind) })
        var next: [ExplorerRow] = []
        var depths: [Int] = []
        func append(_ row: ExplorerRow, depth: Int) {
            next.append(row)
            depths.append(depth)
        }
        func matches(_ note: Note) -> Bool {
            query.isEmpty || note.text.localizedCaseInsensitiveContains(query)
                || note.title.localizedCaseInsensitiveContains(query)
                || (keepEditedMatch && note.id == preferredID)
        }
        // Search keeps ancestor folders visible and temporarily expands the tree.
        var roots = subfolders[nil] ?? []
        if let index = roots.firstIndex(where: { $0.id == store.defaultFolderID }) {
            let first = roots.remove(at: index)
            roots.insert(first, at: 0)
        }
        enum Pending {
            case folder(Folder, Int)
            case note(Note, Scope, Int)
        }
        var stack: [Pending] = roots.reversed().map { .folder($0, 0) }
        while !showingTrash, let entry = stack.popLast() {
            switch entry {
            case .folder(let folder, let depth):
                let parent = Scope.folder(folder.id)
                append(.folder(parent), depth: depth)
                if expanded.contains(parent) || (!query.isEmpty && !showingTrash) {
                    for note in (groups[folder.id] ?? []).filter({ matches($0) }).reversed() {
                        if query.isEmpty || !showingTrash { stack.append(.note(note, parent, depth + 1)) }
                    }
                    for child in (subfolders[folder.id] ?? []).reversed() { stack.append(.folder(child, depth + 1)) }
                }
            case .note(let note, let parent, let depth): append(.note(note.id, parent), depth: depth)
            }
        }
        if showingTrash {
            for note in trash.filter({ matches($0) }) { append(.note(note.id, .trash), depth: 0) }
        }
        if !showingTrash {
            for (entry, depth) in diskRows(query: query) { append(.disk(entry.url, entry.directory), depth: depth) }
        }
        let unchanged = rows == next && rowDepths == depths
        rows = next
        rowDepths = depths
        loadingNote = true
        if unchanged {
            for (index, item) in rows.enumerated() {
                let label = (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? NSTableCellView)?.textField
                switch item {
                case .folder(let parent): label?.stringValue = title(of: parent)
                case .note(let id, _): label?.stringValue = noteTitles[id] ?? ""
                case .disk(let url, _):
                    label?.stringValue = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
                }
            }
            // Update disclosure indicators even for empty folders.
            for (index, item) in rows.enumerated() {
                if case .disk(let url, true) = item,
                    let view = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? NSTableCellView,
                    let button = view.subviews.compactMap({ $0 as? NSButton }).first
                {
                    let open = workspace.state.expandedDirectories.contains(url)
                    button.image = symbolImage(open ? "chevron.down" : "chevron.right", size: 10, weight: .semibold)
                    button.setAccessibilityLabel((open ? "Collapse " : "Expand ") + url.lastPathComponent)
                }
                guard case .folder(let parent) = item,
                    let view = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? NSTableCellView,
                    let button = view.subviews.compactMap({ $0 as? NSButton }).first
                else { continue }
                let open = query.isEmpty ? expanded.contains(parent) : (parent == .trash) == showingTrash
                button.image = symbolImage(open ? "chevron.down" : "chevron.right", size: 10, weight: .semibold)
                button.setAccessibilityLabel((open ? "Collapse " : "Expand ") + title(of: parent))
            }
        } else {
            table.reloadData()
        }
        if let id = preferredID,
            let index = rows.firstIndex(where: {
                if case .note(let value, _) = $0 { return value == id }
                return false
            }),
            case .note(_, let parent) = rows[index]
        {
            scope = parent
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            if !unchanged { table.scrollRowToVisible(index) }
            loadingNote = false
            loadNote(id, in: parent)
        } else if !showingTrash, let disk = diskSelection ?? activeFile {
            if let index = rows.firstIndex(where: {
                if case .disk(let url, _) = $0 { return url == disk }
                return false
            }) {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            } else {
                table.deselectAll(nil)
            }
            loadingNote = false
        } else {
            if let index = rows.firstIndex(of: .folder(scope)) {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            } else {
                table.deselectAll(nil)
            }
            loadingNote = false
            clearEditor()
        }
        updateControls()
    }

    // Internal drags carry a stable identifier, never a row index or path.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard !showingTrash, rows.indices.contains(row) else { return nil }
        diskDrag = nil
        let payload: String
        switch rows[row] {
        case .disk(let url, _) where !workspace.state.roots.contains(url):
            payload = "disk:" + UUID().uuidString
            diskDrag = (payload, url)
        case .folder(.folder(let id)) where id != store.defaultFolderID: payload = "folder:" + id.uuidString
        case .note(let id, .folder(_)): payload = "document:" + id.uuidString
        default: return nil
        }
        let item = NSPasteboardItem()
        item.setString(payload, forType: explorerDragType)
        return item
    }

    private func diskDrop(_ info: NSDraggingInfo, row: Int) -> (URL, URL)? {
        guard !showingTrash, let drag = diskDrag, (info.draggingSource as? NSTableView) === table,
              info.draggingPasteboard.string(forType: explorerDragType) == drag.token,
              rows.indices.contains(row), case .disk(let folder, true) = rows[row],
              rows.contains(where: { if case .disk(let url, _) = $0 { return url == drag.url }; return false }),
              drag.url.deletingLastPathComponent().path != folder.path,
              !LocalFileSystem.contains(drag.url, folder) else { return nil }
        return (drag.url, folder)
    }

    func dropTarget(
        _ info: NSDraggingInfo, row: Int,
        operation: NSTableView.DropOperation
    ) -> DropTarget? {
        guard !showingTrash, let source = info.draggingSource as? NSTableView, source === table,
            let items = info.draggingPasteboard.pasteboardItems, items.count == 1,
            let payload = items[0].string(forType: explorerDragType)
        else { return nil }
        let fields = payload.split(separator: ":", maxSplits: 1)
        guard fields.count == 2, let id = UUID(uuidString: String(fields[1])) else { return nil }
        let parentID: UUID?
        if operation == .on, rows.indices.contains(row), case .folder(.folder(let folder)) = rows[row] {
            parentID = folder
        } else if operation == .above && row == rows.count {
            parentID = nil  // Drop at the end of the tree to promote a folder to root.
        } else {
            return nil
        }
        switch fields[0] {
        case "folder":
            guard store.canMoveFolder(id: id, to: parentID) else { return nil }
            return DropTarget(item: .folder(id), parentID: parentID)
        case "document":
            guard let destination = parentID, store.canMoveNote(id: id, to: destination) else { return nil }
            return DropTarget(item: .document(id), parentID: destination)
        default: return nil
        }
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo,
        proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation
    ) -> NSDragOperation {
        if diskDrop(info, row: row) != nil {
            tableView.setDropRow(row, dropOperation: .on)
            return .move
        }
        // A row is a folder drop target, not an insertion/reordering target.
        if rows.indices.contains(row), case .folder(.folder(_)) = rows[row],
            dropTarget(info, row: row, operation: .on) != nil
        {
            tableView.setDropRow(row, dropOperation: .on)
            return .move
        }
        return dropTarget(info, row: row, operation: operation) == nil ? [] : .move
    }

    func tableView(
        _ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
        row: Int, dropOperation operation: NSTableView.DropOperation
    ) -> Bool {
        if let (url, folder) = diskDrop(info, row: row) {
            diskDrag = nil
            guard saveNotes(), canMutateDiskItem(url) else { return false }
            do {
                try moveInWorkspace(url, to: folder, name: url.lastPathComponent)
                return true
            } catch { show(error); return false }
        }
        guard let target = dropTarget(info, row: row, operation: operation), saveNotes() else { return false }
        do {
            switch target.item {
            case .folder(let id):
                try store.moveFolder(id: id, to: target.parentID)
                clearEditor()
                selectFolder(id)
            case .document(let id):
                guard let destination = target.parentID else { return false }
                try store.moveNote(id: id, to: destination)
                clearEditor()
                scope = .folder(destination)
                expandPath(scope)
                search.stringValue = ""
                refreshNotes(preferredID: id)
            }
            return true
        } catch {
            show(error)
            return false
        }
    }

    @objc func searchChanged(_ sender: Any?) {
        guard saveNotes() else { return }
        refreshNotes(preferredID: selectedID)
    }
    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSSearchField, field === search { searchChanged(field) }
    }
    @objc func findNotes(_ sender: Any?) {
        if focused { toggleFocus(nil) }
        searchBarVisible = true
        layoutBody()
        window.makeFirstResponder(search)
    }
    @objc func toggleWorkspaceSearch(_ sender: Any?) {
        if focused || !searchBarVisible {
            findNotes(sender)
            return
        }
        guard saveNotes() else { return }
        searchBarVisible = false
        search.stringValue = ""
        refreshNotes(preferredID: selectedID)
        window.makeFirstResponder(editor)
    }
}
