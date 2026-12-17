import Foundation

struct Note: Codable, Identifiable {
    let id: UUID
    var text: String
    let createdAt: Date
    var modifiedAt: Date
    var deletedAt: Date? = nil

    init(text: String = "") {
        id = UUID()
        self.text = text
        createdAt = Date()
        modifiedAt = createdAt
    }

    var title: String {
        let firstLine = text.split(whereSeparator: { $0.isNewline })
            .lazy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return firstLine.map { String($0.prefix(100)) } ?? "New Note"
    }
}
