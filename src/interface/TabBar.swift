import AppKit

@MainActor
extension MainWindow {
    // Shared tab strip over notebook UUIDs and native file URLs.
    // Disk drafts live in Workspace; managed notes flush before switching.
    func refreshTabs() {
        let notes = store.notes
        let active = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0.title) })
        let kinds = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0.documentKind) })
        openTabs.removeAll {
            if case .note(let id) = $0 { return active[id] == nil }
            return false
        }
        let retained = Set(openTabs)
        sessions = sessions.filter { retained.contains($0.key) }
        let ids = showingTrash ? [] : openTabs
        func tabTitle(_ ref: DocumentReference) -> String {
            switch ref {
            case .note(let id): return active[id] ?? "Note"
            case .file(let url): return (workspace.files[url]?.dirty == true ? "• " : "") + url.lastPathComponent
            }
        }
        let signature =
            [theme.rawValue, String(describing: activeReference), showingTrash ? "trash" : "notes"]
            + ids.map { String(describing: $0) + tabTitle($0) }
        guard signature != tabSignature else { return }
        tabSignature = signature
        for view in tabDocument.subviews { view.removeFromSuperview() }
        var x: CGFloat = 0
        var selectedFrame: NSRect?
        for (i, id) in ids.enumerated() {
            let title = tabTitle(id)
            let labelFont = NSFont.systemFont(ofSize: 13)
            let width = min(
                240, max(100, ceil((title as NSString).size(withAttributes: [.font: labelFont]).width) + 58))
            let tab = NSView(frame: NSRect(x: x, y: 0, width: width, height: workspaceHeaderHeight))
            let isSelected = id == activeReference
            paint(tab, isSelected ? theme.palette.paper : theme.palette.chrome)
            let glyph = NSImageView(
                frame: NSRect(x: edgeInset, y: (workspaceHeaderHeight - 14) / 2, width: 14, height: 14))
            let plain: Bool
            switch id {
            case .file: plain = true
            case .note(let uuid): plain = kinds[uuid] == .plainText
            }
            glyph.image = symbolImage(plain ? "doc" : "doc.text", size: 12, weight: .regular)
            glyph.contentTintColor = .secondaryLabelColor
            if case .file(let url) = id {
                let icon = fileGlyph(url)
                glyph.image = icon.0
                glyph.contentTintColor = icon.1
            }
            tab.addSubview(glyph)
            let select = button(
                title, #selector(selectTab(_:)),
                hint: {
                    if case .file(let url) = id { return url.path }
                    return title
                }())
            select.tag = i
            select.font = labelFont
            select.alignment = .left
            select.cell?.truncatesLastVisibleLine = true
            let titleX = edgeInset + 14 + controlGap
            let closeX = width - edgeInset - 18
            select.frame = NSRect(
                x: titleX, y: (workspaceHeaderHeight - headerControlHeight) / 2,
                width: max(0, closeX - controlGap - titleX), height: headerControlHeight)
            tab.addSubview(select)
            let close = button("×", #selector(closeTab(_:)), hint: "Close " + title)
            close.tag = i
            close.image = symbolImage("xmark", size: 10, weight: .medium)
            close.imagePosition = close.image == nil ? .noImage : .imageOnly
            close.contentTintColor = .secondaryLabelColor
            close.frame = NSRect(
                x: closeX, y: (workspaceHeaderHeight - headerControlHeight) / 2,
                width: 18, height: headerControlHeight)
            tab.addSubview(close)
            let border = NSView(frame: NSRect(x: width - 1, y: 0, width: 1, height: workspaceHeaderHeight))
            paint(border, theme.palette.strip)
            tab.addSubview(border)
            if isSelected {
                let indicator = NSView(
                    frame: NSRect(x: 0, y: workspaceHeaderHeight - 1, width: width - ruleWidth, height: ruleWidth))
                paint(indicator, theme.palette.accent)
                tab.addSubview(indicator)
                selectedFrame = tab.frame
            }
            tabDocument.addSubview(tab)
            x += width
        }
        if showingTrash, let id = selectedID, let note = store.trashedNotes.first(where: { $0.id == id }) {
            let label = NSTextField(labelWithString: note.title + " — Trash")
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.frame = NSRect(x: edgeInset, y: (workspaceHeaderHeight - 18) / 2, width: 290, height: 18)
            tabDocument.addSubview(label)
            x = 310
        }
        tabDocument.frame = NSRect(x: 0, y: 0, width: max(x, 1), height: workspaceHeaderHeight)
        if let rect = selectedFrame { tabDocument.scrollToVisible(rect) }
    }

    @objc func selectTab(_ sender: NSButton) {
        guard openTabs.indices.contains(sender.tag) else { return }
        activateTab(openTabs[sender.tag])
    }

    func activateTab(_ ref: DocumentReference) {
        guard saveNotes() else { return }
        if case .file(let url) = ref {
            openDiskFile(url)
            return
        }
        guard case .note(let id) = ref, let note = store.notes.first(where: { $0.id == id }), let folder = note.folderID
        else { return }
        scope = .folder(folder)
        expandPath(scope)
        search.stringValue = ""
        refreshNotes(preferredID: id)
        window.makeFirstResponder(editor)
    }

    @objc func closeTab(_ sender: NSButton) {
        guard openTabs.indices.contains(sender.tag) else { return }
        closeTab(at: sender.tag)
    }

    @objc func closeCurrentTab(_ sender: Any?) {
        guard !showingTrash, let ref = activeReference, let index = openTabs.firstIndex(of: ref) else { return }
        closeTab(at: index)
    }

    func closeTab(at index: Int) {
        guard openTabs.indices.contains(index), saveNotes() else { return }
        let ref = openTabs[index]
        if case .file(let url) = ref {
            guard confirmClosingFile(url) else { return }
            guard removeDraft(url) else { return }
            workspace.files.removeValue(forKey: url)
        }
        sessions.removeValue(forKey: ref)
        closedTabs.append(ref)
        if closedTabs.count > 20 { closedTabs.removeFirst() }
        openTabs.remove(at: index)
        if activeReference == ref {
            clearEditor()
            if openTabs.isEmpty {
                refreshNotes(preferredID: nil)
            } else {
                activateTab(openTabs[min(index, openTabs.count - 1)])
            }
        } else {
            refreshTabs()
            persistWorkspace()
        }
    }
}
