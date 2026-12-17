import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main
struct LocalFileSystemTests {
    static func verify(_ condition: @autoclosure () throws -> Bool) throws {
        let value = try condition(); precondition(value)
    }
    static func reject(_ label: String, _ operation: () throws -> Void) {
        do { try operation(); fatalError("Accepted \(label)") } catch { }
    }
    static func main() throws {
        let resolver: (String) -> String? = { "/private" + $0 }
        try verify(try LocalFileSystem.expandSystemAlias("/var/folders/test", resolve: resolver) == "/private/var/folders/test")
        try verify(try LocalFileSystem.expandSystemAlias("/tmp", resolve: resolver) == "/private/tmp")
        try verify(try LocalFileSystem.expandSystemAlias("/etc/hosts", resolve: resolver) == "/private/etc/hosts")
        try verify(try LocalFileSystem.expandSystemAlias("/variable/file", resolve: { _ in nil }) == "/variable/file")
        reject("unexpected system alias target") { _ = try LocalFileSystem.expandSystemAlias("/var/test", resolve: { _ in "/unsafe" }) }
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
        // POSIX canonical path, not Foundation's /private-shortening resolver.
        guard let resolved = realpath(temporary.path, nil) else { fatalError("Cannot resolve test directory") }
        let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        free(resolved)
        defer { try? fm.removeItem(at: root) }
        let protected = root.appendingPathComponent("Yadegar", isDirectory: true)
        try fm.createDirectory(at: protected, withIntermediateDirectories: false)
        let secret = protected.appendingPathComponent("notes.json")
        try Data("private".utf8).write(to: secret)
        let fs = LocalFileSystem(protectedRoot: protected)
        print("Path validation: temporary directory, system aliases, and private root")
        try verify(try fs.selectedURL(temporary) == root)
        #if canImport(Darwin)
        if root.path.hasPrefix("/private/var/") {
            let short = URL(fileURLWithPath: String(root.path.dropFirst("/private".count)), isDirectory: true)
            try verify(try fs.selectedURL(short) == root)
            try verify(try fs.isDirectory(short))
            reject("protected alias") { _ = try fs.read(short.appendingPathComponent("Yadegar/notes.json")) }
        }
        #endif
        let workspace = try fs.createDirectory("Project", in: root)
        let file = try fs.createFile("main.py", in: workspace, text: "سلام\r\nprint(1)\n")
        let original = try fs.read(file)
        precondition(original.bytes == Data("سلام\r\nprint(1)\n".utf8))
        reject("overwrite during create") { _ = try fs.createFile("main.py", in: workspace, text: "overwrite") }
        try verify(try fs.read(file) == original)
        reject("dot dot") { _ = try fs.createFile("..", in: workspace) }
        reject("path traversal") { _ = try fs.createFile("../secret", in: workspace) }
        reject("protected file") { _ = try fs.read(secret) }
        reject("protected directory") { _ = try fs.children(protected) }
        reject("protected ancestor move") { _ = try fs.move(root, to: workspace, name: "bad") }
        try verify(try !fs.children(root).contains { $0.url.path == protected.path })
        let alias = workspace.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: secret)
        reject("symlink") { _ = try fs.read(alias) }
        reject("symlink destination") { _ = try fs.createFile("alias", in: workspace) }
        let linkedDir = workspace.appendingPathComponent("linked-dir")
        try fm.createSymbolicLink(at: linkedDir, withDestinationURL: protected)
        reject("symlink directory") { _ = try fs.children(linkedDir) }
        reject("symlink ancestor") { _ = try fs.read(linkedDir.appendingPathComponent("notes.json")) }
        reject("selected symlink ancestor") { _ = try fs.selectedURL(linkedDir.appendingPathComponent("notes.json")) }
        let outsideLink = root.appendingPathComponent("outside-link")
        try fm.createSymbolicLink(at: outsideLink, withDestinationURL: workspace)
        reject("selected non-private symlink ancestor") { _ = try fs.selectedURL(outsideLink.appendingPathComponent("main.py")) }
        let exactText = "\u{FEFF}a\r\nسلام e\u{301} 😀\t\nlast\r"
        let exact = try fs.createFile("exact.txt", in: workspace, text: exactText)
        let exactBaseline = try fs.read(exact)
        try verify(exactBaseline.bytes == Data(exactText.utf8))
        try verify(try fs.save(exactBaseline.text, to: exact, expecting: exactBaseline) == exactBaseline)
        let updated = try fs.save(exactText + "!", to: exact, expecting: exactBaseline)
        try verify(updated.bytes == Data((exactText + "!").utf8))
        reject("NUL on save") { _ = try fs.save("bad\0text", to: exact, expecting: updated) }
        reject("oversized save") { _ = try fs.save(String(repeating: "a", count: LocalFileSystem.maximumBytes + 1), to: exact, expecting: updated) }
        try verify(try fs.read(exact) == updated)
        print("Exact bytes, no-op saves, and invalid-save rejection passed")
        let binary = workspace.appendingPathComponent("binary")
        try Data([0, 1, 2]).write(to: binary)
        reject("binary") { _ = try fs.read(binary) }
        try Data([0xff, 0xfe]).write(to: binary)
        reject("invalid UTF8") { _ = try fs.read(binary) }
        let huge = workspace.appendingPathComponent("huge")
        try Data(repeating: 65, count: LocalFileSystem.maximumBytes + 1).write(to: huge)
        reject("oversize") { _ = try fs.read(huge) }
        let pipe = workspace.appendingPathComponent("pipe")
        precondition(mkfifo(pipe.path, 0o600) == 0)
        reject("FIFO") { _ = try fs.read(pipe) }
        let second = try fs.createDirectory("Other", in: root)
        reject("cyclic move") { _ = try fs.move(workspace, to: workspace, name: "child") }
        reject("existing move destination") { _ = try fs.move(file, to: workspace, name: "binary") }
        reject("duplicate directory") { _ = try fs.createDirectory("Other", in: root) }
        try fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: file.path)
        let executable = try fs.read(file)
        print("Safe replacement: executable permission preservation and conflict checks")
        let saved = try fs.save("print(2)\n", to: file, expecting: executable)
        precondition(saved.text == "print(2)\n" && saved.mode == 0o750)
        reject("stale baseline") { _ = try fs.save("stale", to: file, expecting: original) }
        try Data("external".utf8).write(to: file)
        reject("external write conflict") { _ = try fs.save("lost", to: file, expecting: saved) }
        try verify(try fs.read(file).text == "external")
        let current = try fs.read(file)
        try fm.removeItem(at: file)
        reject("deleted file") { _ = try fs.save("recreate", to: file, expecting: current) }
        let recreated = try fs.createFile("main.py", in: workspace, text: "external")
        // Force a different inode with a replacement while holding the previous inode alive.
        let held = try fs.read(recreated)
        let keep = try fs.move(recreated, to: workspace, name: "held.py")
        let replacement = try fs.createFile("main.py", in: workspace, text: "external")
        reject("same bytes but replaced inode") { _ = try fs.save("changed", to: replacement, expecting: held) }
        let hardlink = workspace.appendingPathComponent("hardlink")
        try fm.linkItem(at: replacement, to: hardlink)
        let hard = try fs.read(replacement)
        reject("hardlink mutation") { _ = try fs.save("changed", to: replacement, expecting: hard) }
        try fm.removeItem(at: hardlink)
        let moved = try fs.move(replacement, to: second, name: "renamed.py")
        try verify(try fs.read(moved).text == "external")
        precondition(!fm.fileExists(atPath: replacement.path))
        try verify(try fs.read(keep).text == "external")
        try verify(try String(contentsOf: secret, encoding: .utf8) == "private")
        // Working copy: clean reloads, dirty conflicts retain edits, undo-to-baseline is clean.
        var working = FileWorkingCopy(try fs.read(moved))
        working.text = "draft"; precondition(working.dirty)
        try Data("other".utf8).write(to: moved)
        working.observe(try fs.read(moved))
        precondition(working.conflicted && working.text == "draft")
        reject("working-copy conflict") { try working.save(using: fs, at: moved) }
        working.text = working.baseline.text
        precondition(!working.dirty)
        working.observe(try fs.read(moved))
        precondition(!working.conflicted && working.text == "other")
        working.text = "new"
        try working.save(using: fs, at: moved)
        try verify(try !working.dirty && fs.read(moved).text == "new")
        working.observe(nil); precondition(working.conflicted)
        // Workspace state round trip, including pruning missing paths and invalid notebook IDs.
        print("Workspace restoration and private notebook lock")
        let id = UUID(), folder = UUID()
        var state = WorkspaceState()
        state.roots = [second, second, protected]
        state.expandedDirectories = [second, protected]
        state.expandedNoteFolders = [folder, UUID()]
        state.tabs = [.note(id), .file(moved), .note(UUID()), .file(file), .file(secret), .file(moved)]
        state.active = .file(moved)
        let decoded = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
        precondition(decoded == state)
        let sanitized = decoded.sanitized(fileSystem: fs, notes: [id], folders: [folder])
        precondition(sanitized.roots == [second] && sanitized.expandedDirectories == [second])
        precondition(sanitized.tabs == [.note(id), .file(moved)] && sanitized.active == .file(moved))
        precondition(sanitized.expandedNoteFolders == [folder])
        let suite = "Yadegar.tests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = Workspace(fileSystem: fs, notes: [id], folders: [folder], defaults: defaults)
        session.state = sanitized; session.persist()
        let reopened = Workspace(fileSystem: fs, notes: [id], folders: [folder], defaults: defaults)
        precondition(reopened.state == sanitized && reopened.files.isEmpty)
        let lockDirectory = root.appendingPathComponent("lock-test", isDirectory: true)
        var lock: NotebookLock? = try NotebookLock(directory: lockDirectory)
        precondition(lock != nil)
        reject("second notebook writer") { _ = try NotebookLock(directory: lockDirectory) }
        lock = nil
        let nextLock = try NotebookLock(directory: lockDirectory)
        withExtendedLifetime(nextLock) {}
        let badLock = root.appendingPathComponent("bad-lock", isDirectory: true)
        try fm.createDirectory(at: badLock, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: badLock.appendingPathComponent(".writer.lock"), withDestinationURL: secret)
        reject("symlinked lock") { _ = try NotebookLock(directory: badLock) }
        print("Native filesystem, workspace, and notebook-lock tests passed")
    }
}
