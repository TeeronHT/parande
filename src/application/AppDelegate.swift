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
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        add("New Note", to: fileMenu, action: #selector(MainWindow.newNote(_:)), key: "n")
        add("New Text File…", to: fileMenu, action: #selector(MainWindow.newTextFile(_:)))
        add("Open File…", to: fileMenu, action: #selector(MainWindow.openFilePanel(_:)), key: "o")
        add("Open Folder…", to: fileMenu, action: #selector(MainWindow.openFolderPanel(_:)), key: "o", shift: true)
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
        add("Find in Workspace", to: editMenu, action: #selector(MainWindow.findNotes(_:)), key: "f")
        editItem.submenu = editMenu
        menu.addItem(editItem)
        let formatItem = NSMenuItem()
        let formatMenu = NSMenu(title: "Format")
        add("Bold", to: formatMenu, action: #selector(MainWindow.boldText(_:)), key: "b")
        add("Italic", to: formatMenu, action: #selector(MainWindow.italicText(_:)), key: "i")
        add("Underline", to: formatMenu, action: #selector(MainWindow.underlineText(_:)), key: "u")
        formatMenu.addItem(.separator())
        add("Larger Text", to: formatMenu, action: #selector(MainWindow.largerText(_:)), key: "+")
        add("Smaller Text", to: formatMenu, action: #selector(MainWindow.smallerText(_:)), key: "-")
        formatItem.submenu = formatMenu
        menu.addItem(formatItem)
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        add("Refresh Workspace", to: viewMenu, action: #selector(MainWindow.refreshWorkspace(_:)))
        add("Toggle Writing Focus", to: viewMenu, action: #selector(MainWindow.toggleFocus(_:)), key: "f", shift: true)
        add("Line Numbers", to: viewMenu, action: #selector(MainWindow.toggleLineNumbers(_:)))
        add("Monospaced Notes", to: viewMenu, action: #selector(MainWindow.toggleMonospaced(_:)))
        viewMenu.addItem(.separator())
        let themeItem = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        themeItem.submenu = controller.makeThemeMenu()
        viewMenu.addItem(themeItem)
        viewItem.submenu = viewMenu
        menu.addItem(viewItem)
        NSApp.mainMenu = menu
    }
}
