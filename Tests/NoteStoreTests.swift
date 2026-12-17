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
        let startupID = store.defaultFolderID
        precondition(store.folders.count == 1 && store.folders[0].name == "Notes")
        precondition(store.notes[0].folderID == startupID)
        let id = store.createNote()
        precondition(store.notes.first(where: { $0.id == id })?.folderID == startupID)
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
        precondition(store.folders.count == 3)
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
        // Point sizes are independently persisted with other traits, including
        // UTF-16 spans over emoji, and do not change the underlying text bytes.
        let sized = [TextStyleRun(location: 0, length: 4, bold: true, pointSize: 20),
                     TextStyleRun(location: 5, length: 2, underline: true, pointSize: 24),
                     TextStyleRun(location: 8, length: 7, italic: true)]
        try store.update(id: rich, text: content, styles: sized)
        try store.save()
        store = try NoteStore(directory: folder)
        let sizedReload = store.notes.first { $0.id == rich }!
        precondition(sizedReload.text.utf8.elementsEqual(content.utf8) && sizedReload.styles == sized)
        precondition(!Note.validStyles([TextStyleRun(location: 0, length: 4, pointSize: 45)], in: content))
        precondition(!Note.validStyles([TextStyleRun(location: 5, length: 1, pointSize: 20)], in: content))
        do {
            try store.update(id: rich, text: content, styles: [TextStyleRun(location: 0, length: 4, pointSize: 0)])
            fatalError("Invalid font size accepted")
        } catch { }
        precondition(store.notes.first { $0.id == rich }?.styles == sized)
        try store.update(id: rich, text: content, styles: runs)
        try store.save()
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
        precondition(store.notes.first { $0.id == rich }?.folderID == startupID)
        precondition(store.defaultFolderID == startupID)
        precondition((store.notes + store.trashedNotes).allSatisfy { $0.folderID != nil })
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
        // The default folder survives a rename and restart without being recreated.
        try store.renameFolder(id: startupID, name: "Journal")
        store = try NoteStore(directory: folder)
        precondition(store.defaultFolderID == startupID)
        precondition(store.folders.count == 3 && store.folders.contains { $0.id == startupID && $0.name == "Journal" })
        // Migrate a versioned library with pre-existing folders and trashed unfiled notes.
        let migrationDir = folder.appendingPathComponent("migration")
        try FileManager.default.createDirectory(at: migrationDir, withIntermediateDirectories: true)
        let existingNotes = Folder(name: "Notes")
        let existingOther = Folder(name: "Family")
        let unfiled = Note(text: "Unfiled")
        var deletedUnfiled = Note(text: "Deleted")
        deletedUnfiled.deletedAt = Date()
        let filed = Note(text: "Already filed", folderID: existingOther.id)
        let oldVersion = NoteLibrary(notes: [unfiled, deletedUnfiled, filed], folders: [existingNotes, existingOther])
        try JSONEncoder().encode(oldVersion).write(to: migrationDir.appendingPathComponent("notes.json"))
        let migrated = try NoteStore(directory: migrationDir)
        precondition(migrated.defaultFolderID == existingNotes.id && migrated.folders.count == 2)
        precondition(migrated.notes.first { $0.id == unfiled.id }?.folderID == existingNotes.id)
        precondition(migrated.notes.first { $0.id == filed.id }?.folderID == existingOther.id)
        precondition(migrated.trashedNotes.first { $0.id == deletedUnfiled.id }?.folderID == existingNotes.id)
        // Nested folders: root/sibling semantics, scoped names, restart,
        // note movement, backup redaction and malformed hierarchy rejection.
        let nestedDir = folder.appendingPathComponent("nested")
        var nested = try NoteStore(directory: nestedDir)
        let rootID = nested.defaultFolderID
        let rootSibling = try nested.createFolder(name: "Family")
        let childID = try nested.createFolder(name: "Family", parentID: rootID)
        let grandchildID = try nested.createFolder(name: "Childhood", parentID: childID)
        _ = try nested.createFolder(name: "Childhood", parentID: rootSibling)
        do {
            _ = try nested.createFolder(name: "family", parentID: rootID)
            fatalError("Duplicate sibling accepted")
        } catch { }
        do {
            _ = try nested.createFolder(name: "Invalid", parentID: UUID())
            fatalError("Missing parent accepted")
        } catch { }
        try nested.renameFolder(id: childID, name: "Memories")
        precondition(nested.folderPath(id: grandchildID).map(\.name) == ["Notes", "Memories", "Childhood"])
        let nestedNote = nested.createNote(folderID: grandchildID)
        try nested.update(id: nestedNote, text: "Nested فارسی")
        try nested.save()
        nested = try NoteStore(directory: nestedDir)
        precondition(nested.folderPath(id: grandchildID).map(\.id) == [rootID, childID, grandchildID])
        precondition(nested.notes.first(where: { $0.id == nestedNote })?.folderID == grandchildID)
        try nested.moveNote(id: nestedNote, to: rootSibling)
        try nested.moveToTrash(id: nestedNote)
        try nested.restore(id: nestedNote)
        precondition(nested.notes.first(where: { $0.id == nestedNote })?.folderID == rootSibling)
        try nested.moveNote(id: nestedNote, to: grandchildID)
        let nestedFile = nestedDir.appendingPathComponent("notes.json")
        let nestedHistory = nestedDir.appendingPathComponent("Backups/notes-2000-01-01.json")
        let snapshot = try Data(contentsOf: nestedFile)
        try snapshot.write(to: nestedHistory)
        try nested.moveToTrash(id: nestedNote)
        try nested.purgeTrash(ids: [nestedNote])
        let cleaned = try JSONDecoder().decode(NoteLibrary.self, from: Data(contentsOf: nestedHistory))
        precondition(!cleaned.notes.contains { $0.id == nestedNote })
        precondition(cleaned.folders.first(where: { $0.id == grandchildID })?.parentID == childID)
        let valid = try JSONDecoder().decode(NoteLibrary.self, from: Data(contentsOf: nestedFile))
        precondition(valid.version == 4)
        for badParent in [grandchildID, UUID()] {
            var malformed = valid
            malformed.folders[malformed.folders.firstIndex { $0.id == childID }!].parentID = badParent
            let invalid = try JSONEncoder().encode(malformed)
            try invalid.write(to: nestedFile)
            do {
                _ = try NoteStore(directory: nestedDir)
                fatalError("Cyclic or orphaned folder accepted")
            } catch { }
            let unchanged = try Data(contentsOf: nestedFile)
            precondition(unchanged == invalid)
        }
        // Distinct document kinds: old notes remain rich; code content is exact
        // UTF-8 text, with explicit names and no stored styling.
        let dualDir = folder.appendingPathComponent("dual")
        var dual = try NoteStore(directory: dualDir)
        let originalNote = dual.notes[0].id
        try dual.update(id: originalNote, text: "فارسی", styles: [TextStyleRun(location: 0, length: 1, bold: true)])
        let codeID = try dual.createTextFile(name: "script.py", text: "a = 1\r\n    # فارسی\n")
        let exact = "e\u{301}\r\n\tprint(1)\n"
        try dual.update(id: codeID, text: exact, styles: [TextStyleRun(location: 0, length: 1, bold: true)])
        try dual.save()
        dual = try NoteStore(directory: dualDir)
        let plain = dual.notes.first { $0.id == codeID }!
        precondition(plain.documentKind == .plainText && plain.title == "script.py" && plain.styles == nil)
        precondition(plain.text.utf8.elementsEqual(exact.utf8))
        precondition(dual.notes.first { $0.id == originalNote }?.documentKind == .note)
        precondition(dual.notes.first { $0.id == originalNote }?.styles?.first?.bold == true)
        let composed = "é\r\n\tprint(1)\n"
        try dual.update(id: codeID, text: composed)
        try dual.save()
        dual = try NoteStore(directory: dualDir)
        precondition(dual.notes.first { $0.id == codeID }!.text.utf8.elementsEqual(composed.utf8))
        for name in ["", "../script.py", "SCRIPT.PY"] {
            do { _ = try dual.createTextFile(name: name); fatalError("Invalid or duplicate name accepted") } catch { }
        }
        try dual.renameNote(id: codeID, title: "main.py")
        let codeFolder = try dual.createFolder(name: "Code")
        try dual.moveNote(id: codeID, to: codeFolder)
        try dual.moveToTrash(id: codeID)
        try dual.restore(id: codeID)
        precondition(dual.notes.first { $0.id == codeID }?.title == "main.py")
        precondition(dual.notes.first { $0.id == codeID }?.folderID == codeFolder)
        let codeHistory = dualDir.appendingPathComponent("Backups/notes-2000-01-01.json")
        try Data(contentsOf: dual.fileURL).write(to: codeHistory)
        try dual.moveToTrash(id: codeID)
        try dual.purgeTrash(ids: [codeID])
        let cleanHistory = try JSONDecoder().decode(NoteLibrary.self, from: Data(contentsOf: codeHistory))
        precondition(!cleanHistory.notes.contains { $0.id == codeID })
        precondition(cleanHistory.notes.contains { $0.id == originalNote })
        print("Document-kind tests passed")
        // Folder operations are storage transactions. Moves preserve identities,
        // nested contents, formatting and deleted document associations.
        let organizationDir = folder.appendingPathComponent("organization")
        var organization = try NoteStore(directory: organizationDir)
        let root = organization.defaultFolderID
        let source = try organization.createFolder(name: "Source")
        let target = try organization.createFolder(name: "Target")
        let branch = try organization.createFolder(name: "Branch", parentID: source)
        let leaf = try organization.createFolder(name: "Leaf", parentID: branch)
        let otherBranch = try organization.createFolder(name: "Branch", parentID: target)
        let story = organization.createNote(folderID: leaf)
        let storyText = "سلام 😀\nMemories"
        let storyStyles = [TextStyleRun(location: 0, length: 4, bold: true)]
        try organization.update(id: story, text: storyText, styles: storyStyles)
        let script = try organization.createTextFile(name: "main.py", text: "print(1)\n", folderID: branch)
        let alreadyDeleted = organization.createNote(folderID: leaf)
        try organization.update(id: alreadyDeleted, text: "Previously deleted")
        try organization.moveToTrash(id: alreadyDeleted)
        let priorDeletion = organization.trashedNotes.first { $0.id == alreadyDeleted }!.deletedAt
        let unrelated = organization.createNote(folderID: target)
        try organization.update(id: unrelated, text: "Keep me")
        try organization.save()
        let beforeInvalid = try Data(contentsOf: organization.fileURL)
        precondition(!organization.canMoveFolder(id: root, to: target))
        precondition(!organization.canMoveFolder(id: source, to: source))
        precondition(!organization.canMoveFolder(id: source, to: leaf))
        precondition(!organization.canMoveFolder(id: branch, to: target))
        precondition(!organization.canMoveFolder(id: branch, to: source))
        precondition(!organization.canMoveFolder(id: branch, to: UUID()))
        precondition(!organization.canMoveFolder(id: UUID(), to: nil))
        for (id, parent) in [(root, target), (source, source), (source, leaf), (branch, target), (branch, UUID())] {
            do { try organization.moveFolder(id: id, to: parent); fatalError("Invalid folder move accepted") } catch { }
        }
        for id in [root, UUID()] {
            do { try organization.deleteFolder(id: id); fatalError("Invalid folder deletion accepted") } catch { }
        }
        let afterInvalid = try Data(contentsOf: organization.fileURL)
        precondition(beforeInvalid == afterInvalid)
        // Rejected duplicate file drops must not change storage.
        let conflict = try organization.createTextFile(name: "MAIN.PY", folderID: target)
        precondition(!organization.canMoveNote(id: script, to: target))
        precondition(!organization.canMoveNote(id: alreadyDeleted, to: target))
        precondition(!organization.canMoveNote(id: script, to: branch))
        precondition(!organization.canMoveNote(id: UUID(), to: target))
        precondition(!organization.canMoveNote(id: story, to: UUID()))
        do { try organization.moveNote(id: script, to: target); fatalError("Duplicate file move accepted") } catch { }
        try organization.moveToTrash(id: conflict)
        precondition(organization.canMoveNote(id: script, to: target))
        try organization.moveNote(id: script, to: target)
        try organization.moveNote(id: script, to: branch)
        try organization.renameFolder(id: otherBranch, name: "Other branch")
        precondition(organization.canMoveFolder(id: branch, to: target))
        try organization.moveFolder(id: branch, to: target)
        organization = try NoteStore(directory: organizationDir)
        precondition(organization.folderPath(id: leaf).map(\.id) == [target, branch, leaf])
        precondition(organization.notes.first { $0.id == story }?.folderID == leaf)
        precondition(organization.notes.first { $0.id == story }?.styles == storyStyles)
        precondition(organization.trashedNotes.first { $0.id == alreadyDeleted }?.folderID == leaf)
        precondition(organization.canMoveFolder(id: branch, to: nil))
        try organization.moveFolder(id: branch, to: nil)
        precondition(organization.folderPath(id: leaf).map(\.id) == [branch, leaf])
        precondition(organization.folderSubtree(id: branch) == Set([branch, leaf]))
        // Delete a subtree with active and already-trashed documents. No
        // permanent data deletion, no dangling references, unrelated data safe.
        let organizationHistory = organizationDir.appendingPathComponent("Backups/notes-2000-01-01.json")
        try Data(contentsOf: organization.fileURL).write(to: organizationHistory)
        try organization.deleteFolder(id: branch)
        organization = try NoteStore(directory: organizationDir)
        precondition(organization.folderSubtree(id: branch).isEmpty)
        precondition(!organization.folders.contains { $0.id == branch || $0.id == leaf })
        precondition(organization.folders.contains { $0.id == target })
        precondition(organization.notes.first { $0.id == unrelated }?.text == "Keep me")
        for id in [story, script, alreadyDeleted] {
            precondition(organization.trashedNotes.first { $0.id == id }?.folderID == root)
        }
        precondition(organization.trashedNotes.first { $0.id == alreadyDeleted }?.deletedAt == priorDeletion)
        try organization.restore(id: story)
        try organization.restore(id: script)
        precondition(organization.notes.first { $0.id == story }?.text == storyText)
        precondition(organization.notes.first { $0.id == story }?.styles == storyStyles)
        precondition(organization.notes.first { $0.id == script }?.text == "print(1)\n")
        precondition(organization.notes.first { $0.id == script }?.title == "main.py")
        precondition(organization.notes.first { $0.id == script }?.folderID == root)
        try organization.purgeTrash(ids: [alreadyDeleted])
        let organizationSnapshot = try JSONDecoder().decode(NoteLibrary.self, from: Data(contentsOf: organizationHistory))
        precondition(!organizationSnapshot.notes.contains { $0.id == alreadyDeleted })
        precondition(organizationSnapshot.notes.contains { $0.id == story })
        try organization.deleteFolder(id: source) // Empty folder.
        precondition(!organization.folders.contains { $0.id == source })
        print("Workspace organization tests passed")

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
        print("NoteStore tests passed (legacy migration, folders, titles, formatting, trash, backups, invalid data, nested folders, invalid hierarchy)")
    }
}
