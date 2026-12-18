import Foundation

/// Logical lines, not visual wrapping. Selection ending at the next line's
/// start does not include that next line. The empty final line has no span.
enum NoteFormattingRange {
    static func lines(in text: String, selection: NSRange) -> NSRange? {
        let index = EditorLineIndex(text)
        guard selection.location >= 0, selection.location <= index.length,
            selection.length >= 0, selection.length <= index.length - selection.location
        else { return nil }
        let first = index.line(at: selection.location)
        let last = index.line(at: selection.location + max(0, selection.length - 1))
        let start = index.starts[first]
        let end = last + 1 < index.starts.count ? index.starts[last + 1] : index.length
        return NSRange(location: start, length: end - start)
    }
}
