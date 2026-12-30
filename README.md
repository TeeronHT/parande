# Parande

Parande is a local workspace for notes, files and a terminal. The desktop application uses Electron. The browser version runs the same editor and workspace without a local shell.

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

## Local data

Desktop notes and recovery copies use IndexedDB in the Parande Desktop profile. On macOS the profile is under ~/Library/Application Support/Parande Desktop. A small workspace.json records authorized paths on a normal quit when restoration is enabled. Recovered files open separately. Review them and save to a new name.

Browser notes belong to the browser profile and origin, including the port. Browser and desktop data are separate. Clearing site data removes browser notes and drafts. Neither storage area is an encrypted backup. Keep separate copies of important work.

The current limits and remaining parity work are in [ROADMAP.md](ROADMAP.md).
