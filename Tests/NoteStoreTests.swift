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
        store.update(id: id, text: "English and فارسی")
        try store.save()
        let backupDir = folder.appendingPathComponent("Backups")
        let backups = try FileManager.default.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
        precondition(backups.count == 1)
        let backup = try Data(contentsOf: backups[0])
        precondition(backup == original)
        try store.moveToTrash(id: id)
        precondition(store.notes.count == 1 && store.trashedNotes.first?.id == id)
        store.update(id: id, text: "Should not change")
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
        // Refuse to overwrite an unreadable library on launch.
        let corrupt = Data("not json".utf8)
        try corrupt.write(to: file)
        do {
            _ = try NoteStore(directory: folder)
            fatalError("Corrupt library was accepted")
        } catch { }
        let preserved = try Data(contentsOf: file)
        precondition(preserved == corrupt)
        print("NoteStore tests passed")
    }
}
