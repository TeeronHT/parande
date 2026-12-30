# Style

- Keep internal directories and filenames lowercase. Use PascalCase for types and lower camel case for variables and functions.
- Use strict TypeScript, four spaces, single quotes and no trailing semicolons. Use // or /* ... */ comments for behavior that needs explanation.
- Keep desktop APIs in the desktop host and preload. The shared editor should only need a file handle and a source snapshot.
- Add a dependency when the platform-specific work or maintenance cost justifies it. Keep the reason in the architecture notes.
- Keep the Explorer, tab row and status bar fixed when resizing the editor or terminal. Keep note formatting separate from code presentation.
- Do not log working files, note contents, clipboard data or terminal output by default.
