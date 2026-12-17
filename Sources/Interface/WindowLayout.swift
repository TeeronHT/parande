import AppKit

// A wider hit region than the visible one-point rule. Window coordinates
// keep dragging stable while the view itself moves with the sidebar.
@MainActor
final class SidebarResizeHandle: NSView {
    var onBegin: (() -> Void)?
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    var startX: CGFloat = 0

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
extension MainWindow {
    func button(_ title: String, _ action: Selector, hint: String? = nil) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        style(button, hint: hint)
        return button
    }

    func style(_ button: NSButton, hint: String? = nil) {
        button.bezelStyle = .inline
        button.isBordered = false
        button.font = .systemFont(ofSize: 13)
        if let hint = hint { button.toolTip = hint; button.setAccessibilityLabel(hint) }
    }

    func buildInterface() {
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
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.smartInsertDeleteEnabled = false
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

    func layoutBody() {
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

        let gutterWidth: CGFloat = lineNumbers && isTextFile && hasDocument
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

    func updateControls() {
        trashButton.isHidden = focused
        trashButton.title = showingTrash ? "Back" : "Trash"
        trashButton.image = symbolImage(showingTrash ? "trash.fill" : "trash", size: 14)
        trashButton.imagePosition = trashButton.image == nil ? .noImage : .imageOnly
        trashButton.contentTintColor = showingTrash ? theme.palette.accent : .secondaryLabelColor
        trashButton.toolTip = showingTrash ? "Back to folders" : "Show Trash"
        trashButton.setAccessibilityLabel(trashButton.toolTip ?? "Trash")
        emptyTrashButton.isHidden = !showingTrash || focused
        emptyTrashButton.isEnabled = !store.trashedNotes.isEmpty
        search.placeholderString = showingTrash ? "Search trash" : "Search workspace"
        workspaceLabel.stringValue = activeFile == nil ? "Local notebook" : "Local filesystem"
        let editing = hasDocument && !showingTrash
        for button in formatButtons { button.isHidden = !editing || isTextFile; button.isEnabled = editing && !isTextFile }
        status.isHidden = !editing && !saveFailed
        gutter.active = isTextFile && hasDocument
        refreshTabs()
        updatePosition()
        layoutBody()
        persistWorkspace()
    }

    @objc func toggleFocus(_ sender: Any?) {
        focused.toggle()
        for view in [sidebar, search, folderButton] as [NSView] { view.isHidden = focused }
        updateFocusGlyph()
        updateControls()
        window.makeFirstResponder(editor)
    }
}
