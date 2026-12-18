import Foundation

/// Presentation identity is independent of the persistent notebook schema.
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

/// One buffer per opened disk document. No unsaved content is persisted by workspace preferences.
struct FileWorkingCopy {
    var baseline: LocalFileSystem.Revision
    var text: String
    var conflicted = false
    var dirty: Bool { Data(text.utf8) != baseline.bytes }

    init(_ revision: LocalFileSystem.Revision) {
        baseline = revision
        text = revision.text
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
