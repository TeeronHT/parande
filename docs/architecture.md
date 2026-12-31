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

The file watcher and Machines sampler have independent lifetimes. The renderer can stop sampling or choose 1, 2 or 5 seconds. The host validates the sending frame and period. No caller supplies an executable, path, device or host. Hide, minimize, pause, tab changes and renderer teardown cancel the request, stop the helper and discard the baseline. Only one read can run at a time.

Node supplies host CPU and RAM. On macOS a local Objective-C helper takes one fixed request byte over a pipe and returns one bounded, versioned JSON frame. It reads process counters, VM, block drivers, mounted local disk capacity, interface counters and Metal device information. No shell, network endpoint, credentials or elevation are involved. A failed helper retires for the subscription. A fixed ps invocation can still return short names, resident bytes and CPU time with second-resolution start identity. Linux reads procfs and optional sysfs counters. Linux reads numeric cgroup v2 limits separately from host totals. Windows uses a fixed, noninteractive PowerShell process for .NET process counters, with host CPU, RAM and system volume capacity still available when the helper is blocked. Both helpers have one pending read, a deadline and a 2 MiB response cap. The Mac build signs and verifies the development executable locally.

The host projects display fields for up to 4,096 processes. Keys include session, provider, PID and start identity. Each rate uses elapsed monotonic time or CPU tick differences. A reset, missing baseline, changed process source or gap invalidates the affected rate. A process event needs two consecutive complete tables. A disappearing process during a failed or partial scan has unknown status.

The desktop waits for the preload to acknowledge each frame. A stalled renderer skips sampling work until the outstanding frame is consumed. Each skipped interval invalidates the next rate. The process table keeps the viewport and ten extra rows on each side mounted, preserving keyboard navigation and the full scrollbar.

The renderer retains at most 300 frames and 256 observations spanning five minutes, plus the latest process list. It keeps one selected process series. Close clears the history. The personal desktop still has file and shell capabilities. A shared-account test exercises a separate restricted projection on fixtures only. There is no recording database, telemetry service, remote sharing or web endpoint.

## Model registration

The desktop process owns the picker, file handles, fingerprints and registry. The renderer sends an action and an optional registration ID. Paths stay in the desktop process. The registry is capped at 128 models and 1 MiB. A write uses a temporary file, a sync and a rename. On Unix the file is created with mode 0600.

The [GGUF reader](../src/models/gguf.ts) handles little-endian, single-file v2 and v3 models. It checks lengths, alignment, dimensions, block sizes and nonoverlapping extents before hashing. Limits include a 128 MiB directory, 16,384 metadata keys and 32,768 tensors. Split files, unknown encodings and nested arrays are unsupported. Parameter count sums stored tensor elements. The byte count uses each tensor's actual encoding. There is no guarantee that a runtime can load a structurally valid file.

Registration and rescanning stream SHA-256 in chunks of up to 1 MiB. Locate requires the same digest. The visible Models view checks file identity on focus and every five seconds. Ordinary inspection rereads the directory. It does not repeat the full hash. Device, inode, size and modification and change times are inexpensive change indicators. Recheck the contents before any future deployment.

The runtime check uses a separate native confirmation. Cancel is the default. The desktop process directly invokes the selected path with --version and --help, then --list-devices if advertised. Each probe has a six second timeout, a 512 KiB output limit per stream, a minimal environment and a temporary working directory. Each call checks the file identity. Only recognized fields reach the UI. An executable can still access the user's files and network. The digest identifies the selected file and says nothing about the publisher or linked libraries. Checks cannot eliminate a race with someone who can replace the executable at launch. A saved report grants no permission to execute code.

Implementation references include the [GGUF format](https://github.com/ggml-org/ggml/blob/master/docs/gguf.md), [GGML block layouts](https://github.com/ggml-org/llama.cpp/blob/master/ggml/src/ggml-common.h) and [llama-server options](https://github.com/ggml-org/llama.cpp/tree/master/tools/server).

## Tests

npm test builds the project and runs logic, filesystem, search, RTF and PTY tests. npm run test:ui uses a temporary desktop profile and disposable files. It exercises rich-text undo, a file save, editor isolation, the panel height cap and shell visibility. Use an isolated account or VM for security-sensitive tests.

On Unix with Vim, less and awk installed, run `PARANDE_PTY_TEST=1 npm test` to exercise full-screen programs, job control and a 25,000-line output burst. The desktop smoke test also checks regex replacement and opening multiple files from a local Unix terminal.
