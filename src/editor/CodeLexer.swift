import Foundation

enum CodeLanguage: String, CaseIterable {
    case plain = "Text", swift = "Swift", python = "Python", c = "C", cpp = "C++"
    case java = "Java", javascript = "JavaScript", typescript = "TypeScript", json = "JSON", shell = "Shell"

    case markdown = "Markdown", html = "HTML", css = "CSS", yaml = "YAML", toml = "TOML"

    init(filename: String) {
        switch (filename as NSString).pathExtension.lowercased() {
        case "md", "markdown", "mdown": self = .markdown
        case "html", "htm": self = .html
        case "css": self = .css
        case "yaml", "yml": self = .yaml
        case "toml": self = .toml
        case "swift": self = .swift
        case "py", "pyw": self = .python
        case "c": self = .c
        case "h", "cc", "cpp", "cxx", "hh", "hpp", "hxx": self = .cpp
        case "java": self = .java
        case "js", "mjs", "cjs", "jsx": self = .javascript
        case "ts", "tsx", "mts", "cts": self = .typescript
        case "json": self = .json
        case "sh", "bash", "zsh": self = .shell
        default: self = .plain
        }
    }

    var lineComment: String? {
        switch self {
        case .python, .shell, .yaml, .toml: return "#"
        case .plain, .json, .markdown, .html, .css: return nil
        default: return "//"
        }
    }
    var blockComments: Bool {
        switch self {
        case .css, .swift, .c, .cpp, .java, .javascript, .typescript: return true
        default: return false
        }
    }
    var keywords: Set<String> {
        Self.keywordSets[self] ?? []
    }
    private static let keywordSets: [CodeLanguage: Set<String>] = {
        let words: [CodeLanguage: String] = [
            .swift: "actor associatedtype async await break case catch class continue defer deinit do else enum extension fallthrough for func guard if import in init inout internal let nonisolated open operator private protocol public repeat return self Self some static struct subscript super switch throw throws try typealias var where while as is nil true false any weak unowned final override mutating",
            .python: "and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return True try while with yield match case",
            .c: "auto break case char const continue default do double else enum extern float for goto if inline int long register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while _Bool _Atomic",
            .cpp: "alignas alignof auto bool break case catch char class const constexpr consteval constinit continue decltype default delete do double else enum explicit export extern false float for friend goto if inline int long namespace new noexcept nullptr operator private protected public register requires return short signed sizeof static struct switch template this throw true try typedef typename union unsigned using virtual void volatile while concept co_await co_return co_yield",
            .java: "abstract assert boolean break byte case catch char class continue default do double else enum extends final finally float for if implements import instanceof int interface long native new null package private protected public record return sealed short static super switch synchronized this throw throws transient true false try var void volatile while yield",
            .javascript: "async await break case catch class const continue debugger default delete do else export extends false finally for function if import in instanceof let new null of return super switch this throw true try typeof undefined var void while with yield",
            .typescript: "async await break case catch class const continue default delete do else enum export extends false finally for function if import in instanceof interface keyof let namespace new null of readonly return super switch this throw true try type typeof undefined var void while yield abstract as declare implements private protected public satisfies",
            .yaml: "true false null yes no on off",
            .toml: "true false",
            .json: "true false null",
            .shell: "case do done elif else esac fi for function if in select then until while time coproc",
        ]
        return words.mapValues { Set($0.split(separator: " ").map(String.init)) }
    }()
}

enum CodeTokenKind: Equatable {
    case keyword, string, comment, number, directive, bracket
}

struct CodeToken: Equatable {
    let range: NSRange  // UTF-16, relative to the logical line
    let kind: CodeTokenKind
}

enum LexerState: Equatable {
    case normal
    case fence(UInt16, Int)
    case htmlComment
    case htmlTag
    case blockComment(Int)
    case string(delimiter: UInt16, count: Int, hashes: Int)
}

struct LexedLine: Equatable {
    let tokens: [CodeToken]
    let endState: LexerState
}

// A deliberately tolerant lexical scanner, not a parser. It never modifies source.
struct CodeLexer {
    let language: CodeLanguage

    static func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
    static func isIdentifier(_ c: UInt16) -> Bool {
        c == 95 || c == 36 || (65...90).contains(c) || (97...122).contains(c) || c >= 128
    }

    private func markup(_ units: ArraySlice<UInt16>, starting state: LexerState) -> LexedLine {
        let base = units.startIndex
        let end = units.endIndex
        var i = base
        var tokens: [CodeToken] = []
        func at(_ n: Int) -> UInt16 { n < end ? units[n] : 0 }
        func add(_ start: Int, _ kind: CodeTokenKind) {
            if i > start { tokens.append(CodeToken(range: NSRange(location: start - base, length: i - start), kind: kind)) }
        }
        func line(_ kind: CodeTokenKind, _ next: LexerState = .normal) -> LexedLine {
            i = end
            add(base, kind)
            return LexedLine(tokens: tokens, endState: next)
        }
        while i < end && (at(i) == 32 || at(i) == 9) { i += 1 }
        if language == .markdown && state != .htmlComment {
            let first = at(i)
            let start = i
            if first == 96 || first == 126 {
                while i < end && at(i) == first { i += 1 }
            }
            if case .fence(let marker, let count) = state {
                if marker == first, i - start >= count, units[i...].allSatisfy({ $0 == 32 || $0 == 9 }) {
                    return line(.directive)
                }
                return line(.string, state)
            }
            if i - start >= 3 { return line(.directive, .fence(first, i - start)) }
            if first == 35 { return line(.keyword) }
            if first == 62 { return line(.comment) }
        }
        var comment = state == .htmlComment
        var tag = state == .htmlTag
        i = base
        while i < end {
            let start = i
            let c = at(i)
            if comment || (c == 60 && at(i + 1) == 33 && at(i + 2) == 45 && at(i + 3) == 45) {
                if !comment { i += 4 }
                comment = true
                while i < end {
                    if at(i) == 45 && at(i + 1) == 45 && at(i + 2) == 62 {
                        i += 3
                        comment = false
                        break
                    }
                    i += 1
                }
                add(start, .comment)
            } else if language == .html && c == 60 {
                tag = true
                i += 1
                if at(i) == 47 || at(i) == 33 { i += 1 }
                while i < end && (Self.isIdentifier(at(i)) || Self.isDigit(at(i)) || at(i) == 45) { i += 1 }
                add(start, .keyword)
            } else if tag && c == 62 {
                tag = false
                i += 1
                add(start, .keyword)
            } else if (tag && (c == 34 || c == 39)) || (language == .markdown && (c == 96 || c == 91)) {
                let close: UInt16 = c == 91 ? 93 : c
                i += 1
                while i < end && at(i) != close { i += 1 }
                if i < end { i += 1 }
                add(start, c == 91 ? .directive : .string)
            } else if tag && Self.isIdentifier(c) {
                i += 1
                while i < end && (Self.isIdentifier(at(i)) || at(i) == 45) { i += 1 }
                add(start, .directive)
            } else { i += 1 }
        }
        return LexedLine(tokens: tokens, endState: comment ? .htmlComment : tag ? .htmlTag : .normal)
    }

    func lex(_ units: ArraySlice<UInt16>, starting state: LexerState) -> LexedLine {
        guard language != .plain else { return LexedLine(tokens: [], endState: .normal) }
        if language == .markdown || language == .html { return markup(units, starting: state) }
        var state = state
        var tokens: [CodeToken] = []
        let base = units.startIndex
        let end = units.endIndex
        var i = base
        func at(_ index: Int) -> UInt16 { index < end ? units[index] : 0 }
        func emit(_ start: Int, _ kind: CodeTokenKind) {
            if i > start {
                tokens.append(CodeToken(range: NSRange(location: start - base, length: i - start), kind: kind))
            }
        }
        func repeats(_ unit: UInt16, _ count: Int, at index: Int) -> Bool {
            guard count <= end - index else { return false }
            return units[index..<(index + count)].allSatisfy { $0 == unit }
        }
        func scanBlock(from start: Int, depth initial: Int) {
            var depth = initial
            while i < end {
                if at(i) == 42 && at(i + 1) == 47 {
                    i += 2
                    depth -= 1
                    if depth == 0 { break }
                } else if language == .swift && at(i) == 47 && at(i + 1) == 42 {
                    i += 2
                    depth += 1
                } else { i += 1 }
            }
            state = depth == 0 ? .normal : .blockComment(depth)
            emit(start, .comment)
        }
        func scanString(from start: Int, delimiter: UInt16, count: Int, hashes: Int) {
            var continues = false
            while i < end {
                if repeats(delimiter, count, at: i) && repeats(35, hashes, at: i + count) {
                    i += count + hashes
                    state = .normal
                    emit(start, .string)
                    return
                }
                if at(i) == 92 && !(language == .shell && delimiter == 39)
                    && repeats(35, hashes, at: i + 1) {
                    i += 1 + hashes
                    if i < end { i += 1 } else { continues = true }
                } else { i += 1 }
            }
            let multiline = count == 3 || delimiter == 96 || language == .shell || continues
            state = multiline ? .string(delimiter: delimiter, count: count, hashes: hashes) : .normal
            emit(start, .string)
        }
        switch state {
        case .fence, .htmlComment, .htmlTag, .normal: state = .normal
        case .blockComment(let depth): scanBlock(from: i, depth: depth)
        case .string(let delimiter, let count, let hashes):
            scanString(from: i, delimiter: delimiter, count: count, hashes: hashes)
        }
        let keywords = language.keywords
        while i < end {
            let start = i
            let c = at(i)
            if c == 32 || c == 9 { i += 1; continue }
            if language == .toml && c == 91 && units[base..<i].allSatisfy({ $0 == 32 || $0 == 9 }) {
                while i < end && at(i) != 35 { i += 1 }
                emit(start, .directive)
                continue
            }
            if language == .css && (c == 35 || c == 64 || c == 46) {
                i += 1
                while i < end && (Self.isIdentifier(at(i)) || Self.isDigit(at(i)) || at(i) == 45) { i += 1 }
                emit(start, .directive)
                continue
            }
            if (language.lineComment == "#" && c == 35) ||
                (language.lineComment == "//" && c == 47 && at(i + 1) == 47) {
                i = end
                emit(start, .comment)
                break
            }
            if language.blockComments && c == 47 && at(i + 1) == 42 {
                i += 2
                scanBlock(from: start, depth: 1)
                continue
            }
            // Swift raw string delimiters: #"..."# and #"""..."""#.
            var quoteAt = i
            if language == .swift && c == 35 {
                while quoteAt < end && at(quoteAt) == 35 { quoteAt += 1 }
            }
            let quote = at(quoteAt)
            let allowsSingle = language != .swift && language != .json
            let allowsBacktick = language == .javascript || language == .typescript || language == .shell
            if quote == 34 || (quoteAt == i && ((quote == 39 && allowsSingle) || (quote == 96 && allowsBacktick))) {
                let hashes = quoteAt - i
                let triple = (language == .python || language == .swift || language == .java)
                    && repeats(quote, 3, at: quoteAt)
                let count = triple ? 3 : 1
                i = quoteAt + count
                scanString(from: start, delimiter: quote, count: count, hashes: hashes)
                continue
            }
            if c == 35 && (language == .c || language == .cpp || language == .swift) {
                i += 1
                while i < end && (Self.isIdentifier(at(i)) || Self.isDigit(at(i))) { i += 1 }
                emit(start, .directive)
                continue
            }
            if Self.isDigit(c) {
                i += 1
                // Accept incomplete literals while typing. Signs are only part of an exponent.
                while i < end {
                    let next = at(i)
                    if Self.isDigit(next) || next == 95 || (65...90).contains(next) || (97...122).contains(next) {
                        i += 1
                    } else if next == 46 && Self.isDigit(at(i + 1)) {
                        i += 1
                    } else if (next == 43 || next == 45) && [69, 101, 80, 112].contains(at(i - 1)) {
                        i += 1
                    } else { break }
                }
                emit(start, .number)
                continue
            }
            if Self.isIdentifier(c) {
                i += 1
                while i < end && (Self.isIdentifier(at(i)) || Self.isDigit(at(i))) { i += 1 }
                if [.yaml, .toml, .css].contains(language) {
                    while i < end && (Self.isIdentifier(at(i)) || Self.isDigit(at(i)) || at(i) == 45 || at(i) == 46) {
                        i += 1
                    }
                    var j = i
                    while j < end && (at(j) == 32 || at(j) == 9) { j += 1 }
                    if at(j) == (language == .toml ? 61 : 58) { emit(start, .keyword); continue }
                }
                if keywords.contains(String(decoding: units[start..<i], as: UTF16.self)) { emit(start, .keyword) }
                continue
            }
            i += 1
            if [40, 41, 91, 93, 123, 125].contains(c) { emit(start, .bracket) }
        }
        return LexedLine(tokens: tokens, endState: state)
    }
}

// Reuse unchanged prefix/suffix lines once their incoming lexer state agrees.
// The line scan is linear; only changed lines and state propagation are lexed.
struct CodeTokenCache {
    private(set) var language = CodeLanguage.plain
    private(set) var source: [UInt16] = []
    private(set) var lines: [Line] = []
    private(set) var relexedLineCount = 0
    private(set) var bracketTokens: [CodeToken] = []
    struct Line: Equatable {
        let range: Range<Int>
        let content: Range<Int>
        let startState: LexerState
        let result: LexedLine
    }

    static let maximumLength = 512 * 1024
    static let maximumLines = 50000
    static let maximumTokens = 50000
    var isAvailable = true

    mutating func update(_ text: String, language: CodeLanguage) {
        if language == .plain || text.utf8.count > 3 * Self.maximumLength || text.utf16.count > Self.maximumLength {
            self = CodeTokenCache()
            self.language = language
            isAvailable = language == .plain
            return
        }
        let units = Array(text.utf16)
        if self.language == language && isAvailable && units == source && !lines.isEmpty {
            relexedLineCount = 0
            return
        }
        let old = self.language == language && isAvailable ? lines : []
        let prior = source
        var ranges: [(Range<Int>, Range<Int>)] = []
        var start = 0
        var i = 0
        while i < units.count {
            if units[i] == 10 || units[i] == 13 || units[i] == 0x2028 || units[i] == 0x2029 || units[i] == 0x85 {
                let contentEnd = i
                if units[i] == 13 && i + 1 < units.count && units[i + 1] == 10 { i += 1 }
                i += 1
                if ranges.count >= Self.maximumLines {
                    self = CodeTokenCache()
                    isAvailable = false
                    return
                }
                ranges.append((start..<i, start..<contentEnd))
                start = i
            } else { i += 1 }
        }
        ranges.append((start..<units.count, start..<units.count))
        func equal(_ new: Int, _ previous: Int) -> Bool {
            units[ranges[new].0].elementsEqual(prior[old[previous].range])
        }
        var prefix = 0
        while prefix < min(old.count, ranges.count) && equal(prefix, prefix) { prefix += 1 }
        var suffix = 0
        while suffix < min(old.count, ranges.count) - prefix
            && equal(ranges.count - 1 - suffix, old.count - 1 - suffix) { suffix += 1 }
        var next = Array(old.prefix(prefix))
        var state = next.last?.result.endState ?? .normal
        let lexer = CodeLexer(language: language)
        relexedLineCount = 0
        for index in prefix..<ranges.count {
            let (range, content) = ranges[index]
            let result: LexedLine
            if index >= ranges.count - suffix {
                let previous = old[old.count - (ranges.count - index)]
                if previous.startState == state { result = previous.result } else {
                    result = lexer.lex(units[content], starting: state)
                    relexedLineCount += 1
                }
            } else {
                result = lexer.lex(units[content], starting: state)
                relexedLineCount += 1
            }
            next.append(Line(range: range, content: content, startState: state, result: result))
            state = result.endState
        }
        self.language = language
        source = units
        lines = next
        isAvailable = true
        guard next.reduce(0, { $0 + $1.result.tokens.count }) <= Self.maximumTokens else {
            self = CodeTokenCache()
            isAvailable = false
            return
        }
        bracketTokens = next.flatMap { line in
            line.result.tokens.compactMap { token -> CodeToken? in
                guard token.kind == .bracket else { return nil }
                return CodeToken(range: NSRange(location: line.range.lowerBound + token.range.location,
                                                length: token.range.length), kind: .bracket)
            }
        }
    }

    func tokens() -> [CodeToken] {
        lines.flatMap { line in
            line.result.tokens.map {
                CodeToken(range: NSRange(location: line.range.lowerBound + $0.range.location, length: $0.range.length), kind: $0.kind)
            }
        }
    }

    func lineIndex(at offset: Int) -> Int? {
        guard !lines.isEmpty, offset >= 0, offset <= source.count else { return nil }
        var low = 0
        var high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].range.lowerBound <= offset { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    func isLiteral(at offset: Int) -> Bool {
        guard let index = lineIndex(at: offset) else { return false }
        let line = lines[index]
        if offset == line.content.upperBound && line.result.endState != .normal { return true }
        return line.result.tokens.contains { token in
            guard token.kind == .string || token.kind == .comment else { return false }
            let start = line.range.lowerBound + token.range.location
            let end = start + token.range.length
            if offset == start && line.startState != .normal && start == line.range.lowerBound { return true }
            if offset > start && offset < end { return true }
            // End of a line comment is still inside that comment for typing.
            if offset == end && token.kind == .comment && end == line.content.upperBound {
                return true
            }
            if offset == end && token.kind == .string && end == line.content.upperBound {
                let last = end > start ? source[end - 1] : 0
                return last != 34 && last != 39 && last != 96 && last != 35
            }
            return false
        }
    }

    func matchingBrackets(at caret: Int) -> [NSRange] {
        let brackets = bracketTokens
        func find(_ offset: Int) -> Int? {
            var low = 0
            var high = brackets.count
            while low < high {
                let mid = (low + high) / 2
                if brackets[mid].range.location < offset { low = mid + 1 } else { high = mid }
            }
            return low < brackets.count && brackets[low].range.location == offset ? low : nil
        }
        guard let index = find(caret - 1) ?? find(caret) else { return [] }
        let opening: [UInt16: UInt16] = [40: 41, 91: 93, 123: 125]
        let closing: [UInt16: UInt16] = [41: 40, 93: 91, 125: 123]
        let unit = source[brackets[index].range.location]
        let forward = opening[unit] != nil
        let pairs = forward ? opening : closing
        var stack: [UInt16] = []
        var i = index
        while i >= 0 && i < brackets.count {
            let current = source[brackets[i].range.location]
            if let expected = pairs[current] { stack.append(expected) } else {
                guard stack.last == current else { return [] }
                stack.removeLast()
                if stack.isEmpty { return [brackets[index].range, brackets[i].range] }
            }
            i += forward ? 1 : -1
        }
        return []
    }
}
