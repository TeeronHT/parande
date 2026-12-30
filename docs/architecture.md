# Architecture

Parande is a single native macOS application. Components are organized by responsibility, but compiled into one application target. We use AppKit and native OS facilities rather than introducing additional services or libraries for functionality they already provide. The Makefile delegates the build to Xcode.

## State

`MainWindow` coordinates the workspace and its presentation. `Workspace` owns the open tabs, filesystem working copies, restorable navigation state and directory cache. A `DocumentSession` owns a live text view and its undo history, selection, typing attributes and viewport. The window attaches the selected session to the editor scroll view; it does not copy undo operations between text views. Closing a tab releases its session. Undo and viewport state are not persisted across application launches. A change in note font family or an external file reload may invalidate the corresponding undo history.

`NoteStore` is responsible for notebook organization and persistence. Notes are RTF files stored in actual directories. `LocalFileSystem` handles ordinary files and checks the original revision before replacing one. Text edits update a working copy; saving is explicit for ordinary files and automatic for notes.

`DraftStore` checkpoints dirty ordinary-file working copies as independent, atomically replaced binary property lists containing the original revision and draft bytes. Recovery restores buffers, not source files. A changed or missing source retains the original baseline and cannot be overwritten by an ordinary save. Save Copy As remains available. Saving, discarding, or undoing to the baseline removes the associated draft. A completed source save followed by an interrupted draft cleanup is recognized on the next launch. Malformed records remain on disk and are reported. The recovery directory is protected by the application support directory permissions and process lock; snapshots are not encrypted.

For now, editor views are retained only for opened documents, and recovery writes are synchronous on text-change notifications. The 8 MiB ordinary-file editing limit remains. We should measure responsiveness before adding background checkpoint scheduling or session eviction. Atomic replacement addresses interrupted application writes, not all power-loss or storage failure cases. Notes retain their existing short autosave interval; recovery snapshots are for ordinary files only.

## Code editing

`CodeLexer` operates on UTF-16 code units and carries state between logical lines for multiline strings and comments. `CodeTokenCache` is retained in each code view; it compares unchanged line prefixes and suffixes and re-lexes changed lines until incoming state agrees. The line comparison and color application remain linear in document size. Syntax coloring is disabled above 512 Ki UTF-16 units. This is intentionally a lightweight scanner, not a full parser.

`CodeEditing` computes single replacements for indentation, comments and delimiter completion. The text view applies them through native editing and undo. `CodePresentation` uses temporary layout-manager attributes for syntax and bracket colors. Wrapping changes the text container width. Tab stops belong to the code view’s typesetter. Neither preference applies paragraph attributes to existing text. The working copy accepts editor changes only when the UTF-8 bytes differ. Explicit Save writes a dirty working copy after checking its original file revision.

`EditorSurface` contains the scroll view and the line-number gutter. The two share a display scale, persisted under `editorZoom`. The outer frame stays fixed while the available layout width changes with the scale. Notes and wrapped files reflow. Unwrapped files retain horizontal scrolling. The surrounding controls and the document's stored attributes are independent of this scale.

The gutter supplies the gap after each line number. Ordinary files have zero line fragment padding and one point of horizontal inset for the caret. Leading whitespace comes from the file. Notes keep their own margins.

## Search and navigation

The search panel takes a snapshot of active notes and open buffers. A serial operation queue traverses folders through `LocalFileSystem`. Each new request invalidates prior results. Disk content search uses the editor's UTF-8, path and 8 MiB size checks. Quick Open checks names without reading file contents. The Explorer filter still works independently on the visible tree.

Search results use UTF-16 offsets. The panel checks the source again before applying a replacement. Temporary underlines leave the syntax and stored note attributes alone. A replacement inherits the first matched character's attributes and retains unchanged runs within the span. Native insertion handles undo. Files still require an explicit save.

Find caps results at 10,000. Replace All refuses incomplete results. Workspace search stops at 1,000 matches, 50,000 visited paths or an 8 Mi-unit matched text budget. Long-running regular expressions stop at progress callbacks. The panel reports limited results. Back, forward and closed-tab history live in memory. Recent file and folder paths use local preferences.

## Filesystem changes

The monitor watches the active file, its parent and expanded folders with up to 64 native dispatch sources. Bursts are coalesced. Other files are checked on access. Refresh Workspace and window focus also recheck the active document. A missing path remains associated with the original tab. Use Save Copy As to keep a separate copy. A file moved inside Parande retains its clean session. Dirty, conflicting or ambiguous moves are refused.

The status bar identifies LF, CRLF, CR, Unicode and mixed endings. It does not convert them. Syntax processing also has line and token limits to bound temporary display work. The 8 MiB editing limit still applies.

## Development

The application has no third-party runtime dependencies. Implement application-level functionality ourselves when the scope is reasonable. Reuse established implementations for security-critical protocols and software updates. New dependencies should have a concrete justification.

The native test bundle runs selected production sources without launching the application delegate. Tests use temporary directories and isolated settings. Linux tests exercise portable logic, not AppKit rendering or native RTF serialization. Release signing and notarization are not yet implemented.

## Remote machines

The desktop remains native to macOS. Linux machines can eventually be accessed using SSH and remote filesystem and monitoring interfaces. No agent, control plane, cross-platform UI, or remote protocol is needed for the standalone application.
