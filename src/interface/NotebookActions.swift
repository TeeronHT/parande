import AppKit

@MainActor
extension MainWindow {
    @objc func showDocumentMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (title, action) in [
            ("New Note", #selector(newNote(_:))), ("New Text File…", #selector(newTextFile(_:))),
            ("Open File…", #selector(openFilePanel(_:))), ("Open Folder…", #selector(openFolderPanel(_:))),
        ] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 2), in: sender)
    }

    @objc func newTextFile(_ sender: Any?) {
        guard saveNotes() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Untitled.txt"
        if let url = diskSelection {
            panel.directoryURL = ((try? fileSystem.isDirectory(url)) == true) ? url : url.deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let dir = try fileSystem.selectedURL(url.deletingLastPathComponent())
            let created = try fileSystem.createFile(url.lastPathComponent, in: dir)
            workspace.invalidateDirectories()
            openDiskFile(created)
        } catch { show(error) }
    }

    @objc func importTextFile(_ sender: Any?) {
        guard saveNotes() else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.message = "Import a UTF-8 text or supported RTF document as a notebook copy."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let source = try fileSystem.selectedURL(url)
            let bytes = try fileSystem.readBytes(source).bytes
            let value: (text: String, styles: [TextStyleRun])
            if source.pathExtension.lowercased() == "rtf" {
                value = try RTFNoteCodec().decode(bytes)
            } else {
                value = (try fileSystem.read(source).text, [])
            }
            if activeFile != nil || diskSelection != nil || showingTrash {
                clearEditor()
                scope = .folder(store.defaultFolderID)
            }
            guard case .folder(let parent) = scope else { return }
            let id = try store.createNote(folderID: parent, text: value.text, styles: value.styles)
            expandPath(scope)
            search.stringValue = ""
            refreshNotes(preferredID: id)
            window.makeFirstResponder(editor)
        } catch { show(error) }
    }

    @objc func exportTextFile(_ sender: Any?) {
        guard !isTextFile, !showingTrash, let id = selectedID, saveNotes(),
            let note = store.notes.first(where: { $0.id == id })
        else { return }
        let panel = NSSavePanel()
        let safe = note.title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-")
        panel.nameFieldStringValue = (safe.isEmpty ? "Note" : String(safe.prefix(60))) + ".rtf"
        panel.message = "Export a portable RTF copy. Existing files are never overwritten."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let dir = try fileSystem.selectedURL(url.deletingLastPathComponent())
            _ = try fileSystem.createData(url.lastPathComponent, in: dir, bytes: store.exportBytes(id: id))
        } catch { show(error) }
    }

    @objc func exportNotebook(_ sender: Any?) {
        guard saveNotes() else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a destination for a new Parande Notebook folder (active notes only)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let destination = try fileSystem.selectedURL(url)
            let exported = try store.exportNotebook(to: destination, using: fileSystem)
            NSWorkspace.shared.activateFileViewerSelecting([exported])
        } catch { show(error) }
    }

    @objc func newNote(_ sender: Any?) {
        guard saveNotes() else { return }
        if activeFile != nil || diskSelection != nil {
            clearEditor()
            scope = .folder(store.defaultFolderID)
        }
        if showingTrash { scope = .folder(store.defaultFolderID) }
        guard case .folder(let folderID) = scope else { return }
        expandPath(scope)
        do {
            let id = try store.createNote(folderID: folderID)
            search.stringValue = ""
            refreshNotes(preferredID: id)
            window.makeFirstResponder(editor)
        } catch { show(error) }
    }

    @objc func changeTrashState(_ sender: Any?) {
        guard let id = selectedID, saveNotes() else { return }
        do {
            let wasTrash = showingTrash
            if wasTrash { try store.restore(id: id) } else { try store.moveToTrash(id: id) }
            search.stringValue = ""
            clearEditor()
            if wasTrash, let folder = store.notes.first(where: { $0.id == id })?.folderID {
                scope = .folder(folder)
                expandPath(scope)
                refreshNotes(preferredID: id)
            } else {
                refreshNotes(preferredID: nil)
            }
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

    func purge(_ ids: Set<UUID>) {
        guard !ids.isEmpty, saveNotes() else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = ids.count == 1 ? "Permanently delete this note?" : "Permanently delete \(ids.count) notes?"
        alert.informativeText =
            "These notes will be removed from the active notebook Trash. This cannot be undone. Legacy JSON data and external copies are not affected."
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

    func prompt(title: String, detail: String = "", initial: String = "") -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    @objc func showFolderMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let open = menu.addItem(withTitle: "Open Folder…", action: #selector(openFolderPanel(_:)), keyEquivalent: "")
        open.target = self
        menu.addItem(.separator())
        let root = menu.addItem(withTitle: "New Note Folder…", action: #selector(newFolder(_:)), keyEquivalent: "")
        root.target = self
        let child = menu.addItem(
            withTitle: "New Note Subfolder…", action: #selector(newSubfolder(_:)), keyEquivalent: "")
        child.target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 2), in: sender)
    }

    @objc func newFolder(_ sender: Any?) { createFolder(parentID: nil) }

    @objc func newSubfolder(_ sender: Any?) {
        guard case .folder(let id) = scope else { return }
        createFolder(parentID: id)
    }

    func createFolder(parentID: UUID?) {
        guard parentID == nil || (activeFile == nil && diskSelection == nil) else { return }
        let detail =
            parentID.map { "Inside " + store.folderPath(id: $0).map(\.name).joined(separator: " / ") }
            ?? "At the top level"
        guard saveNotes(), let name = prompt(title: parentID == nil ? "New Folder" : "New Subfolder", detail: detail)
        else { return }
        do {
            let id = try store.createFolder(name: name, parentID: parentID)
            clearEditor()
            scope = .folder(id)
            expandPath(scope)
            search.stringValue = ""
            refreshNotes(preferredID: nil)
        } catch { show(error) }
    }

    @objc func renameFolder(_ sender: Any?) {
        guard diskSelection == nil, activeFile == nil, case .folder(let id) = scope,
            let folder = store.folders.first(where: { $0.id == id }),
            saveNotes(), let name = prompt(title: "Rename Folder", initial: folder.name)
        else { return }
        do {
            try store.renameFolder(id: id, name: name)
            refreshNotes(preferredID: selectedID)
        } catch { show(error) }
    }

    func selectFolder(_ id: UUID) {
        scope = .folder(id)
        expandPath(scope)
        search.stringValue = ""
        refreshNotes(preferredID: nil)
    }

    @objc func moveFolder(_ sender: Any?) {
        guard diskSelection == nil, activeFile == nil, selectedID == nil, case .folder(let id) = scope,
            id != store.defaultFolderID,
            saveNotes()
        else { return }
        var destinations: [UUID?] = []
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 28), pullsDown: false)
        if store.canMoveFolder(id: id, to: nil) {
            destinations.append(nil)
            picker.addItem(withTitle: "Top level")
        }
        for folder in store.folders where store.canMoveFolder(id: id, to: folder.id) {
            destinations.append(folder.id)
            picker.addItem(withTitle: store.folderPath(id: folder.id).map(\.name).joined(separator: " / "))
        }
        guard !destinations.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "No available destinations."
            alert.informativeText = "Create another folder or resolve a duplicate folder name first."
            alert.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Move Folder"
        alert.informativeText = "All nested folders and documents will move with it."
        alert.accessoryView = picker
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,
            destinations.indices.contains(picker.indexOfSelectedItem)
        else { return }
        do {
            try store.moveFolder(id: id, to: destinations[picker.indexOfSelectedItem])
            selectFolder(id)
        } catch { show(error) }
    }

    @objc func deleteFolder(_ sender: Any?) {
        guard diskSelection == nil, activeFile == nil, selectedID == nil, case .folder(let id) = scope,
            id != store.defaultFolderID,
            saveNotes(), let folder = store.folders.first(where: { $0.id == id })
        else { return }
        let subtree = store.folderSubtree(id: id)
        let count = store.notes.filter { $0.folderID.map { subtree.contains($0) } ?? false }.count
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete “\(folder.name)” and its subfolders?"
        alert.informativeText =
            "\(count) active documents will move to Trash. The folder structure will be removed. Documents from these folders can be restored to the default Notes folder, but the folder hierarchy itself cannot be restored. Previously trashed documents will remain in Trash."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete Folder")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do {
            try store.deleteFolder(id: id)
            for removed in subtree { expanded.remove(.folder(removed)) }
            selectFolder(folder.parentID ?? store.defaultFolderID)
        } catch { show(error) }
    }

    @objc func renameNote(_ sender: Any?) {
        guard !showingTrash, let id = selectedID, let note = store.notes.first(where: { $0.id == id }),
            saveNotes(),
            let title = prompt(
                title: isTextFile ? "Rename File" : "Rename Note",
                detail: isTextFile
                    ? "Enter the filename and extension." : "Leave blank to use the first line of the note.",
                initial: note.title)
        else { return }
        do {
            try store.renameNote(id: id, title: title)
            refreshNotes(preferredID: id, keepEditedMatch: true)
        } catch { show(error) }
    }

    @objc func moveNote(_ sender: Any?) {
        guard !showingTrash, let id = selectedID, let note = store.notes.first(where: { $0.id == id }), saveNotes()
        else { return }
        let folders = store.folders
        let alert = NSAlert()
        alert.messageText = "Move Note"
        alert.informativeText = "Choose a folder."
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 28), pullsDown: false)
        for folder in folders {
            picker.addItem(withTitle: store.folderPath(id: folder.id).map(\.name).joined(separator: " / "))
        }
        if let folderID = note.folderID, let index = folders.firstIndex(where: { $0.id == folderID }) {
            picker.selectItem(at: index)
        }
        alert.accessoryView = picker
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let index = picker.indexOfSelectedItem
        guard folders.indices.contains(index) else { return }
        let destination = folders[index].id
        do {
            try store.moveNote(id: id, to: destination)
            scope = .folder(destination)
            expandPath(scope)
            search.stringValue = ""
            refreshNotes(preferredID: id)
        } catch { show(error) }
    }
}
