import Foundation

#if !PARANDE_XCTEST
    @main
#endif
struct CodeEditorTests {
    static func main() throws {
        func spellings(_ cache: CodeTokenCache, kind: CodeTokenKind, text: String) -> [String] {
            let source = text as NSString
            return cache.tokens().filter { $0.kind == kind }.map { source.substring(with: $0.range) }
        }
        var cache = CodeTokenCache()
        let swift = "let café = 12\r\n/* outer /* inner */\r\ncomment */\r\nlet s = #\"😀 {\"#\nfunc f() { return }\n"
        cache.update(swift, language: .swift)
        try expect(spellings(cache, kind: .keyword, text: swift) == ["let", "let", "func", "return"])
        try expect(spellings(cache, kind: .number, text: swift) == ["12"])
        try expect(spellings(cache, kind: .comment, text: swift) == ["/* outer /* inner */", "comment */"])
        try expect(spellings(cache, kind: .string, text: swift) == ["#\"😀 {\"#"])
        try expect(cache.lines.count == 6)
        let braces = cache.tokens().filter { $0.kind == .bracket }
        try expect(braces.count == 4)
        let matches = cache.matchingBrackets(at: braces[2].range.location)
        try expect(matches.count == 2 && matches.contains(braces[3].range))
        try expect(cache.matchingBrackets(at: braces[0].range.location).count == 2)
        let changed = swift.replacingOccurrences(of: "12", with: "123")
        cache.update(changed, language: .swift)
        try expect(cache.relexedLineCount == 1, "Only one line should be re-lexed")
        var fresh = CodeTokenCache()
        fresh.update(changed, language: .swift)
        try expect(cache.lines == fresh.lines && cache.tokens() == fresh.tokens())
        let unclosed = changed.replacingOccurrences(of: "comment */", with: "comment")
        cache.update(unclosed, language: .swift)
        fresh.update(unclosed, language: .swift)
        try expect(cache.lines == fresh.lines)
        try expect(spellings(cache, kind: .keyword, text: unclosed) == ["let"])
        cache.update(changed, language: .swift)
        try expect(cache.tokens() == {
            var rebuilt = CodeTokenCache()
            rebuilt.update(changed, language: .swift)
            return rebuilt.tokens()
        }())

        let python = "def f():\n    s = \"\"\"one\n    two # not a comment\n    \"\"\"\n    return 1 # comment\n"
        cache.update(python, language: .python)
        try expect(spellings(cache, kind: .keyword, text: python) == ["def", "return"])
        try expect(spellings(cache, kind: .comment, text: python) == ["# comment"])
        try expect(cache.isLiteral(at: (python as NSString).range(of: "    two").location))
        for (filename, language, source, keyword) in [
            ("readme.MD", CodeLanguage.markdown, "# Title\ntext", "# Title"),
            ("index.htm", .html, "<h1 id=\"a\">Title</h1>", "<h1"),
            ("theme.css", .css, ".a { font-size: 14px; }", "font-size"),
            ("project.yml", .yaml, "use-cache: true", "use-cache"),
            ("config.toml", .toml, "title = 'Bird'", "title"),
            ("a.c", CodeLanguage.c, "int x; /* text */", "int"),
            ("a.hpp", .cpp, "class A {};", "class"),
            ("a.java", .java, "public class A {}", "public"),
            ("a.js", .javascript, "const s = `foo\nbar`;", "const"),
            ("a.ts", .typescript, "interface A {}", "interface"),
            ("a.json", .json, "{\"active\":true}", "true"),
            ("a.sh", .shell, "if true; then # hi", "if"),
        ] {
            try expect(CodeLanguage(filename: filename) == language)
            cache.update(source, language: language)
            try expect(spellings(cache, kind: .keyword, text: source).contains(keyword))
        }
        let md = "~~~swift\r\n# inside\n~~~\n# after"
        cache.update(md, language: .markdown)
        try expect(spellings(cache, kind: .keyword, text: md) == ["# after"])
        try expect(spellings(cache, kind: .string, text: md) == ["# inside"])
        let html = "<!-- a\n<p> --> <b>hey</b>"
        cache.update(html, language: .html)
        try expect(spellings(cache, kind: .keyword, text: html) == ["<b", ">", "</b", ">"])
        cache.update("([)]", language: .swift)
        try expect(cache.matchingBrackets(at: 0).isEmpty)
        cache.update("let x = 1", language: .plain)
        try expect(cache.tokens().isEmpty)
        cache.update(String(repeating: "x", count: CodeTokenCache.maximumLength + 1), language: .swift)
        try expect(!cache.isAvailable && cache.tokens().isEmpty)
        cache.update(String(repeating: "\n", count: 50001), language: .swift)
        try expect(!cache.isAvailable)
        cache.update(String(repeating: "()", count: 25001), language: .swift)
        try expect(!cache.isAvailable)
        let many = (0..<5_000).map { "let value\($0) = \($0)\n" }.joined()
        cache.update(many, language: .swift)
        let edited = many.replacingOccurrences(of: "value2500 = 2500", with: "value2500 = 0")
        cache.update(edited, language: .swift)
        try expect(cache.relexedLineCount == 1)
        fresh.update(edited, language: .swift)
        try expect(cache.lines == fresh.lines)
        // Differential checks exercise suffix shifts, line splits and merges, and incomplete literals.
        var evolving = "let x = 1\r\nlet y = \"😀\"\n"
        let insertions = ["/*", "\r\n", "*/", "x", "\n", "\"", "😀", "#\""]
        for (index, insertion) in insertions.enumerated() {
            let offset = index % 2 == 0 ? 0 : (evolving as NSString).length
            evolving = (evolving as NSString).replacingCharacters(in: NSRange(location: offset, length: 0), with: insertion)
            cache.update(evolving, language: .swift)
            fresh = CodeTokenCache()
            fresh.update(evolving, language: .swift)
            try expect(cache.lines == fresh.lines)
        }
        print("Lexer, multiline state, UTF-16 ranges and incremental cache tests passed")

        let prefs = CodePreferences()
        let sel = NSRange(location: 1, length: 0)
        let newline = CodeEditing.newline("{}", selection: sel, preferences: prefs, language: .swift, insideLiteral: false)!
        try expect(newline.replacement == "\n    \n" && newline.selection.location == 6)
        let crlf = CodeEditing.newline("if x:\r\n", selection: NSRange(location: 5, length: 0),
                                       preferences: prefs, language: .python, insideLiteral: false)!
        try expect(crlf.replacement == "\r\n    ")
        let tab = CodeEditing.tab("x", selection: sel, preferences: prefs)!
        try expect(tab.replacement == "   ")
        try expect(CodeEditing.tab("", selection: NSRange(location: 0, length: 0),
                                   preferences: CodePreferences(tabWidth: 4, useSpaces: false))?.replacement == "\t")
        let block = "    a\r\n    b\n"
        let all = NSRange(location: 0, length: (block as NSString).length)
        let unindent = CodeEditing.outdent(block, selection: all, preferences: prefs)!
        try expect(unindent.replacement == "a\r\nb\n")
        let commented = CodeEditing.comment(block, selection: all, language: .swift)!
        try expect(commented.replacement == "    // a\r\n    // b\n")
        let uncommented = CodeEditing.comment(commented.replacement, selection: commented.selection, language: .swift)!
        try expect(uncommented.replacement == block)
        try expect(CodeEditing.comment(block, selection: all, language: .json) == nil)
        let firstOnly = CodeEditing.comment("a\nb", selection: NSRange(location: 0, length: 2), language: .python)!
        try expect(firstOnly.replacement == "# a\n")
        let paired = CodeEditing.pair("(", text: "😀", selection: NSRange(location: 0, length: 2), insideLiteral: false)!
        try expect(paired.replacement == "(😀)" && paired.selection.length == 2)
        try expect(CodeEditing.pair("(", text: "😀", selection: sel, insideLiteral: false) == nil)
        try expect(CodeEditing.pair(")", text: "()", selection: sel, insideLiteral: false)?.replacement == "")
        try expect(CodeEditing.pair("(", text: "x", selection: sel, insideLiteral: true) == nil)
        try expect(CodePreferences.zoom(-1) == 0.75 && CodePreferences.zoom(9) == 1.75)
        try expect(CodePreferences.zoom(.nan) == 1)
        print("Editing plans, line endings, Unicode boundaries and zoom limits passed")
    }
}
