import AppKit

// Disk workspace operations are intentionally separate from notebook mutation.
@MainActor
extension MainWindow {
    func persistWorkspace() {
        guard workspaceReady else { return }
        workspace.state.active = activeReference
        workspace.state.expandedNoteFolders = Set(
            expanded.compactMap {
                if case .folder(let id) = $0 { return id }
                return nil
            })
        workspace.persist()
        monitor.update(self)
    }

    func diskRows(query: String) -> [(LocalFileSystem.Entry, Int)] {
        var result: [(LocalFileSystem.Entry, Int)] = []
        var pending = workspace.state.roots.reversed().map { (LocalFileSystem.Entry(url: $0, directory: true), 0) }
        // Enumerate only expanded directories. No recursive content search or automatic file reads.
        while let (entry, depth) = pending.popLast(), result.count < 10000 {
            if query.isEmpty || entry.directory || entry.url.lastPathComponent.localizedCaseInsensitiveContains(query) {
                result.append((entry, depth))
            }
            if entry.directory, depth < 32, workspace.state.expandedDirectories.contains(entry.url) {
                let children = workspace.children(in: entry.url, using: fileSystem)
                pending.append(contentsOf: children.prefix(10000).reversed().map { ($0, depth + 1) })
            }
        }
        return result
    }

    func addRoot(_ url: URL) throws {
        guard try fileSystem.isDirectory(url) else { throw LocalFileSystem.Failure.invalidPath }
        if !workspace.state.roots.contains(url) {
            guard workspace.state.roots.count < 64 else { throw LocalFileSystem.Failure.unsupported }
            workspace.state.roots.append(url)
        }
        workspace.state.expandedDirectories.insert(url)
        remember(url)
    }

    @objc func openFolderPanel(_ sender: Any?) {
        guard saveNotes() else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = "Open folders in place. Their contents will not be imported."
        guard panel.runModal() == .OK else { return }
        for picked in panel.urls {
            do {
                let url = try fileSystem.selectedURL(picked)
                try addRoot(url)
            } catch { show(error) }
        }
        workspace.invalidateDirectories()
        if showingTrash {
            clearEditor()
            scope = .folder(store.defaultFolderID)
        }
        search.stringValue = ""
        refreshNotes(preferredID: selectedID)
    }

    @objc func openFilePanel(_ sender: Any?) {
        guard saveNotes() else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.message = "Open a UTF-8 text file in place. Save changes with Command-S."
        guard panel.runModal() == .OK, let picked = panel.url else { return }
        do { openDiskFile(try fileSystem.selectedURL(picked)) } catch { show(error) }
    }

    func openDiskFile(_ url: URL) {
        guard saveNotes() else { return }
        do {
            if activeFile == url {
                checkCurrentDiskFile()
                return
            }
            if var copy = workspace.files[url] {
                copy.observe(try? fileSystem.read(url))
                workspace.files[url] = copy
            } else {
                workspace.files[url] = FileWorkingCopy(try fileSystem.read(url))
            }
            guard let copy = workspace.files[url] else { return }
            if showingTrash { scope = .folder(store.defaultFolderID) }
            loadingNote = true
            selectedID = nil
            activeFile = url
            diskSelection = url
            let ref = DocumentReference.file(url)
            if let cached = sessions[ref], !cached.view.string.utf8.elementsEqual(copy.text.utf8) {
                sessions.removeValue(forKey: ref)
            }
            if attachSession(ref, kind: .plainText) {
                installDiskText(copy.text)
            }
            loadingNote = false
            if !openTabs.contains(.file(url)) { openTabs.append(.file(url)) }
            for root in workspace.state.roots where LocalFileSystem.contains(root, url) {
                var parent = url.deletingLastPathComponent()
                while LocalFileSystem.contains(root, parent) {
                    workspace.state.expandedDirectories.insert(parent)
                    if parent.path == root.path { break }
                    parent = parent.deletingLastPathComponent()
                }
            }
            search.stringValue = ""
            rebuildLineIndex()
            updateDiskStatus()
            refreshNotes(preferredID: nil)
            restoreViewport()
            window.makeFirstResponder(editor)
        } catch {
            // Keep the previous working copy and restore its selection on failure.
            refreshNotes(preferredID: selectedID)
            show(error)
        }
    }

    // If AppKit cannot display a byte-exact round trip, do not let it overwrite
    // the original. The working copy retains the exact decoded source.
    func installDiskText(_ text: String) {
        editor.loadPlainSource(text)
    }

    func checkpointDraft(_ url: URL) {
        guard let copy = workspace.files[url] else { return }
        do {
            try drafts.checkpoint(copy, at: url)
            recoveryFailures.remove(url)
        } catch {
            recoveryFailures.insert(url)
        }
    }

    @discardableResult
    func removeDraft(_ url: URL) -> Bool {
        do {
            try drafts.remove(url)
            recoveryFailures.remove(url)
            return true
        } catch {
            recoveryFailures.insert(url)
            show(error)
            return false
        }
    }

    func updateDiskStatus() {
        guard let url = activeFile, let copy = workspace.files[url] else { return }
        if !editor.isEditable {
            status.stringValue = "Read only — encoding"
            status.textColor = .systemOrange
            status.toolTip = "The editor cannot represent this file without changing its bytes."
            status.isHidden = false
            return
        }
        status.stringValue =
            recoveryFailures.contains(url)
            ? "Recovery not saved" : copy.conflicted ? "Changed on disk" : copy.dirty ? "Unsaved · ⌘S" : "Saved"
        status.textColor =
            recoveryFailures.contains(url) ? .systemRed : copy.conflicted ? .systemOrange : .secondaryLabelColor
        if copy.conflicted && !FileManager.default.fileExists(atPath: url.path) {
            status.stringValue = "Moved or deleted"
        }
        status.toolTip = url.path
        status.isHidden = false
    }

    @discardableResult
    func saveDiskFile(_ url: URL) -> Bool {
        guard var copy = workspace.files[url] else { return true }
        do {
            try copy.save(using: fileSystem, at: url)
            workspace.files[url] = copy
            let removed = removeDraft(url)
            updateDiskStatus()
            refreshTabs()
            return removed
        } catch {
            copy.conflicted = (try? fileSystem.read(url)) != copy.baseline
            workspace.files[url] = copy
            updateDiskStatus()
            if activeFile == url, !copy.conflicted {
                status.stringValue = "Not saved — ⌘S"
                status.textColor = .systemRed
            }
            show(error)
            return false
        }
    }

    func checkCurrentDiskFile() {
        guard let url = activeFile, var copy = workspace.files[url], !loadingNote else { return }
        let previous = copy.text
        copy.observe(try? fileSystem.read(url))
        workspace.files[url] = copy
        if !previous.utf8.elementsEqual(copy.text.utf8) {
            let origin = writing.contentView.bounds.origin
            let selection = editor.selectedRange()
            let wasFocused = window.firstResponder === editor
            loadingNote = true
            sessions.removeValue(forKey: .file(url))
            attachSession(.file(url), kind: .plainText)
            installDiskText(copy.text)
            editor.setSelectedRange(
                NSRange(location: min(selection.location, (copy.text as NSString).length), length: 0))
            loadingNote = false
            rebuildLineIndex()
            if let container = editor.textContainer { editor.layoutManager?.ensureLayout(for: container) }
            let clip = writing.contentView
            let bounded = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size))
            clip.scroll(to: bounded.origin)
            writing.reflectScrolledClipView(clip)
            if wasFocused { window.makeFirstResponder(editor) }
        }
        updateDiskStatus()
        refreshTabs()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard workspaceReady, !loadingNote, !closeApproved, NSApp.modalWindow == nil, saveNotes() else { return }
        workspace.invalidateDirectories()
        checkCurrentDiskFile()
        refreshNotes(preferredID: selectedID, keepEditedMatch: true)
    }

    @objc func refreshWorkspace(_ sender: Any?) {
        guard saveNotes() else { return }
        workspace.invalidateDirectories()
        checkCurrentDiskFile()
        refreshNotes(preferredID: selectedID, keepEditedMatch: true)
    }

    @objc func reloadDiskFile(_ sender: Any?) {
        guard let url = activeFile, var copy = workspace.files[url] else { return }
        if copy.dirty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Discard unsaved changes and reload?"
            alert.informativeText = url.path
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Reload")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        do {
            copy = FileWorkingCopy(try fileSystem.read(url))
            guard removeDraft(url) else { return }
            workspace.files[url] = copy
            loadingNote = true
            sessions.removeValue(forKey: .file(url))
            attachSession(.file(url), kind: .plainText)
            installDiskText(copy.text)
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            loadingNote = false
            rebuildLineIndex()
            updateDiskStatus()
            refreshTabs()
            window.makeFirstResponder(editor)
        } catch { show(error) }
    }

    @objc func saveDiskAs(_ sender: Any?) {
        guard let source = activeFile, let copy = workspace.files[source] else { return }
        let panel = NSSavePanel()
        panel.directoryURL = source.deletingLastPathComponent()
        panel.nameFieldStringValue =
            source.deletingPathExtension().lastPathComponent + "-copy"
            + (source.pathExtension.isEmpty ? "" : "." + source.pathExtension)
        panel.message = "Save an independent copy at a new path. Existing files will not be overwritten."
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do {
            let dir = try fileSystem.selectedURL(target.deletingLastPathComponent())
            let created = try fileSystem.createFile(target.lastPathComponent, in: dir, text: copy.text)
            workspace.invalidateDirectories()
            // Preserve original working copy; the saved copy is opened in its own tab.
            openDiskFile(created)
        } catch { show(error) }
    }

    func confirmClosingFile(_ url: URL) -> Bool {
        guard workspace.files[url]?.dirty == true else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Save changes to \(url.lastPathComponent)?"
        alert.informativeText = url.path
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard Changes")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return saveDiskFile(url)
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func prepareToClose() -> Bool {
        if closeApproved { return true }
        guard saveNotes() else {
            let alert = NSAlert()
            alert.messageText = "Your notebook could not be saved."
            alert.informativeText = status.toolTip ?? "Keep Parande open and try saving again."
            alert.runModal()
            return false
        }
        for ref in openTabs {
            if case .file(let url) = ref, !confirmClosingFile(url) { return false }
        }
        // Do not discard drafts until every close confirmation has succeeded.
        var removed: [URL] = []
        for ref in openTabs {
            if case .file(let url) = ref {
                guard removeDraft(url) else {
                    // Quit was cancelled. Retain recovery for every still-open dirty copy.
                    for previous in removed { checkpointDraft(previous) }
                    return false
                }
                removed.append(url)
            }
        }
        persistWorkspace()
        closeApproved = true
        monitor.stop()
        finder.dismiss()
        return true
    }

    func showDiskMenu(url: URL, directory: Bool, row: Int) {
        let menu = NSMenu()
        func add(_ name: String, _ action: Selector) {
            let item = menu.addItem(withTitle: name, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = url as NSURL
        }
        if directory {
            add("New File…", #selector(createDiskChildFile(_:)))
            add("New Folder…", #selector(createDiskChildFolder(_:)))
            menu.addItem(.separator())
        } else {
            add("Open", #selector(openDiskMenuFile(_:)))
        }
        add("Copy Path", #selector(copyPath(_:)))
        add("Copy Relative Path", #selector(copyPath(_:)))
        menu.items.last?.tag = 1
        add("Reveal in Finder", #selector(revealDiskItem(_:)))
        if workspace.state.roots.contains(url) {
            add("Remove from Workspace", #selector(removeDiskRoot(_:)))
        } else {
            add("Duplicate…", #selector(duplicateDiskItem(_:)))
            add("Rename…", #selector(renameDiskItem(_:)))
            add("Move to Folder…", #selector(moveDiskItem(_:)))
            menu.addItem(.separator())
            add("Move to macOS Trash…", #selector(trashDiskItem(_:)))
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 24, y: table.rect(ofRow: row).maxY), in: table)
    }

    private func menuURL(_ sender: NSMenuItem) -> URL? { sender.representedObject as? URL }
    @objc func openDiskMenuFile(_ sender: NSMenuItem) { if let url = menuURL(sender) { openDiskFile(url) } }
    @objc func revealDiskItem(_ sender: NSMenuItem) {
        guard let url = menuURL(sender), (try? fileSystem.validate(url)) != nil else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    @objc func removeDiskRoot(_ sender: NSMenuItem) {
        guard let url = menuURL(sender), saveNotes() else { return }
        workspace.state.roots.removeAll { $0 == url }
        workspace.state.expandedDirectories = Set(
            workspace.state.expandedDirectories.filter { !LocalFileSystem.contains(url, $0) })
        if diskSelection == url { diskSelection = activeFile }
        refreshNotes(preferredID: selectedID)
    }
    @objc func createDiskChildFile(_ sender: NSMenuItem) {
        guard let dir = menuURL(sender), saveNotes(), let name = prompt(title: "New File", initial: "Untitled.txt")
        else { return }
        do {
            let url = try fileSystem.createFile(name, in: dir)
            workspace.invalidateDirectories()
            openDiskFile(url)
        } catch { show(error) }
    }
    @objc func createDiskChildFolder(_ sender: NSMenuItem) {
        guard let dir = menuURL(sender), saveNotes(), let name = prompt(title: "New Folder") else { return }
        do {
            _ = try fileSystem.createDirectory(name, in: dir)
            workspace.state.expandedDirectories.insert(dir)
            workspace.invalidateDirectories()
            refreshNotes(preferredID: selectedID)
        } catch { show(error) }
    }

    @objc func duplicateDiskItem(_ sender: NSMenuItem) {
        guard let url = menuURL(sender), saveNotes() else { return }
        let folder = (try? fileSystem.isDirectory(url)) == true
        let suffix = folder || url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        let base = suffix.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        guard let name = prompt(title: "Duplicate", detail: "Copies the saved version on disk.",
                                initial: base + " copy" + suffix) else { return }
        let fs = fileSystem
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try fs.duplicate(url, name: name) }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.closeApproved else { return }
                if case .failure(let error) = result { self.show(error) }
                self.refreshWorkspace(nil)
            }
        }
    }

    func moveInWorkspace(_ url: URL, to directory: URL, name: String) throws {
        let move = try workspace.move(url, to: directory, name: name, using: fileSystem)
        for ref in Array(sessions.keys) where move.reference(ref) != ref {
            sessions[move.reference(ref)] = sessions.removeValue(forKey: ref)
        }
        history = history.map(move.reference)
        forward = forward.map(move.reference)
        closedTabs = closedTabs.map(move.reference)
        lastActiveReference = lastActiveReference.map(move.reference)
        diskSelection = diskSelection.map(move.path)
        if let active = activeFile, active != move.path(active) {
            activeFile = move.path(active)
            remember(move.path(active))
            configureCodePresentation()
            rebuildLineIndex()
            updateDiskStatus()
        }
        refreshNotes(preferredID: selectedID)
    }

    func canMutateDiskItem(_ url: URL, trash: Bool = false) -> Bool {
        let open = openTabs.contains {
            if case .file(let file) = $0, LocalFileSystem.contains(url, file) {
                return trash || recoveryFailures.contains(file) || workspace.files[file]?.dirty == true
            }
            return false
        }
        let root = workspace.state.roots.contains { LocalFileSystem.contains(url, $0) }
        if open || root {
            let alert = NSAlert()
            alert.messageText = root ? "Remove nested workspace roots first."
                : trash ? "Close affected tabs before moving to Trash." : "Save affected files before moving them."
            alert.informativeText = url.path
            alert.runModal()
            return false
        }
        return true
    }
    @objc func renameDiskItem(_ sender: NSMenuItem) {
        guard let url = menuURL(sender), saveNotes(), canMutateDiskItem(url),
            let name = prompt(title: "Rename", initial: url.lastPathComponent), name != url.lastPathComponent
        else { return }
        do {
            try moveInWorkspace(url, to: url.deletingLastPathComponent(), name: name)
        } catch { show(error) }
    }
    @objc func moveDiskItem(_ sender: NSMenuItem) {
        guard let url = menuURL(sender), saveNotes(), canMutateDiskItem(url) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Move the original filesystem item."
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do {
            let dir = try fileSystem.selectedURL(target)
            try moveInWorkspace(url, to: dir, name: url.lastPathComponent)
        } catch { show(error) }
    }
    @objc func trashDiskItem(_ sender: NSMenuItem) {
        guard let url = menuURL(sender), saveNotes(), canMutateDiskItem(url, trash: true) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move \(url.lastPathComponent) to macOS Trash?"
        alert.informativeText = url.path
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Move to Trash")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do {
            try fileSystem.trash(url)
            workspace.invalidateDirectories()
            if diskSelection == url { diskSelection = nil }
            refreshNotes(preferredID: selectedID)
        } catch { show(error) }
    }
}
