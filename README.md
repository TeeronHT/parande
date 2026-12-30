# Parande (پرنده)

Parande is a native macOS application for working with files and writing notes. The project is written in Swift using AppKit, with an emphasis on implementing its application-level components ourselves and using native system facilities where appropriate.

## Build

Requires macOS and Xcode. The current deployment target is macOS 14.0. The project has no third-party runtime dependencies.

```sh
make build
make run
make test
make release
```

Builds are quiet by default; use `VERBOSE=1` for the full Xcode output. `make release` builds the optimized application but does not launch it. `make run CONFIGURATION=Release` does both. The build products are under `build/derived-data/Build/Products/`. Open `Parande.xcodeproj` to work in Xcode directly.

`make test-portable` runs the storage, filesystem, recovery, line-index, lexer, code-editing and search tests with `swiftc`. On Linux it uses a test notebook codec; native AppKit and RTF behavior are covered by XCTest on macOS. `make format` applies the project's Swift formatting configuration.

## Data

Notes are stored as RTF files in `~/Library/Application Support/Parande/notebook/`. Ordinary files remain in their original locations. Notes autosave; ordinary files are saved with Command-S.

Open documents retain independent editing state until their tabs close. Unsaved ordinary-file changes are checkpointed separately in `recovery/` and restored as working copies on launch. If the original changed or disappeared, Save Copy As can preserve the recovered text without replacing the original. Recovery files are local and contain document contents; they are not encrypted or a substitute for backups.

## Editor

Code defaults to a 14-point system monospace font. Syntax colors are transient TextKit attributes, not source formatting. Notes retain their own line/selection formatting. Use `⌘=` and `⌘−` to scale the editor and gutter together between 75% and 175%. `⌘0` resets the scale. Notes and wrapped files reflow, while the Explorer, tabs and status bar stay fixed. This leaves stored text and note sizes unchanged.

The View menu controls word wrap, spaces/tabs and tab width. Command-/ toggles line comments in supported languages. Tab and Shift-Tab indent and outdent; Return carries indentation. The status bar shows the detected language, cursor position and zoom.

The lightweight lexer supports Swift, Python, C/C++, Java, JavaScript/TypeScript, JSON, shell, Markdown, HTML, CSS, YAML and TOML. It is not a compiler or a complete language grammar; interpolation, regex literals, heredocs and other advanced constructs may be highlighted imperfectly. Highlighting and bracket matching are disabled for files above 512 Ki UTF-16 code units and for dense files with over 50,000 tokens or over 50,000 line breaks. Unknown extensions remain plain text.

## Working in Parande

| Shortcut | Action |
| --- | --- |
| ⌘F / ⌥⌘F | Find / replace in the current document |
| ⌘G / ⇧⌘G | Next / previous match |
| ⇧⌘F | Search open buffers, notes and files under the workspace folders |
| ⌘P | Open by file name or note title |
| ⌃G | Go to a logical line |
| ⌘[ / ⌘] | Back / forward between documents |
| ⇧⌘T | Reopen a closed tab |
| ⌘B / ⌥⌘B | Toggle Explorer / bold in a note |
| ⌘, | Settings |

Use Return to select a match or open a result. In a results list, use the arrow keys from the search field or double-click a row. Escape closes the panel. Find supports case matching, whole words and regular expressions. With regex enabled, use `$1` for the first capture. Replace All applies to the active document in one undo step. Workspace search only reads documents.

Settings include the code font and size, tab width, spaces, wrapping, line numbers, bracket completion, syntax colors, theme, exclusions and session restoration. Exclusions match exact file or folder names separated by commas. Open buffers are always included. Starting fresh still recovers unsaved work. File → Open Recent keeps up to 24 local paths and has a Clear Recents command.

Use the Explorer context menu to copy paths, reveal files, duplicate the saved version, rename, move, or send items to macOS Trash. Drag a disk item onto a folder in the Explorer to move it. Save affected tabs first. Removing a workspace folder leaves its contents on disk.

## Organization

- `src/application/` — application lifecycle and menus
- `src/interface/` — window, Explorer and tabs
- `src/workspace/` — workspace and document sessions
- `src/editor/` — text editing and formatting
- `src/storage/` — notes, filesystem and recovery
- `tests/` — regression tests
- `docs/` — architecture and development conventions
