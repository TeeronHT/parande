import Foundation

#if !PARANDE_XCTEST
    @main
#endif
struct EditorLineIndexTests {
    static func main() throws {
        let cases: [(String, [Int])] = [
            ("", [0]), ("a", [0]), ("a\n", [0, 2]), ("\n\n", [0, 1, 2]),
            ("abc\r\ndef\rghi\n", [0, 5, 9, 13]),
            ("سلام\n😀x\n", [0, 5, 9]), ("a\u{2028}b\u{2029}", [0, 2, 4]),
        ]
        for (text, expected) in cases {
            let index = EditorLineIndex(text)
            try expect(index.starts == expected, "Incorrect starts for \(text.debugDescription): \(index.starts)")
            for offset in 0...index.length {
                let line = expected.lastIndex(where: { $0 <= offset })!
                let location = index.location(at: offset)
                try expect(location.line == line + 1 && location.column == offset - expected[line] + 1)
            }
        }
        for (text, kind) in [("\r\n\r\n", "CRLF"), ("x\n", "LF"), ("\r\r", "CR"),
                             ("a\n\r\n", "Mixed"), ("", ""), ("x\u{85}", "Unicode")] {
            try expect(EditorLineIndex(text).ending == kind)
        }
        let mixed = "سلام\r\n😀x\nlast\n"
        func lines(_ offset: Int, _ length: Int = 0) -> NSRange? {
            NoteFormattingRange.lines(in: mixed, selection: NSRange(location: offset, length: length))
        }
        try expect(lines(2) == NSRange(location: 0, length: 6))
        try expect(lines(6) == NSRange(location: 6, length: 4))
        try expect(lines(0, 6) == NSRange(location: 0, length: 6))
        try expect(lines(2, 5) == NSRange(location: 0, length: 10))
        try expect(lines(15) == NSRange(location: 15, length: 0))
        try expect(lines(16) == nil)
        try expect(
            NoteFormattingRange.lines(in: "", selection: NSRange(location: 0, length: 0))
                == NSRange(location: 0, length: 0))
        print("Editor line index and formatting range tests passed")
    }
}
