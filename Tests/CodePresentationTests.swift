import AppKit
import XCTest

@MainActor
struct CodePresentationTests {
    private static func withEditor(
        _ body: (NoteTextView, EditorSurface) throws -> Void
    ) throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.close() }
        let host = try XCTUnwrap(window.contentView)
        let surface = EditorSurface(frame: host.bounds)
        host.addSubview(surface)
        surface.arrange(in: host.bounds, scale: 1, gutterWidth: 42)
        let scroll = surface.scroll
        let session = DocumentSession(kind: .plainText)
        let view = session.view
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.frame = scroll.bounds
        view.isEditable = true
        view.allowsUndo = true
        view.codeLanguage = .swift
        view.font = .monospacedSystemFont(ofSize: CGFloat(CodePreferences.defaultFontSize), weight: .regular)
        view.textColor = .textColor
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        scroll.documentView = view
        surface.gutter.editor = view
        view.applyCodeLayout(CodePreferences(), in: scroll)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        try body(view, surface)
    }

    // Finish the initial font fallback and attribute fixing (including emoji)
    // before isolating the effect of a display operation.
    private static func baseline(_ view: NoteTextView) throws -> NSAttributedString {
        let layout = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        let storage = try XCTUnwrap(view.textStorage)
        storage.ensureAttributesAreFixed(in: NSRange(location: 0, length: storage.length))
        layout.ensureLayout(for: container)
        return NSAttributedString(attributedString: storage)
    }

    private static func assertUnchanged(
        _ view: NoteTextView, _ before: NSAttributedString, _ operation: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let storage = try XCTUnwrap(view.textStorage)
        let after = NSAttributedString(attributedString: storage)
        XCTAssertEqual(Data(after.string.utf8), Data(before.string.utf8), operation, file: file, line: line)
        if !after.isEqual(to: before) {
            // Report attribute names and positions only, never document contents.
            var detail = ""
            for i in 0..<min(before.length, after.length) {
                let lhs = before.attributes(at: i, effectiveRange: nil)
                let rhs = after.attributes(at: i, effectiveRange: nil)
                let changed = Set(lhs.keys).union(rhs.keys).filter { key in
                    guard let a = lhs[key] as? NSObject, let b = rhs[key] as? NSObject else { return true }
                    return !a.isEqual(b)
                }
                if !changed.isEmpty {
                    detail = " at UTF-16 offset \(i): " + changed.map { $0.rawValue }.sorted().joined(separator: ", ")
                    break
                }
            }
            XCTFail("\(operation) changed backing attributes\(detail)", file: file, line: line)
        }
        XCTAssertFalse(try XCTUnwrap(view.undoManager).canUndo, operation, file: file, line: line)
    }

    static func main() throws {
        try withEditor { view, surface in
            let scroll = surface.scroll
            let original = "let x = \"😀\"\r\n"
            view.loadPlainSource(original)
            let backing = try baseline(view)
            XCTAssertEqual(Data(backing.string.utf8), Data(original.utf8))
            XCTAssertTrue(view.isEditable)
            XCTAssertEqual(view.textContainerInset.width, 1)
            XCTAssertEqual(try XCTUnwrap(view.textContainer).lineFragmentPadding, 0)
            XCTAssertEqual(view.selectedRange().location, 0)
            let layout = try XCTUnwrap(view.layoutManager)
            view.refreshCodeHighlighting()
            try assertUnchanged(view, backing, "Highlighting")
            XCTAssertNotNil(layout.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil))
            surface.arrange(in: surface.frame, scale: 1.5, gutterWidth: 42)
            try assertUnchanged(view, backing, "Zoom in")
            surface.arrange(in: surface.frame, scale: 0.75, gutterWidth: 42)
            try assertUnchanged(view, backing, "Zoom out")
            surface.arrange(in: surface.frame, scale: 1, gutterWidth: 42)
            try assertUnchanged(view, backing, "Reset zoom")
            view.applyCodeLayout(CodePreferences(tabWidth: 8, useSpaces: false, wrap: true), in: scroll)
            layout.ensureLayout(for: try XCTUnwrap(view.textContainer))
            try assertUnchanged(view, backing, "Wrap and tab width")
            XCTAssertEqual(try XCTUnwrap(view.textContainer).lineFragmentPadding, 0)
            view.applyCodeLayout(CodePreferences(), in: scroll)
            view.refreshCodeHighlighting()
            XCTAssertTrue(scroll.hasHorizontalScroller)
            XCTAssertEqual(scroll.horizontalScrollElasticity, .none)
            XCTAssertEqual(scroll.verticalScrollElasticity, .none)
            try assertUnchanged(view, backing, "Repeated layout and highlighting")
        }
    }

    static func scaling() throws {
        try withEditor { view, surface in
            let scroll = surface.scroll
            let host = try XCTUnwrap(surface.superview)
            let container = try XCTUnwrap(view.textContainer)
            let original = "    let x = 1\n\t" + String(repeating: "long text ", count: 40)
            view.applyCodeLayout(CodePreferences(wrap: true), in: scroll)
            view.loadPlainSource(original)
            let selection = NSRange(location: 4, length: 3)
            view.setSelectedRange(selection)
            let before = try baseline(view)
            let outside = host.bounds
            let paper = surface.frame
            let initialWidth = container.containerSize.width
            for (requested, expected) in [(1.5, 1.5), (5.0, 1.75), (0.4, 0.75), (1.0, 1.0)] {
                surface.arrange(in: paper, scale: requested, gutterWidth: 42)
                XCTAssertEqual(surface.frame, paper)
                XCTAssertEqual(host.bounds, outside)
                XCTAssertEqual(scroll.magnification, 1)
                XCTAssertFalse(scroll.allowsMagnification)
                XCTAssertEqual(scroll.horizontalScrollElasticity, .none)
                XCTAssertEqual(scroll.verticalScrollElasticity, .none)
                XCTAssertEqual(surface.bounds.width * CGFloat(expected), paper.width, accuracy: 0.01)
                let numbers = surface.gutter.convert(surface.gutter.bounds, to: host)
                let editor = scroll.convert(scroll.bounds, to: host)
                XCTAssertEqual(numbers.width, 42 * CGFloat(expected), accuracy: 0.01)
                XCTAssertEqual(numbers.maxX, editor.minX, accuracy: 0.01)
                XCTAssertEqual(editor.maxX, paper.maxX, accuracy: 0.01)
                if expected > 1 { XCTAssertLessThan(container.containerSize.width, initialWidth) }
                if expected < 1 { XCTAssertGreaterThan(container.containerSize.width, initialWidth) }
                XCTAssertEqual(view.selectedRange(), selection)
                XCTAssertEqual(Data(view.string.utf8), Data(original.utf8))
                try assertUnchanged(view, before, "Editor scaling")
            }
        }
    }

    static func searchUndo() throws {
        try withEditor { view, _ in
            let source = "let x = 1\r\nlet y = 2\r\n"
            view.loadPlainSource(source)
            let before = try baseline(view)
            let hits = try SearchQuery(text: "let").find(in: source)
            view.markSearchResults(hits.hits.map(\.range))
            try assertUnchanged(view, before, "Search")
            view.markSearchResults([])
            let undo = try XCTUnwrap(view.undoManager)
            view.applyReplacement(try XCTUnwrap(hits.replacement(in: before, template: "var")))
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            XCTAssertEqual(view.string, "var x = 1\r\nvar y = 2\r\n")
            undo.undo()
            XCTAssertEqual(Data(view.string.utf8), Data(source.utf8))
            XCTAssertFalse(undo.canUndo)
        }
    }

    static func richSearchUndo() throws {
        try withEditor { view, _ in
            view.isRichText = true
            let storage = try XCTUnwrap(view.textStorage)
            let input = NSMutableAttributedString(string: "one two one", attributes: [.font: NSFont.systemFont(ofSize: 16)])
            input.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 24), range: NSRange(location: 0, length: 3))
            input.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 4, length: 3))
            storage.setAttributedString(input)
            let original = try baseline(view)
            let undo = try XCTUnwrap(view.undoManager)
            undo.removeAllActions()
            let matches = try SearchQuery(text: "one").find(in: original.string)
            view.applyReplacement(try XCTUnwrap(matches.replacement(in: original, template: "four")))
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            XCTAssertEqual(view.string, "four two four")
            guard view.string == "four two four" else { return }
            XCTAssertEqual((storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize, 24)
            XCTAssertNotNil(storage.attribute(.underlineStyle, at: 5, effectiveRange: nil))
            undo.undo()
            XCTAssertEqual(view.string, original.string)
            XCTAssertFalse(undo.canUndo)
        }
    }

    static func editUndo() throws {
        try withEditor { view, surface in
            let scroll = surface.scroll
            let original = "let x = \"😀\"\r\n"
            view.loadPlainSource(original)
            _ = try baseline(view)
            let undo = try XCTUnwrap(view.undoManager)
            XCTAssertFalse(undo.canUndo)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.toggleCodeComment()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            XCTAssertEqual(Data(view.string.utf8), Data(("// " + original).utf8))
            view.refreshCodeHighlighting()
            view.applyCodeLayout(CodePreferences(tabWidth: 2, wrap: true), in: scroll)
            surface.arrange(in: surface.frame, scale: 1.25, gutterWidth: 42)
            XCTAssertTrue(undo.canUndo)
            undo.undo()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            XCTAssertEqual(Data(view.string.utf8), Data(original.utf8), "One undo should revert the comment")
            XCTAssertFalse(undo.canUndo)
            view.refreshCodeHighlighting()
            XCTAssertTrue(undo.canRedo)
            undo.redo()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            XCTAssertEqual(Data(view.string.utf8), Data(("// " + original).utf8))
        }
    }

    static func noteZoom() throws {
        _ = NSApplication.shared
        let surface = EditorSurface(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        surface.arrange(in: surface.frame, scale: 1, gutterWidth: 0)
        let scroll = surface.scroll
        let session = DocumentSession(kind: .note)
        let view = session.view
        view.frame = scroll.bounds
        view.isRichText = true
        view.allowsUndo = true
        scroll.documentView = view
        let storage = try XCTUnwrap(view.textStorage)
        let note = NSMutableAttributedString(
            string: "Title\nText", attributes: [.font: NSFont.systemFont(ofSize: 16)])
        note.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 24), range: NSRange(location: 0, length: 5))
        storage.setAttributedString(note)
        let before = try baseline(view)
        for zoom in [0.75, 1.75, 1.0] {
            surface.arrange(in: surface.frame, scale: zoom, gutterWidth: 0)
            XCTAssertTrue(surface.gutter.isHidden)
            try assertUnchanged(view, before, "Rich note zoom")
        }
    }

    static func diskRoundTrip() throws {
        let fm = FileManager.default
        let fs = LocalFileSystem(protectedRoot: nil)
        let root = try fs.selectedURL(fm.temporaryDirectory)
        let directory = try fs.createDirectory(UUID().uuidString, in: root)
        defer { try? fm.removeItem(at: directory) }
        let original = "\u{FEFF}let x = (1)\r\n\t// سلام e\u{301} 😀  \nlast"
        let url = try fs.createFile("untouched.swift", in: directory, text: original)
        let stamp = Date(timeIntervalSince1970: 1_600_000_000)
        try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        let before = try fs.read(url)
        let modification = try fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        XCTAssertNotNil(modification)
        var copy = FileWorkingCopy(before)
        try withEditor { view, surface in
            let scroll = surface.scroll
            view.loadPlainSource(copy.text)
            let backing = try baseline(view)
            XCTAssertEqual(Data(view.string.utf8), Data(original.utf8))
            let offset = (original as NSString).range(of: "(").location
            view.setSelectedRange(NSRange(location: offset, length: 0))
            view.refreshCodeHighlighting()
            XCTAssertEqual(view.bracketHighlights.count, 2)
            surface.arrange(in: surface.frame, scale: 1.5, gutterWidth: 42)
            view.applyCodeLayout(CodePreferences(tabWidth: 2, wrap: true), in: scroll)
            view.refreshCodeHighlighting()
            try assertUnchanged(view, backing, "Display of real source file")
            XCTAssertFalse(copy.acceptEditorText(view.string))
            XCTAssertFalse(copy.dirty)
            try copy.save(using: fs, at: url)
        }
        XCTAssertEqual(try fs.read(url), before, "Source bytes, file identity and permissions must survive")
        let after = try fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        XCTAssertEqual(after, modification, "Viewing or saving a clean document must preserve its timestamp")
    }
}
