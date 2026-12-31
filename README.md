# Parande

Parande is a local workspace for notes, files, a terminal, machine monitoring and model inspection. The desktop application uses Electron. The browser version runs the same editor and workspace without a local shell.

## Getting started

Use Node.js 24 and npm. Run these commands in the directory containing package.json.

~~~sh
npm ci
npm test
npm run test:ui
npm start
~~~

Use a second shell for the browser version.

~~~sh
npm run web
~~~

Open [127.0.0.1:4173](http://127.0.0.1:4173/). The development server binds to the loopback interface. A Chromium browser provides the most complete local file support. Browsers without writable file handles can open a file and download an edited copy using Save As. Some browsers reserve shortcuts such as Command-W and Command-N.

The Makefile provides the same development workflow through make test, make run and make web. The first install and first Electron launch need network access. The application has no account or hosted service. Linux may need Python 3, make, a C++ compiler and Node headers for node-pty. The macOS build uses the bundled native helper on supported architectures.

## Moving from Swift

Use a fresh directory. This is the complete TypeScript source tree. The old build products, Swift sources, Xcode project and test targets are unnecessary here. The optional Git bundle contains the Swift checkpoint.

The old notebook stays under ~/Library/Application Support/Parande/notebook on macOS. Right-click **Notes** in the Explorer and choose **Import RTF notes…** to copy selected notes. Import accepts the plain text and common formatting used by the Swift notebook. It approximates font sizes, omits folder structure and skips unsupported attachments. Check the imported copies and retain the originals. Repeating an import creates another copy.

## Working in Parande

| Action | macOS | Windows and Linux |
| --- | --- | --- |
| New file | ⌘N | Ctrl N |
| New note | ⇧⌘N | Ctrl Shift N |
| Open file or folder | ⌘O or ⇧⌘O | Ctrl O or Ctrl Shift O |
| Recent files and folders | ⌥⌘O | Ctrl Alt O |
| Explorer context menu | Shift F10 | Shift F10 |
| Rename selected file | F2 | F2 |
| Save or Save As | ⌘S or ⇧⌘S | Ctrl S or Ctrl Shift S |
| Find in document | ⌘F | Ctrl F |
| Find and replace | ⌥⌘F | Ctrl H |
| Workspace search | ⇧⌘F | Ctrl Shift F |
| Quick Open | ⌘P | Ctrl P |
| Go to line with Find closed | ⌘G | Ctrl G |
| Close or reopen a tab | ⌘W or ⇧⌘T | Ctrl W or Ctrl Shift T |
| Toggle line comments | ⌘/ | Ctrl / |
| Scale editor and gutter | ⌘+ or ⌘− | Ctrl + or Ctrl − |
| Reset display scale | ⌘0 | Ctrl 0 |
| Toggle terminal | Control + backtick | Ctrl + backtick |
| New terminal | Control + Shift + backtick | Ctrl Shift + backtick |

The plus button creates a note. Right-click it for additional actions. A folder's context menu creates files and directories inside it. Use the gear to change the theme, indentation, line numbers, word wrap, pairing or tab restoration. The Explorer search checks notes, open buffers and workspace files. Find stays attached to the current document.

Notes autosave locally. Use the note toolbar to style a selection or change the size of a line. Code colors and zoom affect only the display. Save ordinary files explicitly. Save As creates a separate copy. When a file changes externally, saving checks the original revision. Keep your edits with Save As if there is a conflict.

The desktop terminal opens below the editor. Drag its upper edge to resize it. The close icon hides the panel and the trash button ends the selected session. Up to six sessions can run at once. A shell starts in the selected folder, the active file's directory, the first workspace folder or your home directory. Commands have the same filesystem access as your account. Your shell configuration and history settings apply.

### Opening files from the terminal

In the integrated desktop terminal, run `open` from the directory you are working in.

~~~sh
open README.md
open src/editor/text.ts "draft notes.md"
open src/editor/*.ts
open .
~~~

Each file opens in its own tab. An existing tab keeps its unsaved edits. A directory opens in the Explorer. The shell expands wildcards on macOS and Linux. Use explicit paths in PowerShell. One command accepts up to 64 paths. Missing files are reported and the other paths still open.

The command is local to Parande's shells and their child processes. It doesn't change your shell configuration. On macOS use `/usr/bin/open` for the usual system behavior. The helper doesn't implement macOS flags such as `-a`. If a shell configuration overrides `open`, check `type -a open` and use `"$PARANDE_OPEN/open" README.md` on macOS or Linux. Remote SSH sessions don't inherit the local helper.

### Files and search

On desktop, right-click a file or nested folder to rename, move, duplicate or send it to the system Trash. Drag an item onto a folder to move it on the same filesystem. Save edits first. Duplicate copies the version on disk. Open a folder's parent to manage the folder itself. Recent paths can be cleared from Open Recent.

External changes reload clean files. An edited tab keeps its buffer and shows a conflict if the disk version changes. Use Save As to keep both. Search uses open buffers first. Settings accepts comma-separated names to skip during folder traversal. Turn on `.*` for regular expressions. Replacement supports `$1`, `$2`, `$&` and `$$`. Replace All applies to the current document and takes one undo step. Narrow the search if there are more than 3,000 matches.

### Notebook copies

Right-click **Notes** and choose **Export notebook…** to save a JSON copy with folders, formatting and trashed notes. **Import notebook…** adds copies with new IDs. Restoring twice creates duplicates. Archives contain private text in the clear and are limited to 128 MiB. If two browser tabs edit the same note concurrently, a conflicting save creates a second note. Refresh other tabs to see it.

### Machines

Click the monitor icon on the left to inspect **This Mac** or **This machine**. It opens beside your files. The terminal can stay open below it. Use ⌘F or Ctrl F to filter by process name or PID, then use the arrow keys to inspect a process. Click a column header to sort. Pause freezes the current view. Switching tabs stops sampling. Closing Machines clears the live history.

Use the sidebar for CPU, Memory, Storage, Network, Accelerators, Processes and Events. The time buttons select 15 seconds, one minute or five minutes. The refresh menu sets the interval to one, two or five seconds. Click **Pause** and drag the slider to follow the same sample across views. Return to the latest sample for the full process list.

Host CPU covers all logical CPUs. In the process table 100% means one logical CPU. RAM minus free can include cache. RSS measures resident memory including shared pages. Footprint measures memory charged to the process by macOS. Select a row, open Memory and choose **Selected process** to compare the two. **Metrics** explains the readings. A dash indicates a missing counter or a rate waiting for a second sample.

Processes are visible within OS permissions. Names can reveal private activity. The monitor keeps a rolling five minutes in memory and has no export, remote access or process controls. Close the tab to clear it. The browser has no live machine access.

On macOS the build tries to compile a small read-only helper with Apple’s clang and system frameworks. If it fails, the app uses basic OS counters and the system process listing. Run `npm run validate:metrics` for a short CPU and RSS check with a 32 MiB allocation in the test process. It prints only its own measurements. For platform coverage and the longer Mac check, see the [M6 through M8 plan](docs/parande-m6-m8.md).

For a quick check on a Mac, open a disposable file, type an edit, and run `yes > /dev/null` in Parande’s terminal. Select Machines, filter for `yes` and check the CPU column. Click the terminal and press Control-C to stop the job. Return to the file and undo the edit.

Run `npm run test:overhead` for a short desktop check with a temporary profile. It tests the monitor while live, paused, under load and closed. The [validation record](docs/validation.md) describes the readings and remaining platform checks.

### Models

On desktop, click the cube in the left bar and choose **Add model**. Pick a single GGUF v2 or v3 file. Parande reads the directory, then reads through the file once to compute its SHA-256 fingerprint. You can cancel the scan. The file stays where it is.

**Overview** shows the architecture, parameter count, context length when available and the tensor encodings. The weight size covers tensor data. Running a model will also need memory for the cache, buffers and runtime. In **Tensors**, use ⌘F or Ctrl F to filter by name or encoding.

If you move a file, choose **Locate**. The fingerprint must match. Use **Rescan** if you deliberately replaced the file and want to update its registration. **Forget** and **Clear registrations** leave the files alone.

You can inspect models without a runtime. To check an installed build, choose **Runtime → Choose llama-server** and select the executable itself. Review its full path and fingerprint before approving. The checks run code with your permissions. Only approve a build you trust. Parande records the version and advertised options. M7.1 does not run inference or install a runtime.

## Local data

Desktop notes and recovery copies use IndexedDB in the Parande Desktop profile. On macOS the profile is under ~/Library/Application Support/Parande Desktop. A recent.json file stores up to 24 recently opened paths. A small workspace.json records authorized paths on a normal quit when restoration is enabled. Recovered files open separately. Review them and save to a new name.

The desktop profile also contains models.json once you register a file. It records local paths, file identities, fingerprints and the last runtime check in plain text. Keep this file private. The model registry is separate from the notebook and workspace.

Browser notes belong to the browser profile and origin, including the port. Browser and desktop data are separate. Clearing site data removes browser notes and drafts. Neither storage area is an encrypted backup. Keep separate copies of important work.

The current limits and remaining parity work are in [ROADMAP.md](ROADMAP.md).
