import Foundation

final class NoteStore {
    private(set) var notes: [Note]
    let fileURL: URL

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
        if FileManager.default.fileExists(atPath: fileURL.path) {
            // Never replace an unreadable or corrupt library with an empty one.
            notes = try JSONDecoder().decode([Note].self, from: Data(contentsOf: fileURL))
        } else {
            notes = []
        }
        if notes.isEmpty {
            notes = [Note()]
            try save()
        }
    }

    @discardableResult
    func createNote() -> UUID {
        let note = Note()
        notes.insert(note, at: 0)
        return note.id
    }

    func update(id: UUID, text: String) {
        guard let index = notes.firstIndex(where: { $0.id == id }),
              notes[index].text != text else { return }
        notes[index].text = text
        notes[index].modifiedAt = Date()
    }

    func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(notes)
        try data.write(to: fileURL, options: .atomic)
    }
}
