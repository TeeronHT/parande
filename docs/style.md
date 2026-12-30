# Style

Follow the [Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/). Prefer clear names, explicit ownership and predictable behavior.

- Use lowercase internal directories, UpperCamelCase Swift filenames and types, and lowerCamelCase functions and values. Preserve conventional initialisms (`URL`, `RTF`, `folderID`) and system-required names. User-created names are not subject to internal conventions.
- Use four-space indentation, UTF-8, LF, and a soft 120-character line limit. Run `make format`.
- Prefer `let` and value types where appropriate. Use reference types for shared identity and AppKit objects. Use `guard` for validation and `throws` for recoverable failures.
- Keep components cohesive; avoid abstractions without a concrete use case. Comments should explain invariants and decisions rather than restate code.
- Use `//` for line comments or `/* ... */` for longer explanations.
- Keep UI operations on the main actor and introduce background work at actual blocking boundaries. Do not pass AppKit objects between actors indiscriminately.
- Use native APIs and implement application-level systems ourselves where reasonable. Review the purpose, license, and maintenance cost of any external dependency before adding it.
- Do not log document content, paths, credentials or terminal output by default.

Run `make test` and a local smoke test before committing changes to the application. Portable tests supplement rather than replace native validation.
