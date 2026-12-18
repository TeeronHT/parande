import Foundation

/// Recovery is separate from workspace preferences and never writes to the source file.
/// Each dirty file has one atomic snapshot containing its original revision and exact draft bytes.
final class DraftStore {
    private struct Record: Codable {
        let version: Int
        let url: URL
        let baseline: LocalFileSystem.Revision
        let bytes: Data
    }

    private let directory: URL
    private let fm = FileManager.default
    private let fs = LocalFileSystem(protectedRoot: nil)
    private var entries: [URL: URL] = [:]
    private var records: [URL: Record] = [:]
    private(set) var warnings: [URL] = []
    private static let maximumRecordBytes = 2 * LocalFileSystem.maximumBytes + 65536

    init(directory support: URL) throws {
        directory = support.appendingPathComponent("recovery", isDirectory: true)
        if !fm.fileExists(atPath: directory.path) {
            _ = try fs.createDirectory("recovery", in: support)
        }
        guard try fs.isDirectory(directory) else { throw LocalFileSystem.Failure.invalidPath }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        for path in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            guard path.pathExtension == "plist", UUID(uuidString: path.deletingPathExtension().lastPathComponent) != nil
            else { continue }
            do {
                try fs.validate(path)
                let info = try path.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard info.isRegularFile == true, let size = info.fileSize, size <= Self.maximumRecordBytes else {
                    throw LocalFileSystem.Failure.invalidText
                }
                let handle = try FileHandle(forReadingFrom: path)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: Self.maximumRecordBytes + 1) ?? Data()
                guard data.count <= Self.maximumRecordBytes else { throw LocalFileSystem.Failure.tooLarge }
                let record = try PropertyListDecoder().decode(Record.self, from: data)
                guard record.version == 1, record.url.isFileURL, record.url.path.hasPrefix("/"),
                    !record.url.path.utf8.contains(0),
                    !record.url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                    record.baseline.bytes.count <= LocalFileSystem.maximumBytes,
                    record.bytes.count <= LocalFileSystem.maximumBytes,
                    !record.baseline.bytes.contains(0), !record.bytes.contains(0),
                    String(data: record.baseline.bytes, encoding: .utf8) != nil,
                    String(data: record.bytes, encoding: .utf8) != nil,
                    entries[record.url] == nil
                else { throw LocalFileSystem.Failure.invalidText }
                entries[record.url] = path
                records[record.url] = record
            } catch {
                warnings.append(path)
            }
        }
    }

    func checkpoint(_ copy: FileWorkingCopy, at url: URL) throws {
        guard copy.dirty else {
            try remove(url)
            return
        }
        let bytes = Data(copy.text.utf8)
        guard bytes.count <= LocalFileSystem.maximumBytes else { throw LocalFileSystem.Failure.tooLarge }
        guard !bytes.contains(0) else { throw LocalFileSystem.Failure.invalidText }
        let record = Record(version: 1, url: url, baseline: copy.baseline, bytes: bytes)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(record)
        guard data.count <= Self.maximumRecordBytes else { throw LocalFileSystem.Failure.tooLarge }
        try fs.validate(directory)
        let path = entries[url] ?? directory.appendingPathComponent("\(UUID()).plist")
        if entries[url] != nil { try fs.validate(path) }
        try data.write(to: path, options: .atomic)
        entries[url] = path
        records[url] = record
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }

    func remove(_ url: URL) throws {
        guard let path = entries[url] else { return }
        try fs.validate(directory)
        try fs.validate(path)
        try fm.removeItem(at: path)
        entries.removeValue(forKey: url)
        records.removeValue(forKey: url)
    }

    /// Restore in memory, even if the original disappeared. A stale baseline blocks Cmd-S;
    /// the existing Save Copy As command remains available without overwriting anything.
    @discardableResult
    func restore(into workspace: Workspace, using sourceFS: LocalFileSystem) -> [URL] {
        var restored: [URL] = []
        for (url, record) in records.sorted(by: { $0.key.path < $1.key.path }) {
            if let root = sourceFS.protectedRoot, LocalFileSystem.contains(root, url) {
                warnings.append(entries[url] ?? directory)
                continue
            }
            let current = try? sourceFS.read(url)
            if current?.bytes == record.bytes {
                // The source save may have finished immediately before a crash.
                do { try remove(url) } catch { warnings.append(entries[url] ?? directory) }
                continue
            }
            var copy = FileWorkingCopy(record.baseline)
            copy.text = String(decoding: record.bytes, as: UTF8.self)
            guard copy.dirty else {
                do { try remove(url) } catch { warnings.append(entries[url] ?? directory) }
                continue
            }
            copy.observe(current)
            workspace.files[url] = copy
            if !workspace.state.tabs.contains(.file(url)) { workspace.state.tabs.append(.file(url)) }
            restored.append(url)
        }
        return restored
    }
}
