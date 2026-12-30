import AppKit

@MainActor
extension MainWindow {
    func configureCodePresentation() {
        guard isTextFile else { return }
        let preferred = baseFont()
        if editor.font != preferred {
            editor.font = preferred
            editor.defaultParagraphStyle = naturalParagraph()
            editor.typingAttributes = attributes()
        }
        editor.codeLanguage = activeFile.map { CodeLanguage(filename: $0.lastPathComponent) } ?? .plain
        editor.applyCodeLayout(codePreferences, in: writing)
    }

    func updateCodePreferences() {
        let defaults = UserDefaults.standard
        defaults.set(codePreferences.tabWidth, forKey: "codeTabWidth")
        defaults.set(codePreferences.useSpaces, forKey: "codeUseSpaces")
        defaults.set(codePreferences.wrap, forKey: "codeWordWrap")
        let previous = loadingNote
        loadingNote = true
        configureCodePresentation()
        loadingNote = previous
        layoutBody()
        updatePosition()
    }

    @objc func toggleCodeWrap(_ sender: Any?) {
        guard isTextFile, hasDocument else { return }
        codePreferences.wrap.toggle()
        updateCodePreferences()
    }

    @objc func toggleCodeSpaces(_ sender: Any?) {
        guard isTextFile, hasDocument else { return }
        codePreferences.useSpaces.toggle()
        updateCodePreferences()
    }

    @objc func setCodeTabWidth(_ sender: NSMenuItem) {
        guard [2, 4, 8].contains(sender.tag) else { return }
        codePreferences.tabWidth = sender.tag
        updateCodePreferences()
    }

    @objc func toggleCodeComment(_ sender: Any?) {
        guard isTextFile, editor.isEditable else { return }
        window.makeFirstResponder(editor)
        editor.toggleCodeComment()
    }

    @objc func zoomIn(_ sender: Any?) { setEditorZoom(editorScale + 0.1) }
    @objc func zoomOut(_ sender: Any?) { setEditorZoom(editorScale - 0.1) }
    @objc func resetZoom(_ sender: Any?) { setEditorZoom(1) }

    private func setEditorZoom(_ value: Double) {
        editorScale = CodePreferences.zoom(value)
        UserDefaults.standard.set(editorScale, forKey: "editorZoom")
        layoutBody()
        updatePosition()
    }
}

@MainActor
extension MainWindow {
    @objc func openPreferences(_ sender: Any?) {
        let defaults = UserDefaults.standard
        let panel = NSAlert()
        panel.messageText = "Parande Settings"
        panel.addButton(withTitle: "Apply")
        panel.addButton(withTitle: "Cancel")
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 410, height: 346))
        func place(_ field: NSView, _ y: CGFloat, label: String = "") {
            if !label.isEmpty {
                let title = NSTextField(labelWithString: label)
                title.frame = NSRect(x: 0, y: y + 3, width: 140, height: 19)
                view.addSubview(title)
            }
            let x: CGFloat = label.isEmpty ? 0 : 143
            field.frame = NSRect(x: x, y: y, width: 410 - x, height: 25)
            view.addSubview(field)
        }
        func choices(_ label: String, _ values: [String], _ current: String, _ y: CGFloat) -> NSPopUpButton {
            let field = NSPopUpButton(frame: .zero, pullsDown: false)
            field.addItems(withTitles: values)
            field.selectItem(withTitle: current)
            place(field, y, label: label)
            return field
        }
        func check(_ title: String, _ value: Bool, _ y: CGFloat) -> NSButton {
            let field = NSButton(checkboxWithTitle: title, target: nil, action: nil)
            field.state = value ? .on : .off
            place(field, y)
            return field
        }
        let palette = choices("Theme", NotebookTheme.allCases.map(\.rawValue), theme.rawValue, 316)
        let fonts = ["System Mono"] + ["Menlo", "Monaco", "Courier"].filter { NSFont(name: $0, size: 14) != nil }
        let face = choices("Code font", fonts, codeFace, 285)
        let size = choices("Size", (10...24).map { String($0) }, String(Int(codeFontSize)), 254)
        let width = choices("Tab width", ["2", "4", "8"], String(codePreferences.width), 223)
        let spaces = check("Indent using spaces", codePreferences.useSpaces, 195)
        let wrap = check("Wrap long lines", codePreferences.wrap, 169)
        let numbers = check("Show line numbers", lineNumbers, 143)
        let pairs = check("Complete brackets and quotes", codePreferences.autoPairs, 117)
        let syntax = check("Highlight syntax", codePreferences.highlight, 91)
        let restore = check("Restore folders and tabs at launch", !defaults.bool(forKey: "startFresh"), 65)
        let exclusions = NSTextField(string: searchExclusions)
        exclusions.placeholderString = "build, node_modules, .git"
        place(exclusions, 32, label: "Exclude from search")
        let hint = NSTextField(labelWithString: "Comma-separated names. Open files are always included.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        place(hint, 3)
        panel.accessoryView = view
        guard panel.runModal() == .alertFirstButtonReturn else { return }
        theme = NotebookTheme(rawValue: palette.titleOfSelectedItem ?? "") ?? theme
        codeFace = face.titleOfSelectedItem ?? "System Mono"
        codeFontSize = CGFloat(size.indexOfSelectedItem + 10)
        codePreferences.tabWidth = Int(width.titleOfSelectedItem ?? "") ?? 4
        codePreferences.useSpaces = spaces.state == .on
        codePreferences.wrap = wrap.state == .on
        codePreferences.autoPairs = pairs.state == .on
        codePreferences.highlight = syntax.state == .on
        lineNumbers = numbers.state == .on
        searchExclusions = exclusions.stringValue
        defaults.set(theme.rawValue, forKey: themeKey)
        defaults.set(codeFace, forKey: "codeFace")
        defaults.set(Int(codeFontSize), forKey: "codeFontSize")
        defaults.set(!codePreferences.autoPairs, forKey: "disablePairs")
        defaults.set(!codePreferences.highlight, forKey: "disableSyntax")
        defaults.set(lineNumbers, forKey: "editorLineNumbers")
        defaults.set(restore.state != .on, forKey: "startFresh")
        defaults.set(searchExclusions, forKey: "searchExclusions")
        applyTheme()
        updateCodePreferences()
        if isTextFile { editor.refreshCodeHighlighting() }
    }
}
