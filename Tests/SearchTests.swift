import Foundation

#if !PARANDE_XCTEST
    @main
#endif
struct SearchTests {
    static func main() throws {
        let text = "🐦 Cat cats\r\ncat"
        let query = SearchQuery(text: "cat", wholeWord: true)
        let results = try query.find(in: text)
        try expect(results.hits.map(\.range.location) == [3, 13])
        try expect(results.index(from: results.hits[0].range, backwards: true) == 1)
        try expect(results.index(from: results.hits[1].range) == 0)
        try expect(try SearchQuery(text: "Cat", matchCase: true).find(in: text).hits.count == 1)
        try expectRejection("bad regex") { _ = try SearchQuery(text: "(", regex: true).find(in: text) }
        let original = NSMutableAttributedString(string: text)
        let key = NSAttributedString.Key("test")
        original.addAttribute(key, value: "a", range: results.hits[0].range)
        original.addAttribute(key, value: "b", range: NSRange(location: 7, length: 4))
        let edit = results.replacement(in: original, template: "$1")
        try expect(edit?.value.string == "$1 cats\r\n$1")
        try expect(edit?.value.attribute(key, at: 0, effectiveRange: nil) as? String == "a")
        try expect(edit?.value.attribute(key, at: 3, effectiveRange: nil) as? String == "b")
        let captures = try SearchQuery(text: "(Cat)", regex: true).find(in: text)
        try expect(captures.replacement(in: original, template: "[$1]", only: 0)?.value.string == "[Cat]")
        let groups = try SearchQuery(text: "(C)(at)(z)?", regex: true).find(in: text)
        try expect(groups.replacement(in: original, template: "$2-$1$3", only: 1)?.value.string == "at-c")
        let capped = try query.find(in: text, limit: 1)
        try expect(capped.incomplete && capped.replacement(in: original, template: "skip") == nil)
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let fs = LocalFileSystem(protectedRoot: nil)
        let dir = try fs.selectedURL(temp)
        let sub = try fs.createDirectory("src", in: dir)
        let build = try fs.createDirectory("build", in: dir)
        _ = try fs.createFile("ignored", in: build, text: "cat")
        let live = try fs.createFile("cat.swift", in: sub, text: "old")
        _ = try fs.createFile("another", in: sub, text: "🐦\r\ncat")
        _ = try fs.createData("binary", in: sub, bytes: Data([0, 99, 97, 116]))
        try fm.createSymbolicLink(at: sub.appendingPathComponent("loop"), withDestinationURL: dir)
        var search = WorkspaceSearch(roots: [dir, sub], notes: [Note(text: "cat")], buffers: [live: "cat"], fs: fs)
        let names = try search.run(SearchQuery(text: ""), namesOnly: true) { false }
        try expect(names.rows.count == 4)
        try expect(try SearchQuery(text: "").find(in: text).hits.isEmpty)
        let restored = WorkspaceSearch(roots: [live], notes: [], buffers: [:], fs: fs)
        let fromTab = try restored.run(SearchQuery(text: "old"), namesOnly: false) { false }
        try expect(fromTab.rows.first?.ref == .file(live))
        let hits = try search.run(query, namesOnly: false) { false }
        try expect(hits.rows.count == 3 && hits.skipped == 1 && hits.rows.last?.line == 2)
        try expect(try search.run(query, namesOnly: true) { false }.rows.count == 2)
        try expect(try search.run(query, namesOnly: false) { true }.rows.isEmpty)
        try expect(try fs.read(live).text == "old")
        search.limit = 1
        try expect(try search.run(query, namesOnly: false) { false }.limited)
        print("Search, replacement runs, CRLF, Unicode, buffers, exclusions, limits and cancellation passed")
    }
}
