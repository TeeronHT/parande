import Foundation

/// The codec is injected so the disk organization can be tested without AppKit.
/// Production always uses RTFNoteCodec; the test codec is never shipped in the app.
@MainActor
protocol NoteCodec {
    func encode(text: String, styles: [TextStyleRun]) throws -> Data
    func decode(_ bytes: Data) throws -> (text: String, styles: [TextStyleRun])
}

@MainActor
final class NoteStore {
    enum Failure: LocalizedError {
        case invalid, duplicate, protectedFolder, missing, changed, unavailable, legacyDirectory
        var errorDescription: String? {
            switch self {
            case .legacyDirectory:
                return
                    "An older notebook directory spelling exists. Quit Parande and move the old notebook outside Application Support/Parande before starting this development build. Nothing was replaced."
            case .invalid: return "Invalid notebook item or formatting. No data was replaced."
            case .duplicate: return "An item with that name already exists."
            case .protectedFolder: return "The default Notes folder cannot be renamed, moved or deleted."
            case .missing: return "The notebook item no longer exists."
            case .changed: return "The notebook item changed outside Parande. Your edits have not been discarded."
            case .unavailable: return "The notebook needs to be reopened before further changes can be made."
            }
        }
    }
    let fileURL: URL  // Notebook root; its parent is the protected application support directory.
    private var trash: URL { fileURL.appendingPathComponent(NotebookPaths.trash, isDirectory: true) }
    private let fs = LocalFileSystem(protectedRoot: nil)
    private let fm = FileManager.default
    private let codec: NoteCodec
    private var folderValues: [UUID: Folder] = [:]
    private var folderURLs: [UUID: URL] = [:]
    private struct Record {
        var note: Note
        var url: URL
        var revision: LocalFileSystem.Revision
    }
    private var records: [UUID: Record] = [:]
    private var pending: Set<UUID> = []
    private var usable = true
    private(set) var defaultFolderID = UUID()
    var notes: [Note] {
        records.values.map(\.note).filter { $0.deletedAt == nil }.sorted {
            $0.modifiedAt == $1.modifiedAt ? $0.id.uuidString < $1.id.uuidString : $0.modifiedAt > $1.modifiedAt
        }
    }
    var trashedNotes: [Note] {
        records.values.map(\.note).filter { $0.deletedAt != nil }.sorted {
            ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast)
        }
    }
    var folders: [Folder] {
        folderValues.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    init(directory: URL, codec: NoteCodec) throws {
        self.codec = codec
        fileURL = directory.appendingPathComponent(NotebookPaths.root, isDirectory: true)
        try requireExactSpelling(NotebookPaths.root, in: directory)
        // The caller owns the process lock. Publish a complete new directory once.
        // Old notes.json and Backups are not read or modified.
        if !fm.fileExists(atPath: fileURL.path) {
            let staging = try fs.createDirectory(".notebook-init-\(UUID())", in: directory)
            defer { try? fm.removeItem(at: staging) }
            _ = try fs.createDirectory(NotebookPaths.trash, in: staging)
            let first = try fs.createDirectory("Notes", in: staging)
            _ = try fs.createFile(".folder-id", in: first, text: UUID().uuidString)
            _ = try fs.move(staging, to: directory, name: NotebookPaths.root)
        }
        guard try fs.isDirectory(fileURL) else { throw Failure.invalid }
        try requireExactSpelling(NotebookPaths.trash, in: fileURL)
        try scan()
    }

    private func requireExactSpelling(_ name: String, in directory: URL) throws {
        let entries = try fm.contentsOfDirectory(atPath: directory.path)
        guard !entries.contains(where: { $0 != name && $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw Failure.legacyDirectory
        }
    }

    private func requireUsable() throws { guard usable else { throw Failure.unavailable } }
    private func marker(_ directory: URL) throws -> UUID {
        let data = try fs.read(directory.appendingPathComponent(".folder-id")).text
        guard let id = UUID(uuidString: data) else { throw Failure.invalid }
        return id
    }
    private func entries(_ url: URL) throws -> [URL] {
        guard try fs.isDirectory(url) else { throw Failure.invalid }
        // Unlike the ordinary Explorer, do not silently omit unsafe items in managed storage.
        return try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil).map {
            url.appendingPathComponent($0.lastPathComponent)
        }
    }
    private func hidden(_ name: String) -> Bool {
        name == ".DS_Store" || name == ".folder-id" || name.hasPrefix(".parande-") || name.hasPrefix(".folder-init-")
    }
    private func parseNote(_ url: URL) throws -> (UUID, String?) {
        guard url.pathExtension == "rtf" else { throw Failure.invalid }
        let base = url.deletingPathExtension().lastPathComponent
        guard let id = UUID(uuidString: String(base.prefix(36))) else { throw Failure.invalid }
        let rest = String(base.dropFirst(36))
        if rest.isEmpty { return (id, nil) }
        guard rest.hasPrefix("--"), !rest.dropFirst(2).isEmpty else { throw Failure.invalid }
        return (id, String(rest.dropFirst(2)))
    }
    private func scan() throws {
        var nextFolders: [UUID: Folder] = [:]
        var nextURLs: [UUID: URL] = [:]
        var nextRecords: [UUID: Record] = [:]
        var seenFolders = Set<UUID>()
        func load(_ url: URL, parent: UUID, deleted: Bool) throws {
            let (id, title) = try parseNote(url)
            guard nextRecords[id] == nil else { throw Failure.invalid }
            let revision = try fs.readBytes(url)
            let value = try codec.decode(revision.bytes)
            guard Note.validStyles(value.styles, in: value.text) else { throw Failure.invalid }
            let dates = try url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            var note = Note(
                id: id, text: value.text, folderID: parent,
                created: dates.creationDate ?? dates.contentModificationDate ?? Date(),
                modified: dates.contentModificationDate)
            note.styles = value.styles.isEmpty ? nil : value.styles
            note.customTitle = title
            note.deletedAt = deleted ? (dates.contentModificationDate ?? Date()) : nil
            nextRecords[id] = Record(note: note, url: url, revision: revision)
        }
        // Explicit stack avoids recursive traversal of deeply nested trees.
        var stack: [(URL, UUID?, Bool)] = []
        for child in try entries(fileURL)
        where child.lastPathComponent != NotebookPaths.trash && !hidden(child.lastPathComponent) {
            stack.append((child, nil, false))
        }
        for child in try entries(trash) where !hidden(child.lastPathComponent) {
            let name = child.lastPathComponent
            if name.hasPrefix("from-"), let parent = UUID(uuidString: String(name.dropFirst(5))) {
                for note in try entries(child) where !hidden(note.lastPathComponent) {
                    try load(note, parent: parent, deleted: true)
                }
            } else if name.hasPrefix("tree-") {
                stack.append((child, nil, true))
            } else {
                throw Failure.invalid
            }
        }
        while let (url, parent, deleted) = stack.popLast() {
            guard try fs.isDirectory(url) else { throw Failure.invalid }
            let id = try marker(url)
            guard seenFolders.insert(id).inserted else { throw Failure.invalid }
            if !deleted {
                nextFolders[id] = Folder(id: id, name: url.lastPathComponent, parentID: parent)
                nextURLs[id] = url
            }
            for child in try entries(url) where !hidden(child.lastPathComponent) {
                if try fs.isDirectory(child) {
                    stack.append((child, id, deleted))
                } else {
                    try load(child, parent: id, deleted: deleted)
                }
            }
        }
        guard let root = nextFolders.values.first(where: { $0.parentID == nil && $0.name == "Notes" }) else {
            throw Failure.invalid
        }
        defaultFolderID = root.id
        folderValues = nextFolders
        folderURLs = nextURLs
        records = nextRecords
    }
    private func rescanAfterChange() throws {
        do { try scan() } catch {
            usable = false
            throw error
        }
    }
    private func directory(_ id: UUID?) throws -> URL {
        guard let id = id else { return fileURL }
        guard let url = folderURLs[id], try marker(url) == id else { throw Failure.missing }
        return url
    }
    private func validName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && name.utf8.count <= 180 && !name.contains("/") && !name.contains(":")
            && !name.contains("\\") && name.rangeOfCharacter(from: .controlCharacters) == nil
    }
    private func folderName(_ name: String, parent: UUID?, except: UUID? = nil) throws -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validName(clean) else { throw Failure.invalid }
        guard
            !folders.contains(where: {
                $0.id != except && $0.parentID == parent && $0.name.caseInsensitiveCompare(clean) == .orderedSame
            })
        else { throw Failure.duplicate }
        return clean
    }
    private func fileName(_ id: UUID, title: String?) -> String {
        id.uuidString + (title.map { "--" + $0 } ?? "") + ".rtf"
    }
    func folderPath(id: UUID) -> [Folder] {
        var result: [Folder] = []
        var current: UUID? = id
        while let value = current, let folder = folderValues[value] {
            result.append(folder)
            current = folder.parentID
        }
        return result.reversed()
    }
    func folderSubtree(id: UUID) -> Set<UUID> {
        Set(folders.filter { folderPath(id: $0.id).contains { $0.id == id } }.map(\.id))
    }
    private func checkedRecord(_ id: UUID) throws -> Record {
        guard let record = records[id] else { throw Failure.missing }
        guard (try? fs.readBytes(record.url)) == record.revision else { throw Failure.changed }
        return record
    }
    private func checkedEncoding(text: String, styles: [TextStyleRun]) throws -> Data {
        guard Note.validStyles(styles, in: text) else { throw Failure.invalid }
        let bytes = try codec.encode(text: text, styles: styles)
        let decoded = try codec.decode(bytes)
        guard decoded.text.utf8.elementsEqual(text.utf8), decoded.styles == styles else { throw Failure.invalid }
        return bytes
    }
    @discardableResult
    func createNote(folderID: UUID? = nil, text: String = "", styles: [TextStyleRun] = []) throws -> UUID {
        try requireUsable()
        try save()
        let parent = folderID ?? defaultFolderID
        let id = UUID()
        let bytes = try checkedEncoding(text: text, styles: styles)
        let url = try fs.createData(fileName(id, title: nil), in: directory(parent), bytes: bytes)
        do {
            let revision = try fs.readBytes(url)
            var note = Note(id: id, text: text, folderID: parent)
            note.styles = styles.isEmpty ? nil : styles
            records[id] = Record(note: note, url: url, revision: revision)
        } catch {
            usable = false
            throw error
        }
        return id
    }
    func update(id: UUID, text: String, styles: [TextStyleRun] = []) throws {
        try requireUsable()
        guard var record = records[id], record.note.deletedAt == nil else { throw Failure.missing }
        guard Note.validStyles(styles, in: text) else { throw Failure.invalid }
        let normalized = styles.filter { !$0.isPlain }
        if record.note.text.utf8.elementsEqual(text.utf8), (record.note.styles ?? []) == normalized { return }
        record.note.text = text
        record.note.styles = normalized.isEmpty ? nil : normalized
        record.note.modifiedAt = Date()
        records[id] = record
        pending.insert(id)
    }
    func save() throws {
        try requireUsable()
        for id in Array(pending) {
            guard var record = records[id] else { throw Failure.missing }
            let bytes = try checkedEncoding(text: record.note.text, styles: record.note.styles ?? [])
            record.revision = try fs.saveBytes(bytes, to: record.url, expecting: record.revision)
            records[id] = record
            pending.remove(id)
        }
    }
    func createFolder(name: String, parentID: UUID? = nil) throws -> UUID {
        try requireUsable()
        try save()
        let clean = try folderName(name, parent: parentID)
        let parent = try directory(parentID)
        let id = UUID()
        let staging = try fs.createDirectory(".folder-init-\(UUID())", in: parent)
        defer { try? fm.removeItem(at: staging) }
        _ = try fs.createFile(".folder-id", in: staging, text: id.uuidString)
        _ = try fs.move(staging, to: parent, name: clean)
        try rescanAfterChange()
        return id
    }
    func renameFolder(id: UUID, name: String) throws {
        try requireUsable()
        try save()
        guard id != defaultFolderID else { throw Failure.protectedFolder }
        guard let folder = folderValues[id] else { throw Failure.missing }
        let clean = try folderName(name, parent: folder.parentID, except: id)
        if folder.name == clean { return }
        _ = try fs.move(directory(id), to: directory(folder.parentID), name: clean)
        try rescanAfterChange()
    }
    func canMoveFolder(id: UUID, to parentID: UUID?) -> Bool {
        guard usable, id != defaultFolderID, let folder = folderValues[id], folder.parentID != parentID else {
            return false
        }
        if let parent = parentID, folderValues[parent] == nil || folderSubtree(id: id).contains(parent) { return false }
        return (try? folderName(folder.name, parent: parentID, except: id)) != nil
    }
    func moveFolder(id: UUID, to parentID: UUID?) throws {
        try requireUsable()
        try save()
        guard canMoveFolder(id: id, to: parentID), let folder = folderValues[id] else { throw Failure.invalid }
        _ = try fs.move(directory(id), to: directory(parentID), name: folder.name)
        try rescanAfterChange()
    }
    func deleteFolder(id: UUID) throws {
        try requireUsable()
        try save()
        guard id != defaultFolderID else { throw Failure.protectedFolder }
        // One rename preserves every file in the subtree even if the process stops.
        _ = try fs.move(directory(id), to: trash, name: "tree-\(id)")
        try rescanAfterChange()
    }
    func renameNote(id: UUID, title: String) throws {
        try requireUsable()
        try save()
        let record = try checkedRecord(id)
        guard record.note.deletedAt == nil else { throw Failure.invalid }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.isEmpty || validName(clean) else { throw Failure.invalid }
        let name = fileName(id, title: clean.isEmpty ? nil : clean)
        if name == record.url.lastPathComponent { return }
        _ = try fs.move(record.url, to: record.url.deletingLastPathComponent(), name: name)
        try rescanAfterChange()
    }
    func canMoveNote(id: UUID, to folderID: UUID) -> Bool {
        guard usable, let note = records[id]?.note, note.deletedAt == nil, note.folderID != folderID else {
            return false
        }
        return folderValues[folderID] != nil
    }
    func moveNote(id: UUID, to folderID: UUID?) throws {
        try requireUsable()
        try save()
        let destination = folderID ?? defaultFolderID
        let record = try checkedRecord(id)
        guard record.note.deletedAt == nil else { throw Failure.invalid }
        if record.note.folderID == destination { return }
        _ = try fs.move(record.url, to: directory(destination), name: record.url.lastPathComponent)
        try rescanAfterChange()
    }
    func moveToTrash(id: UUID) throws {
        try requireUsable()
        try save()
        let record = try checkedRecord(id)
        guard record.note.deletedAt == nil, let parent = record.note.folderID else { throw Failure.invalid }
        let name = "from-\(parent)"
        let target = trash.appendingPathComponent(name, isDirectory: true)
        if !fm.fileExists(atPath: target.path) { _ = try fs.createDirectory(name, in: trash) }
        _ = try fs.move(record.url, to: target, name: record.url.lastPathComponent)
        try rescanAfterChange()
    }
    func restore(id: UUID) throws {
        try requireUsable()
        try save()
        let record = try checkedRecord(id)
        guard record.note.deletedAt != nil else { throw Failure.invalid }
        let parent = record.note.folderID.flatMap { folderValues[$0] != nil ? $0 : nil } ?? defaultFolderID
        _ = try fs.move(record.url, to: directory(parent), name: record.url.lastPathComponent)
        try rescanAfterChange()
    }
    func purgeTrash(ids: Set<UUID>) throws {
        try requireUsable()
        try save()
        // Preflight the entire selection before any irreversible deletion.
        let targets = try ids.map { try checkedRecord($0) }
        guard targets.allSatisfy({ $0.note.deletedAt != nil && LocalFileSystem.contains(trash, $0.url) }) else {
            throw Failure.invalid
        }
        for record in targets {
            try fm.removeItem(at: record.url)
            records.removeValue(forKey: record.note.id)
        }
    }
    func exportBytes(id: UUID) throws -> Data {
        try save()
        return try checkedRecord(id).revision.bytes
    }
    // An explicit portable export, not a backup scheduler. Publish a newly
    // created directory only after every active note has been copied.
    func exportNotebook(to destination: URL, using externalFS: LocalFileSystem) throws -> URL {
        try save()
        let active = try notes.map { try checkedRecord($0.id) }
        let staging = try externalFS.createDirectory(".parande-export-\(UUID())", in: destination)
        defer { try? fm.removeItem(at: staging) }
        var exported: [UUID: URL] = [:]
        for folder in folders.sorted(by: { folderPath(id: $0.id).count < folderPath(id: $1.id).count }) {
            let parent = folder.parentID.flatMap { exported[$0] } ?? staging
            exported[folder.id] = try externalFS.createDirectory(folder.name, in: parent)
        }
        for record in active {
            guard let id = record.note.folderID, let parent = exported[id] else { throw Failure.invalid }
            _ = try externalFS.createData(record.url.lastPathComponent, in: parent, bytes: record.revision.bytes)
        }
        return try externalFS.move(staging, to: destination, name: "Parande Notebook")
    }

}
