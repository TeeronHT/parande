import AppKit

@MainActor
extension MainWindow {
    func selectMatch(_ range: NSRange) {
        guard CodeEditing.valid(range, in: editor.string as NSString) else { return }
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
    }

    @objc func findInDocument(_ sender: Any?) {
        guard hasDocument else { return }
        finder.show(.find)
    }
    @objc func replaceInDocument(_ sender: Any?) { finder.show(.replace) }
    @objc func findInWorkspace(_ sender: Any?) { finder.show(.workspace) }
    @objc func quickOpen(_ sender: Any?) { finder.show(.quick) }
    @objc func nextMatch(_ sender: Any?) { finder.step(backwards: false) }
    @objc func previousMatch(_ sender: Any?) { finder.step(backwards: true) }

    @objc func goToLine(_ sender: Any?) {
        guard hasDocument, let input = prompt(title: "Go to Line", detail: "1–\(lineIndex.starts.count)") else {
            return
        }
        guard let line = Int(input), line > 0, line <= lineIndex.starts.count else {
            NSSound.beep()
            return
        }
        window.makeFirstResponder(editor)
        selectMatch(NSRange(location: lineIndex.starts[line - 1], length: 0))
    }

    func visited(_ ref: DocumentReference?) {
        guard let ref = ref else { return }
        if case .file(let url) = ref { remember(url) }
        guard !navigating, history.last != ref else { return }
        history.append(ref)
        if history.count > 100 { history.removeFirst() }
        forward.removeAll()
    }

    @objc func goBack(_ sender: Any?) {
        guard history.count > 1 else { return }
        navigating = true
        defer { navigating = false }
        let previous = history[history.count - 2]
        activateTab(previous)
        if activeReference == previous {
            forward.append(history.removeLast())
        } else {
            history.remove(at: history.count - 2)
        }
    }

    @objc func goForward(_ sender: Any?) {
        guard let next = forward.popLast() else { return }
        navigating = true
        defer { navigating = false }
        activateTab(next)
        if activeReference == next { history.append(next) }
    }

    @objc func reopenTab(_ sender: Any?) {
        guard let ref = closedTabs.popLast() else { return }
        activateTab(ref)
    }

    func relativePath(_ url: URL) -> String {
        guard
            let root = workspace.state.roots.filter({ LocalFileSystem.contains($0, url) })
                .max(by: { $0.pathComponents.count < $1.pathComponents.count })
        else { return url.path }
        let parts = url.pathComponents.dropFirst(root.pathComponents.count)
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }

    @objc func copyPath(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL ?? activeFile else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sender.tag == 1 ? relativePath(url) : url.path, forType: .string)
    }

    @objc func revealActive(_ sender: Any?) {
        guard let url = activeFile, (try? fileSystem.validate(url)) != nil else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func remember(_ url: URL) {
        let defaults = workspaceDefaults
        var recent = defaults.stringArray(forKey: "recentPaths") ?? []
        recent.removeAll { $0 == url.path }
        recent.insert(url.path, at: 0)
        defaults.set(Array(recent.prefix(24)), forKey: "recentPaths")
    }

    @objc func showRecent(_ sender: Any?) {
        let menu = NSMenu()
        for path in workspaceDefaults.stringArray(forKey: "recentPaths") ?? [] {
            let item = menu.addItem(
                withTitle: (path as NSString).abbreviatingWithTildeInPath,
                action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = path
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "Clear Recents", action: #selector(clearRecent(_:)), keyEquivalent: "").target = self
        menu.popUp(
            positioning: nil, at: NSPoint(x: 14, y: window.contentView?.bounds.height ?? 0),
            in: window.contentView)
    }

    @objc func clearRecent(_ sender: Any?) { workspaceDefaults.removeObject(forKey: "recentPaths") }

    @objc func openRecent(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String, saveNotes() else { return }
        do {
            let url = try fileSystem.selectedURL(URL(fileURLWithPath: path))
            if try fileSystem.isDirectory(url) {
                try addRoot(url)
                workspace.invalidateDirectories()
                if showingTrash {
                    clearEditor()
                    scope = .folder(store.defaultFolderID)
                }
                search.stringValue = ""
                refreshNotes(preferredID: selectedID)
            } else {
                openDiskFile(url)
            }
        } catch { show(error) }
    }
}
