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

`make test-portable` runs the storage, filesystem, recovery and line-index tests with `swiftc`. On Linux it uses a test notebook codec; native AppKit and RTF behavior are covered by XCTest on macOS. `make format` applies the project's Swift formatting configuration.

## Data

Notes are stored as RTF files in `~/Library/Application Support/Parande/notebook/`. Ordinary files remain in their original locations. Notes autosave; ordinary files are saved with Command-S.

Open documents retain independent editing state until their tabs close. Unsaved ordinary-file changes are checkpointed separately in `recovery/` and restored as working copies on launch. If the original changed or disappeared, Save Copy As can preserve the recovered text without replacing the original. Recovery files are local and contain document contents; they are not encrypted or a substitute for backups.

## Organization

- `src/application/` — application lifecycle and menus
- `src/interface/` — window, Explorer and tabs
- `src/workspace/` — workspace and document sessions
- `src/editor/` — text editing and formatting
- `src/storage/` — notes, filesystem and recovery
- `tests/` — regression tests
- `docs/` — architecture and development conventions
