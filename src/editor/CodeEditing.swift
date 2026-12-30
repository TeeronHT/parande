import Foundation

struct CodePreferences: Equatable {
    static let defaultFontSize = 14.0
    static let minimumZoom = 0.75
    static let maximumZoom = 1.75
    var tabWidth = 4
    var useSpaces = true
    var wrap = false
    var autoPairs = true
    var highlight = true

    var width: Int { max(2, min(8, tabWidth)) }
    var indent: String { useSpaces ? String(repeating: " ", count: width) : "\t" }

    static func zoom(_ value: Double) -> Double {
        value.isFinite ? max(minimumZoom, min(maximumZoom, value)) : 1
    }
}

struct CodeEdit: Equatable {
    let range: NSRange
    let replacement: String
    let selection: NSRange
}

// Pure editing plans. AppKit applies each as one native text replacement.
enum CodeEditing {
    static func valid(_ selection: NSRange, in text: NSString) -> Bool {
        guard selection.location >= 0, selection.location <= text.length,
              selection.length >= 0, selection.length <= text.length - selection.location else { return false }
        func boundary(_ offset: Int) -> Bool {
            offset == 0 || offset == text.length || !(0xDC00...0xDFFF).contains(text.character(at: offset))
        }
        return boundary(selection.location) && boundary(NSMaxRange(selection))
    }

    static func leadingIndent(_ line: String) -> String {
        String(line.prefix { $0 == " " || $0 == "\t" })
    }

    static func newline(_ text: String, selection: NSRange, preferences: CodePreferences,
                        language: CodeLanguage, insideLiteral: Bool) -> CodeEdit? {
        let source = text as NSString
        guard valid(selection, in: source) else { return nil }
        var start = 0
        var end = 0
        var contentsEnd = 0
        if source.length > 0 {
            source.getLineStart(&start, end: &end, contentsEnd: &contentsEnd,
                                for: NSRange(location: selection.location, length: 0))
        }
        let prefix = source.substring(with: NSRange(location: start, length: selection.location - start))
        let indent = leadingIndent(prefix)
        let tail = prefix.trimmingCharacters(in: .whitespaces)
        let next = NSMaxRange(selection)
        let following = next < source.length ? source.character(at: next) : 0
        var eol = source.substring(with: NSRange(location: contentsEnd, length: end - contentsEnd))
        if eol.isEmpty && start > 0 {
            var priorEnd = 0
            var priorContent = 0
            source.getLineStart(nil, end: &priorEnd, contentsEnd: &priorContent,
                                for: NSRange(location: start - 1, length: 0))
            eol = source.substring(with: NSRange(location: priorContent, length: priorEnd - priorContent))
        }
        if eol.isEmpty { eol = "\n" }
        let extra = !insideLiteral && language != .plain &&
            (tail.hasSuffix("{") || tail.hasSuffix("[") || tail.hasSuffix("(") ||
             (language == .python && tail.hasSuffix(":")))
        let inner = indent + (extra ? preferences.indent : "")
        var replacement = eol + inner
        let caret = selection.location + (replacement as NSString).length
        if extra && selection.length == 0 &&
            ((tail.hasSuffix("{") && following == 125) || (tail.hasSuffix("[") && following == 93) ||
             (tail.hasSuffix("(") && following == 41)) {
            replacement += eol + indent
        }
        return CodeEdit(range: selection, replacement: replacement, selection: NSRange(location: caret, length: 0))
    }

    static func tab(_ text: String, selection: NSRange, preferences: CodePreferences) -> CodeEdit? {
        let source = text as NSString
        guard valid(selection, in: source) else { return nil }
        if selection.length > 0 {
            return transformLines(text, selection: selection) { $0.isEmpty ? $0 : preferences.indent + $0 }
        }
        var start = 0
        if source.length > 0 { source.getLineStart(&start, end: nil, contentsEnd: nil, for: selection) }
        var column = 0
        for unit in source.substring(with: NSRange(location: start, length: selection.location - start)).utf16 {
            column += unit == 9 ? preferences.width - column % preferences.width : 1
        }
        let insertion = preferences.useSpaces
            ? String(repeating: " ", count: preferences.width - column % preferences.width) : "\t"
        return CodeEdit(range: selection, replacement: insertion,
                        selection: NSRange(location: selection.location + (insertion as NSString).length, length: 0))
    }

    static func outdent(_ text: String, selection: NSRange, preferences: CodePreferences) -> CodeEdit? {
        transformLines(text, selection: selection) { line in
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            let spaces = line.prefix { $0 == " " }.count
            return String(line.dropFirst(min(spaces, preferences.width)))
        }
    }

    static func comment(_ text: String, selection: NSRange, language: CodeLanguage) -> CodeEdit? {
        guard let marker = language.lineComment else { return nil }
        let source = text as NSString
        guard let range = affectedLines(source, selection: selection) else { return nil }
        let parts = splitLines(source.substring(with: range))
        let nonempty = parts.filter { !$0.0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !nonempty.isEmpty else { return nil }
        let remove = nonempty.allSatisfy { $0.0.dropFirst(leadingIndent($0.0).count).hasPrefix(marker) }
        return transformLines(text, selection: selection) { line in
            let indent = leadingIndent(line)
            var rest = String(line.dropFirst(indent.count))
            guard !rest.isEmpty else { return line }
            if remove {
                rest = String(rest.dropFirst(marker.count))
                if rest.hasPrefix(" ") { rest.removeFirst() }
                return indent + rest
            }
            return indent + marker + " " + rest
        }
    }

    private static func affectedLines(_ source: NSString, selection: NSRange) -> NSRange? {
        guard valid(selection, in: source) else { return nil }
        if source.length == 0 { return NSRange(location: 0, length: 0) }
        let last = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
        var start = 0
        var end = 0
        source.getLineStart(&start, end: nil, contentsEnd: nil,
                            for: NSRange(location: selection.location, length: 0))
        source.getLineStart(nil, end: &end, contentsEnd: nil, for: NSRange(location: last, length: 0))
        return NSRange(location: start, length: end - start)
    }

    private static func splitLines(_ text: String) -> [(String, String)] {
        let source = text as NSString
        var result: [(String, String)] = []
        var position = 0
        while position < source.length {
            var end = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd,
                                for: NSRange(location: position, length: 0))
            guard end > position else { break }
            result.append((source.substring(with: NSRange(location: position, length: contentsEnd - position)),
                           source.substring(with: NSRange(location: contentsEnd, length: end - contentsEnd))))
            position = end
        }
        if result.isEmpty { result.append(("", "")) }
        return result
    }

    private static func transformLines(_ text: String, selection: NSRange,
                                       transform: (String) -> String) -> CodeEdit? {
        let source = text as NSString
        guard let range = affectedLines(source, selection: selection) else { return nil }
        let original = source.substring(with: range)
        let parts = splitLines(original)
        let replacement = parts.map { transform($0.0) + $0.1 }.joined()
        guard !replacement.utf8.elementsEqual(original.utf8) else { return nil }
        let size = (replacement as NSString).length
        let next: NSRange
        if selection.length == 0 {
            let delta = size - range.length
            next = NSRange(location: max(range.location, min(range.location + size, selection.location + delta)), length: 0)
        } else {
            next = NSRange(location: range.location, length: size)
        }
        return CodeEdit(range: range, replacement: replacement, selection: next)
    }

    static func pair(_ character: String, text: String, selection: NSRange, insideLiteral: Bool) -> CodeEdit? {
        let source = text as NSString
        guard valid(selection, in: source) else { return nil }
        let pairs = ["(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'"]
        let following = NSMaxRange(selection)
        if selection.length == 0 && following < source.length,
            [")", "]", "}", "\"", "'"].contains(character),
            (!insideLiteral || character == "\"" || character == "'"),
            character.utf16.first == source.character(at: following) {
            // Skip an existing closer without changing source or creating an undo entry.
            return CodeEdit(range: NSRange(location: following, length: 0), replacement: "",
                            selection: NSRange(location: following + 1, length: 0))
        }
        guard !insideLiteral, let closer = pairs[character] else { return nil }
        let selected = source.substring(with: selection)
        let replacement = character + selected + closer
        return CodeEdit(range: selection, replacement: replacement,
                        selection: NSRange(location: selection.location + 1, length: selection.length))
    }
}
