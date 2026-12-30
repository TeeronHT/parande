import Foundation

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

#if !PARANDE_XCTEST
    @main
#endif
struct LocalFileSystemTests {
    static func verify(_ condition: @autoclosure () throws -> Bool) throws {
        try expect(try condition())
    }
    static func reject(_ label: String, _ operation: () throws -> Void) throws {
        try expectRejection(label, operation)
    }
    static func main() throws {
        let resolver: (String) -> String? = { "/private" + $0 }
        try verify(
            try LocalFileSystem.expandSystemAlias("/var/folders/test", resolve: resolver) == "/private/var/folders/test"
        )
        try verify(try LocalFileSystem.expandSystemAlias("/tmp", resolve: resolver) == "/private/tmp")
        try verify(try LocalFileSystem.expandSystemAlias("/etc/hosts", resolve: resolver) == "/private/etc/hosts")
        try verify(try LocalFileSystem.expandSystemAlias("/variable/file", resolve: { _ in nil }) == "/variable/file")
        try reject("unexpected system alias target") {
            _ = try LocalFileSystem.expandSystemAlias("/var/test", resolve: { _ in "/unsafe" })
        }
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
        // POSIX canonical path, not Foundation's /private-shortening resolver.
        guard let resolved = realpath(temporary.path, nil) else {
            throw RegressionFailure(message: "Cannot resolve test directory")
        }
        let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        free(resolved)
        defer { try? fm.removeItem(at: root) }
        let protected = root.appendingPathComponent("Parande", isDirectory: true)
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
                try reject("protected alias") { _ = try fs.read(short.appendingPathComponent("Parande/notes.json")) }
            }
        #endif
        let workspace = try fs.createDirectory("Project", in: root)
        let file = try fs.createFile("main.py", in: workspace, text: "سلام\r\nprint(1)\n")
        let original = try fs.read(file)
        try expect(original.bytes == Data("سلام\r\nprint(1)\n".utf8))
        try reject("overwrite during create") { _ = try fs.createFile("main.py", in: workspace, text: "overwrite") }
        try verify(try fs.read(file) == original)
        try reject("dot dot") { _ = try fs.createFile("..", in: workspace) }
        try reject("path traversal") { _ = try fs.createFile("../secret", in: workspace) }
        try reject("protected file") { _ = try fs.read(secret) }
        try reject("protected directory") { _ = try fs.children(protected) }
        try reject("protected ancestor move") { _ = try fs.move(root, to: workspace, name: "bad") }
        try verify(try !fs.children(root).contains { $0.url.path == protected.path })
        let alias = workspace.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: secret)
        try reject("symlink") { _ = try fs.read(alias) }
        try reject("symlink destination") { _ = try fs.createFile("alias", in: workspace) }
        let linkedDir = workspace.appendingPathComponent("linked-dir")
        try fm.createSymbolicLink(at: linkedDir, withDestinationURL: protected)
        try reject("symlink directory") { _ = try fs.children(linkedDir) }
        try reject("symlink ancestor") { _ = try fs.read(linkedDir.appendingPathComponent("notes.json")) }
        try reject("selected symlink ancestor") {
            _ = try fs.selectedURL(linkedDir.appendingPathComponent("notes.json"))
        }
        let outsideLink = root.appendingPathComponent("outside-link")
        try fm.createSymbolicLink(at: outsideLink, withDestinationURL: workspace)
        try reject("selected non-private symlink ancestor") {
            _ = try fs.selectedURL(outsideLink.appendingPathComponent("main.py"))
        }
        let exactText = "\u{FEFF}a\r\nسلام e\u{301} 😀\t\nlast\r"
        let exact = try fs.createFile("exact.txt", in: workspace, text: exactText)
        let exactBaseline = try fs.read(exact)
        try verify(exactBaseline.bytes == Data(exactText.utf8))
        try verify(try fs.save(exactBaseline.text, to: exact, expecting: exactBaseline) == exactBaseline)
        let duplicate = try fs.duplicate(exact, name: "duplicate.txt")
        let copied = try fs.read(duplicate)
        try verify(copied.bytes == exactBaseline.bytes && copied.inode != exactBaseline.inode)
        try reject("duplicate collision") { _ = try fs.duplicate(exact, name: "duplicate.txt") }
        try reject("duplicate private ancestor") { _ = try fs.duplicate(root, name: "exposed") }
        try reject("duplicate private file") { _ = try fs.duplicate(secret, name: "exposed") }
        try reject("duplicate link") { _ = try fs.duplicate(alias, name: "alias2") }
        try reject("duplicate traversal") { _ = try fs.duplicate(exact, name: "../duplicate") }
        let originalFolder = try fs.createDirectory("folder", in: workspace)
        _ = try fs.createFile("data", in: originalFolder, text: "content")
        let cloned = try fs.duplicate(originalFolder, name: "folder2")
        try verify(try fs.read(cloned.appendingPathComponent("data")).text == "content")
        print("Duplicate file and directory, private paths, aliases and collisions passed")
        var clean = FileWorkingCopy(exactBaseline)
        try expect(!clean.acceptEditorText(exactText))
        try expect(!clean.dirty)
        try clean.save(using: fs, at: exact)
        try expect(try fs.read(exact) == exactBaseline)
        let composed = exactText.precomposedStringWithCanonicalMapping
        try expect(clean.acceptEditorText(composed), "An explicit normalization edit changes UTF-8 bytes")
        try expect(clean.dirty)
        try expect(try fs.read(exact) == exactBaseline, "Unsaved edits must leave source alone")
        try expect(clean.acceptEditorText(exactText))
        try expect(!clean.dirty, "Undoing to the original bytes must clear dirty state")
        let updated = try fs.save(exactText + "!", to: exact, expecting: exactBaseline)
        try verify(updated.bytes == Data((exactText + "!").utf8))
        try reject("NUL on save") { _ = try fs.save("bad\0text", to: exact, expecting: updated) }
        try reject("oversized save") {
            _ = try fs.save(
                String(repeating: "a", count: LocalFileSystem.maximumBytes + 1), to: exact, expecting: updated)
        }
        try verify(try fs.read(exact) == updated)
        print("Exact bytes, no-op saves, and invalid-save rejection passed")
        let binary = workspace.appendingPathComponent("binary")
        try Data([0, 1, 2]).write(to: binary)
        try reject("binary") { _ = try fs.read(binary) }
        try Data([0xff, 0xfe]).write(to: binary)
        try reject("invalid UTF8") { _ = try fs.read(binary) }
        let huge = workspace.appendingPathComponent("huge")
        try Data(repeating: 65, count: LocalFileSystem.maximumBytes + 1).write(to: huge)
        try reject("oversize") { _ = try fs.read(huge) }
        let pipe = workspace.appendingPathComponent("pipe")
        try expect(mkfifo(pipe.path, 0o600) == 0)
        try reject("FIFO") { _ = try fs.read(pipe) }
        let second = try fs.createDirectory("Other", in: root)
        try reject("cyclic move") { _ = try fs.move(workspace, to: workspace, name: "child") }
        try reject("existing move destination") { _ = try fs.move(file, to: workspace, name: "binary") }
        try reject("duplicate directory") { _ = try fs.createDirectory("Other", in: root) }
        try fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: file.path)
        let executable = try fs.read(file)
        print("Safe replacement: executable permission preservation and conflict checks")
        let saved = try fs.save("print(2)\n", to: file, expecting: executable)
        try expect(saved.text == "print(2)\n" && saved.mode == 0o750)
        try reject("stale baseline") { _ = try fs.save("stale", to: file, expecting: original) }
        try Data("external".utf8).write(to: file)
        try reject("external write conflict") { _ = try fs.save("lost", to: file, expecting: saved) }
        try verify(try fs.read(file).text == "external")
        let current = try fs.read(file)
        try fm.removeItem(at: file)
        try reject("deleted file") { _ = try fs.save("recreate", to: file, expecting: current) }
        let recreated = try fs.createFile("main.py", in: workspace, text: "external")
        // Force a different inode with a replacement while holding the previous inode alive.
        let held = try fs.read(recreated)
        let keep = try fs.move(recreated, to: workspace, name: "held.py")
        let replacement = try fs.createFile("main.py", in: workspace, text: "external")
        try reject("same bytes but replaced inode") { _ = try fs.save("changed", to: replacement, expecting: held) }
        let hardlink = workspace.appendingPathComponent("hardlink")
        try fm.linkItem(at: replacement, to: hardlink)
        let hard = try fs.read(replacement)
        try reject("hardlink mutation") { _ = try fs.save("changed", to: replacement, expecting: hard) }
        try fm.removeItem(at: hardlink)
        let moved = try fs.move(replacement, to: second, name: "renamed.py")
        try verify(try fs.read(moved).text == "external")
        try expect(!fm.fileExists(atPath: replacement.path))
        try verify(try fs.read(keep).text == "external")
        try verify(try String(contentsOf: secret, encoding: .utf8) == "private")
        // Working copy: clean reloads, dirty conflicts retain edits, undo-to-baseline is clean.
        var working = FileWorkingCopy(try fs.read(moved))
        working.text = "draft"
        try expect(working.dirty)
        try Data("other".utf8).write(to: moved)
        working.observe(try fs.read(moved))
        try expect(working.conflicted && working.text == "draft")
        try reject("working-copy conflict") { try working.save(using: fs, at: moved) }
        working.text = working.baseline.text
        try expect(!working.dirty)
        working.observe(try fs.read(moved))
        try expect(!working.conflicted && working.text == "other")
        working.text = "new"
        try working.save(using: fs, at: moved)
        try verify(try !working.dirty && fs.read(moved).text == "new")
        working.observe(nil)
        try expect(working.conflicted)
        // Workspace state round trip, including pruning missing paths and invalid notebook IDs.
        print("Workspace restoration and private notebook lock")
        let id = UUID()
        let folder = UUID()
        var state = WorkspaceState()
        state.roots = [second, second, protected]
        state.expandedDirectories = [second, protected]
        state.expandedNoteFolders = [folder, UUID()]
        state.tabs = [.note(id), .file(moved), .note(UUID()), .file(file), .file(secret), .file(moved)]
        state.active = .file(moved)
        let decoded = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
        try expect(decoded == state)
        let sanitized = decoded.sanitized(fileSystem: fs, notes: [id], folders: [folder])
        try expect(sanitized.roots == [second] && sanitized.expandedDirectories == [second])
        try expect(sanitized.tabs == [.note(id), .file(moved)] && sanitized.active == .file(moved))
        try expect(sanitized.expandedNoteFolders == [folder])
        let suite = "Parande.tests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = Workspace(fileSystem: fs, notes: [id], folders: [folder], defaults: defaults)
        session.state = sanitized
        session.persist()
        let reopened = Workspace(fileSystem: fs, notes: [id], folders: [folder], defaults: defaults)
        try expect(reopened.state == sanitized && reopened.files.isEmpty)
        defaults.set(true, forKey: "startFresh")
        let fresh = Workspace(fileSystem: fs, notes: [], folders: [], defaults: defaults)
        try expect(fresh.state == WorkspaceState())
        defaults.removeObject(forKey: "startFresh")
        let dataFile = cloned.appendingPathComponent("data")
        fresh.state.tabs = [.file(dataFile)]
        fresh.state.active = .file(dataFile)
        fresh.files[dataFile] = FileWorkingCopy(try fs.read(dataFile))
        fresh.files[dataFile]?.text = "draft"
        try reject("unsaved child") { _ = try fresh.move(cloned, to: second, name: "renamed", using: fs) }
        fresh.files[dataFile]?.text = "content"
        let relocation = try fresh.move(cloned, to: second, name: "renamed", using: fs)
        let newFile = second.appendingPathComponent("renamed/data")
        try expect(relocation.path(dataFile) == newFile)
        try expect(fresh.files[dataFile] == nil && fresh.files[newFile]?.text == "content")
        try expect(fresh.state.tabs == [.file(newFile)] && fresh.state.active == .file(newFile))
        try verify(try fs.read(newFile).text == "content")
        print("Clean tab relocation, dirty move rejection and fresh launch passed")
        let lockDirectory = root.appendingPathComponent("lock-test", isDirectory: true)
        var lock: NotebookLock? = try NotebookLock(directory: lockDirectory)
        try expect(lock != nil)
        try reject("second notebook writer") { _ = try NotebookLock(directory: lockDirectory) }
        lock = nil
        let nextLock = try NotebookLock(directory: lockDirectory)
        withExtendedLifetime(nextLock) {}
        let badLock = root.appendingPathComponent("bad-lock", isDirectory: true)
        try fm.createDirectory(at: badLock, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: badLock.appendingPathComponent(".writer.lock"), withDestinationURL: secret)
        try reject("symlinked lock") { _ = try NotebookLock(directory: badLock) }
        try testRecovery(root: root, support: protected, fs: fs, defaults: defaults)
        print("Native filesystem, workspace, and notebook-lock tests passed")
    }
    static func testRecovery(root: URL, support: URL, fs: LocalFileSystem, defaults: UserDefaults) throws {
        let directory = try fs.createDirectory("recovery-fixtures", in: root)
        let first = try fs.createFile("a.txt", in: directory, text: "old\r\n")
        let second = try fs.createFile("b.txt", in: directory, text: "old b")
        let missing = try fs.createFile("c.txt", in: directory, text: "old c")
        let committed = try fs.createFile("d.txt", in: directory, text: "old d")
        let recovery = support.appendingPathComponent("recovery", isDirectory: true)
        let fm = FileManager.default
        let store = try DraftStore(directory: support)
        var a = FileWorkingCopy(try fs.read(first))
        try store.checkpoint(a, at: first)
        try expect(fm.contentsOfDirectory(atPath: recovery.path).isEmpty)
        a.text = "draft"
        try store.checkpoint(a, at: first)
        a.text = "draft سلام 😀\r\n"
        try store.checkpoint(a, at: first)
        try expect(fm.contentsOfDirectory(atPath: recovery.path).count == 1)
        try expect(fs.read(first).bytes == Data("old\r\n".utf8))
        var b = FileWorkingCopy(try fs.read(second))
        b.text = "draft b"
        try store.checkpoint(b, at: second)
        try Data("external".utf8).write(to: second)
        var c = FileWorkingCopy(try fs.read(missing))
        c.text = "draft c"
        try store.checkpoint(c, at: missing)
        try fm.removeItem(at: missing)
        var d = FileWorkingCopy(try fs.read(committed))
        d.text = "draft d"
        try store.checkpoint(d, at: committed)
        try d.save(using: fs, at: committed)  // simulate a crash before draft cleanup
        let invalid = recovery.appendingPathComponent("\(UUID()).plist")
        try Data("malformed".utf8).write(to: invalid)
        let reopened = try DraftStore(directory: support)
        let workspace = Workspace(fileSystem: fs, notes: [], folders: [], defaults: defaults)
        let restored = reopened.restore(into: workspace, using: fs)
        try expect(Set(restored) == [first, second, missing])
        try expect(reopened.warnings == [invalid])
        try expect(workspace.files[first]?.text == a.text && workspace.files[first]?.conflicted == false)
        try expect(workspace.files[second]?.text == b.text && workspace.files[second]?.conflicted == true)
        try expect(workspace.files[missing]?.text == c.text && workspace.files[missing]?.conflicted == true)
        try expect(workspace.state.tabs.contains(.file(missing)))
        try expect(fs.read(second).text == "external" && !fm.fileExists(atPath: missing.path))
        var conflict = workspace.files[second]!
        try reject("recovered conflict") { try conflict.save(using: fs, at: second) }
        var deleted = workspace.files[missing]!
        try reject("recovered missing file") { try deleted.save(using: fs, at: missing) }
        var valid = workspace.files[first]!
        try valid.save(using: fs, at: first)
        try reopened.remove(first)
        try expect(fs.read(first).bytes == Data(a.text.utf8))
        b.text = b.baseline.text
        try reopened.checkpoint(b, at: second)  // undo back to baseline clears draft
        try reopened.remove(missing)  // explicit discard
        try expect(fm.contentsOfDirectory(atPath: recovery.path) == [invalid.lastPathComponent])
        try expect(fm.fileExists(atPath: invalid.path))
        print("Recovery snapshots, conflicts, missing files, save and discard passed")
    }

}
