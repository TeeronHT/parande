import Foundation

private enum StoreError: LocalizedError {
    case invalidLibrary, invalidFolder, duplicateFolder, emptyFolderName, invalidPurge, unexpectedBackup, invalidFilename, duplicateFilename
    case protectedFolder, cyclicFolderMove
    var errorDescription: String? {
        switch self {
        case .invalidLibrary: return "The notes library is invalid or uses an unsupported format."
        case .invalidFolder: return "That folder no longer exists."
        case .protectedFolder: return "The default Notes folder cannot be moved or deleted."
        case .cyclicFolderMove: return "A folder cannot be moved inside itself or one of its descendants."
        case .duplicateFolder: return "A folder with that name already exists."
        case .emptyFolderName: return "Enter a folder name."
        case .invalidPurge: return "Only notes already in Trash can be permanently deleted."
        case .invalidFilename: return "Enter a filename without slashes or control characters."
        case .duplicateFilename: return "A text file with that name already exists in this folder."
        case .unexpectedBackup: return "An unrecognized backup was found. Permanent deletion was stopped; the notes remain in Trash."
        }
    }
}

final class NoteStore {
    private var library: NoteLibrary
    let fileURL: URL
    private let backupDirectory: URL

    var notes: [Note] {
        library.notes.filter { $0.deletedAt == nil }.sorted {
            if $0.modifiedAt == $1.modifiedAt { return $0.id.uuidString < $1.id.uuidString }
            return $0.modifiedAt > $1.modifiedAt
        }
    }

    var trashedNotes: [Note] {
        library.notes.filter { $0.deletedAt != nil }.sorted {
            ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast)
        }
    }

    var defaultFolderID: UUID {
        // Initialization establishes this invariant before the store is exposed.
        guard let id = library.defaultFolderID else { preconditionFailure("Missing default folder") }
        return id
    }

    var folders: [Folder] {
        library.folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    init(directory: URL? = nil) throws {
        let folder: URL
        if let directory = directory {
            folder = directory
        } else {
            let support = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
            folder = support.appendingPathComponent("Yadegar", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("notes.json")
        backupDirectory = folder.appendingPathComponent("Backups", isDirectory: true)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let data = try Data(contentsOf: fileURL)
            library = try Self.decodeLibrary(data)
        } else {
            library = NoteLibrary()
        }
        let beforeMigration = library
        library.version = 3
        if library.defaultFolderID == nil {
            if let existing = library.folders.first(where: { $0.parentID == nil && $0.name.localizedCaseInsensitiveCompare("Notes") == .orderedSame }) {
                library.defaultFolderID = existing.id
            } else {
                let folder = Folder(name: "Notes")
                library.folders.append(folder)
                library.defaultFolderID = folder.id
            }
        }
        for index in library.notes.indices where library.notes[index].folderID == nil {
            library.notes[index].folderID = defaultFolderID
        }
        if notes.isEmpty { library.notes.insert(Note(folderID: defaultFolderID), at: 0) }
        if library != beforeMigration { try save() }
    }

    private static func decodeLibrary(_ data: Data) throws -> NoteLibrary {
        let decoder = JSONDecoder()
        let decoded: NoteLibrary
        if let oldNotes = try? decoder.decode([Note].self, from: data) {
            decoded = NoteLibrary(notes: oldNotes)
        } else {
            decoded = try decoder.decode(NoteLibrary.self, from: data)
        }
        let folderIDs = Set(decoded.folders.map(\.id))
        guard [1, 2, 3].contains(decoded.version), folderIDs.count == decoded.folders.count,
              Set(decoded.notes.map(\.id)).count == decoded.notes.count,
              (decoded.defaultFolderID.map { id in decoded.folders.contains { $0.id == id && $0.parentID == nil } } ?? true),
              validHierarchy(decoded.folders),
              decoded.notes.allSatisfy({ note in
                  (note.folderID.map { folderIDs.contains($0) } ?? true) &&
                  Note.validStyles(note.styles ?? [], in: note.text) &&
                  (note.documentKind != .plainText || (decoded.version == 3 &&
                      (note.styles ?? []).isEmpty && note.customTitle.map(validFilename) == true))
              }) else { throw StoreError.invalidLibrary }
        return decoded
    }

    private static func validHierarchy(_ folders: [Folder]) -> Bool {
        let byID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        var verified = Set<UUID>()
        for folder in folders {
            var path = Set<UUID>()
            var current: UUID? = folder.id
            while let id = current, !verified.contains(id) {
                guard let entry = byID[id], path.insert(id).inserted else { return false }
                current = entry.parentID
            }
            verified.formUnion(path)
        }
        return true
    }

    // Root-to-leaf path for navigation and unambiguous destination labels.
    func folderPath(id: UUID) -> [Folder] {
        let byID = Dictionary(uniqueKeysWithValues: library.folders.map { ($0.id, $0) })
        var path: [Folder] = []
        var current: UUID? = id
        while let value = current, let folder = byID[value] {
            path.append(folder)
            current = folder.parentID
        }
        return Array(path.reversed())
    }

    private static func encodeLibrary(_ value: NoteLibrary) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    @discardableResult
    func createNote(folderID: UUID? = nil) -> UUID {
        let validFolder = folderID.flatMap { id in library.folders.contains { $0.id == id } ? id : nil }
        let note = Note(folderID: validFolder ?? defaultFolderID)
        library.notes.insert(note, at: 0)
        return note.id
    }

    private static func validFilename(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") &&
            !name.contains("\\") && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private func filename(_ proposed: String, folderID: UUID, excluding id: UUID? = nil) throws -> String {
        let clean = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validFilename(clean) else { throw StoreError.invalidFilename }
        guard !library.notes.contains(where: {
            $0.id != id && $0.deletedAt == nil && $0.folderID == folderID &&
            $0.documentKind == .plainText && $0.title.localizedCaseInsensitiveCompare(clean) == .orderedSame
        }) else { throw StoreError.duplicateFilename }
        return clean
    }

    @discardableResult
    func createTextFile(name: String, text: String = "", folderID: UUID? = nil) throws -> UUID {
        let destination = folderID ?? defaultFolderID
        guard library.folders.contains(where: { $0.id == destination }) else { throw StoreError.invalidFolder }
        var file = Note(text: text, folderID: destination)
        file.kind = .plainText
        file.customTitle = try filename(name, folderID: destination)
        try transaction { library.notes.insert(file, at: 0) }
        return file.id
    }

    func update(id: UUID, text: String, styles: [TextStyleRun] = []) throws {
        guard let index = library.notes.firstIndex(where: { $0.id == id && $0.deletedAt == nil }) else { return }
        let normalized = library.notes[index].documentKind == .plainText ? [] : styles.filter { !$0.isPlain }
        guard Note.validStyles(normalized, in: text) else { throw StoreError.invalidLibrary }
        guard !library.notes[index].text.utf8.elementsEqual(text.utf8) || (library.notes[index].styles ?? []) != normalized else { return }
        library.notes[index].text = text
        library.notes[index].styles = normalized.isEmpty ? nil : normalized
        library.notes[index].modifiedAt = Date()
    }

    private func transaction(_ change: () -> Void) throws {
        try save()
        let previous = library
        change()
        do { try save() } catch { library = previous; throw error }
    }

    func renameNote(id: UUID, title: String) throws {
        guard let index = library.notes.firstIndex(where: { $0.id == id && $0.deletedAt == nil }) else { return }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: String?
        if library.notes[index].documentKind == .plainText {
            value = try filename(title, folderID: library.notes[index].folderID ?? defaultFolderID, excluding: id)
        } else { value = clean.isEmpty ? nil : clean }
        guard library.notes[index].customTitle != value else { return }
        try transaction {
            library.notes[index].customTitle = value
            library.notes[index].modifiedAt = Date()
        }
    }

    private func folderName(_ name: String, parentID: UUID?, excluding id: UUID? = nil) throws -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw StoreError.emptyFolderName }
        guard !library.folders.contains(where: {
            $0.id != id && $0.parentID == parentID && $0.name.localizedCaseInsensitiveCompare(clean) == .orderedSame
        }) else { throw StoreError.duplicateFolder }
        return clean
    }

    @discardableResult
    func createFolder(name: String, parentID: UUID? = nil) throws -> UUID {
        if let id = parentID, !library.folders.contains(where: { $0.id == id }) {
            throw StoreError.invalidFolder
        }
        let folder = Folder(name: try folderName(name, parentID: parentID), parentID: parentID)
        try transaction { library.folders.append(folder) }
        return folder.id
    }

    func renameFolder(id: UUID, name: String) throws {
        guard let index = library.folders.firstIndex(where: { $0.id == id }) else { throw StoreError.invalidFolder }
        let clean = try folderName(name, parentID: library.folders[index].parentID, excluding: id)
        guard library.folders[index].name != clean else { return }
        try transaction { library.folders[index].name = clean }
    }

    // Shared by the context menu and drag/drop. The default folder is a
    // permanent root, and moves preserve stable folder/document identities.
    private func validateFolderMove(id: UUID, to parentID: UUID?) throws -> Int {
        guard id != defaultFolderID else { throw StoreError.protectedFolder }
        guard let index = library.folders.firstIndex(where: { $0.id == id }) else {
            throw StoreError.invalidFolder
        }
        if let parentID = parentID {
            let path = folderPath(id: parentID)
            guard !path.isEmpty else { throw StoreError.invalidFolder }
            guard !path.contains(where: { $0.id == id }) else { throw StoreError.cyclicFolderMove }
        }
        _ = try folderName(library.folders[index].name, parentID: parentID, excluding: id)
        return index
    }

    func canMoveFolder(id: UUID, to parentID: UUID?) -> Bool {
        guard let index = try? validateFolderMove(id: id, to: parentID) else { return false }
        return library.folders[index].parentID != parentID
    }

    func moveFolder(id: UUID, to parentID: UUID?) throws {
        let index = try validateFolderMove(id: id, to: parentID)
        guard library.folders[index].parentID != parentID else { return }
        try transaction { library.folders[index].parentID = parentID }
    }

    // Iterative traversal works for arbitrarily deep valid hierarchies.
    func folderSubtree(id: UUID) -> Set<UUID> {
        guard library.folders.contains(where: { $0.id == id }) else { return [] }
        let children = Dictionary(grouping: library.folders, by: \.parentID)
        var pending = [id]
        var result = Set<UUID>()
        while let next = pending.popLast() {
            if result.insert(next).inserted {
                pending.append(contentsOf: (children[next] ?? []).map(\.id))
            }
        }
        return result
    }

    // Deleting a container never permanently deletes a document. Existing
    // trashed documents are also rehomed so no dangling folder IDs survive.
    // Folder structure itself is removed; restored documents go to Notes.
    func deleteFolder(id: UUID) throws {
        guard id != defaultFolderID else { throw StoreError.protectedFolder }
        let subtree = folderSubtree(id: id)
        guard !subtree.isEmpty else { throw StoreError.invalidFolder }
        let destination = defaultFolderID
        let now = Date()
        try transaction {
            for index in library.notes.indices {
                guard let folderID = library.notes[index].folderID, subtree.contains(folderID) else { continue }
                library.notes[index].folderID = destination
                if library.notes[index].deletedAt == nil { library.notes[index].deletedAt = now }
            }
            library.folders.removeAll { subtree.contains($0.id) }
            if !library.notes.contains(where: { $0.deletedAt == nil }) {
                library.notes.insert(Note(folderID: destination), at: 0)
            }
        }
    }

    private func validateNoteMove(id: UUID, to folderID: UUID) throws -> Int? {
        guard library.folders.contains(where: { $0.id == folderID }) else { throw StoreError.invalidFolder }
        guard let index = library.notes.firstIndex(where: { $0.id == id && $0.deletedAt == nil }) else { return nil }
        if library.notes[index].documentKind == .plainText {
            _ = try filename(library.notes[index].title, folderID: folderID, excluding: id)
        }
        return index
    }

    func canMoveNote(id: UUID, to folderID: UUID) -> Bool {
        guard let index = try? validateNoteMove(id: id, to: folderID) else { return false }
        return library.notes[index].folderID != folderID
    }

    func moveNote(id: UUID, to requestedFolderID: UUID?) throws {
        let folderID = requestedFolderID ?? defaultFolderID
        guard let index = try validateNoteMove(id: id, to: folderID),
              library.notes[index].folderID != folderID else { return }
        try transaction {
            library.notes[index].folderID = folderID
            library.notes[index].modifiedAt = Date()
        }
    }

    func moveToTrash(id: UUID) throws {
        guard let index = library.notes.firstIndex(where: { $0.id == id && $0.deletedAt == nil }) else { return }
        try transaction {
            library.notes[index].deletedAt = Date()
            if notes.isEmpty { library.notes.insert(Note(folderID: defaultFolderID), at: 0) }
        }
    }

    func restore(id: UUID) throws {
        guard let index = library.notes.firstIndex(where: { $0.id == id && $0.deletedAt != nil }) else { return }
        if library.notes[index].documentKind == .plainText {
            _ = try filename(library.notes[index].title, folderID: library.notes[index].folderID ?? defaultFolderID, excluding: id)
        }
        try transaction {
            library.notes[index].deletedAt = nil
            library.notes[index].modifiedAt = Date()
        }
    }

    // Logical erasure, not physical SSD sanitization. Redact historical
    // snapshots first and commit the live library last. A failed/interrupted
    // operation leaves the targeted notes in Trash and is safe to retry.
    // The current single-process, synchronous storage model serializes this
    // operation with all other saves. Never call save() to commit the purge:
    // its legacy daily backup policy could resurrect the deleted data.
    func purgeTrash(ids: Set<UUID>) throws {
        guard !ids.isEmpty else { return }
        guard ids.isSubset(of: Set(trashedNotes.map(\.id))) else { throw StoreError.invalidPurge }
        var next = library
        next.notes.removeAll { ids.contains($0.id) }
        let nextData = try Self.encodeLibrary(next)
        let fm = FileManager.default
        var backups: [URL] = []
        if fm.fileExists(atPath: backupDirectory.path) {
            let dirInfo = try backupDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard dirInfo.isDirectory == true, dirInfo.isSymbolicLink != true else { throw StoreError.unexpectedBackup }
            backups = try fm.contentsOfDirectory(at: backupDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                .filter { $0.lastPathComponent != ".DS_Store" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        // Preflight every backup before making any changes. Fail closed if a
        // backup cannot be understood (including future storage formats).
        for url in backups {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true,
                  url.pathExtension == "json", url.lastPathComponent.hasPrefix("notes-") else {
                throw StoreError.unexpectedBackup
            }
            _ = try Self.decodeLibrary(Data(contentsOf: url))
        }
        // Process one snapshot at a time to bound temporary memory usage.
        for url in backups {
            var snapshot = try Self.decodeLibrary(Data(contentsOf: url))
            let count = snapshot.notes.count
            snapshot.notes.removeAll { ids.contains($0.id) }
            if snapshot.notes.count != count {
                try Self.encodeLibrary(snapshot).write(to: url, options: .atomic)
            }
        }
        // Only publish the live library after all managed historical copies
        // have been redacted. No backup of the old live state is made here.
        try nextData.write(to: fileURL, options: .atomic)
        library = next
    }

    func save() throws {
        let data = try Self.encodeLibrary(library)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let previous = try Data(contentsOf: fileURL)
            guard previous != data else { return }
            // Existing daily backup policy remains until the storage milestone.
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            let backup = backupDirectory.appendingPathComponent("notes-\(formatter.string(from: Date())).json")
            try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: backup.path) {
                try previous.write(to: backup, options: .atomic)
            }
        }
        try data.write(to: fileURL, options: .atomic)
    }
}
