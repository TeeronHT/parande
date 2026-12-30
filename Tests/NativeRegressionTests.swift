import AppKit
import XCTest

// Unhosted tests: compile the same non-entry-point production files into this bundle.
// The application delegate is never started; no real notebook is opened.
final class NativeRegressionTests: XCTestCase {
    @MainActor
    func testSearchEntryPoints() async throws {
        let app = NSApplication.shared
        let fm = FileManager.default
        let id = UUID().uuidString
        let root = fm.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let suite = "Parande.SearchTests." + id
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let support = root.appendingPathComponent("support", isDirectory: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: false)
        let store = try NoteStore(directory: support, codec: RTFNoteCodec())
        let note = try store.createNote(text: "Searchable text")
        let owner = MainWindow(store: store, drafts: try DraftStore(directory: support), workspaceDefaults: defaults)
        owner.window.makeKeyAndOrderFront(nil)
        defer {
            owner.finder.dismiss()
            owner.monitor.stop()
            owner.window.close()
        }

        func checkPanel(_ title: String, height: CGFloat) throws {
            let panel = try XCTUnwrap(app.windows.first { $0 is NSPanel && $0.title == title && $0.isVisible })
            let content = try XCTUnwrap(panel.contentView)
            XCTAssertGreaterThanOrEqual(content.bounds.width, 580)
            XCTAssertGreaterThanOrEqual(content.bounds.height, height)
            let field = try XCTUnwrap(content.subviews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
            XCTAssertTrue(content.bounds.contains(field.frame))
            XCTAssertTrue(panel.initialFirstResponder === field)
        }

        owner.activateTab(.note(note))
        XCTAssertTrue(owner.hasDocument)
        owner.findButton.performClick(nil)
        try checkPanel("Search Workspace", height: 410)
        let find = #selector(MainWindow.findInDocument(_:))
        XCTAssertTrue(app.sendAction(find, to: owner, from: nil))
        try checkPanel("Find — this note", height: 106)
        owner.replaceInDocument(nil)
        try checkPanel("Find and Replace — this note", height: 138)
        owner.quickOpen(nil)
        try checkPanel("Quick Open", height: 380)
        owner.finder.dismiss()
        XCTAssertTrue(app.sendAction(find, to: owner, from: nil))
        try checkPanel("Find — this note", height: 106)
        owner.finder.dismiss()
        owner.clearEditor()
        let menuItem = NSMenuItem(title: "Find", action: find, keyEquivalent: "f")
        XCTAssertFalse(owner.validateMenuItem(menuItem))

        // The same selection should produce one match locally and two in the workspace.
        let directory = try owner.fileSystem.createDirectory("project", in: owner.fileSystem.selectedURL(root))
        let first = try owner.fileSystem.createFile("first.txt", in: directory, text: "marker")
        let second = try owner.fileSystem.createFile("second.txt", in: directory, text: "marker")
        try owner.addRoot(directory)
        owner.openDiskFile(second)
        owner.openDiskFile(first)
        owner.editor.setSelectedRange(NSRange(location: 0, length: 6))
        XCTAssertTrue(owner.validateMenuItem(menuItem))
        XCTAssertTrue(app.sendAction(find, to: owner, from: menuItem))
        try checkPanel("Find — first.txt", height: 106)
        for _ in 0..<150 {
            if owner.finder.matches != nil { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(owner.finder.matches?.hits.count, 1)
        XCTAssertTrue(owner.finder.rows.isEmpty)
        owner.findButton.performClick(nil)
        try checkPanel("Search Workspace", height: 410)
        for _ in 0..<150 {
            if !owner.finder.rows.isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(owner.finder.matches)
        XCTAssertEqual(Set(owner.finder.rows.map(\.ref)), Set([DocumentReference.file(first), .file(second)]))
        XCTAssertEqual(owner.activeFile, first)
        XCTAssertEqual(try owner.fileSystem.read(first).text, "marker")
    }

    func testSearch() throws { try SearchTests.main() }

    func testFilesystemAndWorkspace() throws {
        try LocalFileSystemTests.main()
    }

    func testCodeEditor() throws {
        try CodeEditorTests.main()
    }

    @MainActor
    func testCodePresentation() async throws {
        try CodePresentationTests.main()
    }

    @MainActor
    func testEditorScaling() async throws {
        try CodePresentationTests.scaling()
    }

    @MainActor
    func testSearchUndo() async throws { try CodePresentationTests.searchUndo() }

    @MainActor
    func testRichSearchUndo() async throws { try CodePresentationTests.richSearchUndo() }

    @MainActor
    func testCodeEditUndo() async throws {
        try CodePresentationTests.editUndo()
    }

    @MainActor
    func testUntouchedSourceFile() async throws {
        try CodePresentationTests.diskRoundTrip()
    }

    @MainActor
    func testNoteZoomPreservesFormatting() async throws {
        try CodePresentationTests.noteZoom()
    }

    func testEditorLineIndex() throws {
        try EditorLineIndexTests.main()
    }

    @MainActor
    func testNativeRTFNotebook() async throws {
        try NoteStoreTests.main()
    }

    @MainActor
    func testAppKitFormattingUndo() async throws {
        try AppKitFormattingTests.main()
    }

    @MainActor
    func testDocumentSessions() async throws {
        try AppKitFormattingTests.testDocumentSessions()
    }

}
