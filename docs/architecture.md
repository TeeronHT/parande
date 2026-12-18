# Architecture

Parande is a single native macOS application. Components are organized by responsibility, but compiled into one application target. We use AppKit and native OS facilities rather than introducing additional services or libraries for functionality they already provide. The Makefile delegates the build to Xcode.

## State

`MainWindow` coordinates the workspace and its presentation. `Workspace` owns the open tabs, filesystem working copies, restorable navigation state and directory cache. A `DocumentSession` owns a live text view and its undo history, selection, typing attributes and viewport. The window attaches the selected session to the editor scroll view; it does not copy undo operations between text views. Closing a tab releases its session. Undo and viewport state are not persisted across application launches. A change in note font family or an external file reload may invalidate the corresponding undo history.

`NoteStore` is responsible for notebook organization and persistence. Notes are RTF files stored in actual directories. `LocalFileSystem` handles ordinary files and checks the original revision before replacing one. Text edits update a working copy; saving is explicit for ordinary files and automatic for notes.

`DraftStore` checkpoints dirty ordinary-file working copies as independent, atomically replaced binary property lists containing the original revision and draft bytes. Recovery restores buffers, not source files. A changed or missing source retains the original baseline and cannot be overwritten by an ordinary save. Save Copy As remains available. Saving, discarding, or undoing to the baseline removes the associated draft. A completed source save followed by an interrupted draft cleanup is recognized on the next launch. Malformed records remain on disk and are reported. The recovery directory is protected by the application support directory permissions and process lock; snapshots are not encrypted.

For now, editor views are retained only for opened documents, and recovery writes are synchronous on text-change notifications. The 8 MiB ordinary-file editing limit remains. We should measure responsiveness before adding background checkpoint scheduling or session eviction. Atomic replacement addresses interrupted application writes, not all power-loss or storage failure cases. Notes retain their existing short autosave interval; recovery snapshots are for ordinary files only.

## Development

The application has no third-party runtime dependencies. Implement application-level functionality ourselves when the scope is reasonable. Reuse established implementations for security-critical protocols and software updates. New dependencies should have a concrete justification.

The native test bundle runs selected production sources without launching the application delegate. Tests use temporary directories and isolated settings. Linux tests exercise portable logic, not AppKit rendering or native RTF serialization. Release signing and notarization are not yet implemented.

## Remote machines

The desktop remains native to macOS. Linux machines can eventually be accessed using SSH and remote filesystem and monitoring interfaces. No agent, control plane, cross-platform UI, or remote protocol is needed for the standalone application.
