import Foundation

@main
struct EditorLineIndexTests {
    static func main() {
        let cases: [(String, [Int])] = [
            ("", [0]), ("a", [0]), ("a\n", [0, 2]), ("\n\n", [0, 1, 2]),
            ("abc\r\ndef\rghi\n", [0, 5, 9, 13]),
            ("سلام\n😀x\n", [0, 5, 9]), ("a\u{2028}b\u{2029}", [0, 2, 4])
        ]
        for (text, expected) in cases {
            let index = EditorLineIndex(text)
            precondition(index.starts == expected, "Incorrect starts for \(text.debugDescription): \(index.starts)")
            for offset in 0...index.length {
                let line = expected.lastIndex(where: { $0 <= offset })!
                let location = index.location(at: offset)
                precondition(location.line == line + 1 && location.column == offset - expected[line] + 1)
            }
        }
        print("Editor line index tests passed")
    }
}
