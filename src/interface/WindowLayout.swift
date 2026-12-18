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
        if let hint = hint {
            button.toolTip = hint
            button.setAccessibilityLabel(hint)
        }
    }

    func initializeEditor() {
        editor.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 700, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 12, height: 16)
        editor.isRichText = true
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.smartInsertDeleteEnabled = false
        editor.font = baseFont()
        editor.textColor = .textColor
        editor.backgroundColor = .textBackgroundColor
        editor.defaultParagraphStyle = naturalParagraph()
        editor.typingAttributes = attributes()
        editor.delegate = self
        updateEditorColors()
    }

    func updateEditorColors() {
        let palette = theme.palette
        editor.backgroundColor = palette.paper
        editor.insertionPointColor = palette.accent
        editor.selectedTextAttributes = [.backgroundColor: palette.selection, .foregroundColor: NSColor.textColor]
    }

    func buildInterface() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 650))
        root.autoresizesSubviews = true
        window.contentView = root
        let newButton = newDocumentButton
        newButton.target = self
        newButton.action = #selector(showDocumentMenu(_:))
        style(newButton, hint: "New note or text file")
        newButton.image = symbolImage("plus", size: 14, weight: .medium)
        newButton.imagePosition = newButton.image == nil ? .noImage : .imageOnly
        let smaller = button("A−", #selector(smallerText(_:)), hint: "Decrease text size")
        let larger = button("A+", #selector(largerText(_:)), hint: "Increase text size")
        let bold = button("B", #selector(boldText(_:)), hint: "Bold")
        bold.font = .boldSystemFont(ofSize: 14)
        let italic = button("I", #selector(italicText(_:)), hint: "Italic")
        italic.font = NSFontManager.shared.convert(.systemFont(ofSize: 14), toHaveTrait: .italicFontMask)
        let underline = button("U", #selector(underlineText(_:)), hint: "Underline")
        underline.attributedTitle = NSAttributedString(
            string: "U", attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue])
        formatButtons = [smaller, larger, bold, italic, underline]
        for button in formatButtons { button.isHidden = true }
        focusButton.target = self
        focusButton.action = #selector(toggleFocus(_:))
        style(focusButton)
        focusButton.font = .systemFont(ofSize: 15, weight: .semibold)
        findButton.target = self
        findButton.action = #selector(toggleWorkspaceSearch(_:))
        style(findButton, hint: "Search workspace")
        findButton.image = symbolImage("magnifyingglass", size: 22, weight: .regular)
        findButton.imagePosition = .imageOnly
        explorerTitle.font = .systemFont(ofSize: 12, weight: .medium)
        explorerTitle.textColor = .secondaryLabelColor
        focusButton.toolTip = "Hide folders and notes"
        focusButton.setAccessibilityLabel("Hide folders and notes")
        folderButton.target = self
        folderButton.action = #selector(showFolderMenu(_:))
        style(folderButton, hint: "New folder or subfolder")
        folderButton.title = "+"
        folderButton.image = symbolImage("folder.badge.plus", size: 14)
        folderButton.imagePosition = folderButton.image == nil ? .noImage : .imageOnly
        folderButton.contentTintColor = .labelColor
        status.stringValue = "Saved"
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.alignment = .right
        status.lineBreakMode = .byTruncatingTail

        trashButton.target = self
        trashButton.action = #selector(toggleTrash(_:))
        style(trashButton, hint: "Show Trash")
        trashButton.imagePosition = .imageOnly
        emptyTrashButton.target = self
        emptyTrashButton.action = #selector(emptyTrash(_:))
        style(emptyTrashButton, hint: "Permanently delete all notes in Trash")
        search.placeholderString = "Search notes"
        search.font = .systemFont(ofSize: 13)
        search.focusRingType = .none
        search.bezelStyle = .squareBezel
        search.sendsSearchStringImmediately = true
        search.delegate = self
        search.target = self
        search.action = #selector(searchChanged(_:))
        sidebar.hasVerticalScroller = true
        sidebar.autohidesScrollers = true
        sidebar.borderType = .noBorder
        sidebar.documentView = table
        table.headerView = nil
        table.rowHeight = 24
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
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(showExplorerMenu(_:))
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
            let maximum = max(
                self.minSidebarWidth,
                min(
                    self.maxSidebarWidth,
                    root.bounds.width - self.railWidth - self.minEditorWidth - self.ruleWidth))
            self.preferredSidebarWidth = min(maximum, max(self.minSidebarWidth, self.resizeStartWidth + delta))
            self.layoutBody()
        }
        sidebarResize.onEnd = { [weak self] in
            guard let self = self else { return }
            UserDefaults.standard.set(Double(self.preferredSidebarWidth), forKey: self.sidebarWidthKey)
        }

        writing.hasVerticalScroller = true
        writing.autohidesScrollers = true
        writing.borderType = .noBorder
        writing.documentView = editor
        initializeEditor()
        gutter.editor = editor
        gutter.setAccessibilityLabel("Line numbers")
        writing.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(editorScrolled(_:)),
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

        for view in [folderButton, newButton, explorerTitle] as [NSView] {
            view.autoresizingMask = []
            navigationBar.addSubview(view)
        }
        for view in [focusButton, findButton, trashButton] as [NSView] {
            view.autoresizingMask = []
            activityRail.addSubview(view)
        }
        activityRail.addSubview(railSelection)
        statusBar.addSubview(status)
        let views: [NSView] =
            [
                activityRail, railRule, navigationBackground, sidebar, writing, gutter,
                tabScroll, statusBar, statusRule, vertical, navigationBar, search, searchRule,
                emptyTrashButton, footerRule, headerRule, toolbarRule, sidebarResize,
            ] + formatButtons.map { $0 as NSView }
        for view in views {
            view.autoresizingMask = []
            view.translatesAutoresizingMaskIntoConstraints = true
            root.addSubview(view)
        }
        layoutBody()
        table.frame = NSRect(origin: .zero, size: sidebar.contentSize)
        table.autoresizingMask = [.width]
        column.width = sidebar.contentSize.width
        editor.frame = NSRect(origin: .zero, size: writing.contentSize)
    }

    func layoutBody() {
        guard let root = window.contentView else { return }
        let width = root.bounds.width
        let top = root.bounds.height
        let bottom = statusHeight
        let editorX = navigationWidth
        let editorWidth = max(0, width - editorX)
        let headerY = top - workspaceHeaderHeight
        let headerBottom = headerY - ruleWidth
        let showFormatting = hasDocument && !showingTrash && !isTextFile
        let editorTop = headerBottom - (showFormatting ? toolbarHeight + ruleWidth : 0)
        let showSearch = searchBarVisible || !search.stringValue.isEmpty
        let searchBottom = headerBottom - (showSearch ? searchRowHeight : 0)
        let footerTop = bottom + (showingTrash ? footerHeight : 0)
        func place(_ view: NSView, _ rect: NSRect) {
            if view.frame != rect { view.frame = rect }
        }
        // One left activity rail with real actions only. No placeholder panels.
        place(activityRail, NSRect(x: 0, y: bottom, width: railWidth, height: max(0, top - bottom)))
        place(railRule, NSRect(x: railWidth - ruleWidth, y: bottom, width: ruleWidth, height: max(0, top - bottom)))
        let railHeight = max(0, top - bottom)
        place(focusButton, NSRect(x: 0, y: max(0, railHeight - 44), width: railWidth - 1, height: 44))
        place(findButton, NSRect(x: 0, y: max(0, railHeight - 88), width: railWidth - 1, height: 44))
        place(trashButton, NSRect(x: 0, y: 4, width: railWidth - 1, height: 40))
        let railSelectionY: CGFloat = showingTrash ? 4 : showSearch ? max(0, railHeight - 88) : max(0, railHeight - 44)
        place(railSelection, NSRect(x: 0, y: railSelectionY, width: 2, height: 40))
        railSelection.isHidden = focused && !showingTrash
        place(navigationBackground, NSRect(x: railWidth, y: bottom, width: sidebarWidth, height: max(0, top - bottom)))
        navigationBackground.isHidden = focused
        navigationBar.isHidden = focused
        search.isHidden = focused || !showSearch
        searchRule.isHidden = focused || !showSearch
        sidebar.isHidden = focused
        place(navigationBar, NSRect(x: railWidth, y: headerY, width: sidebarWidth, height: workspaceHeaderHeight))
        let controlY = (workspaceHeaderHeight - headerControlHeight) / 2
        let folderX = sidebarWidth - edgeInset - 24
        let newX = folderX - 24 - controlGap
        place(explorerTitle, NSRect(x: 14, y: (workspaceHeaderHeight - 16) / 2, width: max(0, newX - 20), height: 16))
        place(newDocumentButton, NSRect(x: newX, y: controlY, width: 24, height: headerControlHeight))
        place(folderButton, NSRect(x: folderX, y: controlY, width: 24, height: headerControlHeight))
        place(
            search,
            NSRect(x: railWidth + edgeInset, y: searchBottom + 4, width: sidebarWidth - edgeInset * 2, height: 24))
        place(searchRule, NSRect(x: railWidth, y: searchBottom, width: sidebarWidth, height: ruleWidth))
        place(
            sidebar, NSRect(x: railWidth, y: footerTop, width: sidebarWidth, height: max(0, searchBottom - footerTop)))
        place(vertical, NSRect(x: editorX - ruleWidth, y: bottom, width: ruleWidth, height: max(0, top - bottom)))
        vertical.isHidden = focused
        place(tabScroll, NSRect(x: editorX, y: headerY, width: editorWidth, height: workspaceHeaderHeight))
        // A single header rule intersects both vertical panel boundaries.
        place(headerRule, NSRect(x: railWidth, y: headerBottom, width: width - railWidth, height: ruleWidth))
        place(sidebarResize, NSRect(x: editorX - 4, y: bottom, width: 7, height: max(0, headerBottom - bottom)))
        sidebarResize.isHidden = focused
        // Notes alone get a compact formatting row; code starts directly under tabs.
        var right = width - edgeInset
        let buttonWidths: [CGFloat] = [36, 36, 28, 28, 28]
        for (index, control) in formatButtons.enumerated().reversed() {
            let w = buttonWidths[index]
            place(control, NSRect(x: right - w, y: editorTop + 3, width: w, height: headerControlHeight))
            right -= w + controlGap
        }
        toolbarRule.isHidden = !showFormatting
        place(toolbarRule, NSRect(x: editorX, y: editorTop, width: editorWidth, height: ruleWidth))
        let gutterWidth: CGFloat =
            lineNumbers && isTextFile && hasDocument
            ? max(42, CGFloat(String(lineIndex.starts.count).count) * 9 + 17) : 0
        let editorHeight = max(0, editorTop - bottom)
        place(gutter, NSRect(x: editorX, y: bottom, width: gutterWidth, height: editorHeight))
        gutter.isHidden = gutterWidth == 0
        place(
            writing,
            NSRect(x: editorX + gutterWidth, y: bottom, width: max(0, editorWidth - gutterWidth), height: editorHeight))
        if isTextFile {
            let minimum = NSSize(width: writing.contentSize.width, height: 0)
            if editor.minSize != minimum { editor.minSize = minimum }
            if editor.frame.width < minimum.width {
                editor.setFrameSize(NSSize(width: minimum.width, height: editor.frame.height))
            }
        }
        place(statusBar, NSRect(x: 0, y: 0, width: width, height: statusHeight))
        place(statusRule, NSRect(x: 0, y: statusHeight - ruleWidth, width: width, height: ruleWidth))
        let labelHeight: CGFloat = 17
        let labelY = (statusHeight - labelHeight) / 2
        workspaceLabel.frame = NSRect(x: edgeInset, y: labelY, width: 190, height: labelHeight)
        positionLabel.frame = NSRect(x: max(0, width - 320), y: labelY, width: 312, height: labelHeight)
        place(status, NSRect(x: max(200, width - 500), y: labelY, width: 172, height: labelHeight))
        gutter.needsDisplay = true
        place(footerRule, NSRect(x: railWidth, y: footerTop - ruleWidth, width: sidebarWidth, height: ruleWidth))
        footerRule.isHidden = focused || !showingTrash
        place(
            emptyTrashButton, NSRect(x: railWidth + edgeInset, y: bottom + 3, width: 112, height: headerControlHeight))
    }

    func windowDidResize(_ notification: Notification) { layoutBody() }

    func updateControls() {
        trashButton.isHidden = false
        trashButton.title = showingTrash ? "Back" : "Trash"
        trashButton.image = symbolImage(showingTrash ? "trash.fill" : "trash", size: 20, weight: .regular)
        trashButton.imagePosition = trashButton.image == nil ? .noImage : .imageOnly
        trashButton.contentTintColor = showingTrash ? theme.palette.accent : .secondaryLabelColor
        trashButton.toolTip = showingTrash ? "Back to folders" : "Show Trash"
        trashButton.setAccessibilityLabel(trashButton.toolTip ?? "Trash")
        emptyTrashButton.isHidden = !showingTrash || focused
        emptyTrashButton.isEnabled = !store.trashedNotes.isEmpty
        explorerTitle.stringValue = showingTrash ? "TRASH" : "EXPLORER"
        search.placeholderString = showingTrash ? "Search trash" : "Search workspace"
        workspaceLabel.stringValue = activeFile == nil ? "Local notebook" : "Local filesystem"
        let editing = hasDocument && !showingTrash
        for button in formatButtons {
            button.isHidden = !editing || isTextFile
            button.isEnabled = editing && !isTextFile
        }
        status.isHidden = !editing && !saveFailed
        gutter.active = isTextFile && hasDocument
        refreshTabs()
        updatePosition()
        layoutBody()
        persistWorkspace()
    }

    @objc func toggleFocus(_ sender: Any?) {
        focused.toggle()
        for view in [sidebar, search, navigationBar] as [NSView] { view.isHidden = focused }
        updateFocusGlyph()
        updateControls()
        window.makeFirstResponder(editor)
    }
}
