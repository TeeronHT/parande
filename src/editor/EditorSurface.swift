import AppKit

@MainActor
extension NSScrollView {
    // Use native scrolling with fixed edges across the workspace.
    static func workspaceScrollView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.allowsMagnification = false
        return scroll
    }
}

// The gutter and scroll view share a coordinate system. Changing its scale
// leaves the surrounding window, document fonts and scroll magnification alone.
@MainActor
final class EditorSurface: NSView {
    let scroll = NSScrollView.workspaceScrollView()
    let gutter = LineNumberGutter()
    private(set) var scale: Double = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizesSubviews = false
        scroll.borderType = .noBorder
        addSubview(scroll)
        addSubview(gutter)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    func arrange(in rect: NSRect, scale requested: Double, gutterWidth: CGFloat) {
        let next = CodePreferences.zoom(requested)
        let scaling = next != scale
        let clip = scroll.contentView
        let origin = clip.bounds.origin
        let view = scroll.documentView as? NSTextView
        let wraps = view?.textContainer?.widthTracksTextView == true
        let anchor = scaling && wraps ? view.flatMap { topLine(in: $0) } : nil

        if frame != rect { frame = rect }
        guard rect.width > 0, rect.height > 0 else { return }
        scale = next
        let logical = NSRect(x: 0, y: 0, width: rect.width / CGFloat(next), height: rect.height / CGFloat(next))
        if bounds != logical { bounds = logical }
        let gap = min(max(0, gutterWidth), logical.width)
        let numbers = NSRect(x: 0, y: 0, width: gap, height: logical.height)
        let paper = NSRect(x: gap, y: 0, width: logical.width - gap, height: logical.height)
        if gutter.frame != numbers { gutter.frame = numbers }
        gutter.isHidden = gap == 0
        if scroll.frame != paper { scroll.frame = paper }
        gutter.needsDisplay = true
        guard let view = view else { return }

        let width = max(1, clip.bounds.width)
        let previousMinimum = view.minSize.width
        let minimum = NSSize(width: width, height: 0)
        if view.minSize != minimum { view.minSize = minimum }
        // A long unwrapped line may extend past the viewport. Preserve that
        // width, but let a previously fitted short document shrink with it.
        if wraps || view.frame.width < width || view.frame.width <= previousMinimum {
            if view.frame.width != width {
                view.setFrameSize(NSSize(width: width, height: view.frame.height))
            }
        }
        guard scaling else { return }
        var target = NSPoint(x: wraps ? 0 : origin.x, y: origin.y)
        if let anchor = anchor, let layout = view.layoutManager,
           anchor.character < (view.textStorage?.length ?? 0) {
            let glyph = layout.glyphIndexForCharacter(at: anchor.character)
            if glyph < layout.numberOfGlyphs {
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                target.y = line.minY + view.textContainerOrigin.y - anchor.offset
            }
        }
        let visible = NSRect(origin: target, size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(visible).origin)
        scroll.reflectScrolledClipView(clip)
        view.needsDisplay = true
    }

    // A wrapped line may move vertically as the available width changes.
    // Retain the first visible character instead of zooming toward the cursor.
    private func topLine(in view: NSTextView) -> (character: Int, offset: CGFloat)? {
        guard view.visibleRect.minY > 0, let layout = view.layoutManager,
              let container = view.textContainer, (view.textStorage?.length ?? 0) > 0 else { return nil }
        let origin = view.textContainerOrigin
        let visible = view.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        guard glyphs.length > 0 else { return nil }
        let line = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        return (layout.characterIndexForGlyph(at: glyphs.location), line.minY - visible.minY)
    }
}
