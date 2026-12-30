import AppKit
import os

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "local.parande", category: "application")
    private var mainWindow: MainWindow?
    private var notebookLock: NotebookLock?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let directory = support.appendingPathComponent("Parande", isDirectory: true)
            notebookLock = try NotebookLock(directory: directory)
            let store = try NoteStore(directory: directory, codec: RTFNoteCodec())
            let drafts = try DraftStore(directory: directory)
            let controller = MainWindow(store: store, drafts: drafts)
            mainWindow = controller
            installMenu(controller: controller)
            controller.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            if !drafts.warnings.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Some recovery drafts could not be opened."
                alert.informativeText =
                    "The original files and unreadable drafts have not been changed. Inspect the recovery directory in Application Support/Parande."
                alert.runModal()
            }
        } catch {
            logger.error("Notebook startup failed")
            let alert = NSAlert()
            alert.messageText = "Parande could not open your notes."
            alert.informativeText = "Your existing notes have not been replaced.\n\n\(error.localizedDescription)"
            alert.alertStyle = .critical
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let mainWindow = mainWindow else { return .terminateNow }
        if mainWindow.prepareToClose() { return .terminateNow }
        return .terminateCancel
    }

    private func installMenu(controller: MainWindow) {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Parande")
        appMenu.addItem(withTitle: "Quit Parande", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)

        func add(_ title: String, to submenu: NSMenu, action: Selector, key: String = "", shift: Bool = false) {
            let item = submenu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = controller
            if shift { item.keyEquivalentModifierMask = [.command, .shift] }
        }
        add("Settings…", to: appMenu, action: #selector(MainWindow.openPreferences(_:)), key: ",")
        if let settings = appMenu.items.last {
            appMenu.removeItem(settings)
            appMenu.insertItem(settings, at: 0)
            appMenu.insertItem(.separator(), at: 1)
        }
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        add("New Note", to: fileMenu, action: #selector(MainWindow.newNote(_:)), key: "n")
        add("New Text File…", to: fileMenu, action: #selector(MainWindow.newTextFile(_:)))
        add("Open File…", to: fileMenu, action: #selector(MainWindow.openFilePanel(_:)), key: "o")
        add("Open Folder…", to: fileMenu, action: #selector(MainWindow.openFolderPanel(_:)), key: "o", shift: true)
        add("Open Recent…", to: fileMenu, action: #selector(MainWindow.showRecent(_:)))
        add("Reopen Closed Tab", to: fileMenu, action: #selector(MainWindow.reopenTab(_:)), key: "t", shift: true)
        add("Reveal in Finder", to: fileMenu, action: #selector(MainWindow.revealActive(_:)))
        add("Copy Path", to: fileMenu, action: #selector(MainWindow.copyPath(_:)))
        add("Copy Relative Path", to: fileMenu, action: #selector(MainWindow.copyPath(_:)))
        fileMenu.items.last?.tag = 1
        add("Import into Notebook…", to: fileMenu, action: #selector(MainWindow.importTextFile(_:)))
        add("Export Note as RTF…", to: fileMenu, action: #selector(MainWindow.exportTextFile(_:)))
        add("Export Notebook…", to: fileMenu, action: #selector(MainWindow.exportNotebook(_:)))
        add("New Folder…", to: fileMenu, action: #selector(MainWindow.newFolder(_:)), key: "n", shift: true)
        add("New Subfolder…", to: fileMenu, action: #selector(MainWindow.newSubfolder(_:)))
        add("Save", to: fileMenu, action: #selector(MainWindow.saveAction(_:)), key: "s")
        add("Save Copy As…", to: fileMenu, action: #selector(MainWindow.saveDiskAs(_:)), key: "s", shift: true)
        add("Reload File from Disk…", to: fileMenu, action: #selector(MainWindow.reloadDiskFile(_:)))
        add("Close Editor Tab", to: fileMenu, action: #selector(MainWindow.closeCurrentTab(_:)), key: "w")
        fileMenu.addItem(.separator())
        add("Rename Note…", to: fileMenu, action: #selector(MainWindow.renameNote(_:)), key: "r", shift: true)
        add("Rename Folder…", to: fileMenu, action: #selector(MainWindow.renameFolder(_:)))
        add("Move Folder…", to: fileMenu, action: #selector(MainWindow.moveFolder(_:)))
        add("Delete Folder…", to: fileMenu, action: #selector(MainWindow.deleteFolder(_:)))
        add("Move Note…", to: fileMenu, action: #selector(MainWindow.moveNote(_:)), key: "m", shift: true)
        add("Move Note to Trash", to: fileMenu, action: #selector(MainWindow.changeTrashState(_:)))
        add("Delete Permanently…", to: fileMenu, action: #selector(MainWindow.deletePermanently(_:)))
        add("Empty Trash…", to: fileMenu, action: #selector(MainWindow.emptyTrash(_:)))
        add("Show / Hide Trash", to: fileMenu, action: #selector(MainWindow.toggleTrash(_:)))
        fileItem.submenu = fileMenu
        menu.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        for (title, action, key) in [
            ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
            ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"),
        ] {
            editMenu.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        editMenu.addItem(.separator())
        add("Find…", to: editMenu, action: #selector(MainWindow.findInDocument(_:)), key: "f")
        add("Replace…", to: editMenu, action: #selector(MainWindow.replaceInDocument(_:)), key: "f")
        editMenu.items.last?.keyEquivalentModifierMask = [.command, .option]
        add("Find Next", to: editMenu, action: #selector(MainWindow.nextMatch(_:)), key: "g")
        add("Find Previous", to: editMenu, action: #selector(MainWindow.previousMatch(_:)), key: "g", shift: true)
        add("Search Workspace…", to: editMenu, action: #selector(MainWindow.findInWorkspace(_:)), key: "f", shift: true)
        editMenu.addItem(.separator())
        add("Toggle Line Comment", to: editMenu, action: #selector(MainWindow.toggleCodeComment(_:)), key: "/")
        editItem.submenu = editMenu
        menu.addItem(editItem)
        let formatItem = NSMenuItem()
        let formatMenu = NSMenu(title: "Format")
        add("Bold", to: formatMenu, action: #selector(MainWindow.boldText(_:)), key: "b")
        formatMenu.items.last?.keyEquivalentModifierMask = [.command, .option]
        add("Italic", to: formatMenu, action: #selector(MainWindow.italicText(_:)), key: "i")
        add("Underline", to: formatMenu, action: #selector(MainWindow.underlineText(_:)), key: "u")
        formatMenu.addItem(.separator())
        add("Larger Text", to: formatMenu, action: #selector(MainWindow.largerText(_:)))
        add("Smaller Text", to: formatMenu, action: #selector(MainWindow.smallerText(_:)))
        formatItem.submenu = formatMenu
        menu.addItem(formatItem)
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        add("Refresh Workspace", to: viewMenu, action: #selector(MainWindow.refreshWorkspace(_:)))
        add("Toggle Explorer", to: viewMenu, action: #selector(MainWindow.toggleFocus(_:)), key: "b")
        add("Filter Explorer", to: viewMenu, action: #selector(MainWindow.toggleWorkspaceSearch(_:)))
        add("Line Numbers", to: viewMenu, action: #selector(MainWindow.toggleLineNumbers(_:)))
        add("Monospaced Notes", to: viewMenu, action: #selector(MainWindow.toggleMonospaced(_:)))
        add("Zoom In", to: viewMenu, action: #selector(MainWindow.zoomIn(_:)), key: "=")
        add("Zoom Out", to: viewMenu, action: #selector(MainWindow.zoomOut(_:)), key: "-")
        add("Reset Zoom", to: viewMenu, action: #selector(MainWindow.resetZoom(_:)), key: "0")
        viewMenu.addItem(.separator())
        add("Word Wrap", to: viewMenu, action: #selector(MainWindow.toggleCodeWrap(_:)))
        add("Indent Using Spaces", to: viewMenu, action: #selector(MainWindow.toggleCodeSpaces(_:)))
        let tabWidthItem = NSMenuItem(title: "Tab Width", action: nil, keyEquivalent: "")
        let tabWidthMenu = NSMenu(title: "Tab Width")
        for width in [2, 4, 8] {
            let item = tabWidthMenu.addItem(withTitle: String(width), action: #selector(MainWindow.setCodeTabWidth(_:)), keyEquivalent: "")
            item.target = controller
            item.tag = width
        }
        tabWidthItem.submenu = tabWidthMenu
        viewMenu.addItem(tabWidthItem)
        viewMenu.addItem(.separator())
        let themeItem = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        themeItem.submenu = controller.makeThemeMenu()
        viewMenu.addItem(themeItem)
        viewItem.submenu = viewMenu
        menu.addItem(viewItem)
        let goItem = NSMenuItem()
        let goMenu = NSMenu(title: "Go")
        add("Back", to: goMenu, action: #selector(MainWindow.goBack(_:)), key: "[")
        add("Forward", to: goMenu, action: #selector(MainWindow.goForward(_:)), key: "]")
        add("Quick Open…", to: goMenu, action: #selector(MainWindow.quickOpen(_:)), key: "p")
        add("Go to Line…", to: goMenu, action: #selector(MainWindow.goToLine(_:)), key: "g")
        goMenu.items.last?.keyEquivalentModifierMask = [.control]
        goItem.submenu = goMenu
        menu.addItem(goItem)
        NSApp.mainMenu = menu
    }
}
