import Foundation

final class NoteStore {
    private var library: [Note]
    let fileURL: URL
    private let backupDirectory: URL

    var notes: [Note] {
        library.filter { $0.deletedAt == nil }.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    var trashedNotes: [Note] {
        library.filter { $0.deletedAt != nil }.sorted {
            ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast)
        }
    }

    init(directory: URL? = nil) throws {
        let folder: URL
        if let directory = directory {
            folder = directory
        } else {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true
            )
            folder = support.appendingPathComponent("Yadegar", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("notes.json")
        backupDirectory = folder.appendingPathComponent("Backups", isDirectory: true)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            // Never replace an unreadable or corrupt library with an empty one.
            library = try JSONDecoder().decode([Note].self, from: Data(contentsOf: fileURL))
        } else {
            library = []
        }
        if notes.isEmpty {
            library.insert(Note(), at: 0)
            try save()
        }
    }

    @discardableResult
    func createNote() -> UUID {
        let note = Note()
        library.insert(note, at: 0)
        return note.id
    }

    func update(id: UUID, text: String) {
        guard let index = library.firstIndex(where: { $0.id == id && $0.deletedAt == nil }),
              library[index].text != text else { return }
        library[index].text = text
        library[index].modifiedAt = Date()
    }

    func moveToTrash(id: UUID) throws {
        guard let index = library.firstIndex(where: { $0.id == id && $0.deletedAt == nil }) else { return }
        try save()
        let previous = library
        library[index].deletedAt = Date()
        if notes.isEmpty { library.insert(Note(), at: 0) }
        do { try save() } catch { library = previous; throw error }
    }

    func restore(id: UUID) throws {
        guard let index = library.firstIndex(where: { $0.id == id && $0.deletedAt != nil }) else { return }
        try save()
        let previous = library
        library[index].deletedAt = nil
        do { try save() } catch { library = previous; throw error }
    }

    func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(library)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let previous = try Data(contentsOf: fileURL)
            guard previous != data else { return }
            // One snapshot of the last saved library before the first change each day.
            // Do not overwrite an existing snapshot or silently proceed if backup fails.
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
