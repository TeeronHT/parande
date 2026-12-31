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

A desktop poll checks up to 256 open files and expanded folders every second. The browser checks its active file and expanded folders about every three seconds while visible. Notifications are advisory. Save rechecks the bytes and file identity before replacement. Moves across devices can fail. A failed recursive copy may leave an incomplete destination. External changes during a filesystem operation remain possible.

A notebook save compares versions and writes in the same IndexedDB transaction. The record queue keeps successive edits from one tab in order. Conflicting document edits get separate IDs. Export reads committed records. Import validates the hierarchy and filters formatting before writing the batch in one transaction.

Regular expressions run in a worker with an 850 ms timeout per scan. The editor uses a sparse line index. Above 20,000 lines or 512 Ki UTF-16 units it displays the native text area with a window of line numbers. Wrapping applies up to 150,000 units and 4,000 lines. Syntax rendering stops after 40,000 colored tokens.

## Terminal

Only a desktop action starts a shell. Startup uses the working directory argument without constructing a command line from workspace contents. Terminal bytes do not enter the note or file editor. OSC and DCS content is ignored. Paste rejects control sequences and asks about tabs or multiple lines. Hiding the terminal preserves the live process. The application never restores shell processes or stores terminal transcripts.

The host creates a private request directory for each app run. The Unix terminal prepends it to PATH and PowerShell defines a local open command. Helpers publish a complete NUL-delimited request with the current directory and arguments by renaming a temporary file. The host validates each path using the same checks as Open File. Processes running as the same user can issue these requests. Opening a file never runs it. Terminal output cannot issue requests through escape sequences.

The host pauses a PTY with 256 Ki UTF-16 units of unacknowledged output and resumes it below 64 Ki. The preload acknowledges chunks after the terminal parser consumes them. The renderer caches rows that have scrolled off the live grid.

## Local machine metrics

The existing file watcher and the Machines sampler have independent lifetimes. The renderer may request one boolean subscription. The host verifies the sending frame and accepts no target, executable, arguments, paths or sampling interval. A hidden or closed window, a paused or inactive tab and renderer teardown stop sampling. The same renderer still has the existing file and shell bridge. This is a personal desktop monitor.

The host reads system counters and a bounded list of up to 4,096 process records. macOS invokes the fixed system ps executable without a shell, requesting short names and counters. Linux reads numeric procfs entries in batches. The host projects a fixed set of display fields before sending them to the UI. Process identity uses a session ID, PID and start time. macOS start times from ps have one-second precision. A skipped, failed or late read must not manufacture a zero CPU reading.

The shared calculation code keeps a maximum of 300 points for the machine and 300 for a single selected process. The UI expands its time scale as samples arrive and leaves gaps after interruptions. There is no telemetry database, remote collection or web API. The account-filtering fixture only tests a projection. A remote service will need to establish identity and permissions independently before collecting or publishing shared data.

## Tests

npm test builds the project and runs logic, filesystem, search, RTF and PTY tests. npm run test:ui uses a temporary desktop profile and disposable files. It exercises rich-text undo, a file save, editor isolation, the panel height cap and shell visibility. Use an isolated account or VM for security-sensitive tests.

On Unix with Vim, less and awk installed, run `PARANDE_PTY_TEST=1 npm test` to exercise full-screen programs, job control and a 25,000-line output burst. The desktop smoke test also checks regex replacement and opening multiple files from a local Unix terminal.
