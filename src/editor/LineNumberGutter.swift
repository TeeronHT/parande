import AppKit

// Draw only visible TextKit fragments. No second text view, duplicated
// document or independently scrolling line-number list is needed.
@MainActor
final class LineNumberGutter: NSView {
    weak var editor: NSTextView?
    var index = EditorLineIndex() { didSet { needsDisplay = true } }
    var active = false { didSet { needsDisplay = true } }
    var numberColor = NSColor.secondaryLabelColor { didSet { needsDisplay = true } }
    var currentColor = NSColor.labelColor { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard active, let editor = editor, let layout = editor.layoutManager,
            let container = editor.textContainer
        else { return }
        let origin = editor.textContainerOrigin
        let visible = editor.visibleRect
        let inContainer = visible.offsetBy(dx: -origin.x, dy: -origin.y)
        let range = layout.glyphRange(forBoundingRect: inContainer, in: container)
        let current = index.line(at: editor.selectedRange().location)
        let size = max(8, min(22, (editor.font?.pointSize ?? 14) * 0.78))
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        func number(_ line: Int, _ rect: NSRect) {
            let fragment = convert(rect.offsetBy(dx: origin.x, dy: origin.y), from: editor)
            let y = fragment.minY
            let label = NSAttributedString(
                string: String(line + 1),
                attributes: [
                    .font: font, .foregroundColor: line == current ? currentColor : numberColor,
                ])
            let dimensions = label.size()
            let point = NSPoint(
                x: bounds.maxX - dimensions.width - 9,
                y: y + max(0, (fragment.height - dimensions.height) / 2))
            if point.y + dimensions.height >= dirtyRect.minY && point.y <= dirtyRect.maxY {
                label.draw(at: point)
            }
        }
        if range.length > 0 {
            layout.enumerateLineFragments(forGlyphRange: range) { rect, _, _, glyphs, _ in
                let character = layout.characterIndexForGlyph(at: glyphs.location)
                let line = self.index.line(at: character)
                // Wrapped continuations have no number.
                if self.index.starts[line] == character { number(line, rect) }
            }
        }
        // TextKit represents an empty document or a final blank line with an
        // extra fragment rather than a glyph range.
        if index.starts.last == index.length {
            let rect = layout.extraLineFragmentRect
            if rect.height > 0 {
                number(index.starts.count - 1, rect)
            } else if index.length == 0 {
                number(0, NSRect(x: 0, y: 0, width: 1, height: font.ascender - font.descender + font.leading))
            }
        }
    }
}
