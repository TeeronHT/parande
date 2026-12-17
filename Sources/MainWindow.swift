import AppKit
import QuartzCore

// Keep pasted content within the supported formatting model (no attachments,
// arbitrary fonts, colors or sizes). Rich formatting can be applied in Yadegar.
@MainActor
private final class NoteTextView: NSTextView {
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}

// The palette affects the window, navigation, editor and selections, not note data.
private struct NotebookPalette {
    let chrome: NSColor
    let navigation: NSColor
    let paper: NSColor
    let strip: NSColor
    let selection: NSColor
    let accent: NSColor

    private static func color(_ hex: UInt32) -> NSColor {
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

private enum NotebookTheme: String, CaseIterable {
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
private final class NotebookRowView: NSTableRowView {
    var selectionColor: NSColor = .selectedContentBackgroundColor

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        selectionColor.setFill()
        NSBezierPath(rect: bounds).fill()
    }
}

@MainActor
private final class ExplorerTableView: NSTableView {
    var onContextClick: ((Int) -> Void)?

    override func rightMouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        if index >= 0, let handler = onContextClick { handler(index) }
        else { super.rightMouseDown(with: event) }
    }
}

// A wider hit region than the visible one-point rule. Window coordinates
// keep dragging stable while the view itself moves with the sidebar.
@MainActor
private final class SidebarResizeHandle: NSView {
    var onBegin: (() -> Void)?
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    private var startX: CGFloat = 0

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }
    override func mouseDown(with event: NSEvent) {
        startX = event.locationInWindow.x
        onBegin?()
    }
    override func mouseDragged(with event: NSEvent) {
        onDrag?(event.locationInWindow.x - startX)
    }
    override func mouseUp(with event: NSEvent) { onEnd?() }
}

@MainActor
final class MainWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSWindowDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    let window: NSWindow
    private let store: NoteStore
    private let table = ExplorerTableView()
    private let editor = NoteTextView()
    private let search = NSSearchField()
    private let trashButton = NSButton(title: "Trash", target: nil, action: nil)
    private let footerRule = NSView()
    private let emptyTrashButton = NSButton(title: "Empty Trash…", target: nil, action: nil)
    private let navigationBar = NSView()
    private let navigationBackground = NSView()
    private let toolbarRule = NSView()
    private let headerRule = NSView()
    private var theme = NotebookTheme.graphite
    private let themeKey = "notebookTheme"
    private var saveFailed = false
    private var autosaveTimer: Timer?    
    private let sidebar = NSScrollView()
    private let writing = NSScrollView()
    private let gutter = LineNumberGutter()
    private let tabScroll = NSScrollView()
    private let tabDocument = NSView()
    private let statusBar = NSView()
    private let statusRule = NSView()
    private let workspaceLabel = NSTextField(labelWithString: "Local workspace")
    private let positionLabel = NSTextField(labelWithString: "")
    private var lineIndex = EditorLineIndex()
    private var openTabs: [UUID] = []
    private var tabSignature: [String] = []
    private let statusHeight: CGFloat = 23
    private var lineNumbers = UserDefaults.standard.object(forKey: "editorLineNumbers") as? Bool ?? true
    private var monospaced = UserDefaults.standard.object(forKey: "noteMonospaced") as? Bool ?? false
    private var currentKind: DocumentKind = .note
    private var isTextFile: Bool { currentKind == .plainText }
    private let codeFontSize: CGFloat = 15
    private let vertical = NSView()
    private let status = NSTextField(labelWithString: "")
    private let focusButton = NSButton(title: "−", target: nil, action: nil)
    private let folderButton = NSButton(title: "+", target: nil, action: nil)
    private var formatButtons: [NSButton] = []
    private enum Scope: Hashable { case folder(UUID), trash }
    private enum ExplorerRow: Equatable { case folder(Scope), note(UUID, Scope) }
    private var scope: Scope
    private var expanded: Set<Scope> = []
    private var rows: [ExplorerRow] = []
    private var noteTitles: [UUID: String] = [:]
    private var noteKinds: [UUID: DocumentKind] = [:]
    private var showingTrash: Bool { scope == .trash }
    private var lastFolder: Scope?
    private var lastNoteID: UUID?
    private var focused = false
    private var selectedID: UUID?
    private var loadingNote = false
    private var fontSize: CGFloat = 16
    private let fontSizeKey = "editorFontSize"
    private let sidebarResize = SidebarResizeHandle()
    private let sidebarWidthKey = "workspaceSidebarWidth"
    private let minSidebarWidth: CGFloat = 220
    private let maxSidebarWidth: CGFloat = 600
    private let minEditorWidth: CGFloat = 360
    private var preferredSidebarWidth: CGFloat = 290
    private var resizeStartWidth: CGFloat = 290
    private var sidebarWidth: CGFloat {
        let available = window.contentView?.bounds.width ?? 1000
        return min(preferredSidebarWidth, max(minSidebarWidth,
            min(maxSidebarWidth, available - minEditorWidth - ruleWidth)))
    }
    private var navigationWidth: CGFloat { sidebarWidth + ruleWidth }
    private let toolbarHeight: CGFloat = 28
    // The Explorer controls and tabs share one header and one bottom rule.
    private let workspaceHeaderHeight: CGFloat = 30
    private let collapsedHeaderWidth: CGFloat = 32
    private let footerHeight: CGFloat = 30
    private let ruleWidth: CGFloat = 1
    // Shared spacing for the explorer header, rows and Trash footer.
    private let edgeInset: CGFloat = 8
    private let controlGap: CGFloat = 6
    private let headerControlHeight: CGFloat = 24
    private let treeIndent: CGFloat = 16
    private var rowDepths: [Int] = []
    private let explorerDragType = NSPasteboard.PasteboardType("org.yadegar.workspace-item")
    private enum DragItem { case folder(UUID), document(UUID) }
    private struct DropTarget { let item: DragItem; let parentID: UUID? }
    private enum Format { case bold, italic, underline }

    init(store: NoteStore) {
        self.store = store
        scope = .folder(store.defaultFolderID)
        expanded = [.folder(store.defaultFolderID)]
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Yadegar"
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        let savedSize = UserDefaults.standard.double(forKey: fontSizeKey)
        if savedSize >= 16 && savedSize <= 44 { fontSize = CGFloat(savedSize) }
        if let value = UserDefaults.standard.string(forKey: themeKey),
           let storedTheme = NotebookTheme(rawValue: value) { theme = storedTheme }
        let savedWidth = UserDefaults.standard.double(forKey: sidebarWidthKey)
        if savedWidth.isFinite && savedWidth >= minSidebarWidth && savedWidth <= maxSidebarWidth {
            preferredSidebarWidth = CGFloat(savedWidth)
        }
        buildInterface()
        applyTheme()
        window.contentMinSize = NSSize(width: 850, height: 400)
        window.setContentSize(NSSize(width: 1000, height: 650))
        window.center()
        refreshNotes(preferredID: store.notes.first(where: { $0.folderID == store.defaultFolderID })?.id)
        window.makeFirstResponder(editor)
    }

    private func button(_ title: String, _ action: Selector, hint: String? = nil) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        style(button, hint: hint)
        return button
    }

    private func style(_ button: NSButton, hint: String? = nil) {
        button.bezelStyle = .inline
        button.isBordered = false
        button.font = .systemFont(ofSize: 13)
        if let hint = hint { button.toolTip = hint; button.setAccessibilityLabel(hint) }
    }

    private func buildInterface() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 650))
        root.autoresizesSubviews = true
        window.contentView = root
        let newButton = button("+", #selector(showDocumentMenu(_:)), hint: "New note or text file")
        newButton.image = symbolImage("plus", size: 14, weight: .medium)
        newButton.imagePosition = newButton.image == nil ? .noImage : .imageOnly
        let smaller = button("A−", #selector(smallerText(_:)), hint: "Decrease text size")
        let larger = button("A+", #selector(largerText(_:)), hint: "Increase text size")
        let bold = button("B", #selector(boldText(_:)), hint: "Bold")
        bold.font = .boldSystemFont(ofSize: 14)
        let italic = button("I", #selector(italicText(_:)), hint: "Italic")
        italic.font = NSFontManager.shared.convert(.systemFont(ofSize: 14), toHaveTrait: .italicFontMask)
        let underline = button("U", #selector(underlineText(_:)), hint: "Underline")
        underline.attributedTitle = NSAttributedString(string: "U", attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue])
        formatButtons = [smaller, larger, bold, italic, underline]
        focusButton.target = self; focusButton.action = #selector(toggleFocus(_:))
        style(focusButton)
        focusButton.font = .systemFont(ofSize: 15, weight: .semibold)
        focusButton.toolTip = "Hide folders and notes"
        focusButton.setAccessibilityLabel("Hide folders and notes")
        folderButton.target = self; folderButton.action = #selector(showFolderMenu(_:)); style(folderButton, hint: "New folder or subfolder")
        folderButton.title = "+"
        folderButton.image = symbolImage("folder.badge.plus", size: 14)
        folderButton.imagePosition = folderButton.image == nil ? .noImage : .imageOnly
        folderButton.contentTintColor = .labelColor
        status.stringValue = "Saved"
        status.font = .systemFont(ofSize: 13)
        status.textColor = .secondaryLabelColor
        status.alignment = .right
        status.lineBreakMode = .byTruncatingTail

        trashButton.target = self; trashButton.action = #selector(toggleTrash(_:))
        style(trashButton, hint: "Show Trash")
        trashButton.imagePosition = .imageOnly
        emptyTrashButton.target = self; emptyTrashButton.action = #selector(emptyTrash(_:))
        style(emptyTrashButton, hint: "Permanently delete all notes in Trash")
        search.placeholderString = "Search notes"
        search.font = .systemFont(ofSize: 13)
        search.focusRingType = .none
        search.bezelStyle = .squareBezel
        search.sendsSearchStringImmediately = true
        search.delegate = self; search.target = self; search.action = #selector(searchChanged(_:))
        sidebar.hasVerticalScroller = true; sidebar.autohidesScrollers = true
        sidebar.borderType = .noBorder
        sidebar.documentView = table
        table.headerView = nil; table.rowHeight = 26
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.style = .plain
        table.setAccessibilityLabel("Folders and notes")
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .controlBackgroundColor
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self; table.delegate = self
        table.target = self; table.doubleAction = #selector(showExplorerMenu(_:))
        table.onContextClick = { [weak self] row in self?.openExplorerMenu(at: row) }
        table.registerForDraggedTypes([explorerDragType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        sidebarResize.setAccessibilityLabel("Resize Explorer")
        sidebarResize.onBegin = { [weak self] in
            guard let self = self else { return }
            self.resizeStartWidth = self.sidebarWidth
        }
        sidebarResize.onDrag = { [weak self] delta in
            guard let self = self, let root = self.window.contentView else { return }
            let maximum = max(self.minSidebarWidth, min(self.maxSidebarWidth,
                root.bounds.width - self.minEditorWidth - self.ruleWidth))
            self.preferredSidebarWidth = min(maximum, max(self.minSidebarWidth, self.resizeStartWidth + delta))
            self.layoutBody()
        }
        sidebarResize.onEnd = { [weak self] in
            guard let self = self else { return }
            UserDefaults.standard.set(Double(self.preferredSidebarWidth), forKey: self.sidebarWidthKey)
        }

        writing.hasVerticalScroller = true; writing.autohidesScrollers = true
        writing.borderType = .noBorder; writing.documentView = editor
        editor.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 12, height: 16)
        editor.isRichText = true; editor.importsGraphics = false; editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = baseFont(); editor.textColor = .textColor
        editor.backgroundColor = .textBackgroundColor
        editor.defaultParagraphStyle = naturalParagraph()
        editor.typingAttributes = attributes()
        editor.delegate = self
        gutter.editor = editor
        gutter.setAccessibilityLabel("Line numbers")
        writing.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(editorScrolled(_:)),
            name: NSView.boundsDidChangeNotification, object: writing.contentView)
        tabScroll.borderType = .noBorder
        tabScroll.hasHorizontalScroller = true
        tabScroll.autohidesScrollers = true
        tabScroll.scrollerStyle = .overlay
        tabScroll.documentView = tabDocument
        for label in [workspaceLabel, positionLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = .secondaryLabelColor
            statusBar.addSubview(label)
        }
        positionLabel.alignment = .right

        let height = root.bounds.height, width = root.bounds.width
        // A single add glyph, with the editing controls anchored to the right.
        let buttonY = height - toolbarHeight + (toolbarHeight - headerControlHeight) / 2
        newButton.frame = NSRect(x: edgeInset, y: buttonY, width: 24, height: 24)
        newButton.autoresizingMask = [.maxXMargin, .minYMargin]
        var rightEdge = width - edgeInset
        for (control, w) in [(underline, CGFloat(28)), (italic, 28), (bold, 28), (larger, 36), (smaller, 36)] {
            control.frame = NSRect(x: rightEdge - w, y: buttonY, width: w, height: 24)
            control.autoresizingMask = [.minXMargin, .minYMargin]
            rightEdge -= w + controlGap
        }
        status.autoresizingMask = []
        navigationBar.autoresizingMask = []
        navigationBackground.autoresizingMask = []
        for view in [folderButton, search, focusButton] as [NSView] {
            view.autoresizingMask = []
            navigationBar.addSubview(view)
        }
        for view in [sidebar, vertical, writing, trashButton, emptyTrashButton, footerRule, toolbarRule, headerRule] as [NSView] {
            // Body frames are managed together, so the Trash footer and focus mode
            // cannot compete with the native autoresizing masks.
            view.autoresizingMask = []
        }
        let views: [NSView] = [newButton as NSView] + formatButtons.map { $0 as NSView }
            + [status, navigationBackground, sidebar, writing, gutter, tabScroll, statusBar, statusRule, vertical, navigationBar, trashButton, emptyTrashButton, footerRule, headerRule, toolbarRule, sidebarResize]
        for view in views { view.translatesAutoresizingMaskIntoConstraints = true; root.addSubview(view) }
        layoutBody()
        table.frame = NSRect(origin: .zero, size: sidebar.contentSize)
        table.autoresizingMask = [.width]; column.width = sidebar.contentSize.width
        editor.frame = NSRect(origin: .zero, size: writing.contentSize)
    }

    private func layoutBody() {
        guard let root = window.contentView else { return }
        let width = root.bounds.width
        let toolbarBottom = root.bounds.height - toolbarHeight
        let headerBottom = toolbarBottom - workspaceHeaderHeight - ruleWidth
        let headerY = headerBottom + ruleWidth
        let bottom = statusHeight
        let footerTop = bottom + footerHeight
        let controlY = (workspaceHeaderHeight - headerControlHeight) / 2
        let headerWidth = focused ? collapsedHeaderWidth : sidebarWidth
        let tabX = headerWidth + ruleWidth
        let editorX: CGFloat = focused ? 0 : navigationWidth
        let editorWidth = max(0, width - editorX)
        func place(_ view: NSView, _ rect: NSRect) {
            if view.frame != rect { view.frame = rect }
        }

        let statusWidth: CGFloat = 158
        let labelHeight = ceil(status.intrinsicContentSize.height)

        let statusRight = formatButtons.first.map {
            !$0.isHidden
                ? $0.frame.minX - controlGap
                : width - edgeInset
        } ?? width - edgeInset

        place(status, NSRect(
            x: statusRight - statusWidth,
            y: toolbarBottom + (toolbarHeight - labelHeight) / 2,
            width: statusWidth,
            height: labelHeight
        ))

        // Continuous horizontal rules are drawn once, across the whole window.
        // Both headers occupy the exact same vertical interval, even in focus mode.
        place(toolbarRule, NSRect(x: 0, y: toolbarBottom, width: width, height: ruleWidth))
        place(headerRule, NSRect(x: 0, y: headerBottom, width: width, height: ruleWidth))
        place(navigationBackground, NSRect(x: 0, y: bottom, width: sidebarWidth,
                                          height: max(0, toolbarBottom - bottom)))
        navigationBackground.isHidden = focused
        place(navigationBar, NSRect(x: 0, y: headerY, width: headerWidth, height: workspaceHeaderHeight))
        paint(navigationBar, theme.palette.navigation)
        let controlWidth: CGFloat = 24
        let toggleX = sidebarWidth - edgeInset - controlWidth
        let searchX = edgeInset + controlWidth + controlGap
        let searchWidth = max(0, toggleX - controlGap - searchX)
        place(folderButton, NSRect(x: edgeInset, y: controlY, width: controlWidth, height: headerControlHeight))
        place(search, NSRect(x: searchX, y: controlY, width: searchWidth, height: headerControlHeight))
        place(focusButton, NSRect(x: focused ? (collapsedHeaderWidth - controlWidth) / 2 : toggleX,
                                  y: controlY, width: controlWidth, height: headerControlHeight))
        place(sidebar, NSRect(x: 0, y: footerTop, width: sidebarWidth,
                             height: max(0, headerBottom - footerTop)))
        // With the sidebar hidden, only a short divider remains beside the restore button.
        let dividerBottom = focused ? headerY : bottom
        place(vertical, NSRect(x: headerWidth, y: dividerBottom, width: ruleWidth,
                               height: max(0, toolbarBottom - dividerBottom)))
        place(tabScroll, NSRect(x: tabX, y: headerY, width: max(0, width - tabX), height: workspaceHeaderHeight))
        // Do not intercept header controls or the status bar.
        place(sidebarResize, NSRect(x: sidebarWidth - 3, y: bottom, width: 7,
                                    height: max(0, headerBottom - bottom)))
        sidebarResize.isHidden = focused

        let gutterWidth: CGFloat = lineNumbers && isTextFile && selectedID != nil
            ? max(44, CGFloat(String(lineIndex.starts.count).count) * 10 + 18) : 0
        let editorHeight = max(0, headerBottom - bottom)
        place(gutter, NSRect(x: editorX, y: bottom, width: gutterWidth, height: editorHeight))
        gutter.isHidden = gutterWidth == 0
        place(writing, NSRect(x: editorX + gutterWidth, y: bottom,
                              width: max(0, editorWidth - gutterWidth), height: editorHeight))
        if isTextFile {
            let minimum = NSSize(width: writing.contentSize.width, height: 0)
            if editor.minSize != minimum { editor.minSize = minimum }
            if editor.frame.width < minimum.width { editor.setFrameSize(NSSize(width: minimum.width, height: editor.frame.height)) }
        }
        place(statusBar, NSRect(x: 0, y: 0, width: width, height: statusHeight))
        place(statusRule, NSRect(x: 0, y: statusHeight - ruleWidth, width: width, height: ruleWidth))
        workspaceLabel.frame = NSRect(x: edgeInset, y: 3, width: 190, height: 17)
        positionLabel.frame = NSRect(x: max(0, width - 320), y: 3, width: 312, height: 17)
        gutter.needsDisplay = true
        let footerY = (footerHeight - headerControlHeight) / 2
        place(footerRule, NSRect(x: 0, y: footerTop - ruleWidth, width: sidebarWidth, height: ruleWidth))
        footerRule.isHidden = focused
        place(trashButton, NSRect(x: sidebarWidth - edgeInset - controlWidth, y: bottom + footerY,
                                  width: controlWidth, height: headerControlHeight))
        place(emptyTrashButton, NSRect(x: edgeInset, y: bottom + footerY, width: 112, height: headerControlHeight))
    }

    func windowDidResize(_ notification: Notification) { layoutBody() }

    private func paint(_ view: NSView, _ color: NSColor) {
        if !view.wantsLayer { view.wantsLayer = true }
        if view.layer?.backgroundColor != color.cgColor { view.layer?.backgroundColor = color.cgColor }
    }

    private func applyTheme() {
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

    private func symbolImage(_ name: String, size: CGFloat = 14, weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    private func updateFocusGlyph() {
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

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = NotebookRowView()
        view.selectionColor = theme.palette.selection
        return view
    }

    private func naturalParagraph() -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = isTextFile ? .left : .natural
        paragraph.baseWritingDirection = isTextFile ? .leftToRight : .natural
        if isTextFile {
            let font = baseFont()
            let height = ceil(font.ascender - font.descender + font.leading) + 3
            paragraph.minimumLineHeight = height
            paragraph.maximumLineHeight = height
            paragraph.lineBreakMode = .byClipping
        }
        return paragraph
    }

    private func baseFont(bold: Bool = false) -> NSFont {
        if isTextFile { return .monospacedSystemFont(ofSize: codeFontSize, weight: .regular) }
        if monospaced { return .monospacedSystemFont(ofSize: fontSize, weight: bold ? .bold : .regular) }
        return bold ? .boldSystemFont(ofSize: fontSize) : .systemFont(ofSize: fontSize)
    }

    private func attributes(bold: Bool = false, italic: Bool = false, underline: Bool = false) -> [NSAttributedString.Key: Any] {
        var font = baseFont(bold: bold)
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return [.font: font, .foregroundColor: NSColor.textColor,
                .paragraphStyle: naturalParagraph(), .underlineStyle: underline ? NSUnderlineStyle.single.rawValue : 0]
    }

    private func traits(_ attrs: [NSAttributedString.Key: Any]) -> (Bool, Bool, Bool) {
        let font = attrs[.font] as? NSFont ?? .systemFont(ofSize: fontSize)
        let mask = NSFontManager.shared.traits(of: font)
        return (mask.contains(.boldFontMask), mask.contains(.italicFontMask), (attrs[.underlineStyle] as? Int ?? 0) != 0)
    }

    private func styledText(_ note: Note) -> NSAttributedString {
        let text = NSMutableAttributedString(string: note.text, attributes: attributes())
        for run in (isTextFile ? [] : note.styles ?? []) {
            text.addAttributes(attributes(bold: run.bold, italic: run.italic, underline: run.underline),
                range: NSRange(location: run.location, length: run.length))
        }
        return text
    }

    private func extractStyles() -> [TextStyleRun] {
        guard !isTextFile, let storage = editor.textStorage else { return [] }
        var runs: [TextStyleRun] = []
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, range, _ in
            let (b, i, u) = self.traits(attrs)
            guard b || i || u else { return }
            if let last = runs.last, last.location + last.length == range.location,
               last.bold == b, last.italic == i, last.underline == u {
                runs[runs.count - 1] = TextStyleRun(location: last.location, length: last.length + range.length, bold: b, italic: i, underline: u)
            } else { runs.append(TextStyleRun(location: range.location, length: range.length, bold: b, italic: i, underline: u)) }
        }
        return runs
    }

    private func children(of parent: Scope) -> [Note] {
        switch parent {
        case .folder(let id): return store.notes.filter { $0.folderID == id }
        case .trash: return store.trashedNotes
        }
    }

    private func title(of parent: Scope) -> String {
        switch parent {
        case .folder(let id): return store.folders.first { $0.id == id }?.name ?? ""
        case .trash: return "Trash"
        }
    }

    private func note(for id: UUID, in parent: Scope) -> Note? {
        children(of: parent).first { $0.id == id }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let cell = NSTableCellView()
        let name: String, symbol: String
        let indent: CGFloat
        // Reserve the same disclosure slot for folders and files. Every level
        // moves by one constant step; the outer padding matches the header.
        let depth = min(rowDepths[row], 10)
        let base = CGFloat(4) + CGFloat(depth) * treeIndent
        // Subtle indentation guides, behind the disclosure and label.
        for level in 0..<depth {
            let guide = NSView()
            guide.identifier = NSUserInterfaceItemIdentifier("indentGuide")
            guide.translatesAutoresizingMaskIntoConstraints = false
            paint(guide, theme.palette.strip.withAlphaComponent(0.75))
            cell.addSubview(guide)
            NSLayoutConstraint.activate([
                guide.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 11 + CGFloat(level) * treeIndent),
                guide.topAnchor.constraint(equalTo: cell.topAnchor),
                guide.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
                guide.widthAnchor.constraint(equalToConstant: 1)
            ])
        }
        switch rows[row] {
        case .folder(let parent):
            name = title(of: parent); indent = base + 16
            symbol = parent == .trash ? "trash" : "folder"
            let disclosure = NSButton(title: "", target: self, action: #selector(toggleDisclosure(_:)))
            let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let open = query.isEmpty ? expanded.contains(parent) : (parent == .trash) == showingTrash
            disclosure.image = symbolImage(open ? "chevron.down" : "chevron.right", size: 10, weight: .semibold)
            disclosure.imagePosition = .imageOnly; disclosure.isBordered = false
            disclosure.contentTintColor = .secondaryLabelColor
            disclosure.tag = row
            disclosure.setAccessibilityLabel((open ? "Collapse " : "Expand ") + name)
            disclosure.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(disclosure)
            NSLayoutConstraint.activate([
                disclosure.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: base),
                disclosure.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                disclosure.widthAnchor.constraint(equalToConstant: 16),
                disclosure.heightAnchor.constraint(equalToConstant: 26)])
        case .note(let id, _):
            name = noteTitles[id] ?? ""; symbol = noteKinds[id] == .plainText ? "doc" : "doc.text"; indent = base + 16
        }
        let image = NSImageView()
        image.image = symbolImage(symbol, size: 14, weight: .regular)
        image.imageScaling = .scaleProportionallyDown
        image.contentTintColor = .secondaryLabelColor
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: 14); label.lineBreakMode = .byTruncatingTail
        for view in [image, label] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(view) }
        cell.textField = label
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: indent),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 16), image.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: controlGap),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -edgeInset),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }

    private func expandPath(_ target: Scope) {
        expanded.insert(target)
        if case .folder(let id) = target {
            for folder in store.folderPath(id: id) { expanded.insert(.folder(folder.id)) }
        }
    }

    private func isInside(_ target: Scope, ancestor: Scope) -> Bool {
        if target == ancestor { return true }
        guard case .folder(let id) = target, case .folder(let parentID) = ancestor else { return false }
        return store.folderPath(id: id).contains { $0.id == parentID }
    }

    @objc private func toggleDisclosure(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag), case .folder(let parent) = rows[sender.tag], saveNotes() else { return }
        // Search temporarily expands matching groups. Leave search to collapse one.
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let wasOpen = query.isEmpty ? expanded.contains(parent) : (parent == .trash) == showingTrash
        search.stringValue = ""
        if wasOpen {
            expanded.remove(parent)
            if isInside(scope, ancestor: parent) { scope = parent; clearEditor() }
        } else { expandPath(parent) }
        refreshNotes(preferredID: selectedID)
    }

    @objc private func showExplorerMenu(_ sender: Any?) {
        openExplorerMenu(at: table.clickedRow)
    }

    private func openExplorerMenu(at index: Int) {
        guard rows.indices.contains(index), saveNotes() else { return }
        let item = rows[index]
        // Resolve the clicked identity before selection can expand/reload the tree.
        if table.selectedRow != index {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
        }
        switch item {
        case .folder(.folder(let id)):
            guard scope == .folder(id), selectedID == nil else { return }
            add("New Note", #selector(newNote(_:)))
            add("New Text File…", #selector(newTextFile(_:)))
            add("New Subfolder…", #selector(newSubfolder(_:)))
            menu.addItem(.separator())
            add("Rename…", #selector(renameFolder(_:)))
            if id != store.defaultFolderID {
                add("Move Folder…", #selector(moveFolder(_:)))
                menu.addItem(.separator())
                add("Delete Folder…", #selector(deleteFolder(_:)))
            }
        case .folder(.trash): return
        case .note(let id, let parent):
            guard selectedID == id, scope == parent else { return }
            if parent == .trash {
                add("Restore", #selector(changeTrashState(_:)))
                add("Delete Permanently…", #selector(deletePermanently(_:)))
            } else {
                add("Rename…", #selector(renameNote(_:)))
                add("Move to Folder…", #selector(moveNote(_:)))
                menu.addItem(.separator())
                add("Move to Trash", #selector(changeTrashState(_:)))
            }
        }
        guard let currentRow = rows.firstIndex(of: item) else { return }
        let rect = table.rect(ofRow: currentRow)
        menu.popUp(positioning: nil, at: NSPoint(x: 24, y: rect.maxY), in: table)
    }

    @objc func toggleTrash(_ sender: Any?) {
        guard saveNotes() else { return }
        if focused { toggleFocus(nil) }
        let wasTrash = showingTrash
        if !wasTrash { lastFolder = scope; lastNoteID = selectedID }
        clearEditor()
        search.stringValue = ""
        if wasTrash {
            scope = lastFolder ?? .folder(store.defaultFolderID)
            expandPath(scope)
            refreshNotes(preferredID: lastNoteID)
        } else {
            scope = .trash
            refreshNotes(preferredID: nil)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !loadingNote else { return }
        let row = table.selectedRow
        guard saveNotes() else { refreshNotes(preferredID: selectedID); return }
        guard rows.indices.contains(row) else { clearEditor(); return }
        switch rows[row] {
        case .folder(let parent):
            if (parent == .trash) != showingTrash { search.stringValue = "" }
            scope = parent
            expandPath(parent)
            clearEditor()
            refreshNotes(preferredID: nil)
        case .note(let id, let parent):
            scope = parent
            expandPath(parent)
            loadNote(id, in: parent)
        }
    }

    private func loadNote(_ id: UUID, in parent: Scope) {
        guard let note = note(for: id, in: parent) else { clearEditor(); return }
        guard selectedID != note.id else { updateControls(); return }
        loadingNote = true
        selectedID = note.id
        configureEditor(for: note.documentKind)
        if parent != .trash && !openTabs.contains(id) { openTabs.append(id) }
        editor.isEditable = parent != .trash
        editor.textStorage?.setAttributedString(styledText(note))
        editor.undoManager?.removeAllActions()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.typingAttributes = attributes()
        editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
        loadingNote = false
        rebuildLineIndex()
        updateControls()
    }

    private func clearEditor() {
        loadingNote = true; selectedID = nil
        configureEditor(for: .note)
        editor.string = ""; editor.undoManager?.removeAllActions(); editor.isEditable = false
        editor.typingAttributes = attributes()
        loadingNote = false; rebuildLineIndex(); updateControls()
    }

    private func refreshNotes(preferredID: UUID?, keepEditedMatch: Bool = false) {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let active = store.notes
        let trash = store.trashedNotes
        let groups = Dictionary(grouping: active, by: \.folderID)
        let folders = store.folders
        let subfolders = Dictionary(grouping: folders, by: \.parentID)
        noteTitles = Dictionary(uniqueKeysWithValues: (active + trash).map { ($0.id, $0.title) })
        noteKinds = Dictionary(uniqueKeysWithValues: (active + trash).map { ($0.id, $0.documentKind) })
        var next: [ExplorerRow] = []
        var depths: [Int] = []
        func append(_ row: ExplorerRow, depth: Int) { next.append(row); depths.append(depth) }
        func matches(_ note: Note) -> Bool {
            query.isEmpty || note.text.localizedCaseInsensitiveContains(query) || note.title.localizedCaseInsensitiveContains(query)
                || (keepEditedMatch && note.id == preferredID)
        }
        // Search keeps ancestor folders visible and temporarily expands the tree.
        var roots = subfolders[nil] ?? []
        if let index = roots.firstIndex(where: { $0.id == store.defaultFolderID }) {
            let first = roots.remove(at: index)
            roots.insert(first, at: 0)
        }
        enum Pending { case folder(Folder, Int), note(Note, Scope, Int) }
        var stack: [Pending] = roots.reversed().map { .folder($0, 0) }
        while !showingTrash, let entry = stack.popLast() {
            switch entry {
            case .folder(let folder, let depth):
                let parent = Scope.folder(folder.id)
                append(.folder(parent), depth: depth)
                if expanded.contains(parent) || (!query.isEmpty && !showingTrash) {
                    for note in (groups[folder.id] ?? []).filter({ matches($0) }).reversed() {
                        if query.isEmpty || !showingTrash { stack.append(.note(note, parent, depth + 1)) }
                    }
                    for child in (subfolders[folder.id] ?? []).reversed() { stack.append(.folder(child, depth + 1)) }
                }
            case .note(let note, let parent, let depth): append(.note(note.id, parent), depth: depth)
            }
        }
        if showingTrash {
            for note in trash.filter({ matches($0) }) { append(.note(note.id, .trash), depth: 0) }
        }
        let unchanged = rows == next && rowDepths == depths
        rows = next
        rowDepths = depths
        loadingNote = true
        if unchanged {
            for (index, item) in rows.enumerated() {
                let label = (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? NSTableCellView)?.textField
                switch item {
                case .folder(let parent): label?.stringValue = title(of: parent)
                case .note(let id, _): label?.stringValue = noteTitles[id] ?? ""
                }
            }
            // Update disclosure indicators even for empty folders.
            for (index, item) in rows.enumerated() {
                guard case .folder(let parent) = item,
                      let view = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? NSTableCellView,
                      let button = view.subviews.compactMap({ $0 as? NSButton }).first else { continue }
                let open = query.isEmpty ? expanded.contains(parent) : (parent == .trash) == showingTrash
                button.image = symbolImage(open ? "chevron.down" : "chevron.right", size: 10, weight: .semibold)
                button.setAccessibilityLabel((open ? "Collapse " : "Expand ") + title(of: parent))
            }
        } else { table.reloadData() }
        if let id = preferredID, let index = rows.firstIndex(where: { if case .note(let value, _) = $0 { return value == id }; return false }),
           case .note(_, let parent) = rows[index] {
            scope = parent
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            if !unchanged { table.scrollRowToVisible(index) }
            loadingNote = false
            loadNote(id, in: parent)
        } else {
            if let index = rows.firstIndex(of: .folder(scope)) {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            } else { table.deselectAll(nil) }
            loadingNote = false
            clearEditor()
        }
        updateControls()
    }

    // One editor; its presentation changes with the persistent document kind.
    private func configureEditor(for kind: DocumentKind) {
        currentKind = kind
        editor.isRichText = !isTextFile
        writing.hasHorizontalScroller = isTextFile
        editor.isHorizontallyResizable = isTextFile
        editor.autoresizingMask = isTextFile ? [] : [.width]
        editor.textContainer?.widthTracksTextView = !isTextFile
        editor.minSize = NSSize(width: writing.contentSize.width, height: 0)
        editor.frame = NSRect(origin: .zero, size: writing.contentSize)
        editor.textContainer?.containerSize = NSSize(
            width: isTextFile ? CGFloat.greatestFiniteMagnitude : writing.contentSize.width,
            height: CGFloat.greatestFiniteMagnitude)
        editor.defaultParagraphStyle = naturalParagraph()
        editor.font = baseFont()
        editor.typingAttributes = attributes()
        writing.contentView.scroll(to: .zero)
        writing.reflectScrolledClipView(writing.contentView)
    }

    @objc private func showDocumentMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (title, action) in [("New Note", #selector(newNote(_:))), ("New Text File…", #selector(newTextFile(_:))), ("Import Text File…", #selector(importTextFile(_:)))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 2), in: sender)
    }

    @objc func newTextFile(_ sender: Any?) {
        guard saveNotes(), let name = prompt(title: "New Text File", detail: "Enter a filename, such as script.py or README.md.", initial: "Untitled.txt") else { return }
        createTextFile(name: name, text: "")
    }

    private func createTextFile(name: String, text: String) {
        if showingTrash { scope = .folder(store.defaultFolderID) }
        guard case .folder(let folderID) = scope else { return }
        do {
            let id = try store.createTextFile(name: name, text: text, folderID: folderID)
            expandPath(scope); search.stringValue = ""
            refreshNotes(preferredID: id)
            window.makeFirstResponder(editor)
        } catch { show(error) }
    }

    @objc func importTextFile(_ sender: Any?) {
        guard saveNotes() else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false; panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.message = "Import a UTF-8 text file as an independent workspace copy."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            createTextFile(name: url.lastPathComponent, text: text)
        } catch { show(error) }
    }

    @objc func exportTextFile(_ sender: Any?) {
        guard isTextFile, !showingTrash, let id = selectedID, saveNotes(),
              let file = store.notes.first(where: { $0.id == id }) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.title
        panel.message = "Export an independent UTF-8 copy."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(file.text.utf8).write(to: url, options: .atomic) } catch { show(error) }
    }

    @objc func newNote(_ sender: Any?) {
        guard saveNotes() else { return }
        if showingTrash { scope = .folder(store.defaultFolderID) }
        guard case .folder(let folderID) = scope else { return }
        expandPath(scope)
        let id = store.createNote(folderID: folderID)
        search.stringValue = ""
        refreshNotes(preferredID: id)
        _ = saveNotes(); window.makeFirstResponder(editor)
    }

    func textDidChange(_ notification: Notification) {
        guard !loadingNote, !showingTrash, selectedID != nil else { return }

        status.stringValue = "Saving…"
        status.textColor = .secondaryLabelColor
        status.toolTip = nil
        status.isHidden = false

        normalizeDisplayFonts()
        rebuildLineIndex()

        if autosaveTimer == nil {
            autosaveTimer = Timer.scheduledTimer(
                timeInterval: 0.25,
                target: self,
                selector: #selector(flushAutosave(_:)),
                userInfo: nil,
                repeats: false
            )
        }
    }

    @objc private func flushAutosave(_ timer: Timer) {
        guard autosaveTimer === timer else { return }
        saveAction(nil)
    }

    private func updateControls() {
        trashButton.isHidden = focused
        trashButton.title = showingTrash ? "Back" : "Trash"
        trashButton.image = symbolImage(showingTrash ? "trash.fill" : "trash", size: 14)
        trashButton.imagePosition = trashButton.image == nil ? .noImage : .imageOnly
        trashButton.contentTintColor = showingTrash ? theme.palette.accent : .secondaryLabelColor
        trashButton.toolTip = showingTrash ? "Back to folders" : "Show Trash"
        trashButton.setAccessibilityLabel(trashButton.toolTip ?? "Trash")
        emptyTrashButton.isHidden = !showingTrash || focused
        emptyTrashButton.isEnabled = !store.trashedNotes.isEmpty
        search.placeholderString = showingTrash ? "Search trash" : "Search notes"
        let editing = selectedID != nil && !showingTrash
        for button in formatButtons { button.isHidden = !editing || isTextFile; button.isEnabled = editing && !isTextFile }
        status.isHidden = !editing && !saveFailed
        gutter.active = isTextFile && selectedID != nil
        refreshTabs()
        updatePosition()
        layoutBody()
    }

    @objc func changeTrashState(_ sender: Any?) {
        guard let id = selectedID, saveNotes() else { return }
        do {
            let wasTrash = showingTrash
            if wasTrash { try store.restore(id: id) } else { try store.moveToTrash(id: id) }
            search.stringValue = ""
            clearEditor()
            if wasTrash, let folder = store.notes.first(where: { $0.id == id })?.folderID {
                scope = .folder(folder); expandPath(scope)
                refreshNotes(preferredID: id)
            } else { refreshNotes(preferredID: nil) }
            _ = saveNotes()
        } catch { show(error) }
    }

    @objc func deletePermanently(_ sender: Any?) {
        guard showingTrash, let id = selectedID else { return }
        purge([id])
    }

    @objc func emptyTrash(_ sender: Any?) {
        purge(Set(store.trashedNotes.map(\.id)))
    }

    private func purge(_ ids: Set<UUID>) {
        guard !ids.isEmpty, saveNotes() else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = ids.count == 1 ? "Permanently delete this note?" : "Permanently delete \(ids.count) notes?"
        alert.informativeText = "These notes and their revisions in Yadegar’s local backups will be removed. This cannot be undone. External copies are not affected."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete Permanently")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do {
            try store.purgeTrash(ids: ids)
            clearEditor()
            refreshNotes(preferredID: nil)
            _ = saveNotes()
        } catch { show(error) }
    }

    private func prompt(title: String, detail: String = "", initial: String = "") -> String? {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = initial; alert.accessoryView = field
        alert.addButton(withTitle: "Save"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    @objc private func showFolderMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let root = menu.addItem(withTitle: "New Folder…", action: #selector(newFolder(_:)), keyEquivalent: "")
        root.target = self
        let child = menu.addItem(withTitle: "New Subfolder…", action: #selector(newSubfolder(_:)), keyEquivalent: "")
        child.target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 2), in: sender)
    }

    @objc func newFolder(_ sender: Any?) { createFolder(parentID: nil) }

    @objc func newSubfolder(_ sender: Any?) {
        guard case .folder(let id) = scope else { return }
        createFolder(parentID: id)
    }

    private func createFolder(parentID: UUID?) {
        let detail = parentID.map { "Inside " + store.folderPath(id: $0).map(\.name).joined(separator: " / ") } ?? "At the top level"
        guard saveNotes(), let name = prompt(title: parentID == nil ? "New Folder" : "New Subfolder", detail: detail) else { return }
        do {
            let id = try store.createFolder(name: name, parentID: parentID)
            scope = .folder(id); expandPath(scope); search.stringValue = ""; refreshNotes(preferredID: nil)
        } catch { show(error) }
    }

    @objc func renameFolder(_ sender: Any?) {
        guard case .folder(let id) = scope, let folder = store.folders.first(where: { $0.id == id }),
              saveNotes(), let name = prompt(title: "Rename Folder", initial: folder.name) else { return }
        do { try store.renameFolder(id: id, name: name); refreshNotes(preferredID: selectedID) } catch { show(error) }
    }

    private func selectFolder(_ id: UUID) {
        scope = .folder(id)
        expandPath(scope)
        search.stringValue = ""
        refreshNotes(preferredID: nil)
    }

    @objc func moveFolder(_ sender: Any?) {
        guard selectedID == nil, case .folder(let id) = scope, id != store.defaultFolderID,
              saveNotes() else { return }
        var destinations: [UUID?] = []
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 28), pullsDown: false)
        if store.canMoveFolder(id: id, to: nil) {
            destinations.append(nil); picker.addItem(withTitle: "Top level")
        }
        for folder in store.folders where store.canMoveFolder(id: id, to: folder.id) {
            destinations.append(folder.id)
            picker.addItem(withTitle: store.folderPath(id: folder.id).map(\.name).joined(separator: " / "))
        }
        guard !destinations.isEmpty else {
            let alert = NSAlert(); alert.messageText = "No available destinations."
            alert.informativeText = "Create another folder or resolve a duplicate folder name first."
            alert.runModal(); return
        }
        let alert = NSAlert(); alert.messageText = "Move Folder"
        alert.informativeText = "All nested folders and documents will move with it."
        alert.accessoryView = picker
        alert.addButton(withTitle: "Move"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,
              destinations.indices.contains(picker.indexOfSelectedItem) else { return }
        do {
            try store.moveFolder(id: id, to: destinations[picker.indexOfSelectedItem])
            selectFolder(id)
        } catch { show(error) }
    }

    @objc func deleteFolder(_ sender: Any?) {
        guard selectedID == nil, case .folder(let id) = scope, id != store.defaultFolderID,
              saveNotes(), let folder = store.folders.first(where: { $0.id == id }) else { return }
        let subtree = store.folderSubtree(id: id)
        let count = store.notes.filter { $0.folderID.map { subtree.contains($0) } ?? false }.count
        let alert = NSAlert(); alert.alertStyle = .warning
        alert.messageText = "Delete “\(folder.name)” and its subfolders?"
        alert.informativeText = "\(count) active documents will move to Trash. The folder structure will be removed. Documents from these folders can be restored to the default Notes folder, but the folder hierarchy itself cannot be restored. Previously trashed documents will remain in Trash."
        alert.addButton(withTitle: "Cancel"); alert.addButton(withTitle: "Delete Folder")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do {
            try store.deleteFolder(id: id)
            for removed in subtree { expanded.remove(.folder(removed)) }
            selectFolder(folder.parentID ?? store.defaultFolderID)
        } catch { show(error) }
    }

    // Internal drags carry a stable identifier, never a row index or path.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard !showingTrash, rows.indices.contains(row) else { return nil }
        let payload: String
        switch rows[row] {
        case .folder(.folder(let id)) where id != store.defaultFolderID: payload = "folder:" + id.uuidString
        case .note(let id, .folder(_)): payload = "document:" + id.uuidString
        default: return nil
        }
        let item = NSPasteboardItem()
        item.setString(payload, forType: explorerDragType)
        return item
    }

    private func dropTarget(_ info: NSDraggingInfo, row: Int,
                            operation: NSTableView.DropOperation) -> DropTarget? {
        guard !showingTrash, let source = info.draggingSource as? NSTableView, source === table,
              let items = info.draggingPasteboard.pasteboardItems, items.count == 1,
              let payload = items[0].string(forType: explorerDragType) else { return nil }
        let fields = payload.split(separator: ":", maxSplits: 1)
        guard fields.count == 2, let id = UUID(uuidString: String(fields[1])) else { return nil }
        let parentID: UUID?
        if operation == .on, rows.indices.contains(row), case .folder(.folder(let folder)) = rows[row] {
            parentID = folder
        } else if operation == .above && row == rows.count {
            parentID = nil // Drop at the end of the tree to promote a folder to root.
        } else { return nil }
        switch fields[0] {
        case "folder":
            guard store.canMoveFolder(id: id, to: parentID) else { return nil }
            return DropTarget(item: .folder(id), parentID: parentID)
        case "document":
            guard let destination = parentID, store.canMoveNote(id: id, to: destination) else { return nil }
            return DropTarget(item: .document(id), parentID: destination)
        default: return nil
        }
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        // A row is a folder drop target, not an insertion/reordering target.
        if rows.indices.contains(row), case .folder(.folder(_)) = rows[row],
           dropTarget(info, row: row, operation: .on) != nil {
            tableView.setDropRow(row, dropOperation: .on)
            return .move
        }
        return dropTarget(info, row: row, operation: operation) == nil ? [] : .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation operation: NSTableView.DropOperation) -> Bool {
        guard let target = dropTarget(info, row: row, operation: operation), saveNotes() else { return false }
        do {
            switch target.item {
            case .folder(let id):
                try store.moveFolder(id: id, to: target.parentID)
                selectFolder(id)
            case .document(let id):
                guard let destination = target.parentID else { return false }
                try store.moveNote(id: id, to: destination)
                scope = .folder(destination); expandPath(scope); search.stringValue = ""
                refreshNotes(preferredID: id)
            }
            return true
        } catch { show(error); return false }
    }

    @objc func renameNote(_ sender: Any?) {
        guard !showingTrash, let id = selectedID, let note = store.notes.first(where: { $0.id == id }),
              saveNotes(), let title = prompt(title: isTextFile ? "Rename File" : "Rename Note", detail: isTextFile ? "Enter the filename and extension." : "Leave blank to use the first line of the note.", initial: note.title) else { return }
        do { try store.renameNote(id: id, title: title); refreshNotes(preferredID: id, keepEditedMatch: true) } catch { show(error) }
    }

    @objc func moveNote(_ sender: Any?) {
        guard !showingTrash, let id = selectedID, let note = store.notes.first(where: { $0.id == id }), saveNotes() else { return }
        let folders = store.folders
        let alert = NSAlert(); alert.messageText = "Move Note"; alert.informativeText = "Choose a folder."
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 28), pullsDown: false)
        for folder in folders { picker.addItem(withTitle: store.folderPath(id: folder.id).map(\.name).joined(separator: " / ")) }
        if let folderID = note.folderID, let index = folders.firstIndex(where: { $0.id == folderID }) { picker.selectItem(at: index) }
        alert.accessoryView = picker; alert.addButton(withTitle: "Move"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let index = picker.indexOfSelectedItem
        guard folders.indices.contains(index) else { return }
        let destination = folders[index].id
        do {
            try store.moveNote(id: id, to: destination)
            scope = .folder(destination); expandPath(scope)
            search.stringValue = ""; refreshNotes(preferredID: id)
        } catch { show(error) }
    }

    @objc private func searchChanged(_ sender: Any?) {
        guard saveNotes() else { return }
        refreshNotes(preferredID: selectedID)
    }
    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSSearchField, field === search { searchChanged(field) }
    }
    @objc func findNotes(_ sender: Any?) {
        if focused { toggleFocus(nil) }
        window.makeFirstResponder(search)
    }

    @objc func toggleFocus(_ sender: Any?) {
        focused.toggle()
        for view in [sidebar, search, folderButton] as [NSView] { view.isHidden = focused }
        updateFocusGlyph()
        updateControls()
        window.makeFirstResponder(editor)
    }

    @objc func smallerText(_ sender: Any?) { changeFontSize(by: -2) }
    @objc func largerText(_ sender: Any?) { changeFontSize(by: 2) }
    private func changeFontSize(by delta: CGFloat) {
        guard !isTextFile, editor.isEditable else { return }
        let old = fontSize
        fontSize = max(16, min(44, fontSize + delta))
        guard fontSize != old else { return }
        normalizeDisplayFonts()
        gutter.needsDisplay = true
        UserDefaults.standard.set(Double(fontSize), forKey: fontSizeKey)
    }

    // A native undo can reinsert text carrying the former display font size.
    // Normalize sizes without changing stored formatting or creating undo steps.
    private func normalizeDisplayFonts(forceFamily: Bool = false) {
        guard !isTextFile else { return }
        let wasLoading = loadingNote
        loadingNote = true
        defer { loadingNote = wasLoading }
        if let storage = editor.textStorage {
            var replacements: [(NSRange, NSFont)] = []
            storage.enumerateAttribute(.font, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                let font = value as? NSFont ?? .systemFont(ofSize: self.fontSize)
                if forceFamily || value == nil || font.pointSize != self.fontSize {
                    let mask = NSFontManager.shared.traits(of: font)
                    var replacement = self.baseFont(bold: mask.contains(.boldFontMask))
                    if mask.contains(.italicFontMask) { replacement = NSFontManager.shared.convert(replacement, toHaveTrait: .italicFontMask) }
                    replacements.append((range, replacement))
                }
            }
            if !replacements.isEmpty {
                storage.beginEditing()
                for (range, font) in replacements { storage.addAttribute(.font, value: font, range: range) }
                storage.endEditing()
            }
        }
        let (b, i, u) = traits(editor.typingAttributes)
        if forceFamily || (editor.typingAttributes[.font] as? NSFont)?.pointSize != fontSize {
            editor.typingAttributes = attributes(bold: b, italic: i, underline: u)
        }
    }

    @objc func toggleLineNumbers(_ sender: Any?) {
        lineNumbers.toggle()
        UserDefaults.standard.set(lineNumbers, forKey: "editorLineNumbers")
        layoutBody()
    }

    @objc func toggleMonospaced(_ sender: Any?) {
        guard !isTextFile else { return }
        monospaced.toggle()
        UserDefaults.standard.set(monospaced, forKey: "noteMonospaced")
        normalizeDisplayFonts(forceFamily: true)
        gutter.needsDisplay = true
    }

    private func rebuildLineIndex() {
        lineIndex.reset(editor.string)
        gutter.index = lineIndex
        updatePosition()
    }

    private func updatePosition() {
        guard selectedID != nil else { positionLabel.stringValue = ""; return }
        if !isTextFile {
            positionLabel.stringValue = "Note" + (showingTrash ? "    Read only" : "")
            return
        }
        let position = lineIndex.location(at: editor.selectedRange().location)
        positionLabel.stringValue = "Text    Ln \(position.line), Col \(position.column)    UTF-8" + (showingTrash ? "    Read only" : "")
        gutter.needsDisplay = true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if !loadingNote { updatePosition() }
    }

    @objc private func editorScrolled(_ notification: Notification) { gutter.needsDisplay = true }

    // Tabs are navigation state only. The one editor and NoteStore remain the
    // only owners of text and undo state; switching always flushes edits first.
    private func refreshTabs() {
        let notes = store.notes
        let active = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0.title) })
        let kinds = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0.documentKind) })
        openTabs.removeAll { active[$0] == nil }
        let ids = showingTrash ? [] : openTabs
        let signature = [theme.rawValue, selectedID?.uuidString ?? "", showingTrash ? "trash" : "notes"] + ids.map { $0.uuidString + (active[$0] ?? "") }
        guard signature != tabSignature else { return }
        tabSignature = signature
        for view in tabDocument.subviews { view.removeFromSuperview() }
        var x: CGFloat = 0
        var selectedFrame: NSRect?
        for (i, id) in ids.enumerated() {
            let title = active[id] ?? "Note"
            let labelFont = NSFont.systemFont(ofSize: 12)
            let width = min(220, max(105, ceil((title as NSString).size(withAttributes: [.font: labelFont]).width) + 58))
            let tab = NSView(frame: NSRect(x: x, y: 0, width: width, height: workspaceHeaderHeight))
            let isSelected = id == selectedID
            paint(tab, isSelected ? theme.palette.paper : theme.palette.chrome)
            let glyph = NSImageView(frame: NSRect(x: edgeInset, y: (workspaceHeaderHeight - 14) / 2, width: 14, height: 14))
            glyph.image = symbolImage(kinds[id] == .plainText ? "doc" : "doc.text", size: 12, weight: .regular)
            glyph.contentTintColor = .secondaryLabelColor
            tab.addSubview(glyph)
            let select = button(title, #selector(selectTab(_:)), hint: title)
            select.tag = i; select.font = labelFont; select.alignment = .left
            select.cell?.truncatesLastVisibleLine = true
            let titleX = edgeInset + 14 + controlGap
            let closeX = width - edgeInset - 18
            select.frame = NSRect(x: titleX, y: (workspaceHeaderHeight - headerControlHeight) / 2,
                                  width: max(0, closeX - controlGap - titleX), height: headerControlHeight)
            tab.addSubview(select)
            let close = button("×", #selector(closeTab(_:)), hint: "Close " + title)
            close.tag = i
            close.image = symbolImage("xmark", size: 10, weight: .medium)
            close.imagePosition = close.image == nil ? .noImage : .imageOnly
            close.contentTintColor = .secondaryLabelColor
            close.frame = NSRect(x: closeX, y: (workspaceHeaderHeight - headerControlHeight) / 2,
                                 width: 18, height: headerControlHeight)
            tab.addSubview(close)
            let border = NSView(frame: NSRect(x: width - 1, y: 0, width: 1, height: workspaceHeaderHeight))
            paint(border, theme.palette.strip); tab.addSubview(border)
            if isSelected {
                let indicator = NSView(frame: NSRect(x: 0, y: workspaceHeaderHeight - 1, width: width - ruleWidth, height: ruleWidth))
                paint(indicator, theme.palette.accent); tab.addSubview(indicator)
                selectedFrame = tab.frame
            }
            tabDocument.addSubview(tab)
            x += width
        }
        if showingTrash, let id = selectedID, let note = store.trashedNotes.first(where: { $0.id == id }) {
            let label = NSTextField(labelWithString: note.title + " — Trash")
            label.font = .systemFont(ofSize: 12); label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.frame = NSRect(x: edgeInset, y: (workspaceHeaderHeight - 18) / 2, width: 290, height: 18)
            tabDocument.addSubview(label); x = 310
        }
        tabDocument.frame = NSRect(x: 0, y: 0, width: max(x, 1), height: workspaceHeaderHeight)
        if let rect = selectedFrame { tabDocument.scrollToVisible(rect) }
    }

    @objc private func selectTab(_ sender: NSButton) {
        guard openTabs.indices.contains(sender.tag) else { return }
        activateTab(openTabs[sender.tag])
    }

    private func activateTab(_ id: UUID) {
        guard saveNotes(), let note = store.notes.first(where: { $0.id == id }), let folder = note.folderID else { return }
        scope = .folder(folder); expandPath(scope); search.stringValue = ""
        refreshNotes(preferredID: id)
        window.makeFirstResponder(editor)
    }

    @objc private func closeTab(_ sender: NSButton) {
        guard openTabs.indices.contains(sender.tag) else { return }
        closeTab(at: sender.tag)
    }

    @objc func closeCurrentTab(_ sender: Any?) {
        guard !showingTrash, let id = selectedID, let index = openTabs.firstIndex(of: id) else { return }
        closeTab(at: index)
    }

    private func closeTab(at index: Int) {
        guard openTabs.indices.contains(index), saveNotes() else { return }
        let id = openTabs.remove(at: index)
        if selectedID == id {
            if openTabs.isEmpty { refreshNotes(preferredID: nil) }
            else { activateTab(openTabs[min(index, openTabs.count - 1)]) }
        } else { refreshTabs() }
    }

    @objc func boldText(_ sender: Any?) { toggleFormat(.bold) }
    @objc func italicText(_ sender: Any?) { toggleFormat(.italic) }
    @objc func underlineText(_ sender: Any?) { toggleFormat(.underline) }
    private func has(_ format: Format, _ attrs: [NSAttributedString.Key: Any]) -> Bool {
        let (b, i, u) = traits(attrs)
        switch format { case .bold: return b; case .italic: return i; case .underline: return u }
    }
    private func applying(_ format: Format, enabled: Bool, to attrs: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var (b, i, u) = traits(attrs)
        switch format { case .bold: b = enabled; case .italic: i = enabled; case .underline: u = enabled }
        return attributes(bold: b, italic: i, underline: u)
    }
    private func toggleFormat(_ format: Format) {
        guard !isTextFile, editor.isEditable, let storage = editor.textStorage else { return }
        let range = editor.selectedRange()
        window.makeFirstResponder(editor)
        if range.length == 0 {
            let attrs = editor.typingAttributes
            editor.typingAttributes = applying(format, enabled: !has(format, attrs), to: attrs)
            return
        }
        guard NSMaxRange(range) <= storage.length else { return }
        var allEnabled = true
        storage.enumerateAttributes(in: range) { attrs, _, _ in if !self.has(format, attrs) { allEnabled = false } }
        let before = storage.attributedSubstring(from: range)
        let after = NSMutableAttributedString(attributedString: before)
        var changes: [(NSRange, [NSAttributedString.Key: Any])] = []
        before.enumerateAttributes(in: NSRange(location: 0, length: before.length)) { attrs, part, _ in
            changes.append((part, self.applying(format, enabled: !allEnabled, to: attrs)))
        }
        for (part, attrs) in changes { after.addAttributes(attrs, range: part) }
        replaceFormatting(range: range, with: after)
    }
    private func replaceFormatting(range: NSRange, with replacement: NSAttributedString) {
        guard let storage = editor.textStorage, NSMaxRange(range) <= storage.length else { return }
        let old = storage.attributedSubstring(from: range)
        editor.breakUndoCoalescing()
        editor.undoManager?.registerUndo(withTarget: self) { target in target.replaceFormatting(range: range, with: old) }
        editor.undoManager?.setActionName("Formatting")
        storage.replaceCharacters(in: range, with: replacement)
        editor.setSelectedRange(range)
        editor.didChangeText()
    }

    private func show(_ error: Error) { NSAlert(error: error).runModal() }

    @discardableResult
    func saveNotes() -> Bool {
        autosaveTimer?.invalidate()
        autosaveTimer = nil

        do {
            if !loadingNote, !showingTrash, let id = selectedID {
                try store.update(id: id, text: editor.string, styles: extractStyles())
            }
            try store.save()
            saveFailed = false
            status.stringValue = "Saved"; status.textColor = .secondaryLabelColor; status.toolTip = nil
            status.isHidden = selectedID == nil || showingTrash
            return true
        } catch {
            saveFailed = true; status.isHidden = false
            status.stringValue = "Not saved — ⌘S"; status.textColor = .systemRed; status.toolTip = error.localizedDescription
            return false
        }
    }
    @objc func saveAction(_ sender: Any?) {
        if saveNotes(), !showingTrash, let id = selectedID {
            refreshNotes(preferredID: id, keepEditedMatch: true)
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { saveNotes() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleLineNumbers(_:)):
            menuItem.state = lineNumbers ? .on : .off; return isTextFile && selectedID != nil
        case #selector(toggleMonospaced(_:)):
            menuItem.state = monospaced ? .on : .off; return !isTextFile && selectedID != nil
        case #selector(closeCurrentTab(_:)):
            return !showingTrash && selectedID != nil
        case #selector(changeTheme(_:)):
            menuItem.state = (menuItem.representedObject as? String) == theme.rawValue ? .on : .off
            return true
        case #selector(renameNote(_:)), #selector(moveNote(_:)):
            return selectedID != nil && !showingTrash
        case #selector(exportTextFile(_:)):
            return isTextFile && selectedID != nil && !showingTrash
        case #selector(boldText(_:)), #selector(italicText(_:)), #selector(underlineText(_:)), #selector(smallerText(_:)), #selector(largerText(_:)):
            return selectedID != nil && !showingTrash && !isTextFile
        case #selector(moveFolder(_:)), #selector(deleteFolder(_:)):
            if selectedID == nil, case .folder(let id) = scope { return id != store.defaultFolderID }
            return false
        case #selector(renameFolder(_:)), #selector(newSubfolder(_:)):
            if case .folder = scope { return true }; return false
        case #selector(deletePermanently(_:)):
            return showingTrash && selectedID != nil
        case #selector(emptyTrash(_:)):
            return !store.trashedNotes.isEmpty
        case #selector(changeTrashState(_:)):
            menuItem.title = showingTrash ? "Restore Note" : "Move Note to Trash"
            return selectedID != nil
        default: return true
        }
    }
}
