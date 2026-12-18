import Foundation

#if canImport(AppKit)
    import AppKit
#endif

// The Linux codec exercises the storage layer only. On macOS run the same
// suite with actual AppKit RTF serialization.
#if !canImport(AppKit)
    struct TestCodec: NoteCodec {
        struct Value: Codable {
            var text: String
            var styles: [TextStyleRun]
        }
        func encode(text: String, styles: [TextStyleRun]) throws -> Data {
            try JSONEncoder().encode(Value(text: text, styles: styles))
        }
        func decode(_ bytes: Data) throws -> (text: String, styles: [TextStyleRun]) {
            let v = try JSONDecoder().decode(Value.self, from: bytes)
            return (v.text, v.styles)
        }
    }
#endif
#if !PARANDE_XCTEST
    @main
#endif
@MainActor
struct NoteStoreTests {
    static func main() throws {
        #if canImport(AppKit)
            _ = NSApplication.shared
            let codec = RTFNoteCodec()
        #else
            let codec = TestCodec()
        #endif
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        // Reject old directory spellings on both case-sensitive and insensitive volumes.
        let oldRoot = root.appendingPathComponent("Notebook", isDirectory: true)
        try fm.createDirectory(at: oldRoot, withIntermediateDirectories: false)
        try expectRejection("legacy root spelling") { _ = try NoteStore(directory: root, codec: codec) }
        try expect(fm.contentsOfDirectory(atPath: root.path) == ["Notebook"])
        try fm.removeItem(at: oldRoot)
        let legacy = root.appendingPathComponent("notes.json")
        try Data("legacy test data".utf8).write(to: legacy)
        var store = try NoteStore(directory: root, codec: codec)
        let newRoot = root.appendingPathComponent("notebook", isDirectory: true)
        try expect(Set(fm.contentsOfDirectory(atPath: newRoot.path)) == ["Notes", ".trash"])
        let trash = newRoot.appendingPathComponent(".trash")
        try fm.removeItem(at: trash)
        let oldTrash = newRoot.appendingPathComponent(".Trash")
        try fm.createDirectory(at: oldTrash, withIntermediateDirectories: false)
        try expectRejection("legacy trash spelling") { _ = try NoteStore(directory: root, codec: codec) }
        try expect(Set(fm.contentsOfDirectory(atPath: newRoot.path)) == ["Notes", ".Trash"])
        try fm.removeItem(at: oldTrash)
        try fm.createDirectory(at: trash, withIntermediateDirectories: false)
        let defaultID = store.defaultFolderID
        try expect(store.notes.isEmpty)
        let family = try store.createFolder(name: "Family")
        let nested = try store.createFolder(name: "Childhood", parentID: family)
        let a = try store.createNote(folderID: nested)
        let b = try store.createNote()
        let text = "سلام 😀 English\nNext line\n"
        let styles = [
            TextStyleRun(location: 0, length: 4, bold: true, pointSize: 20),
            TextStyleRun(location: 5, length: 2, underline: true, pointSize: 24),
            TextStyleRun(location: 8, length: 7, italic: true),
        ]
        try store.update(id: a, text: text, styles: styles)
        try store.save()
        let before = try store.exportBytes(id: b)
        try store.renameNote(id: a, title: "Memories")
        try store.renameFolder(id: family, name: "Family history")
        try expect(!store.canMoveFolder(id: family, to: nested))
        try expect(!store.canMoveFolder(id: defaultID, to: family))
        try store.moveFolder(id: nested, to: nil)
        store = try NoteStore(directory: root, codec: codec)
        try expect(store.defaultFolderID == defaultID)
        guard let loaded = store.notes.first(where: { $0.id == a }) else {
            throw RegressionFailure(message: "Missing reloaded note")
        }
        try expect(
            loaded.text.utf8.elementsEqual(text.utf8) && loaded.styles == styles && loaded.title == "Memories"
                && loaded.folderID == nested)
        let actual = root.appendingPathComponent("notebook/Childhood/\(a.uuidString)--Memories.rtf")
        try expect(fm.fileExists(atPath: actual.path))
        let unchanged = try store.exportBytes(id: b)
        try expect(unchanged == before)
        try store.moveToTrash(id: a)
        store = try NoteStore(directory: root, codec: codec)
        try expect(store.trashedNotes.first?.id == a)
        try store.restore(id: a)
        try expect(store.notes.first { $0.id == a }?.folderID == nested)
        try store.deleteFolder(id: nested)
        try expect(store.trashedNotes.contains { $0.id == a })
        try store.restore(id: a)
        try expect(store.notes.first { $0.id == a }?.folderID == defaultID)
        try store.moveToTrash(id: a)
        try store.purgeTrash(ids: [a])
        store = try NoteStore(directory: root, codec: codec)
        try expect(store.notes.map(\.id) == [b] && store.trashedNotes.isEmpty)
        let bytes = try Data(contentsOf: legacy)
        try expect(bytes == Data("legacy test data".utf8))
        try expectRejection("unsafe name accepted") { _ = try store.createFolder(name: "../escape") }
        try expectRejection("duplicate folder accepted") { _ = try store.createFolder(name: "notes") }
        let exportDir = try LocalFileSystem(protectedRoot: nil).createDirectory("Exports", in: root)
        let exportFS = LocalFileSystem(protectedRoot: store.fileURL)
        let exported = try store.exportNotebook(to: exportDir, using: exportFS)
        let exportedB = exported.appendingPathComponent("Notes/\(b.uuidString).rtf")
        let exportedBytes = try Data(contentsOf: exportedB)
        try expect(exportedBytes == before)
        try expectRejection("export collision accepted") {
            _ = try store.exportNotebook(to: exportDir, using: exportFS)
        }
        let stillExported = try Data(contentsOf: exportedB)
        try expect(stillExported == before)
        let bURL = root.appendingPathComponent("notebook/Notes/\(b.uuidString).rtf")
        let changed = try codec.encode(text: "outside edit", styles: [])
        try changed.write(to: bURL)
        try store.update(id: b, text: "inside edit")
        try expectRejection("conflict accepted") { try store.save() }
        let disk = try Data(contentsOf: bURL)
        try expect(disk == changed)
        store = try NoteStore(directory: root, codec: codec)
        try expect(store.notes.first?.text == "outside edit")
        let link = root.appendingPathComponent("notebook/Notes/\(UUID()).rtf")
        try fm.createSymbolicLink(at: link, withDestinationURL: bURL)
        try expectRejection("symlink accepted") { _ = try NoteStore(directory: root, codec: codec) }
        try fm.removeItem(at: link)
        let invalid = Data("not a note".utf8)
        try invalid.write(to: bURL)
        try expectRejection("malformed note accepted") { _ = try NoteStore(directory: root, codec: codec) }
        let untouched = try Data(contentsOf: bURL)
        try expect(untouched == invalid)
        #if canImport(AppKit)
            print("Native RTF notebook tests passed")
        #else
            print("Notebook filesystem tests passed (test codec; RTF requires macOS)")
        #endif
    }
}
