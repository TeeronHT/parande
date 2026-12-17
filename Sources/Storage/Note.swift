import Foundation

// UTF-16 offsets match NSTextStorage and NSRange. Only the supported
// presentation attributes and note point sizes are persisted; font family and colors are display settings.
struct TextStyleRun: Codable, Equatable {
    let location: Int
    let length: Int
    var bold: Bool = false
    var italic: Bool = false
    var underline: Bool = false

    // nil is the default 16-point note size, including old library records.
    var pointSize: Int? = nil

    var isPlain: Bool { !bold && !italic && !underline && (pointSize == nil || pointSize == 16) }
}

struct Folder: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var parentID: UUID? = nil

    init(name: String, parentID: UUID? = nil) {
        id = UUID()
        self.name = name
        self.parentID = parentID
    }
}

enum DocumentKind: String, Codable {
    case note, plainText
}

struct Note: Codable, Identifiable, Equatable {
    let id: UUID
    var text: String
    let createdAt: Date
    var modifiedAt: Date
    var deletedAt: Date? = nil
    var customTitle: String? = nil
    var folderID: UUID? = nil
    var styles: [TextStyleRun]? = nil
    // Absent in older libraries: always interpret as a rich note.
    var kind: DocumentKind? = nil
    var documentKind: DocumentKind { kind ?? .note }

    init(text: String = "", folderID: UUID? = nil) {
        id = UUID()
        self.text = text
        self.folderID = folderID
        createdAt = Date()
        modifiedAt = createdAt
    }

    var title: String {
        if documentKind == .plainText { return customTitle ?? "Untitled.txt" }
        if let customTitle = customTitle { return customTitle }
        let firstLine = text.split(whereSeparator: { $0.isNewline })
            .lazy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return firstLine.map { String($0.prefix(100)) } ?? "New Note"
    }

    // Reject out-of-range, overlapping, or surrogate-splitting spans rather
    // than allowing a damaged file to reach AppKit.
    static func validStyles(_ runs: [TextStyleRun], in text: String) -> Bool {
        let units = Array(text.utf16)
        let count = units.count
        func boundary(_ offset: Int) -> Bool {
            offset == 0 || offset == count || !(0xDC00...0xDFFF).contains(units[offset])
        }
        var previousEnd = 0
        for run in runs {
            guard run.location >= previousEnd, run.length > 0,
                  run.location <= count, run.length <= count - run.location,
                  boundary(run.location), boundary(run.location + run.length),
                  run.pointSize.map({ (16...44).contains($0) }) ?? true else { return false }
            previousEnd = run.location + run.length
        }
        return true
    }
}

struct NoteLibrary: Codable, Equatable {
    var version: Int = 1
    var notes: [Note] = []
    var folders: [Folder] = []
    // Optional for decoding older libraries; normalized on open.
    var defaultFolderID: UUID? = nil
}
