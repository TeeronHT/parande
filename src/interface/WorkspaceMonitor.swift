import AppKit
import Darwin

// Watch the document and its parent. Atomic replacement changes the inode,
// so the old file descriptor must be retired before the next observation.
@MainActor
final class WorkspaceMonitor {
    private var watches: [URL: DispatchSourceFileSystemObject] = [:]
    private var refresh: DispatchWorkItem?
    private var pending = Set<URL>()

    func update(_ owner: MainWindow) {
        var paths = Set<URL>()
        if let file = owner.activeFile {
            paths.insert(file)
            paths.insert(file.deletingLastPathComponent())
        }
        for row in owner.rows {
            if paths.count >= 64 { break }
            if case .disk(let url, true) = row, owner.workspace.state.expandedDirectories.contains(url) {
                paths.insert(url)
            }
        }
        for url in Array(watches.keys) where !paths.contains(url) { watches.removeValue(forKey: url)?.cancel() }
        for url in paths where watches[url] == nil {
            guard (try? owner.fileSystem.validate(url)) != nil else { continue }
            let fd = open(url.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .delete, .rename, .revoke], queue: .main)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self, weak owner] in
                guard let self = self, let owner = owner else { return }
                self.pending.insert(url)
                self.schedule(owner)
            }
            watches[url] = source
            source.resume()
        }
    }

    private func schedule(_ owner: MainWindow) {
        guard refresh == nil, !owner.closeApproved else { return }
        let item = DispatchWorkItem { [weak self, weak owner] in
            guard let self = self, let owner = owner else { return }
            self.refresh = nil
            guard !owner.closeApproved else { return }
            guard !owner.loadingNote, !owner.noteDirty, !owner.editor.hasMarkedText(), NSApp.modalWindow == nil else {
                self.schedule(owner)
                return
            }
            let changed = self.pending
            self.pending.removeAll()
            for path in changed { self.watches.removeValue(forKey: path)?.cancel() }
            if let url = owner.activeFile, changed.contains(url) || changed.contains(url.deletingLastPathComponent()) {
                self.watches.removeValue(forKey: url)?.cancel()
                owner.checkCurrentDiskFile()
            }
            if changed.contains(where: { $0 != owner.activeFile }) {
                owner.workspace.invalidateDirectories()
                owner.refreshNotes(preferredID: owner.selectedID, keepEditedMatch: true)
            }
            self.update(owner)
        }
        refresh = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    func stop() {
        refresh?.cancel()
        refresh = nil
        for source in watches.values { source.cancel() }
        watches.removeAll()
    }
}
