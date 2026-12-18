import AppKit
import QuartzCore

// The palette affects the window, navigation, editor and selections, not note data.
struct NotebookPalette {
    let chrome: NSColor
    let navigation: NSColor
    let paper: NSColor
    let strip: NSColor
    let selection: NSColor
    let accent: NSColor

    static func color(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    init(
        _ chrome: UInt32, _ navigation: UInt32, _ paper: UInt32,
        _ strip: UInt32, _ selection: UInt32, _ accent: UInt32
    ) {
        self.chrome = Self.color(chrome)
        self.navigation = Self.color(navigation)
        self.paper = Self.color(paper)
        self.strip = Self.color(strip)
        self.selection = Self.color(selection)
        self.accent = Self.color(accent)
    }
}

enum NotebookTheme: String, CaseIterable {
    case violet = "Violet"
    case graphite = "Graphite"
    case ocean = "Ocean"
    case forest = "Forest"

    var palette: NotebookPalette {
        switch self {
        case .violet: return NotebookPalette(0x30283D, 0x272132, 0x211C2B, 0x533C71, 0x594375, 0xD8C5F5)
        case .graphite: return NotebookPalette(0x181818, 0x181818, 0x1F1F1F, 0x303030, 0x37373D, 0xD4D4D4)
        case .ocean: return NotebookPalette(0x243343, 0x202D3B, 0x19232F, 0x31536F, 0x3D5874, 0xBEDDF5)
        case .forest: return NotebookPalette(0x29382F, 0x222F28, 0x1B2820, 0x3B5945, 0x42644E, 0xC5E4CC)
        }
    }
}

@MainActor
extension MainWindow {
    func paint(_ view: NSView, _ color: NSColor) {
        if !view.wantsLayer { view.wantsLayer = true }
        if view.layer?.backgroundColor != color.cgColor { view.layer?.backgroundColor = color.cgColor }
    }

    func applyTheme() {
        let palette = theme.palette
        window.backgroundColor = palette.chrome
        if let root = window.contentView { paint(root, palette.chrome) }
        paint(activityRail, palette.chrome)
        paint(railSelection, palette.accent)
        paint(railRule, palette.strip)
        paint(searchRule, palette.strip)
        findButton.contentTintColor = .secondaryLabelColor
        paint(navigationBar, palette.navigation)
        paint(navigationBackground, palette.navigation)
        paint(vertical, palette.strip)
        paint(toolbarRule, palette.strip)
        paint(headerRule, palette.strip)
        paint(footerRule, palette.strip)
        paint(statusRule, palette.strip)
        paint(statusBar, palette.chrome)
        paint(gutter, palette.paper)
        paint(tabDocument, palette.chrome)
        tabScroll.drawsBackground = true
        tabScroll.backgroundColor = palette.chrome
        gutter.currentColor = palette.accent
        tabSignature = []
        refreshTabs()
        trashButton.contentTintColor = showingTrash ? palette.accent : .secondaryLabelColor
        for scroll in [sidebar] {
            scroll.drawsBackground = true
            scroll.backgroundColor = palette.navigation
        }
        table.backgroundColor = palette.navigation
        writing.drawsBackground = true
        writing.backgroundColor = palette.paper
        updateEditorColors()
        updateFocusGlyph()
        // Change only row decoration; do not reload the editor or its undo state.
        for list in [table] {
            list.enumerateAvailableRowViews { row, _ in
                if let row = row as? NotebookRowView {
                    row.selectionColor = palette.selection
                    row.needsDisplay = true
                }
            }
        }
        for index in 0..<table.numberOfRows {
            guard let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) else { continue }
            for guide in cell.subviews where guide.identifier?.rawValue == "indentGuide" {
                paint(guide, palette.strip.withAlphaComponent(0.75))
            }
        }
    }

    func symbolImage(_ name: String, size: CGFloat = 14, weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    func fileGlyph(_ url: URL) -> (NSImage?, NSColor) {
        let ext = url.pathExtension.lowercased()
        let name: String
        let color: NSColor
        switch ext {
        case "swift":
            name = "swift"
            color = NotebookPalette.color(0xE89A65)
        case "py", "js", "ts", "c", "cpp", "h", "hpp", "rs", "go", "java":
            name = "chevron.left.forwardslash.chevron.right"
            color = NotebookPalette.color(0xA0B8D3)
        case "json", "yaml", "yml", "toml", "plist":
            name = "curlybraces"
            color = NotebookPalette.color(0xD6B875)
        case "md":
            name = "doc.richtext"
            color = NotebookPalette.color(0x8CB6CC)
        default:
            name = "doc"
            color = .secondaryLabelColor
        }
        return (symbolImage(name, size: 13, weight: .regular) ?? symbolImage("doc", size: 13), color)
    }

    func updateFocusGlyph() {
        focusButton.image = symbolImage("doc.on.doc", size: 22, weight: .regular)
        focusButton.title = focused ? "+" : "−"
        focusButton.imagePosition = focusButton.image == nil ? .noImage : .imageOnly
        focusButton.contentTintColor = focused ? .secondaryLabelColor : theme.palette.accent
        focusButton.toolTip = focused ? "Show folders and notes" : "Hide folders and notes"
        focusButton.setAccessibilityLabel(focusButton.toolTip ?? "Toggle navigation")
    }

    @objc func changeTheme(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let selected = NotebookTheme(rawValue: name) else {
            return
        }
        theme = selected
        UserDefaults.standard.set(name, forKey: themeKey)
        applyTheme()
    }

    func makeThemeMenu() -> NSMenu {
        let menu = NSMenu(title: "Theme")
        for theme in NotebookTheme.allCases {
            let item = menu.addItem(withTitle: theme.rawValue, action: #selector(changeTheme(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = theme.rawValue
        }
        return menu
    }
}
