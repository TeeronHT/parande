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
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    init(_ chrome: UInt32, _ navigation: UInt32, _ paper: UInt32,
         _ strip: UInt32, _ selection: UInt32, _ accent: UInt32) {
        self.chrome = Self.color(chrome); self.navigation = Self.color(navigation)
        self.paper = Self.color(paper); self.strip = Self.color(strip)
        self.selection = Self.color(selection); self.accent = Self.color(accent)
    }
}

enum NotebookTheme: String, CaseIterable {
    case violet = "Violet", graphite = "Graphite", ocean = "Ocean", forest = "Forest"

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
        tabScroll.drawsBackground = true; tabScroll.backgroundColor = palette.chrome
        gutter.currentColor = palette.accent
        tabSignature = []
        refreshTabs()
        trashButton.contentTintColor = showingTrash ? palette.accent : .secondaryLabelColor
        for scroll in [sidebar] {
            scroll.drawsBackground = true; scroll.backgroundColor = palette.navigation
        }
        table.backgroundColor = palette.navigation
        writing.drawsBackground = true; writing.backgroundColor = palette.paper
        editor.backgroundColor = palette.paper
        editor.insertionPointColor = palette.accent
        editor.selectedTextAttributes = [.backgroundColor: palette.selection, .foregroundColor: NSColor.textColor]
        updateFocusGlyph()
        // Change only row decoration; do not reload the editor or its undo state.
        for list in [table] {
            list.enumerateAvailableRowViews { row, _ in
                if let row = row as? NotebookRowView {
                    row.selectionColor = palette.selection; row.needsDisplay = true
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

    func updateFocusGlyph() {
        focusButton.image = symbolImage(focused ? "plus" : "minus", size: 12, weight: .semibold)
        focusButton.title = focused ? "+" : "−"
        focusButton.imagePosition = focusButton.image == nil ? .noImage : .imageOnly
        focusButton.contentTintColor = theme.palette.accent
        focusButton.toolTip = focused ? "Show folders and notes" : "Hide folders and notes"
        focusButton.setAccessibilityLabel(focusButton.toolTip ?? "Toggle navigation")
    }

    @objc func changeTheme(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let selected = NotebookTheme(rawValue: name) else { return }
        theme = selected
        UserDefaults.standard.set(name, forKey: themeKey)
        applyTheme()
    }

    func makeThemeMenu() -> NSMenu {
        let menu = NSMenu(title: "Theme")
        for theme in NotebookTheme.allCases {
            let item = menu.addItem(withTitle: theme.rawValue, action: #selector(changeTheme(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = theme.rawValue
        }
        return menu
    }
}
