import Foundation

// Presentation identity is independent of the persistent notebook schema.
enum DocumentReference: Hashable, Codable {
    case note(UUID)
    case file(URL)
}

struct WorkspaceState: Codable, Equatable {
    var roots: [URL] = []
    var expandedDirectories: Set<URL> = []
    var expandedNoteFolders: Set<UUID> = []
    var tabs: [DocumentReference] = []
    var active: DocumentReference?

    func sanitized(fileSystem: LocalFileSystem, notes: Set<UUID>, folders: Set<UUID>) -> Self {
        var result = self
        var seen = Set<URL>()
        result.roots = roots.prefix(64).compactMap { raw in
            guard let url = try? fileSystem.selectedURL(raw), (try? fileSystem.isDirectory(url)) == true,
                seen.insert(url).inserted
            else { return nil }
            return url
        }
        result.expandedDirectories = Set(
            expandedDirectories.compactMap { raw in
                guard let path = try? fileSystem.selectedURL(raw), (try? fileSystem.isDirectory(path)) == true,
                    result.roots.contains(where: { LocalFileSystem.contains($0, path) })
                else { return nil }
                return path
            })
        result.expandedNoteFolders.formIntersection(folders)
        func validated(_ ref: DocumentReference) -> DocumentReference? {
            switch ref {
            case .note(let id): return notes.contains(id) ? ref : nil
            case .file(let raw):
                guard let url = try? fileSystem.selectedURL(raw), (try? fileSystem.isDirectory(url)) == false else {
                    return nil
                }
                return .file(url)
            }
        }
        var seenTabs = Set<DocumentReference>()
        result.tabs = tabs.prefix(128).compactMap { ref in
            guard let ref = validated(ref), seenTabs.insert(ref).inserted else { return nil }
            return ref
        }
        result.active = active.flatMap(validated).flatMap { result.tabs.contains($0) ? $0 : nil }
        return result
    }
}

// One buffer per opened disk document. No unsaved content is persisted by workspace preferences.
struct FileWorkingCopy {
    var baseline: LocalFileSystem.Revision
    var text: String
    var conflicted = false
    var dirty: Bool { !text.utf8.elementsEqual(baseline.bytes) }

    init(_ revision: LocalFileSystem.Revision) {
        baseline = revision
        text = revision.text
    }
    // Swift String equality treats canonically equivalent Unicode as identical.
    // A source edit can intentionally change the exact UTF-8 representation.
    mutating func acceptEditorText(_ value: String) -> Bool {
        guard !text.utf8.elementsEqual(value.utf8) else { return false }
        text = value
        return true
    }

    mutating func observe(_ revision: LocalFileSystem.Revision?) {
        guard let revision = revision else {
            conflicted = true
            return
        }
        if dirty {
            conflicted = baseline != revision
        } else {
            baseline = revision
            text = revision.text
            conflicted = false
        }
    }
    mutating func save(using fs: LocalFileSystem, at url: URL) throws {
        guard dirty else { return }
        baseline = try fs.save(text, to: url, expecting: baseline)
        conflicted = false
    }
}

final class Workspace {
    private static let key = "workspaceState.v1"
    var state: WorkspaceState
    var files: [URL: FileWorkingCopy] = [:]
    private var directoryCache: [URL: [LocalFileSystem.Entry]] = [:]
    func children(in directory: URL, using fs: LocalFileSystem) -> [LocalFileSystem.Entry] {
        if let cached = directoryCache[directory] { return cached }
        let entries = (try? fs.children(directory)) ?? []
        directoryCache[directory] = entries
        return entries
    }
    func invalidateDirectories() { directoryCache.removeAll() }
    private let defaults: UserDefaults
    private var persisted: WorkspaceState?
    init(fileSystem: LocalFileSystem, notes: Set<UUID>, folders: Set<UUID>, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.bool(forKey: "startFresh") {
            state = WorkspaceState()
            return
        }
        let restored =
            defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(WorkspaceState.self, from: $0) }
            ?? WorkspaceState()
        state = restored.sanitized(fileSystem: fileSystem, notes: notes, folders: folders)
    }
    func persist() {
        guard persisted != state, let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.key)
        persisted = state
    }
}

struct FileRelocation {
    let source: URL
    let destination: URL

    func path(_ url: URL) -> URL {
        guard url.pathComponents.starts(with: source.pathComponents) else { return url }
        let suffix = url.pathComponents.dropFirst(source.pathComponents.count)
        if suffix.isEmpty { return destination }
        let result = suffix.reduce(destination) { $0.appendingPathComponent($1, isDirectory: false) }
        return URL(fileURLWithPath: result.path, isDirectory: url.hasDirectoryPath)
    }

    func reference(_ ref: DocumentReference) -> DocumentReference {
        guard case .file(let url) = ref else { return ref }
        return .file(path(url))
    }
}

extension Workspace {
    // Refuse ambiguous aliases, unsaved buffers, conflicts and destination tabs
    // before touching disk. A clean move keeps its session and undo history.
    func move(_ url: URL, to folder: URL, name: String, using fs: LocalFileSystem) throws -> FileRelocation {
        let target = try fs.child(name, in: folder)
        guard !state.roots.contains(where: { LocalFileSystem.contains(url, $0) }) else {
            throw LocalFileSystem.Failure.invalidPath
        }
        for ref in state.tabs {
            guard case .file(let file) = ref else { continue }
            if LocalFileSystem.contains(target, file) { throw LocalFileSystem.Failure.exists }
            if LocalFileSystem.contains(url, file) {
                guard file.pathComponents.starts(with: url.pathComponents) else { throw LocalFileSystem.Failure.invalidPath }
                if let copy = files[file] {
                    guard !copy.dirty, !copy.conflicted, try fs.read(file) == copy.baseline else {
                        throw LocalFileSystem.Failure.changed
                    }
                }
            }
        }
        let destination = try fs.move(url, to: folder, name: name)
        let relocation = FileRelocation(source: url, destination: destination)
        for key in Array(files.keys) where relocation.path(key) != key {
            files[relocation.path(key)] = files.removeValue(forKey: key)
        }
        state.tabs = state.tabs.map(relocation.reference)
        state.active = state.active.map(relocation.reference)
        state.expandedDirectories = Set(state.expandedDirectories.map(relocation.path))
        if state.roots.contains(where: { LocalFileSystem.contains($0, folder) }) {
            state.expandedDirectories.insert(folder)
        }
        invalidateDirectories()
        return relocation
    }
}
