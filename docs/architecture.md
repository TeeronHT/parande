# Architecture

The desktop application and browser use one HTML, CSS and TypeScript interface. TypeScript compiles directly to ES modules. The Electron preload compiles separately to CommonJS. We maintain the editor, notebook, workspace, terminal parser and layout here. The only direct runtime package in package.json is node-pty, which connects interactive shells to the host operating system.

## Boundaries

- src/core contains the file interface, shared data types and text validation.
- src/platform/desktop owns native selection dialogs, filesystem access, clean tab restoration and shell processes. The renderer runs with context isolation and sandboxing. The preload exposes specific operations. It never exposes arbitrary Node modules or raw IPC.
- src/platform/browser uses handles obtained from the browser's pickers. The development server only serves static frontend files. It has no filesystem API or shell endpoint.
- src/editor owns line ending projection, lightweight language highlighting, the text area, the gutter and keyboard editing. A separate preformatted layer renders escaped tokens.
- src/notebook owns local records and import of the old text-only RTF subset. The rich editor uses browser editing commands and a filtered set of formatting tags.
- src/workspace searches open buffers first, then traverses selected folders with cancellation and resource limits.
- src/interface coordinates the views, open tabs, recovery, the Explorer, commands and Find.
- src/terminal contains a streaming control sequence parser, a character grid, input encoding and the bottom panel. Each session owns its own grid and up to 1,500 history lines.

## Persistence

File selection and directory traversal issue opaque handles. The desktop checks the sender and resolves handles in the main process. A write checks a digest of the original, writes a unique sibling file, flushes it, checks the original again and renames the sibling. The independent check and rename leave a small race with external writers. Replacement preserves ordinary permission bits. ACLs, extended attributes and ownership are outside the current guarantee. Multiple hard links and symlinks are rejected.

The browser uses a writable file stream when supported. Both implementations accept UTF-8 text up to 8 MiB and reject embedded NULs. The editor normalizes line endings for display and restores the original BOM and line endings on save. Mixed endings are best effort after structural edits.

Notes and recovery drafts are separate IndexedDB stores. The code tracks unsaved file content independently of the disk revision. Recovery never replaces a source file. On focus the active file is checked for external changes. Clean documents can reload. A dirty document remains in memory.

## Terminal

Only a desktop action starts a shell. Startup uses the working directory argument without constructing a command line from workspace contents. Terminal bytes do not enter the note or file editor. OSC and DCS content is ignored. Paste rejects control sequences and asks about tabs or multiple lines. Hiding the terminal preserves the live process. The application never restores shell processes or stores terminal transcripts.

## Tests

npm test builds the project and runs logic, filesystem, search, RTF and PTY tests. npm run test:ui uses a temporary desktop profile and disposable files. It exercises rich-text undo, a file save, editor isolation, the panel height cap and shell visibility. Use an isolated account or VM for security-sensitive tests.
