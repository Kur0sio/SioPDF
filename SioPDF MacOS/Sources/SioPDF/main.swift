import AppKit
import UniformTypeIdentifiers

@MainActor
final class FolioApp: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSWindowDelegate,
                      NSTableViewDataSource, NSTableViewDelegate {
    private let updates = AppUpdates()
    private var welcome: NSWindow?
    private var finishedLaunch = false
    private var recentURLs: [URL] = []
    private let recentTable = NSTableView()
    private let recentScroll = NSScrollView()
    private lazy var noRecents = NSTextField(labelWithString: AppLanguage.text("No recent PDFs"))

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        if !AppLanguage.hasSelection { chooseInitialLanguage() }
        makeMenus()
        finishedLaunch = true
        if NSDocumentController.shared.documents.isEmpty { showWelcome() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.updates.checkOnLaunch() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        updates.installAfterTermination()
    }

    private func chooseInitialLanguage() {
        let suggested = AppLanguage.systemLanguage
        let alert = NSAlert()
        alert.messageText = AppLanguage.text("Choose your language", language: suggested)
        alert.addButton(withTitle: AppLanguage.text("Continue", language: suggested))
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26))
        popup.userInterfaceLayoutDirection = AppLanguage.layoutDirection(language: suggested)
        popup.setAccessibilityLabel(AppLanguage.text("Language", language: suggested))
        popup.addItem(withTitle: AppLanguage.text("Use System Language", language: suggested))
        popup.addItems(withTitles: AppLanguage.languages.map(\.name))
        alert.accessoryView = popup
        if alert.runModal() == .alertFirstButtonReturn, popup.indexOfSelectedItem > 0 {
            AppLanguage.save(AppLanguage.languages[popup.indexOfSelectedItem - 1].code)
        } else {
            AppLanguage.save(AppLanguage.systemChoice)
        }
    }

    @objc private func changeLanguage(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String, code != AppLanguage.selected else { return }
        AppLanguage.save(code)
        for item in sender.menu?.items ?? [] {
            item.state = (item.representedObject as? String) == code ? .on : .off
        }
        let alert = NSAlert()
        alert.messageText = AppLanguage.text("Restart SioPDF to apply the language change.", language: code)
        alert.addButton(withTitle: AppLanguage.text("OK", language: code))
        alert.runModal()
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
        guard finishedLaunch else { return }
        if welcome == nil { welcome = makeWelcome() }
        refreshRecentPDFs(NSDocumentController.shared.recentDocumentURLs)
        welcome?.makeKeyAndOrderFront(nil)
    }

    @objc func openDocument() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf] + OfficeDocumentConversion.extensions.compactMap {
            UTType(filenameExtension: $0)
        }
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = AppLanguage.text("Word and other text documents open as PDF copies.")
        panel.begin { [weak self] result in
            guard result == .OK, let self else { return }
            for url in panel.urls {
                self.openFile(at: url)
            }
        }
    }

    private func openFile(at url: URL) {
        guard OfficeDocumentConversion.extensions.contains(url.pathExtension.lowercased()) else {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                if let error, (error as NSError).code != NSUserCancelledError { NSApp.presentError(error) }
            }
            return
        }

        Task {
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try OfficeDocumentConversion.pdfData(from: url)
                }.value
                let document = FolioDocument()
                try document.read(from: data, ofType: "com.adobe.pdf")
                document.fileType = "com.adobe.pdf"
                document.displayName = url.deletingPathExtension().lastPathComponent
                showDocument(document)
                document.updateChangeCount(.changeDone)
            } catch {
                NSApp.presentError(error)
            }
        }
    }

    private func showDocument(_ document: FolioDocument) {
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
    }

    @objc private func createPDF() {
        do {
            let document = try FolioDocument.blank()
            showDocument(document)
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
        AppLanguage.applyLayout(to: row)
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
        let subtitle = NSTextField(labelWithString: AppLanguage.text("Read, mark up, and organize your PDFs."))
        subtitle.font = .systemFont(ofSize: 14)
        subtitle.textColor = .secondaryLabelColor

        let open = NSButton(title: AppLanguage.text("Open File…"), target: self, action: #selector(openDocument))
        open.bezelStyle = .rounded
        open.controlSize = .large
        open.keyEquivalent = "\r"
        let create = NSButton(title: AppLanguage.text("Create New PDF"), target: self, action: #selector(createPDF))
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
        AppLanguage.applyLayout(to: root)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: -7)
        ])
        return window
    }

    private func makeRecentList() -> NSView {
        let heading = NSTextField(labelWithString: AppLanguage.text("Recent PDFs"))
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
        recentTable.setAccessibilityLabel(AppLanguage.text("Recent PDFs"))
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

    @objc private func exportDocument(_ sender: NSMenuItem) {
        guard let document = NSDocumentController.shared.currentDocument as? FolioDocument,
              let format = sender.representedObject as? OfficeDocumentConversion.Format,
              let type = UTType(filenameExtension: format.rawValue) else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = document.fileURL?.deletingPathExtension().lastPathComponent ?? document.displayName
        panel.message = AppLanguage.text("Export editable text. Images, signatures, drawings, and the original PDF layout are omitted.")
        let export: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data = try document.officeExportData(as: format)
                Task {
                    do {
                        try await Task.detached(priority: .userInitiated) {
                            let output = try OfficeDocumentConversion.exportData(data, as: format)
                            try output.write(to: url, options: .atomic)
                        }.value
                    } catch {
                        NSApp.presentError(error)
                    }
                }
            } catch {
                NSApp.presentError(error)
            }
        }
        if let window = document.windowForSheet {
            panel.beginSheetModal(for: window, completionHandler: export)
        } else {
            panel.begin(completionHandler: export)
        }
    }

    @objc private func performReaderAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? String, let reader = currentReader else { return }
        _ = reader.perform(NSSelectorFromString(action))
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(exportDocument) { return currentReader != nil }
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
            let title = AppLanguage.text(title)
            let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            root.submenu = menu
            main.addItem(root)
            return menu
        }

        @discardableResult
        func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
                  _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: AppLanguage.text(title), action: action, keyEquivalent: key)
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
        let language = NSMenuItem(title: AppLanguage.text("Language"), action: nil, keyEquivalent: "")
        let languageMenu = NSMenu(title: language.title)
        let choices = [(code: AppLanguage.systemChoice, name: "Use System Language")] + AppLanguage.languages
        for choice in choices {
            let entry = item(languageMenu, choice.name, #selector(changeLanguage(_:)), target: self)
            entry.representedObject = choice.code
            entry.state = AppLanguage.selected == choice.code ? .on : .off
        }
        language.submenu = languageMenu
        app.addItem(language)
        app.addItem(.separator())
        item(app, "Hide SioPDF", #selector(NSApplication.hide(_:)), "h", target: NSApp)
        item(app, "Quit SioPDF", #selector(NSApplication.terminate(_:)), "q", target: NSApp)

        let file = addMenu("File")
        item(file, "New PDF", #selector(createPDF), "n", target: self)
        item(file, "Open…", #selector(openDocument), "o", target: self)
        file.addItem(.separator())
        item(file, "Close Window", #selector(NSWindow.performClose(_:)), "w")
        item(file, "Save", #selector(NSDocument.save(_:)), "s")
        item(file, "Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift])
        let export = NSMenuItem(title: AppLanguage.text("Export As"), action: nil, keyEquivalent: "")
        let formats = NSMenu(title: export.title)
        for format in OfficeDocumentConversion.Format.allCases {
            item(formats, format.menuTitle, #selector(exportDocument(_:)), target: self).representedObject = format
        }
        export.submenu = formats
        file.addItem(export)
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
    app.run()
}

enum OfficeDocumentConversion {
    enum Format: String, CaseIterable, Sendable {
        case docx, doc, word, odt, rtf, txt

        var menuTitle: String {
            switch self {
            case .docx: return "Word Document (.docx)…"
            case .doc: return "Word 97–2003 (.doc)…"
            case .word: return "Word Document with .word Extension…"
            case .odt: return "OpenDocument Text (.odt)…"
            case .rtf: return "Rich Text (.rtf)…"
            case .txt: return "Plain Text (.txt)…"
            }
        }

        var conversionFilter: String? {
            switch self {
            case .docx, .word: return "docx:Office Open XML Text"
            case .doc: return "doc:MS Word 97"
            case .odt: return "odt:writer8"
            case .rtf, .txt: return nil
            }
        }
    }

    static let extensions = Format.allCases.map(\.rawValue)

    enum ConversionError: LocalizedError {
        case converterUnavailable, conversionFailed(String), conversionTimedOut

        var errorDescription: String? {
            switch self {
            case .converterUnavailable:
                return "Install LibreOffice to convert between PDF, Word, and OpenDocument formats."
            case .conversionFailed(let format):
                return "LibreOffice could not convert this document to .\(format)."
            case .conversionTimedOut:
                return "Converting this document to PDF took too long."
            }
        }
    }

    static func pdfData(from source: URL) throws -> Data {
        try convert(sourceFilter: "pdf:writer_pdf_Export") { _ in source }
    }

    static func exportData(_ data: Data, as format: Format) throws -> Data {
        guard let filter = format.conversionFilter else { return data }
        return try convert(sourceFilter: filter) { directory in
            let input = directory.appendingPathComponent("document.rtf")
            try data.write(to: input, options: .atomic)
            return input
        }
    }

    private static func convert(sourceFilter: String, prepareInput: (URL) throws -> URL) throws -> Data {
        let outputExtension = String(sourceFilter.prefix { $0 != ":" })
        let files = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let applications = [URL(fileURLWithPath: "/Applications"), files.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        let appExecutables = applications.map {
            $0.appendingPathComponent("LibreOffice.app/Contents/MacOS/soffice")
        }
        let commandPaths = (env["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map {
            URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent("soffice")
        }
        guard let executable = (appExecutables + commandPaths).first(where: { files.isExecutableFile(atPath: $0.path) }) else {
            throw ConversionError.converterUnavailable
        }

        let directory = files.temporaryDirectory.appendingPathComponent("SioPDF-conversion-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let profile = directory.appendingPathComponent("profile", isDirectory: true)
        let userProfile = profile.appendingPathComponent("user", isDirectory: true)
        try files.createDirectory(at: userProfile, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let profileSettings = """
            <?xml version="1.0" encoding="UTF-8"?>
            <oor:items xmlns:oor="http://openoffice.org/2001/registry">
              <item oor:path="/org.openoffice.Office.Common/Security/Scripting">
                <prop oor:name="MacroSecurityLevel" oor:op="fuse"><value>3</value></prop>
              </item>
            </oor:items>
            """
        try profileSettings.write(to: userProfile.appendingPathComponent("registrymodifications.xcu"),
                                  atomically: true, encoding: .utf8)

        let source = try prepareInput(directory)

        // An isolated profile keeps conversion independent of any open LibreOffice windows.
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-env:UserInstallation=" + profile.absoluteString, "--headless", "--convert-to",
                             sourceFilter, "--outdir", directory.path, source.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        guard finished.wait(timeout: .now() + 120) == .success else {
            if process.isRunning { process.terminate() }
            throw ConversionError.conversionTimedOut
        }

        let output = directory.appendingPathComponent(source.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(outputExtension)
        guard process.terminationStatus == 0, let data = try? Data(contentsOf: output), !data.isEmpty else {
            throw ConversionError.conversionFailed(outputExtension)
        }
        return data
    }
}

enum AppLanguage {
    static let systemChoice = "system"
    static let languages = [
        (code: "en", name: "English"), (code: "tr", name: "Türkçe"), (code: "ru", name: "Русский"),
        (code: "ko", name: "한국어"), (code: "ja", name: "日本語"), (code: "zh-Hans", name: "简体中文"),
        (code: "ka", name: "ქართული"), (code: "ar", name: "العربية"), (code: "es", name: "Español"),
        (code: "fr", name: "Français"),
        (code: "de", name: "Deutsch")
    ]
    private static let preference = "SioPDFInterfaceLanguage"
    static var hasSelection: Bool { UserDefaults.standard.string(forKey: preference) != nil }
    static var selected: String { UserDefaults.standard.string(forKey: preference) ?? systemChoice }
    static let active = selected == systemChoice ? systemLanguage : selected
    static var systemLanguage: String {
        for preferred in Locale.preferredLanguages {
            guard let first = preferred.split(separator: "-").first else { continue }
            if first == "zh" { return "zh-Hans" }
            if languages.contains(where: { $0.code == first }) { return String(first) }
        }
        return "en"
    }

    private static let translations: [String: [String: String]] = {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "InterfaceTranslations", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode([String: [String: String]].self, from: data) else { return [:] }
        return table
    }()

    static func save(_ code: String) { UserDefaults.standard.set(code, forKey: preference) }

    static func text(_ key: String, language: String = active) -> String {
        translations[language == systemChoice ? systemLanguage : language]?[key] ?? key
    }

    static func layoutDirection(language: String = active) -> NSUserInterfaceLayoutDirection {
        (language == systemChoice ? systemLanguage : language) == "ar" ? .rightToLeft : .leftToRight
    }

    @MainActor
    static func applyLayout(to view: NSView, excluding fixedContent: NSView? = nil) {
        if view === fixedContent {
            view.userInterfaceLayoutDirection = .leftToRight
            return
        }

        view.userInterfaceLayoutDirection = layoutDirection()
        // Leave the private view hierarchies of AppKit controls and tables alone.
        let children: [NSView]
        if let stack = view as? NSStackView {
            children = stack.arrangedSubviews
        } else if let scroll = view as? NSScrollView {
            children = [scroll.documentView].compactMap { $0 }
        } else if view is NSControl {
            children = []
        } else {
            children = view.subviews
        }
        for child in children { applyLayout(to: child, excluding: fixedContent) }
    }
}
