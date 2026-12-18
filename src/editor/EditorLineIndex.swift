import Foundation

// TextKit uses UTF-16 character offsets. Keep one index per logical line,
// not per visual (wrapped) fragment, and use binary search for cursor queries.
struct EditorLineIndex {
    private(set) var starts: [Int] = [0]
    private(set) var length = 0

    init(_ text: String = "") { reset(text) }

    mutating func reset(_ text: String) {
        let string = text as NSString
        length = string.length
        starts = [0]
        var position = 0
        while position < length {
            var end = 0
            var contentEnd = 0
            string.getLineStart(
                nil, end: &end, contentsEnd: &contentEnd,
                for: NSRange(location: position, length: 0))
            guard end > position else { break }
            if contentEnd < end { starts.append(end) }
            position = end
        }
    }

    func line(at offset: Int) -> Int {
        let offset = max(0, min(offset, length))
        var low = 0
        var high = starts.count
        while low < high {
            let mid = low + (high - low) / 2
            if starts[mid] <= offset { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    func location(at offset: Int) -> (line: Int, column: Int) {
        let offset = max(0, min(offset, length))
        let index = line(at: offset)
        return (index + 1, offset - starts[index] + 1)
    }
}
