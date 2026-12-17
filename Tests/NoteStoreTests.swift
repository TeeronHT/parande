import Foundation

@main
struct NoteStoreTests {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Write a library in the original format (without deletedAt).
        struct OldNote: Codable {
            let id: UUID
            let text: String
            let createdAt: Date
            let modifiedAt: Date
        }
        let old = OldNote(id: UUID(), text: "خاطرات کودکی من", createdAt: Date(), modifiedAt: Date())
        let original = try JSONEncoder().encode([old])
        let file = folder.appendingPathComponent("notes.json")
        try original.write(to: file)
        var store = try NoteStore(directory: folder)
        precondition(store.notes.count == 1 && store.notes[0].text == old.text)
        let id = store.createNote()
        try store.update(id: id, text: "English and فارسی")
        try store.save()
        let backupDir = folder.appendingPathComponent("Backups")
        let backups = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
        precondition(backups.count == 1)
        let backup = try Data(contentsOf: backups[0])
        precondition(backup == original)
        try store.moveToTrash(id: id)
        precondition(store.notes.count == 1 && store.trashedNotes.first?.id == id)
        try store.update(id: id, text: "Should not change")
        store = try NoteStore(directory: folder)
        precondition(store.trashedNotes.first?.text == "English and فارسی")
        try store.restore(id: id)
        store = try NoteStore(directory: folder)
        precondition(store.notes.count == 2 && store.trashedNotes.isEmpty)
        try store.moveToTrash(id: id)
        try store.moveToTrash(id: old.id)
        precondition(store.notes.count == 1 && store.notes[0].text.isEmpty && store.trashedNotes.count == 2)
        let savedBackup = try Data(contentsOf: backups[0])
        precondition(savedBackup == original)
        // Folder and formatting metadata are stored in the same atomic library.
        let family = try store.createFolder(name: "  خانواده  ")
        let empty = try store.createFolder(name: "Empty folder")
        precondition(store.folders.count == 2)
        do {
            _ = try store.createFolder(name: "empty FOLDER")
            fatalError("Duplicate folder name accepted")
        } catch { }
        try store.renameFolder(id: empty, name: "Childhood")
        let rich = store.createNote(folderID: family)
        let content = "سلام 😀 English"
        let runs = [TextStyleRun(location: 0, length: 4, bold: true),
                    TextStyleRun(location: 5, length: 2, underline: true),
                    TextStyleRun(location: 8, length: 7, italic: true)]
        try store.update(id: rich, text: content, styles: runs)
        try store.renameNote(id: rich, title: "  خاطرات  ")
        try store.save()
        store = try NoteStore(directory: folder)
        precondition(store.notes.first?.id == rich)
        let reloaded = store.notes.first { $0.id == rich }!
        precondition(reloaded.text == content && reloaded.styles == runs)
        precondition(reloaded.folderID == family && reloaded.title == "خاطرات")
        precondition(store.folders.contains { $0.id == empty && $0.name == "Childhood" })
        try store.moveNote(id: rich, to: empty)
        try store.moveToTrash(id: rich)
        store = try NoteStore(directory: folder)
        precondition(store.trashedNotes.first { $0.id == rich }?.folderID == empty)
        try store.restore(id: rich)
        precondition(store.notes.first { $0.id == rich }?.styles == runs)
        try store.renameNote(id: rich, title: "")
        precondition(store.notes.first { $0.id == rich }?.title == content)
        try store.moveNote(id: rich, to: nil)
        store = try NoteStore(directory: folder)
        precondition(store.notes.first { $0.id == rich }?.folderID == nil)
        precondition(!Note.validStyles([TextStyleRun(location: 5, length: 1, bold: true)], in: content))
        do {
            try store.update(id: rich, text: content, styles: [TextStyleRun(location: 999, length: 1, bold: true)])
            fatalError("Invalid style range accepted")
        } catch { }
        precondition(store.notes.first { $0.id == rich }?.styles == runs)
        do {
            try store.moveNote(id: rich, to: UUID())
            fatalError("Unknown folder accepted")
        } catch { }
        try store.save()
        let beforeNoChange = try Data(contentsOf: file)
        try store.save()
        let afterNoChange = try Data(contentsOf: file)
        precondition(beforeNoChange == afterNoChange)
        // Permanent deletion must remove all revisions by ID, even if text
        // and titles have changed. Other notes/folders and snapshots survive.
        let historyURL = backupDir.appendingPathComponent("notes-2001-01-01.json")
        let historical = try JSONDecoder().decode(NoteLibrary.self, from: beforeNoChange)
        try JSONEncoder().encode(historical).write(to: historyURL)
        do {
            try store.purgeTrash(ids: [rich])
            fatalError("Active note accepted for permanent deletion")
        } catch { }
        try store.moveToTrash(id: rich)
        let badBackup = backupDir.appendingPathComponent("notes-2001-01-02.json")
        try Data("bad backup".utf8).write(to: badBackup)
        let untouched = try Data(contentsOf: historyURL)
        do {
            try store.purgeTrash(ids: [rich])
            fatalError("Purge accepted corrupt backup")
        } catch { }
        precondition(store.trashedNotes.contains { $0.id == rich })
        let stillUntouched = try Data(contentsOf: historyURL)
        precondition(untouched == stillUntouched)
        try FileManager.default.removeItem(at: badBackup)
        try store.purgeTrash(ids: [rich, old.id])
        try store.save()
        store = try NoteStore(directory: folder)
        precondition(!store.trashedNotes.contains { $0.id == rich || $0.id == old.id })
        let redacted = try JSONDecoder().decode(NoteLibrary.self, from: Data(contentsOf: historyURL))
        precondition(redacted.notes == historical.notes.filter { $0.id != rich && $0.id != old.id })
        precondition(redacted.folders == historical.folders)
        let redactedLegacy = try JSONDecoder().decode(NoteLibrary.self, from: Data(contentsOf: backups[0]))
        precondition(redactedLegacy.notes.isEmpty)
        try store.purgeTrash(ids: Set(store.trashedNotes.map(\.id)))
        store = try NoteStore(directory: folder)
        precondition(store.trashedNotes.isEmpty && !store.notes.isEmpty)
        // A future schema must never be opened or overwritten by this version.
        var unsupported = try JSONDecoder().decode(NoteLibrary.self, from: Data(contentsOf: file))
        unsupported.version = 99
        let futureData = try JSONEncoder().encode(unsupported)
        try futureData.write(to: file)
        do {
            _ = try NoteStore(directory: folder)
            fatalError("Unsupported library accepted")
        } catch { }
        let afterFuture = try Data(contentsOf: file)
        precondition(afterFuture == futureData)
        // Refuse to overwrite an unreadable library on launch.
        let corrupt = Data("not json".utf8)
        try corrupt.write(to: file)
        do {
            _ = try NoteStore(directory: folder)
            fatalError("Corrupt library was accepted")
        } catch { }
        let preserved = try Data(contentsOf: file)
        precondition(preserved == corrupt)
        print("NoteStore tests passed (legacy migration, folders, titles, formatting, trash, backups, invalid data)")
    }
}
