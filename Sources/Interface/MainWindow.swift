import AppKit

@MainActor
final class MainWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSWindowDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    let window: NSWindow
    let store: NoteStore
    let table = ExplorerTableView()
    let editor = NoteTextView()
    let search = NSSearchField()
    let trashButton = NSButton(title: "Trash", target: nil, action: nil)
    let footerRule = NSView()
    let emptyTrashButton = NSButton(title: "Empty Trash…", target: nil, action: nil)
    let navigationBar = NSView()
    let navigationBackground = NSView()
    let toolbarRule = NSView()
    let headerRule = NSView()
    var theme = NotebookTheme.graphite
    let themeKey = "notebookTheme"
    var saveFailed = false
    var noteDirty = false
    var autosaveTimer: Timer?    
    let sidebar = NSScrollView()
    let writing = NSScrollView()
    let gutter = LineNumberGutter()
    let tabScroll = NSScrollView()
    let tabDocument = NSView()
    let statusBar = NSView()
    let statusRule = NSView()
    let workspaceLabel = NSTextField(labelWithString: "Local workspace")
    let positionLabel = NSTextField(labelWithString: "")
    var lineIndex = EditorLineIndex()
    let fileSystem: LocalFileSystem
    let workspace: Workspace
    var openTabs: [DocumentReference] {
        get { workspace.state.tabs }
        set { workspace.state.tabs = newValue }
    }
    var activeFile: URL?
    var diskSelection: URL?
    var workspaceReady = false
    var closeApproved = false
    var lastActiveReference: DocumentReference?
    var activeReference: DocumentReference? {
        if let url = activeFile { return .file(url) }
        if !showingTrash, let id = selectedID { return .note(id) }
        return nil
    }
    var hasDocument: Bool { selectedID != nil || activeFile != nil }
    var tabSignature: [String] = []
    let statusHeight: CGFloat = 23
    var lineNumbers = UserDefaults.standard.object(forKey: "editorLineNumbers") as? Bool ?? true
    var monospaced = UserDefaults.standard.object(forKey: "noteMonospaced") as? Bool ?? false
    var currentKind: DocumentKind = .note
    var isTextFile: Bool { currentKind == .plainText }
    let codeFontSize: CGFloat = 15
    let vertical = NSView()
    let status = NSTextField(labelWithString: "")
    let focusButton = NSButton(title: "−", target: nil, action: nil)
    let folderButton = NSButton(title: "+", target: nil, action: nil)
    var formatButtons: [NSButton] = []
    enum Scope: Hashable { case folder(UUID), trash }
    enum ExplorerRow: Equatable { case folder(Scope), note(UUID, Scope), disk(URL, Bool) }
    var scope: Scope
    var expanded: Set<Scope> = []
    var rows: [ExplorerRow] = []
    var noteTitles: [UUID: String] = [:]
    var noteKinds: [UUID: DocumentKind] = [:]
    var showingTrash: Bool { scope == .trash }
    var lastFolder: Scope?
    var lastNoteID: UUID?
    var focused = false
    var selectedID: UUID?
    var loadingNote = false
    let fontSize: CGFloat = 16
    let sidebarResize = SidebarResizeHandle()
    let sidebarWidthKey = "workspaceSidebarWidth"
    let minSidebarWidth: CGFloat = 220
    let maxSidebarWidth: CGFloat = 600
    let minEditorWidth: CGFloat = 360
    var preferredSidebarWidth: CGFloat = 290
    var resizeStartWidth: CGFloat = 290
    var sidebarWidth: CGFloat {
        let available = window.contentView?.bounds.width ?? 1000
        return min(preferredSidebarWidth, max(minSidebarWidth,
            min(maxSidebarWidth, available - minEditorWidth - ruleWidth)))
    }
    var navigationWidth: CGFloat { sidebarWidth + ruleWidth }
    let toolbarHeight: CGFloat = 28
    // The Explorer controls and tabs share one header and one bottom rule.
    let workspaceHeaderHeight: CGFloat = 30
    let collapsedHeaderWidth: CGFloat = 32
    let footerHeight: CGFloat = 30
    let ruleWidth: CGFloat = 1
    // Shared spacing for the explorer header, rows and Trash footer.
    let edgeInset: CGFloat = 8
    let controlGap: CGFloat = 6
    let headerControlHeight: CGFloat = 24
    let treeIndent: CGFloat = 16
    var rowDepths: [Int] = []
    let explorerDragType = NSPasteboard.PasteboardType("org.yadegar.workspace-item")
    enum DragItem { case folder(UUID), document(UUID) }
    struct DropTarget { let item: DragItem; let parentID: UUID? }
    enum Format { case bold, italic, underline }

    init(store: NoteStore) {
        self.store = store
        let fs = LocalFileSystem(protectedRoot: store.fileURL.deletingLastPathComponent())
        fileSystem = fs
        workspace = Workspace(fileSystem: fs, notes: Set(store.notes.map(\.id)), folders: Set(store.folders.map(\.id)))
        scope = .folder(store.defaultFolderID)
        expanded = [.folder(store.defaultFolderID)]
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Yadegar"
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        if let value = UserDefaults.standard.string(forKey: themeKey),
           let storedTheme = NotebookTheme(rawValue: value) { theme = storedTheme }
        let savedWidth = UserDefaults.standard.double(forKey: sidebarWidthKey)
        if savedWidth.isFinite && savedWidth >= minSidebarWidth && savedWidth <= maxSidebarWidth {
            preferredSidebarWidth = CGFloat(savedWidth)
        }
        buildInterface()
        applyTheme()
        window.contentMinSize = NSSize(width: 850, height: 400)
        window.setContentSize(NSSize(width: 1000, height: 650))
        window.center()
        let restored = workspace.state.active
        expanded.formUnion(workspace.state.expandedNoteFolders.map { .folder($0) })
        if let restored = restored {
            refreshNotes(preferredID: nil)
            activateTab(restored)
        } else if openTabs.isEmpty {
            refreshNotes(preferredID: store.notes.first(where: { $0.folderID == store.defaultFolderID })?.id)
        } else { refreshNotes(preferredID: nil) }
        workspaceReady = true
        persistWorkspace()
        window.makeFirstResponder(editor)
    }

    func show(_ error: Error) { NSAlert(error: error).runModal() }

    @discardableResult
    func saveNotes() -> Bool {
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        if activeFile != nil {
            // Only user text-change notifications update the working copy.
            // Loading or presenting a file must not silently dirty it.
            updateDiskStatus()
            return true
        }

        do {
            if noteDirty, !loadingNote, !showingTrash, let id = selectedID {
                try store.update(id: id, text: editor.string, styles: extractStyles())
            }
            try store.save()
            noteDirty = false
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
    @objc func saveAction(_ sender: Any?) {
        if let url = activeFile {
            _ = saveNotes()
            _ = saveDiskFile(url)
        } else if saveNotes(), !showingTrash, let id = selectedID {
            refreshNotes(preferredID: id, keepEditedMatch: true)
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { prepareToClose() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(saveDiskAs(_:)), #selector(reloadDiskFile(_:)):
            return activeFile != nil
        case #selector(toggleLineNumbers(_:)):
            menuItem.state = lineNumbers ? .on : .off; return isTextFile && hasDocument
        case #selector(toggleMonospaced(_:)):
            menuItem.state = monospaced ? .on : .off; return !isTextFile && selectedID != nil
        case #selector(closeCurrentTab(_:)):
            return !showingTrash && hasDocument
        case #selector(changeTheme(_:)):
            menuItem.state = (menuItem.representedObject as? String) == theme.rawValue ? .on : .off
            return true
        case #selector(renameNote(_:)), #selector(moveNote(_:)):
            return selectedID != nil && !showingTrash
        case #selector(exportTextFile(_:)):
            return isTextFile && selectedID != nil && !showingTrash
        case #selector(boldText(_:)), #selector(italicText(_:)), #selector(underlineText(_:)), #selector(smallerText(_:)), #selector(largerText(_:)):
            return selectedID != nil && !showingTrash && !isTextFile
        case #selector(moveFolder(_:)), #selector(deleteFolder(_:)):
            if diskSelection == nil, activeFile == nil, selectedID == nil, case .folder(let id) = scope { return id != store.defaultFolderID }
            return false
        case #selector(renameFolder(_:)), #selector(newSubfolder(_:)):
            if diskSelection == nil, activeFile == nil, case .folder = scope { return true }; return false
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
