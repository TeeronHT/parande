import Foundation

// TextKit uses UTF-16 character offsets. Keep one index per logical line,
// not per visual (wrapped) fragment, and use binary search for cursor queries.
struct EditorLineIndex {
    private(set) var starts: [Int] = [0]
    private(set) var length = 0
    private(set) var ending = ""

    init(_ text: String = "") { reset(text) }

    mutating func reset(_ text: String) {
        // Count the original UTF-16 units once, including both halves of CRLF.
        // The label describes the source. It never normalizes a line ending.
        starts = [0]
        length = 0
        var kinds = 0
        var cr = false
        for unit in text.utf16 {
            if cr {
                kinds |= unit == 10 ? 2 : 4
                starts.append(unit == 10 ? length + 1 : length)
            }
            if unit == 10 && !cr {
                starts.append(length + 1)
                kinds |= 1
            } else if unit == 0x2028 || unit == 0x2029 || unit == 0x85 {
                starts.append(length + 1)
                kinds |= 8
            }
            cr = unit == 13
            length += 1
        }
        if cr { starts.append(length); kinds |= 4 }
        switch kinds {
        case 0: ending = ""
        case 1: ending = "LF"
        case 2: ending = "CRLF"
        case 4: ending = "CR"
        case 8: ending = "Unicode"
        default: ending = "Mixed"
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
