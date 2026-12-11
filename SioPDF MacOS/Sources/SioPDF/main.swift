import AppKit

@MainActor
final class FolioApp: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSWindowDelegate,
                      NSTableViewDataSource, NSTableViewDelegate {
    private let updates = AppUpdates()
    private var welcome: NSWindow?
    private var recentURLs: [URL] = []
    private let recentTable = NSTableView()
    private let recentScroll = NSScrollView()
    private let noRecents = NSTextField(labelWithString: "No recent PDFs")

    func applicationWillFinishLaunching(_ notification: Notification) {
        makeMenus()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.updates.checkOnLaunch() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        updates.installAfterTermination()
    }

    @objc private func checkForUpdates() { updates.check(manually: true) }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }


    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showWelcome() }
        return true
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        showWelcome()
        return true
    }

    @objc func showWelcome() {
        if welcome == nil { welcome = makeWelcome() }
        refreshRecentPDFs(NSDocumentController.shared.recentDocumentURLs)
        welcome?.makeKeyAndOrderFront(nil)
    }

    @objc private func openPDF() {
        NSDocumentController.shared.openDocument(nil)
    }

    @objc private func createPDF() {
        do {
            let document = try FolioDocument.blank()
            NSDocumentController.shared.addDocument(document)
            document.makeWindowControllers()
            document.showWindows()
        } catch { NSApp.presentError(error) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshRecentPDFs(NSDocumentController.shared.recentDocumentURLs)
    }

    func refreshRecentPDFs(_ urls: [URL]) {
        recentURLs = Array(urls.prefix(12))
        recentTable.reloadData()
        recentTable.deselectAll(nil)
        recentScroll.isHidden = recentURLs.isEmpty
        noRecents.isHidden = !recentURLs.isEmpty
        if !recentURLs.isEmpty { recentTable.scrollRowToVisible(0) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { recentURLs.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard recentURLs.indices.contains(row) else { return nil }
        let url = recentURLs[row]
        let icon = NSImageView(image: NSImage(systemSymbolName: "doc", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let name = NSTextField(labelWithString: url.lastPathComponent)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [icon, name])
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        row.toolTip = url.path
        return row
    }

    @objc private func openRecent(_ sender: NSTableView) {
        guard recentURLs.indices.contains(sender.clickedRow) else { return }
        NSDocumentController.shared.openDocument(withContentsOf: recentURLs[sender.clickedRow], display: true) { _, _, error in
            if let error, (error as NSError).code != NSUserCancelledError { NSApp.presentError(error) }
        }
    }

    func makeWelcome() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 490, height: 500),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.title = "SioPDF"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        let iconImage = NSImage(systemSymbolName: "doc.richtext", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 64, weight: .light))
        let icon = NSImageView(image: iconImage ?? NSImage())
        icon.contentTintColor = .controlAccentColor

        let title = NSTextField(labelWithString: "SioPDF")
        title.font = .systemFont(ofSize: 38, weight: .semibold)
        let subtitle = NSTextField(labelWithString: "Read, mark up, and organize your PDFs.")
        subtitle.font = .systemFont(ofSize: 14)
        subtitle.textColor = .secondaryLabelColor

        let open = NSButton(title: "Open PDF…", target: self, action: #selector(openPDF))
        open.bezelStyle = .rounded
        open.controlSize = .large
        open.keyEquivalent = "\r"
        let create = NSButton(title: "Create New PDF", target: self, action: #selector(createPDF))
        create.bezelStyle = .rounded
        create.controlSize = .large
        let controls = NSStackView(views: [open, create])
        controls.spacing = 10

        let recent = makeRecentList()

        let content = NSStackView(views: [icon, title, subtitle, controls, recent])
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 8
        content.setCustomSpacing(18, after: icon)
        content.setCustomSpacing(20, after: subtitle)
        content.setCustomSpacing(24, after: controls)
        content.translatesAutoresizingMaskIntoConstraints = false
        guard let root = window.contentView else { return window }
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: -7)
        ])
        return window
    }

    private func makeRecentList() -> NSView {
        let heading = NSTextField(labelWithString: "Recent PDFs")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        noRecents.textColor = .secondaryLabelColor

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("RecentPDF"))
        column.resizingMask = .autoresizingMask
        recentTable.addTableColumn(column)
        recentTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        recentTable.headerView = nil
        recentTable.style = .plain
        recentTable.rowHeight = 28
        recentTable.intercellSpacing = NSSize(width: 0, height: 1)
        recentTable.backgroundColor = .clear
        recentTable.allowsMultipleSelection = false
        recentTable.setAccessibilityLabel("Recent PDFs")
        recentTable.dataSource = self
        recentTable.delegate = self
        recentTable.target = self
        recentTable.action = #selector(openRecent(_:))

        recentScroll.documentView = recentTable
        recentScroll.drawsBackground = false
        recentScroll.hasVerticalScroller = true
        recentScroll.autohidesScrollers = true
        let body = NSView()
        for view in [recentScroll, noRecents] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(view)
        }
        NSLayoutConstraint.activate([
            recentScroll.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            recentScroll.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            recentScroll.topAnchor.constraint(equalTo: body.topAnchor),
            recentScroll.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            noRecents.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            noRecents.topAnchor.constraint(equalTo: body.topAnchor, constant: 8),
            body.widthAnchor.constraint(equalToConstant: 360),
            body.heightAnchor.constraint(equalToConstant: 145)
        ])
        let section = NSStackView(views: [heading, body])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 5
        return section
    }

    private var currentReader: ReaderController? {
        (NSDocumentController.shared.currentDocument as? FolioDocument)?.reader
    }

    @objc private func performReaderAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? String, let reader = currentReader else { return }
        _ = reader.perform(NSSelectorFromString(action))
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(performReaderAction) {
            if menuItem.representedObject as? String == NSStringFromSelector(#selector(ReaderController.editDocumentText)) {
                return currentReader?.canEditDocumentText == true
            }
            return currentReader != nil
        }
        return true
    }

    private func makeMenus() {
        let main = NSMenu()
        NSApp.mainMenu = main

        func addMenu(_ title: String) -> NSMenu {
            let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            root.submenu = menu
            main.addItem(root)
            return menu
        }

        @discardableResult
        func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
                  _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            menu.addItem(item)
            return item
        }

        func readerItem(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
                        _ modifiers: NSEvent.ModifierFlags = .command) {
            let entry = item(menu, title, #selector(performReaderAction), key, modifiers, target: self)
            entry.representedObject = NSStringFromSelector(action)
        }

        let app = addMenu("SioPDF")
        item(app, "About SioPDF", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp)
        item(app, "Check for Updates…", #selector(checkForUpdates), target: self)
        app.addItem(.separator())
        item(app, "Hide SioPDF", #selector(NSApplication.hide(_:)), "h", target: NSApp)
        item(app, "Quit SioPDF", #selector(NSApplication.terminate(_:)), "q", target: NSApp)

        let file = addMenu("File")
        item(file, "New PDF", #selector(createPDF), "n", target: self)
        item(file, "Open…", #selector(openPDF), "o", target: self)
        file.addItem(.separator())
        item(file, "Close Window", #selector(NSWindow.performClose(_:)), "w")
        item(file, "Save", #selector(NSDocument.save(_:)), "s")
        item(file, "Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift])
        file.addItem(.separator())
        item(file, "Print…", #selector(NSDocument.printDocument(_:)), "p")

        let edit = addMenu("Edit")
        item(edit, "Undo", Selector(("undo:")), "z")
        item(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        item(edit, "Cut", #selector(NSText.cut(_:)), "x")
        item(edit, "Copy", #selector(NSText.copy(_:)), "c")
        item(edit, "Paste", #selector(NSText.paste(_:)), "v")
        item(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        readerItem(edit, "Find in PDF", #selector(ReaderController.focusSearch), "f")
        readerItem(edit, "Next Match", #selector(ReaderController.nextMatch), "g")
        readerItem(edit, "Previous Match", #selector(ReaderController.previousMatch), "g", [.command, .shift])
        readerItem(edit, "Edit PDF Text", #selector(ReaderController.editDocumentText))
        readerItem(edit, "Highlight Selected Text", #selector(ReaderController.highlightSelection), "h", [.command, .shift])

        let view = addMenu("View")
        readerItem(view, "Show or Hide Sidebar", #selector(ReaderController.toggleSidebar), "s", [.command, .option])
        readerItem(view, "Zoom In", #selector(ReaderController.zoomIn), "=")
        readerItem(view, "Zoom Out", #selector(ReaderController.zoomOut), "-")
        readerItem(view, "Fit to Window", #selector(ReaderController.fitPage), "0")
        item(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let page = addMenu("Page")
        readerItem(page, "Previous Page", #selector(ReaderController.previousPage), "[")
        readerItem(page, "Next Page", #selector(ReaderController.nextPage), "]")
        page.addItem(.separator())
        readerItem(page, "Rotate Left", #selector(ReaderController.rotateLeft))
        readerItem(page, "Rotate Right", #selector(ReaderController.rotateRight))
        readerItem(page, "Move Page Earlier", #selector(ReaderController.moveEarlier))
        readerItem(page, "Move Page Later", #selector(ReaderController.moveLater))
        readerItem(page, "Insert PDF After Page…", #selector(ReaderController.insertPDF))
        readerItem(page, "Delete Current Page", #selector(ReaderController.deletePage))

        let window = addMenu("Window")
        item(window, "Welcome to SioPDF", #selector(showWelcome), target: self)
        item(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        NSApp.windowsMenu = window
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = FolioApp()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    DispatchQueue.main.async {
        if NSDocumentController.shared.documents.isEmpty { delegate.showWelcome() }
    }
    app.run()
}
