import Foundation

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

// A conservative UTF-8 editor, not a virtual filesystem. Paths are never shell input.
struct LocalFileSystem: Sendable {
    static let maximumBytes = 8 * 1024 * 1024
    struct Entry: Equatable {
        let url: URL
        let directory: Bool
    }
    struct Revision: Equatable, Codable {
        let bytes: Data
        let device: UInt64
        let inode: UInt64
        let mode: UInt16
        var text: String { String(decoding: bytes, as: UTF8.self) }
    }
    enum Failure: LocalizedError {
        case invalidPath, protectedPath, unsupported, tooLarge, invalidText, changed, exists, invalidName, readOnly
        case io(Int32)
        var errorDescription: String? {
            switch self {
            case .invalidPath: return "This path is unavailable or contains a symbolic link."
            case .protectedPath:
                return "Parande’s private application data cannot be edited through the file workspace."
            case .unsupported: return "Only ordinary UTF-8 text files and directories are supported."
            case .tooLarge: return "This file exceeds the 8 MiB editing limit."
            case .invalidText: return "This file is not supported UTF-8 text."
            case .changed:
                return
                    "The file changed on disk, was replaced, or disappeared. Your edits are still in memory. Use Save As or reload the file."
            case .exists: return "An item already exists at that location. Nothing was overwritten."
            case .invalidName: return "Enter a single filename, without slashes, colons or control characters."
            case .readOnly: return "This file is not safe to replace or is not writable."
            case .io(let code): return String(cString: strerror(code))
            }
        }
    }
    let protectedRoot: URL?
    private var fm: FileManager { .default }
    init(protectedRoot: URL?) {
        guard let protectedRoot = protectedRoot else {
            self.protectedRoot = nil
            return
        }
        // Resolve the private directory once, without Foundation's /private shortening.
        if let resolved = realpath(protectedRoot.path, nil) {
            self.protectedRoot = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            free(resolved)
        } else {
            self.protectedRoot = protectedRoot
        }
    }

    // Accept only the OS's conventional root aliases. Do not resolve arbitrary
    // symlinks, and never standardize away a traversal component before checking it.
    private static func checkedPath(_ url: URL) throws -> String {
        let path = url.path
        guard url.isFileURL, path.hasPrefix("/"), !path.utf8.contains(0),
            !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { throw Failure.invalidPath }
        #if canImport(Darwin)
            return try expandSystemAlias(path) { alias in
                guard let resolved = realpath(alias, nil) else { return nil }
                defer { free(resolved) }
                return String(cString: resolved)
            }
        #else
            return path
        #endif
    }
    // Kept platform-independent so the alias policy can be regression-tested on Linux.
    static func expandSystemAlias(_ path: String, resolve: (String) -> String?) throws -> String {
        for alias in ["/var", "/tmp", "/etc"] where path == alias || path.hasPrefix(alias + "/") {
            guard resolve(alias) == "/private" + alias else { throw Failure.invalidPath }
            return "/private" + path
        }
        return path
    }
    static func contains(_ ancestor: URL, _ item: URL) -> Bool {
        guard let a = try? checkedPath(ancestor), let b = try? checkedPath(item) else { return false }
        let aa = a.split(separator: "/")
        let bb = b.split(separator: "/")
        // Conservative on case-insensitive filesystems.
        return aa.count <= bb.count
            && zip(aa, bb).allSatisfy { String($0.0).caseInsensitiveCompare(String($0.1)) == .orderedSame }
    }
    private func checkProtected(_ url: URL, destructive: Bool = false) throws {
        if let root = protectedRoot, Self.contains(root, url) || (destructive && Self.contains(url, root)) {
            throw Failure.protectedPath
        }
    }
    private func info(_ url: URL) throws -> stat {
        var s = stat()
        guard lstat(url.path, &s) == 0 else { throw Failure.io(errno) }
        return s
    }
    private func type(_ s: stat) -> mode_t { s.st_mode & mode_t(S_IFMT) }
    func selectedURL(_ url: URL) throws -> URL {
        try validate(url)
        let path = try Self.checkedPath(url)
        return URL(fileURLWithPath: path, isDirectory: type(try info(url)) == mode_t(S_IFDIR))
    }
    func validate(_ url: URL, destructive: Bool = false) throws {
        let path = try Self.checkedPath(url)
        try checkProtected(url, destructive: destructive)
        let protectedIdentity = protectedRoot.flatMap { try? info($0) }
        var prefix = ""
        // Walk from root to leaf, refusing links before accessing descendants.
        for component in path.split(separator: "/") {
            prefix += "/" + component
            let s = try info(URL(fileURLWithPath: prefix, isDirectory: false))
            if type(s) == mode_t(S_IFLNK) { throw Failure.invalidPath }
            if let identity = protectedIdentity, s.st_dev == identity.st_dev, s.st_ino == identity.st_ino {
                throw Failure.protectedPath
            }
        }
        let s = try info(url)
        if destructive, type(s) == mode_t(S_IFDIR), let protectedRoot = protectedRoot {
            let privatePath = protectedRoot.path
            var prefix = "/"
            for component in [Substring("")] + privatePath.split(separator: "/") {
                if !component.isEmpty { prefix += (prefix == "/" ? "" : "/") + component }
                if let ancestor = try? info(URL(fileURLWithPath: prefix)), s.st_dev == ancestor.st_dev,
                    s.st_ino == ancestor.st_ino
                {
                    throw Failure.protectedPath
                }
            }
        }
        guard [mode_t(S_IFREG), mode_t(S_IFDIR)].contains(type(s)) else { throw Failure.unsupported }
    }
    func isDirectory(_ url: URL) throws -> Bool {
        try validate(url)
        return type(try info(url)) == mode_t(S_IFDIR)
    }
    func children(_ directory: URL) throws -> [Entry] {
        guard try isDirectory(directory) else { throw Failure.invalidPath }
        let urls = try fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey],
            options: [])
        return urls.compactMap { raw in
            let url = directory.appendingPathComponent(raw.lastPathComponent)
            guard !(protectedRoot.map { Self.contains($0, url) } ?? false),
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]),
                values.isSymbolicLink != true
            else { return nil }
            guard values.isDirectory == true || values.isRegularFile == true else { return nil }
            return Entry(
                url: URL(fileURLWithPath: url.path, isDirectory: values.isDirectory == true),
                directory: values.isDirectory == true)
        }.sorted { a, b in
            if a.directory != b.directory { return a.directory }
            return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }
    }
    func read(_ url: URL) throws -> Revision {
        let revision = try readBytes(url)
        guard String(data: revision.bytes, encoding: .utf8) != nil, !revision.bytes.contains(0) else {
            throw Failure.invalidText
        }
        return revision
    }
    func readBytes(_ url: URL) throws -> Revision {
        try validate(url)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.io(errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        var after = stat()
        guard fstat(fd, &before) == 0 else { throw Failure.io(errno) }
        guard type(before) == mode_t(S_IFREG) else { throw Failure.unsupported }
        guard before.st_size <= Self.maximumBytes else { throw Failure.tooLarge }
        var data = Data()
        while data.count <= Self.maximumBytes {
            let chunk = try handle.read(upToCount: min(65536, Self.maximumBytes + 1 - data.count)) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        guard data.count <= Self.maximumBytes else { throw Failure.tooLarge }
        guard fstat(fd, &after) == 0 else { throw Failure.io(errno) }
        #if canImport(Darwin)
            let unchanged =
                before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec
                && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
        #else
            let unchanged =
                before.st_mtim.tv_sec == after.st_mtim.tv_sec && before.st_mtim.tv_nsec == after.st_mtim.tv_nsec
        #endif
        let current = try info(url)
        guard unchanged, before.st_size == after.st_size, after.st_size == data.count, current.st_ino == after.st_ino,
            current.st_dev == after.st_dev
        else { throw Failure.changed }
        return Revision(
            bytes: data, device: UInt64(truncatingIfNeeded: after.st_dev),
            inode: UInt64(truncatingIfNeeded: after.st_ino), mode: UInt16(after.st_mode & 0o7777))
    }
    func save(_ text: String, to url: URL, expecting baseline: Revision) throws -> Revision {
        let bytes = Data(text.utf8)
        guard !bytes.contains(0) else { throw Failure.invalidText }
        return try saveBytes(bytes, to: url, expecting: baseline)
    }
    func saveBytes(_ bytes: Data, to url: URL, expecting baseline: Revision) throws -> Revision {
        guard bytes.count <= Self.maximumBytes else { throw Failure.tooLarge }
        guard let current = try? readBytes(url), current == baseline else { throw Failure.changed }
        if bytes == current.bytes { return current }
        let s = try info(url)
        guard s.st_nlink == 1, s.st_uid == getuid(), s.st_mode & 0o7000 == 0, access(url.path, W_OK) == 0 else {
            throw Failure.readOnly
        }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".parande-\(UUID().uuidString).tmp")
        try createBytes(bytes, at: temporary, mode: mode_t(current.mode))
        defer { try? fm.removeItem(at: temporary) }
        // Recheck immediately before publication. This detects ordinary conflicts, not a hostile concurrent writer racing rename.
        guard let latest = try? readBytes(url), latest == baseline else { throw Failure.changed }
        let latestInfo = try info(url)
        guard latestInfo.st_nlink == 1, latestInfo.st_uid == getuid(), latestInfo.st_mode & 0o7000 == 0,
            access(url.path, W_OK) == 0
        else { throw Failure.readOnly }
        #if canImport(Darwin)
            // Preserve original metadata using the native safe replacement API.
            _ = try fm.replaceItemAt(url, withItemAt: temporary, backupItemName: nil, options: [])
        #else
            guard rename(temporary.path, url.path) == 0 else { throw Failure.io(errno) }
        #endif
        let published = try readBytes(url)
        guard published.bytes == bytes else { throw Failure.changed }
        return published
    }
    private func createBytes(_ bytes: Data, at url: URL, mode: mode_t = 0o600) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else {
            if errno == EEXIST { throw Failure.exists }
            throw Failure.io(errno)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: bytes)
            guard fchmod(fd, mode) == 0 else { throw Failure.io(errno) }
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            try? fm.removeItem(at: url)
            throw error
        }
    }
    func child(_ name: String, in directory: URL) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"),
            name.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw Failure.invalidName }
        guard try isDirectory(directory) else { throw Failure.invalidPath }
        let url = directory.appendingPathComponent(name)
        try checkProtected(url)
        return url
    }
    func createFile(_ name: String, in directory: URL, text: String = "") throws -> URL {
        let url = try child(name, in: directory)
        let data = Data(text.utf8)
        guard data.count <= Self.maximumBytes else { throw Failure.tooLarge }
        guard !data.contains(0) else { throw Failure.invalidText }
        try createBytes(data, at: url)
        return url
    }
    func createData(_ name: String, in directory: URL, bytes: Data) throws -> URL {
        guard bytes.count <= Self.maximumBytes else { throw Failure.tooLarge }
        let url = try child(name, in: directory)
        try createBytes(bytes, at: url)
        return url
    }
    func createDirectory(_ name: String, in directory: URL) throws -> URL {
        let url = try child(name, in: directory)
        guard mkdir(url.path, mode_t(0o700)) == 0 else {
            if errno == EEXIST { throw Failure.exists }
            throw Failure.io(errno)
        }
        return URL(fileURLWithPath: url.path, isDirectory: true)
    }
    // FileManager's native copy refuses an existing destination. Keep the
    // source intact even if the copy runs out of space or permissions.
    func duplicate(_ source: URL, name: String) throws -> URL {
        try validate(source, destructive: true)
        let target = try child(name, in: source.deletingLastPathComponent())
        guard !Self.contains(source, target) else { throw Failure.invalidPath }
        var existing = stat()
        guard lstat(target.path, &existing) != 0, errno == ENOENT else { throw Failure.exists }
        let folder = try isDirectory(source)
        try fm.copyItem(at: source, to: target)
        return URL(fileURLWithPath: target.path, isDirectory: folder)
    }

    func move(_ source: URL, to directory: URL, name: String) throws -> URL {
        try validate(source, destructive: true)
        let destination = try child(name, in: directory)
        guard !Self.contains(source, destination) else { throw Failure.invalidPath }
        var existing = stat()
        guard lstat(destination.path, &existing) != 0, errno == ENOENT else { throw Failure.exists }
        // Do not implement a potentially destructive copy/delete across volumes.
        guard try info(source).st_dev == info(directory).st_dev else { throw Failure.invalidPath }
        let directoryItem = try isDirectory(source)
        try fm.moveItem(at: source, to: destination)
        return URL(fileURLWithPath: destination.path, isDirectory: directoryItem)
    }
    #if canImport(Darwin)
        func trash(_ url: URL) throws {
            try validate(url, destructive: true)
            try fm.trashItem(at: url, resultingItemURL: nil)
        }
    #endif
}
