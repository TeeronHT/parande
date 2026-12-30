import Foundation

struct SearchQuery {
    var text: String
    var matchCase = false
    var wholeWord = false
    var regex = false

    func compile() throws -> NSRegularExpression {
        var pattern = regex ? text : NSRegularExpression.escapedPattern(for: text)
        if pattern.isEmpty { pattern = "(?:)" }
        if wholeWord { pattern = "(?<!\\w)(?:\(pattern))(?!\\w)" }
        var options: NSRegularExpression.Options = [.anchorsMatchLines]
        if !matchCase { options.insert(.caseInsensitive) }
        return try NSRegularExpression(pattern: pattern, options: options)
    }

    // ICU's progress notifications let a superseded query stop within a long file.
    func find(in source: String, limit: Int = 10000, cancelled: @escaping () -> Bool = { false }) throws -> Matches {
        scan(source, using: try compile(), limit: limit, cancelled: cancelled)
    }

    fileprivate func scan(
        _ source: String, using expression: NSRegularExpression, limit: Int,
        cancelled: @escaping () -> Bool
    ) -> Matches {
        var result = Matches(expression: expression, regex: regex)
        guard !text.isEmpty, !cancelled() else { return result }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        expression.enumerateMatches(
            in: source, options: [.reportProgress],
            range: NSRange(location: 0, length: source.utf16.count)
        ) { hit, flags, stop in
            if cancelled() || flags.contains(.internalError) || ProcessInfo.processInfo.systemUptime > deadline {
                result.incomplete = true
                stop.pointee = true
            } else if let hit = hit {
                if result.hits.count == limit {
                    result.incomplete = true
                    stop.pointee = true
                } else {
                    result.hits.append(Matches.Hit(hit))
                }
            }
        }
        return result
    }
}

struct Matches: Sendable {
    // Only copy ranges across queues. Foundation's text checking results
    // belong to the operation that enumerated them.
    struct Hit: Sendable {
        let range: NSRange
        let captures: [NSRange]

        init(_ match: NSTextCheckingResult) {
            range = match.range
            captures = (1..<match.numberOfRanges).map { match.range(at: $0) }
        }

        func expand(_ template: String, in source: String, using expression: NSRegularExpression) -> String {
            var ranges = [range] + captures
            let count = ranges.count
            let match = NSTextCheckingResult.regularExpressionCheckingResult(
                ranges: &ranges, count: count, regularExpression: expression)
            return expression.replacementString(for: match, in: source, offset: 0, template: template)
        }
    }

    let expression: NSRegularExpression
    let regex: Bool
    var hits: [Hit] = []
    var incomplete = false

    func index(from selection: NSRange, backwards: Bool = false, includeCurrent: Bool = false) -> Int? {
        guard !hits.isEmpty else { return nil }
        if let i = hits.firstIndex(where: { $0.range == selection }) {
            if includeCurrent { return i }
            return (i + (backwards ? hits.count - 1 : 1)) % hits.count
        }
        if backwards { return hits.lastIndex { NSMaxRange($0.range) <= selection.location } ?? hits.count - 1 }
        return hits.firstIndex { $0.range.location >= selection.location } ?? 0
    }

    struct Replacement {
        let range: NSRange
        let value: NSAttributedString
    }

    // Assemble one edit from the unchanged runs and the replacement strings. The caller
    // checks snapshot identity first. Refuse partial Replace All or excessive expansion.
    func replacement(in original: NSAttributedString, template: String, only index: Int? = nil) -> Replacement? {
        if index == nil && incomplete { return nil }
        let chosen: [Hit]
        if let index = index {
            guard hits.indices.contains(index) else { return nil }
            chosen = [hits[index]]
        } else {
            chosen = hits
        }
        guard let first = chosen.first, let last = chosen.last, !template.utf8.contains(0) else { return nil }
        let source = original.string
        let span = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        let value = NSMutableAttributedString(string: "")
        var position = span.location
        var bytes = source.utf8.count
        let string = source as NSString
        for hit in chosen {
            let r = hit.range
            guard r.location >= position, NSMaxRange(r) <= original.length else { return nil }
            let new =
                regex ? hit.expand(template, in: source, using: expression) : template
            let old = string.substring(with: r)
            bytes += new.utf8.count - old.utf8.count
            guard bytes <= LocalFileSystem.maximumBytes else { return nil }
            if r.location > position {
                value.append(
                    original.attributedSubstring(from: NSRange(location: position, length: r.location - position)))
            }
            if old.utf8.elementsEqual(new.utf8) {
                value.append(original.attributedSubstring(from: r))
            } else {
                let attrs =
                    original.length == 0
                    ? [:]
                    : original.attributes(
                        at: min(r.location, original.length - 1),
                        effectiveRange: nil)
                value.append(NSAttributedString(string: new, attributes: attrs))
            }
            position = NSMaxRange(r)
        }
        return Replacement(range: span, value: value)
    }
}

struct SearchHit {
    let ref: DocumentReference
    let title: String
    var preview = ""
    var line: Int?
    var range: NSRange?
    var matched: String?
}

struct SearchResults {
    var rows: [SearchHit] = []
    var skipped = 0
    var limited = false
}

struct WorkspaceSearch: Sendable {
    static let defaultExclusions =
        ".git, .build, build, DerivedData, node_modules, dist, .venv, __pycache__, vendor, target"
    let roots: [URL]
    let notes: [Note]
    let buffers: [URL: String]
    let fs: LocalFileSystem
    var exclusions = defaultExclusions
    var limit = 1000

    func run(_ query: SearchQuery, namesOnly: Bool, cancelled: @escaping () -> Bool) throws -> SearchResults {
        let excluded = Set(
            exclusions.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        var result = SearchResults()
        var visited = Set<URL>()
        var matchedUnits = 0
        let expression = try query.compile()
        func done() -> Bool {
            if result.rows.count >= limit || visited.count >= 50000 { result.limited = true }
            return cancelled() || result.limited
        }
        func inspect(_ ref: DocumentReference, title: String, load: () throws -> String) throws {
            if done() { return }
            if namesOnly {
                if query.text.isEmpty
                    || expression.firstMatch(in: title, range: NSRange(location: 0, length: title.utf16.count)) != nil
                {
                    result.rows.append(SearchHit(ref: ref, title: title))
                }
                return
            }
            let text: String
            do { text = try load() } catch {
                result.skipped += 1
                return
            }
            let hits = query.scan(text, using: expression, limit: limit - result.rows.count, cancelled: cancelled)
            if hits.incomplete { result.limited = true }
            guard !hits.hits.isEmpty, !cancelled() else { return }
            let lines = EditorLineIndex(text)
            let string = text as NSString
            for match in hits.hits {
                let r = match.range
                matchedUnits += r.length
                if matchedUnits > 8 * 1024 * 1024 {
                    result.limited = true
                    break
                }
                let i = lines.line(at: r.location)
                let start = max(lines.starts[i], r.location - 50)
                let end = min(i + 1 < lines.starts.count ? lines.starts[i + 1] : string.length, start + 150)
                let preview = string.substring(with: NSRange(location: start, length: end - start))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                result.rows.append(
                    SearchHit(
                        ref: ref, title: title, preview: preview, line: i + 1,
                        range: r, matched: string.substring(with: r)))
            }
        }
        for note in notes {
            if done() { break }
            try inspect(.note(note.id), title: note.title) { note.text }
        }
        // Open buffers have priority and may live outside the selected roots.
        for url in buffers.keys.sorted(by: { $0.path < $1.path }) {
            if done() { break }
            visited.insert(url)
            try inspect(.file(url), title: url.lastPathComponent) { buffers[url] ?? "" }
        }
        var pending = Array(roots.reversed())
        while !done(), let directory = pending.popLast() {
            guard visited.insert(directory).inserted else { continue }
            if !directory.hasDirectoryPath, (try? fs.isDirectory(directory)) == false {
                try inspect(.file(directory), title: directory.lastPathComponent) { try fs.read(directory).text }
                continue
            }
            guard let entries = try? fs.children(directory) else {
                result.skipped += 1
                continue
            }
            for entry in entries {
                if done() { break }
                let url = entry.url
                if excluded.contains(url.lastPathComponent.lowercased()) { continue }
                if entry.directory {
                    pending.append(url)
                    continue
                }
                guard visited.insert(url).inserted else { continue }
                try inspect(.file(url), title: url.lastPathComponent) { try fs.read(url).text }
            }
        }
        return result
    }
}
