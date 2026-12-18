import AppKit

/// Only plain text and the supported rich-text attributes are accepted into the editor.
/// Never persist the dark UI's foreground colors in a portable document.
@MainActor
struct RTFNoteCodec: NoteCodec {
    func encode(text: String, styles: [TextStyleRun]) throws -> Data {
        guard Note.validStyles(styles, in: text) else { throw NoteStore.Failure.invalid }
        if text.isEmpty { return Data("{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs32 }".utf8) }
        func attributes(_ run: TextStyleRun?) -> [NSAttributedString.Key: Any] {
            let size = CGFloat(run?.pointSize ?? 16)
            var font = NSFont(name: "Helvetica", size: size) ?? NSFont.systemFont(ofSize: size)
            if run?.bold == true { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
            if run?.italic == true { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            return [.font: font, .underlineStyle: run?.underline == true ? NSUnderlineStyle.single.rawValue : 0]
        }
        let content = NSMutableAttributedString(string: text, attributes: attributes(nil))
        for run in styles {
            content.setAttributes(attributes(run), range: NSRange(location: run.location, length: run.length))
        }
        return try content.data(
            from: NSRange(location: 0, length: content.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }
    func decode(_ bytes: Data) throws -> (text: String, styles: [TextStyleRun]) {
        guard bytes.starts(with: Data("{\\rtf".utf8)), bytes.count <= LocalFileSystem.maximumBytes else {
            throw NoteStore.Failure.invalid
        }
        let content = try NSAttributedString(
            data: bytes, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        var result: [TextStyleRun] = []
        var supported = true
        content.enumerateAttributes(in: NSRange(location: 0, length: content.length)) { attrs, range, _ in
            if attrs[.attachment] != nil {
                supported = false
                return
            }
            let font = attrs[.font] as? NSFont ?? .systemFont(ofSize: 16)
            let traits = NSFontManager.shared.traits(of: font)
            let raw = font.pointSize
            guard raw.isFinite, raw >= 16, raw <= 44, raw.rounded() == raw else {
                supported = false
                return
            }
            let size = Int(raw)
            let next = TextStyleRun(
                location: range.location, length: range.length, bold: traits.contains(.boldFontMask),
                italic: traits.contains(.italicFontMask), underline: (attrs[.underlineStyle] as? Int ?? 0) != 0,
                pointSize: size == 16 ? nil : size)
            guard !next.isPlain else { return }
            if let last = result.last, last.location + last.length == next.location, last.bold == next.bold,
                last.italic == next.italic, last.underline == next.underline, last.pointSize == next.pointSize
            {
                result[result.count - 1] = TextStyleRun(
                    location: last.location, length: last.length + next.length, bold: last.bold, italic: last.italic,
                    underline: last.underline, pointSize: last.pointSize)
            } else {
                result.append(next)
            }
        }
        guard supported, Note.validStyles(result, in: content.string) else { throw NoteStore.Failure.invalid }
        return (content.string, result)
    }
}
