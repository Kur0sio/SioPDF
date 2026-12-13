import AppKit
import PDFKit
import QuartzCore
import UniformTypeIdentifiers

final class ReaderController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, PDFDocumentDelegate {
    private static let swatchSize: CGFloat = 30
    private static let swatchSpacing: CGFloat = 4
    private static let swatchPadding = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)

    private enum ColorTool: String {
        case highlight = "Highlight"
        case pen = "Pen"
        case text = "Text"

        var defaultColor: NSColor {
            switch self {
            case .highlight: return NSColor(calibratedRed: 1, green: 0.80, blue: 0.14, alpha: 1)
            case .pen: return MarkupView.defaultInkColor
            case .text: return .black
            }
        }

        var choices: [(name: String, color: NSColor)] {
            [("Default", defaultColor), ("Yellow", .systemYellow), ("Orange", .systemOrange),
             ("Red", .systemRed), ("Pink", .systemPink), ("Purple", .systemPurple),
             ("Blue", .systemBlue), ("Green", .systemGreen), ("Black", .black)]
        }
    }

    private static let basicTools: [MarkupTool] = [.pointer, .note, .replace]
    private unowned let document: FolioDocument
    private let pdfView = MarkupView()
    private let sidebar = NSStackView()
    private let search = NSSearchField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let section = NSTextField(labelWithString: AppLanguage.text("Pages"))
    private let clearSearch = NSButton(title: "Clear", target: nil, action: nil)
    private static let pageDragType = NSPasteboard.PasteboardType("app.foliopdf.sidebar-page")
    private weak var addPageButton: NSButton?
    private weak var deletePageButton: NSButton?
    private weak var activeWritingPage: PDFPage?
    private var openedWritingPage = false
    private let pageField = NSTextField()
    private let pageCount = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let zoom = NSTextField()
    private let tools = NSSegmentedControl(
        labels: ReaderController.basicTools.map { AppLanguage.text($0.rawValue) }, trackingMode: .selectOne, target: nil, action: nil
    )
    private var thumbnails: [Int: NSImage] = [:]
    private var matches: [PDFSelection] = []
    private var searchActive = false
    private var searchRunning = false
    private var markupButtons: [NSButton] = []
    private weak var highlightButton: MarkupToggleButton?
    private weak var penButton: MarkupToggleButton?
    private weak var textButton: MarkupToggleButton?
    private weak var eraserButton: MarkupToggleButton?
    private weak var photoButton: NSSegmentedControl?
    private weak var signatureButton: MarkupToggleButton?
    private var pendingImage: (kind: ImageMarkupKind, data: Data, size: CGSize)?
    private struct PagePlacement {
        let pageIndex: Int
        let point: CGPoint
    }
    private var floatingPlacement: PagePlacement?
    private let eraserPopover = NSPopover()
    private let notePopover = NSPopover()
    private let swatchPopover = NSPopover()
    private var swatchTool: ColorTool?
    private var selectedSwatches: [ColorTool: Int] = [:]
    private weak var penWidthPreview: PenWidthPreview?
    private var highlightColor = ColorTool.highlight.defaultColor
    private var textColor = ColorTool.text.defaultColor
    private var newTextStyle = TextBoxStyle()
    private let formattingBar = TextFormattingBar()
    private let floatingFormattingBar = TextFormattingBar(compact: true)
    private var floatingPanel: NSVisualEffectView?
    private var floatingColorButtons: [NSButton] = []
    private weak var undoButton: NSButton?
    private weak var redoButton: NSButton?
    private var isHighlighting = false
    private var isSelectingSearchResult = false
    private var lastHighlightedRegions: [Int: [CGRect]] = [:]
    private var highlightTimer: Timer?
    private var observingDocument: PDFDocument?
    private var pageChangeZoom: (fit: Bool, scale: CGFloat)?
    private var saveButton: NSButton?

    private let tutorialPreferences: UserDefaults
    private let signatureStore: () throws -> SavedSignatureStore

    init(document: FolioDocument, tutorialPreferences: UserDefaults = .standard,
         signatureStore: @escaping () throws -> SavedSignatureStore = SavedSignatureStore.local) {
        self.document = document
        self.tutorialPreferences = tutorialPreferences
        self.signatureStore = signatureStore
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ReaderController uses code-based layout") }

    override func loadView() {
        let root = NSView()
        view = root
        let toolbar = makeToolbar()
        let footer = makeFooter()
        configureSidebar()
        pdfView.userInterfaceLayoutDirection = .leftToRight
        pdfView.displayMode = .singlePageContinuous
        pdfView.backgroundColor = .windowBackgroundColor
        pdfView.pageShadowsEnabled = true
        pdfView.minScaleFactor = 0.05
        pdfView.maxScaleFactor = 8
        pdfView.canMarkAnswers = { [weak self] in self?.document.canAnnotate == true }
        pdfView.onAnswerClick = { [weak self] page, bounds in self?.document.toggleAnswer(on: page, in: bounds) }
        pdfView.onPoint = { [weak self] tool, page, point in self?.placeMarkup(tool, on: page, at: point) }
        pdfView.onErase = { [weak self] in self?.document.eraseAnnotations($0) }
        pdfView.onNoteOpen = { [weak self] annotation, anchor in self?.openNote(annotation, at: anchor) }
        pdfView.onTextEdit = { [weak self] page, line, text in
            guard let self else { return }
            do {
                var replacement = line
                replacement.text = text
                try self.document.replaceText(on: page, with: replacement)
            } catch { self.presentError(error) }
        }
        pdfView.onBoxEdit = { [weak self] page, annotation, text in
            self?.document.editTextBox(annotation, on: page, text: text)
        }
        pdfView.onBoxMove = { [weak self] page, annotation, bounds in
            self?.document.moveTextBox(annotation, on: page, to: bounds)
        }
        pdfView.onBoxResize = { [weak self] page, annotation, bounds in
            self?.document.resizeTextBox(annotation, on: page, to: bounds)
        }
        pdfView.onBoxWidth = { [weak self] page, annotation, bounds in
            self?.document.changeTextBoxWidth(annotation, on: page, to: bounds)
        }
        pdfView.onBoxAdd = { [weak self] page, point, text, style in
            self?.addText(text, isNote: false, on: page, at: point, style: style)
        }
        pdfView.onBoxFormat = { [weak self] page, annotation, style in
            self?.document.formatTextBox(annotation, on: page, style: style)
        }
        pdfView.onBoxColor = { [weak self] page, annotation, color in
            self?.document.colorTextBox(annotation, on: page, color: color)
        }
        pdfView.onBeginPageWriting = { [weak self] page, point in
            self?.startWriting(on: page, at: point) ?? false
        }
        pdfView.onPageWritingChanged = { [weak self] page, annotation, text in
            try self?.document.writePageBody(text, on: page, annotation: annotation)
        }
        pdfView.onPageWritingFull = { [weak self] in
            self?.status.stringValue = AppLanguage.text("This page is full. Use New Page in the sidebar to continue.")
            NSSound.beep()
        }
        pdfView.onContinuePageWriting = { [weak self] page, attributes in
            guard let self else { return }
            guard self.document.canAssemble else {
                self.status.stringValue = AppLanguage.text("This page is full. This PDF restricts adding pages.")
                NSSound.beep()
                return
            }
            self.insertWritingPage(after: self.document.pdf.index(for: page), typingAttributes: attributes)
        }
        pdfView.onPhotoMenu = { [weak self] page, annotation in self?.photoMenu(for: annotation, on: page) }
        pdfView.onPageContextMenu = { [weak self] page, point in self?.pageMenu(on: page, at: point) }
        pdfView.onShowTextToolbar = { [weak self] in self?.showFloatingTextToolbar(at: $0) }
        pdfView.canEditPageText = { [weak self] in self?.document.canReplaceText == true }
        pdfView.onFormattingContextChanged = { [weak self] in self?.refreshFormatting() }
        pdfView.isFormattingClick = { [weak self] event in
            guard let self else { return false }
            let controls: [NSView?] = [self.formattingBar, self.undoButton, self.redoButton, self.floatingPanel]
            return controls.compactMap { $0 }.contains {
                event.window === $0.window && $0.bounds.contains($0.convert(event.locationInWindow, from: nil))
            }
        }
        formattingBar.onChange = { [weak self] style in self?.applyTextStyle(style) }
        floatingFormattingBar.onChange = { [weak self] style in self?.applyTextStyle(style) }
        pdfView.onStroke = { [weak self] page, points in self?.addInk(on: page, points: points) }
        let canvas = NSView()
        canvas.clipsToBounds = true
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        canvas.addSubview(pdfView)
        NSLayoutConstraint.activate([
            pdfView.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: canvas.topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: canvas.bottomAnchor)
        ])
        pdfView.addLiveMarkup(to: canvas)
        pdfView.addTextLayer(to: canvas)
        let body = NSStackView(views: [sidebar, canvas])
        body.spacing = 0
        body.orientation = .horizontal
        sidebar.widthAnchor.constraint(equalToConstant: 212).isActive = true
        sidebar.setHuggingPriority(.required, for: .horizontal)
        canvas.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let content = NSStackView(views: [toolbar, separator(), formattingBar, separator(), body, separator(), footer])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 0
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        AppLanguage.applyLayout(to: root, excluding: canvas)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        for row in content.arrangedSubviews {
            row.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdfView)
        notifications.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: pdfView)
        notifications.addObserver(self, selector: #selector(selectionChanged), name: .PDFViewSelectionChanged, object: pdfView)
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            notifications.addObserver(self, selector: #selector(refreshHistoryButtons), name: name, object: nil)
        }
        reloadPDF()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard !openedWritingPage else { return }
        openedWritingPage = true
        if let page = pdfView.currentPage { startWriting(on: page) }
        checkForPrintedAnswers(in: document.pdf, from: 0)
    }

    private func checkForPrintedAnswers(in pdf: PDFDocument, from index: Int) {
        let tutorial = VideoTutorial.printedAnswers
        guard document.canAnnotate, !tutorialPreferences.bool(forKey: tutorial.optOutKey), index < pdf.pageCount else { return }
        DispatchQueue.main.async { [weak self, weak pdf] in
            guard let self, let pdf, self.document.pdf === pdf, let window = self.view.window,
                  window.isVisible, !self.tutorialPreferences.bool(forKey: tutorial.optOutKey) else { return }
            if window.attachedSheet != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak pdf] in
                    if let pdf { self?.checkForPrintedAnswers(in: pdf, from: index) }
                }
            } else if let page = pdf.page(at: index), PrintedAnswer.hasTarget(on: page) {
                tutorial.showIfNeeded(on: window, preferences: self.tutorialPreferences)
            } else {
                self.checkForPrintedAnswers(in: pdf, from: index + 1)
            }
        }
    }

    deinit {
        highlightTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    private func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    private func makeToolbar() -> NSView {
        let open = iconButton("folder", "Open File", #selector(openPDF))
        let save = iconButton("square.and.arrow.down", "Save PDF", #selector(savePDF))
        saveButton = save
        let sidebarSymbol = AppLanguage.layoutDirection() == .rightToLeft ? "sidebar.right" : "sidebar.left"
        let sidebarButton = iconButton(sidebarSymbol, "Show or Hide Sidebar", #selector(toggleSidebar))
        let undo = iconButton("arrow.uturn.backward", "Undo", #selector(undoChange))
        let redo = iconButton("arrow.uturn.forward", "Redo", #selector(redoChange))
        undoButton = undo
        redoButton = redo
        let highlight = MarkupToggleButton(symbol: "highlighter", label: "Highlight", target: self,
                                           action: #selector(toggleHighlight))
        highlightButton = highlight
        let pen = MarkupToggleButton(symbol: "pencil.tip", label: "Pen", target: self,
                                     action: #selector(togglePen))
        penButton = pen
        let text = makeTextToolButton()
        textButton = text
        let eraser = MarkupToggleButton(symbol: "eraser", label: "Erase", target: self,
                                        action: #selector(toggleEraser))
        eraserButton = eraser
        let photo = NSSegmentedControl.folioIconSegment("photo", label: "Add Photo",
                                                        target: self, action: #selector(choosePhoto))
        photoButton = photo
        let signature = MarkupToggleButton(symbol: "signature", label: "Signature", target: self,
                                           action: #selector(showSignatureOptions(_:)))
        signatureButton = signature
        markupButtons = [highlight, pen, text, eraser, signature]

        tools.target = self
        tools.action = #selector(toolChanged)
        tools.selectedSegment = 0
        tools.segmentStyle = .rounded
        for (index, tool) in Self.basicTools.enumerated() {
            tools.setToolTip(tool.hint, forSegment: index)
        }

        let pages = iconButton("ellipsis.circle", "Page Actions", #selector(showPageActions))
        let spacer = NSView()
        let row = rowStack([open, save, sidebarButton, undo, redo, spacer, highlight, pen, eraser, text, photo, signature,
                            tools, pages])
        // Keep the editing controls right-aligned by stretching the gap after Undo and Redo.
        let preferredSpacerWidth = spacer.widthAnchor.constraint(equalToConstant: 0)
        preferredSpacerWidth.priority = .fittingSizeCompression
        preferredSpacerWidth.isActive = true
        tools.setContentHuggingPriority(.required, for: .horizontal)
        row.edgeInsets = NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)
        return row
    }

    private func applyTextStyle(_ style: TextBoxStyle) {
        guard pdfView.isEditingPageText ? document.canReplaceText : document.canAnnotate else { return }
        if pdfView.writingEditor != nil {
            pdfView.formatPageWriting(style)
        } else if !pdfView.formatInlineText(style) {
            if let selection = pdfView.formattingSelection {
                document.formatTextBox(selection.annotation, on: selection.page, style: style)
            } else {
                newTextStyle = style
            }
        }
        refreshFormatting()
    }

    private func refreshFormatting() {
        let style = pdfView.writingStyle ?? pdfView.inlineTextStyle ?? pdfView.formattingSelection?.annotation.textBoxStyle ?? newTextStyle
        let enabled = pdfView.isEditingPageText ? document.canReplaceText : document.canAnnotate
        formattingBar.update(style, enabled: enabled)
        if let floatingPanel {
            if pdfView.inlineTextStyle == nil {
                floatingPanel.removeFromSuperview()
                self.floatingPanel = nil
                floatingPlacement = nil
                floatingColorButtons.removeAll()
            } else {
                floatingFormattingBar.update(style, enabled: enabled)
                let color = pdfView.inlineTextColor?.usingColorSpace(.deviceRGB)
                for (button, choice) in zip(floatingColorButtons, ColorTool.text.choices) {
                    button.image = swatchImage(color: choice.color, diameter: 19,
                                               selected: choice.color.usingColorSpace(.deviceRGB) == color)
                }
            }
        }
        refreshHistoryButtons()
    }

    private func showFloatingTextToolbar(at windowPoint: CGPoint) {
        guard pdfView.inlineTextStyle != nil else { return }
        let position = pdfView.convert(windowPoint, from: nil)
        floatingPlacement = pdfView.page(for: position, nearest: false).map {
            PagePlacement(pageIndex: document.pdf.index(for: $0), point: pdfView.convert(position, to: $0))
        }
        let panel = floatingPanel ?? makeFloatingTextPanel()
        floatingPanel = panel
        refreshFormatting()
        guard let content = panel.subviews.first else { return }
        let size = content.fittingSize
        let point = view.convert(windowPoint, from: nil)
        let gap: CGFloat = 24
        let x = min(view.bounds.maxX - size.width - 8, max(view.bounds.minX + 8, point.x - 18))
        let y = point.y + gap + size.height <= view.bounds.maxY - 8
            ? point.y + gap : max(view.bounds.minY + 8, point.y - size.height - gap)
        panel.frame = NSRect(origin: CGPoint(x: x, y: y), size: size)
        if panel.superview == nil { view.addSubview(panel, positioned: .above, relativeTo: nil) }
    }

    private func makeFloatingTextPanel() -> NSVisualEffectView {
        let panel = NSVisualEffectView()
        panel.material = .popover
        panel.blendingMode = .withinWindow
        panel.state = .active
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 9
        panel.layer?.masksToBounds = true
        panel.layer?.borderWidth = 1
        panel.layer?.borderColor = NSColor.separatorColor.cgColor
        floatingColorButtons = ColorTool.text.choices.enumerated().map { index, choice in
            let button = NSButton(image: swatchImage(color: choice.color, diameter: 19), target: self,
                                  action: #selector(chooseFloatingTextColor))
            button.isBordered = false
            button.title = ""
            button.tag = index
            button.setAccessibilityLabel(choice.name)
            button.toolTip = choice.name
            button.widthAnchor.constraint(equalToConstant: 23).isActive = true
            button.heightAnchor.constraint(equalToConstant: 22).isActive = true
            return button
        }
        let cut = FloatingIconButton(symbol: "scissors", label: "Cut", target: self, action: #selector(cutInlineText))
        let copy = FloatingIconButton(symbol: "doc.on.doc", label: "Copy", target: self, action: #selector(copyInlineText))
        let paste = FloatingIconButton(symbol: "clipboard", label: "Paste", target: self, action: #selector(pasteInlineText))
        let signature = FloatingIconButton(symbol: "signature", label: "Insert Signature", target: self,
                                           action: #selector(insertSignatureFromTextToolbar(_:)))
        signature.isEnabled = document.canAnnotate
        let colorRow = rowStack(floatingColorButtons + [NSView(), cut, copy, paste, signature])
        colorRow.spacing = 3
        let content = NSStackView(views: [floatingFormattingBar, colorRow])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 3
        content.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        content.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(content)
        AppLanguage.applyLayout(to: panel)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            content.topAnchor.constraint(equalTo: panel.topAnchor),
            content.bottomAnchor.constraint(equalTo: panel.bottomAnchor)
        ])
        return panel
    }

    @objc private func chooseFloatingTextColor(_ sender: NSButton) {
        let choices = ColorTool.text.choices
        guard choices.indices.contains(sender.tag) else { return }
        let color = choices[sender.tag].color
        _ = pdfView.colorInlineText(color.usingColorSpace(.deviceRGB) ?? color)
    }

    @objc private func cutInlineText() { pdfView.sendInlineTextAction(#selector(NSText.cut(_:))) }
    @objc private func copyInlineText() { pdfView.sendInlineTextAction(#selector(NSText.copy(_:))) }
    @objc private func pasteInlineText() { pdfView.sendInlineTextAction(#selector(NSText.paste(_:))) }

    @objc private func refreshHistoryButtons() {
        undoButton?.isEnabled = pdfView.inlineUndoManager?.canUndo == true || document.undoManager?.canUndo == true
        redoButton?.isEnabled = pdfView.inlineUndoManager?.canRedo == true || document.undoManager?.canRedo == true
    }

    @objc private func undoChange() {
        if let editor = pdfView.inlineUndoManager, editor.canUndo { editor.undo() }
        else { document.undoManager?.undo() }
        refreshFormatting()
    }

    @objc private func redoChange() {
        if let editor = pdfView.inlineUndoManager, editor.canRedo { editor.redo() }
        else { document.undoManager?.redo() }
        refreshFormatting()
    }

    @objc private func toggleHighlight(_ sender: MarkupToggleButton) {
        if isHighlighting {
            setHighlighting(false)
            return
        }
        sender.setActive(false)
        showSwatches(for: .highlight, below: sender)
    }

    @objc private func togglePen(_ sender: MarkupToggleButton) {
        if pdfView.tool == .ink {
            setTool(.pointer)
            return
        }
        sender.setActive(false)
        showSwatches(for: .pen, below: sender)
    }

    @objc private func toggleText(_ sender: MarkupToggleButton) {
        if pdfView.tool == .text {
            setTool(.pointer)
            return
        }
        sender.setActive(false)
        showSwatches(for: .text, below: sender)
    }

    @objc private func toggleEraser(_ sender: MarkupToggleButton) {
        if pdfView.tool == .eraser {
            setTool(.pointer)
            return
        }
        sender.setActive(false)
        if eraserPopover.isShown {
            eraserPopover.close()
            return
        }
        let buttons = EraseMode.allCases.enumerated().map { index, mode in
            let button = NSButton(title: AppLanguage.text(mode.rawValue), target: self, action: #selector(chooseEraseMode))
            button.bezelStyle = .rounded
            button.tag = index
            return button
        }
        let row = rowStack(buttons)
        row.edgeInsets = NSEdgeInsets(top: 7, left: 8, bottom: 7, right: 8)
        let controller = NSViewController()
        controller.view = row
        eraserPopover.contentViewController = controller
        eraserPopover.contentSize = row.fittingSize
        eraserPopover.behavior = .transient
        eraserPopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: sender.isFlipped ? .maxY : .minY)
    }

    @objc private func chooseEraseMode(_ sender: NSButton) {
        guard EraseMode.allCases.indices.contains(sender.tag) else { return }
        pdfView.eraseMode = EraseMode.allCases[sender.tag]
        eraserPopover.close()
        setTool(.eraser)
    }

    private func showSwatches(for tool: ColorTool, below sender: NSButton) {
        if swatchPopover.isShown {
            swatchPopover.close()
            if swatchTool == tool { return }
        }
        swatchTool = tool
        let buttons = tool.choices.enumerated().map { index, choice in
            let selected = index == (selectedSwatches[tool] ?? 0)
            let image = swatchImage(color: choice.color, diameter: 26, selected: selected)
            let button = NSButton(image: image, target: self, action: #selector(chooseSwatch))
            button.title = ""
            button.isBordered = false
            button.tag = index
            button.setAccessibilityLabel(choice.name)
            button.widthAnchor.constraint(equalToConstant: Self.swatchSize).isActive = true
            button.heightAnchor.constraint(equalToConstant: Self.swatchSize).isActive = true
            return button
        }
        let swatches = rowStack(buttons)
        swatches.spacing = Self.swatchSpacing
        let layout = tool == .pen ? makePenPicker(swatches: swatches) : swatches
        let content = NSViewController()
        content.view = NSView()
        content.view.addSubview(layout)
        AppLanguage.applyLayout(to: content.view)
        layout.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            layout.leadingAnchor.constraint(equalTo: content.view.leadingAnchor, constant: Self.swatchPadding.left),
            layout.trailingAnchor.constraint(equalTo: content.view.trailingAnchor, constant: -Self.swatchPadding.right),
            layout.centerYAnchor.constraint(equalTo: content.view.centerYAnchor)
        ])
        swatchPopover.contentViewController = content
        resizeSwatchPicker()
        swatchPopover.behavior = .transient
        swatchPopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: sender.isFlipped ? .maxY : .minY)
    }

    private func resizeSwatchPicker() {
        guard let tool = swatchTool, let content = swatchPopover.contentViewController else { return }
        let zoom = pdfView.scaleFactor
        if tool == .pen {
            penWidthPreview?.setZoom(zoom)
            penWidthPreview?.setDiameter(pdfView.displayedInkWidth, animate: false)
        }
        let count = CGFloat(tool.choices.count)
        let width = count * Self.swatchSize + (count - 1) * Self.swatchSpacing
            + Self.swatchPadding.left + Self.swatchPadding.right
        let height = Self.swatchSize + Self.swatchPadding.top + Self.swatchPadding.bottom
        let size = NSSize(width: width, height: tool == .highlight ? height : height + Self.swatchSpacing + PenWidthPreview.rowHeight(at: zoom))
        content.preferredContentSize = size
        swatchPopover.contentSize = size
    }

    private func makePenPicker(swatches: NSStackView) -> NSStackView {
        let width = NSSlider(value: Double(pdfView.inkWidth), minValue: 1, maxValue: Double(MarkupView.maximumInkWidth),
                             target: self, action: #selector(changePenWidth))
        width.isContinuous = true
        width.controlSize = .small
        width.setAccessibilityLabel("Pen Width")
        width.toolTip = "Pen stroke width"
        let preview = PenWidthPreview(color: pdfView.inkColor)
        penWidthPreview = preview
        let widthRow = rowStack([width, preview])
        widthRow.spacing = 8
        let layout = NSStackView(views: [swatches, widthRow])
        layout.orientation = .vertical
        layout.alignment = .leading
        layout.spacing = Self.swatchSpacing
        widthRow.widthAnchor.constraint(equalTo: swatches.widthAnchor).isActive = true
        return layout
    }

    @objc private func changePenWidth(_ sender: NSSlider) {
        let width = (sender.doubleValue * 2).rounded() / 2
        sender.doubleValue = width
        pdfView.inkWidth = width
        penWidthPreview?.setDiameter(pdfView.displayedInkWidth, animate: true)
    }

    @objc private func chooseSwatch(_ sender: NSButton) {
        guard document.canAnnotate, let tool = swatchTool, tool.choices.indices.contains(sender.tag) else { return }
        selectedSwatches[tool] = sender.tag
        swatchPopover.close()
        applyMarkupColor(tool.choices[sender.tag].color, for: tool)
    }

    private func swatchImage(color: NSColor, diameter: CGFloat, selected: Bool = false) -> NSImage {
        NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
            let swatch = NSBezierPath(ovalIn: rect.insetBy(dx: selected ? 3 : 1, dy: selected ? 3 : 1))
            color.setFill()
            swatch.fill()
            NSColor.separatorColor.setStroke()
            swatch.stroke()
            if selected {
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
                ring.lineWidth = 1.5
                NSColor.controlAccentColor.setStroke()
                ring.stroke()
            }
            return true
        }
    }

    private func makeTextToolButton() -> MarkupToggleButton {
        let glyph = NSAttributedString(string: "T", attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .bold),
            .foregroundColor: NSColor.black
        ])
        let icon = NSImage(size: NSSize(width: 18, height: 20), flipped: false) { rect in
            let size = glyph.size()
            glyph.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            return true
        }
        icon.isTemplate = true
        return MarkupToggleButton(image: icon, label: "Text", target: self, action: #selector(toggleText))
    }

    private func applyMarkupColor(_ choice: NSColor, for tool: ColorTool) {
        let color = choice.usingColorSpace(.deviceRGB) ?? choice
        switch tool {
        case .highlight:
            if highlightColor != color { lastHighlightedRegions = [:] }
            highlightColor = color
            setTool(.pointer)
            setHighlighting(true)
            highlightSelection(keepingSelection: true)
        case .pen:
            pdfView.inkColor = color
            setTool(.ink)
        case .text:
            textColor = color
            setTool(.text)
        }
    }

    private func makeFooter() -> NSView {
        pageField.alignment = .right
        pageField.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        pageField.widthAnchor.constraint(equalToConstant: 45).isActive = true
        pageField.toolTip = "Enter a page number and press Return"
        pageField.setAccessibilityLabel("Current page")
        pageField.target = self
        pageField.action = #selector(goToPage)
        pageCount.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        pageCount.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let rtl = AppLanguage.layoutDirection() == .rightToLeft
        let previous = iconButton(rtl ? "chevron.right" : "chevron.left", "Previous Page", #selector(previousPage))
        let next = iconButton(rtl ? "chevron.left" : "chevron.right", "Next Page", #selector(nextPage))
        let fit = iconButton("arrow.up.left.and.arrow.down.right", "Fit to Window", #selector(fitPage))
        let zoomOut = iconButton("minus.magnifyingglass", "Zoom Out", #selector(zoomOut))
        let zoomIn = iconButton("plus.magnifyingglass", "Zoom In", #selector(zoomIn))
        zoom.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        zoom.alignment = .center
        zoom.widthAnchor.constraint(equalToConstant: 60).isActive = true
        zoom.toolTip = "Enter a zoom percentage and press Return"
        zoom.setAccessibilityLabel("Zoom percentage")
        zoom.target = self
        zoom.action = #selector(applyZoomPercentage)
        zoom.cell?.sendsActionOnEndEditing = true
        let row = rowStack([previous, pageField, pageCount, next, NSView(), status, fit, zoomOut, zoom, zoomIn])
        row.setCustomSpacing(12, after: status)
        row.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 14)
        return row
    }

    private func configureSidebar() {
        sidebar.orientation = .vertical
        sidebar.alignment = .leading
        sidebar.spacing = 8
        sidebar.edgeInsets = NSEdgeInsets(top: 14, left: 12, bottom: 10, right: 12)
        search.placeholderString = AppLanguage.text("Search PDF")
        search.alignment = .natural
        search.sendsWholeSearchString = true
        search.target = self
        search.action = #selector(runSearch)
        section.font = .systemFont(ofSize: 12, weight: .semibold)
        clearSearch.bezelStyle = .inline
        clearSearch.target = self
        clearSearch.action = #selector(clearSearchResults)
        clearSearch.isHidden = true
        let add = iconButton("plus", "New Page", #selector(addWritingPage))
        addPageButton = add
        let remove = iconButton("trash", "Delete Page", #selector(deletePage))
        deletePageButton = remove
        let heading = rowStack([section, NSView(), clearSearch, add, remove])
        heading.heightAnchor.constraint(equalToConstant: 25).isActive = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Page"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.rowHeight = 120
        table.intercellSpacing = NSSize(width: 0, height: 4)
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.setAccessibilityLabel("PDF pages and search results")
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([Self.pageDragType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        for item in [search, heading, scroll] {
            sidebar.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: sidebar.widthAnchor, constant: -24).isActive = true
        }
    }

    private func rowStack(_ items: [NSView]) -> NSStackView {
        let row = NSStackView(views: items)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    private func iconButton(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        return iconButton(image, label, action)
    }

    private func iconButton(_ image: NSImage, _ label: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: image, target: self, action: action)
        button.bezelStyle = .texturedRounded
        button.controlSize = .regular
        button.toolTip = AppLanguage.text(label)
        button.setAccessibilityLabel(AppLanguage.text(label))
        button.widthAnchor.constraint(equalToConstant: 32).isActive = true
        return button
    }

    func reloadPDF(showing index: Int = 0) {
        guard isViewLoaded else { return }
        stopWriting()
        cancelPendingHighlight()
        lastHighlightedRegions = [:]
        let tool = pdfView.tool
        let oldScale = pdfView.scaleFactor
        let fit = pdfView.autoScales
        let hasDocument = pdfView.document != nil
        let anchor = pdfView.currentDestination
        let anchorIndex = anchor?.page.flatMap { pdfView.document?.index(for: $0) }
        pdfView.discardInlineEdit()
        observingDocument?.delegate = nil
        observingDocument?.cancelFindString()
        observingDocument = document.pdf
        document.pdf.delegate = self
        pdfView.showDocument(document.pdf)
        pdfView.autoScales = !hasDocument || fit
        if hasDocument && !fit { pdfView.scaleFactor = oldScale }
        for (index, tool) in Self.basicTools.enumerated() {
            let enabled = tool == .pointer || (tool == .replace ? canEditDocumentText : document.canAnnotate)
            tools.setEnabled(enabled, forSegment: index)
        }
        saveButton?.isEnabled = document.canSave
        addPageButton?.isEnabled = document.canAssemble
        for button in markupButtons { button.isEnabled = document.canAnnotate }
        photoButton?.isEnabled = document.canAnnotate
        if !document.canAnnotate { setHighlighting(false) }
        switch tool {
        case .replace where canEditDocumentText: setTool(.replace)
        case .ink where document.canAnnotate, .text where document.canAnnotate,
             .eraser where document.canAnnotate: setTool(tool)
        default: setTool(.pointer)
        }
        pagesChanged(showing: document.pdf.page(at: index), resetView: false)
        if let anchor, anchorIndex == index, let page = document.pdf.page(at: index) {
            pdfView.go(to: PDFDestination(page: page, at: anchor.point))
        }
        refreshFormatting()
    }

    @objc private func addWritingPage() {
        guard document.canAssemble else { return }
        insertWritingPage(after: currentPageIndex)
    }

    private func insertWritingPage(after pageIndex: Int, typingAttributes: [NSAttributedString.Key: Any]? = nil) {
        guard (0..<document.pdf.pageCount).contains(pageIndex) else { return }
        let index = pageIndex + 1
        do {
            finishTextEdit()
            try document.addWritingPage(at: index)
            if let page = document.pdf.page(at: index) { startWriting(on: page, typingAttributes: typingAttributes) }
        } catch { presentError(error) }
    }

    @discardableResult
    private func startWriting(on page: PDFPage, at point: CGPoint? = nil,
                              typingAttributes: [NSAttributedString.Key: Any]? = nil) -> Bool {
        guard document.canAnnotate, let body = page.annotations.first(where: \.isWritingBody) else { return false }
        if pdfView.tool != .pointer && pdfView.tool != .replace { setTool(.pointer) }
        activeWritingPage = page
        pdfView.beginPageWriting(on: page, annotation: body, at: point, typingAttributes: typingAttributes)
        updateToolStatus()
        return true
    }

    private func stopWriting() {
        guard let page = activeWritingPage else { return }
        activeWritingPage = nil
        pdfView.endPageWriting()
        let index = document.pdf.index(for: page)
        if (0..<table.numberOfRows).contains(index), !searchActive {
            table.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integer: 0))
        }
        updateToolStatus()
    }

    func pageBodyChanged(on page: PDFPage, annotation: PDFAnnotation) {
        thumbnails.removeValue(forKey: document.pdf.index(for: page))
        pdfView.updatePageWriting(from: annotation)
        pdfView.invalidateMarkup(on: [page])
        refreshFormatting()
    }

    func annotationsChanged(on pages: [PDFPage]) {
        for page in pages {
            thumbnails.removeValue(forKey: document.pdf.index(for: page))
        }
        pdfView.invalidateMarkup(on: pages)
        refreshFormatting()
        table.reloadData()
        syncSidebar()
    }

    var hasLiveMarkup: Bool { pdfView.hasLiveMarkup }

    func withNativeMarkup<T>(on page: PDFPage? = nil, _ body: () -> T) -> T {
        pdfView.withNativeMarkup(on: page, body)
    }

    func prepareForPageChange() {
        stopWriting()
        cancelPendingHighlight()
        searchRunning = false
        document.pdf.cancelFindString()
        pageChangeZoom = (pdfView.autoScales, pdfView.scaleFactor)
        pdfView.showDocument(nil)
    }

    func pagesChanged(showing page: PDFPage?, resetView: Bool = true) {
        clearSearchResults()
        thumbnails.removeAll()
        if resetView {
            if pageChangeZoom == nil { prepareForPageChange() }
            let zoom = pageChangeZoom
            pageChangeZoom = nil
            pdfView.showDocument(document.pdf)
            if let zoom {
                if zoom.fit { pdfView.autoScales = true } else { pdfView.scaleFactor = zoom.scale }
            }
        }
        if let page { pdfView.go(to: page) }
        table.reloadData()
        pageChanged()
        scaleChanged()
    }

    var currentPageIndex: Int { pageIndex ?? 0 }

    private var pageIndex: Int? {
        guard let page = pdfView.currentPage else { return nil }
        let index = document.pdf.index(for: page)
        return (0..<document.pdf.pageCount).contains(index) ? index : nil
    }

    @objc private func pageChanged() {
        if let activeWritingPage, activeWritingPage !== pdfView.currentPage { stopWriting() }
        deletePageButton?.isEnabled = document.canAssemble && document.pdf.pageCount > 1 && pageIndex != nil
        pageField.stringValue = pageIndex.map { String($0 + 1) } ?? ""
        pageCount.stringValue = String.localizedStringWithFormat(AppLanguage.text("of %ld"), document.pdf.pageCount)
        syncSidebar()
    }

    private func syncSidebar() {
        guard !searchActive, let index = pageIndex, index < table.numberOfRows, table.selectedRow != index else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    @objc private func scaleChanged() {
        pdfView.positionInlineEditInLayer()
        zoom.stringValue = "\(Int((pdfView.scaleFactor * 100).rounded()))%"
        if swatchPopover.isShown { resizeSwatchPicker() }
    }

    @objc private func selectionChanged() {
        guard canAutomaticallyHighlight, !isSelectingSearchResult else { return }
        guard pdfView.currentSelection?.string?.isEmpty == false else {
            lastHighlightedRegions = [:]
            return
        }
        guard highlightTimer == nil else { return }
        // PDFKit updates a selection throughout a drag. Apply the highlight after release.
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            timer.invalidate()
            self?.highlightTimer = nil
            if let self, self.canAutomaticallyHighlight {
                self.highlightSelection(keepingSelection: true)
            }
        }
        highlightTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func openPDF() {
        (NSApp.delegate as? FolioApp)?.openDocument()
    }
    @objc private func savePDF() { document.save(nil) }
    @objc func toggleSidebar() { sidebar.isHidden.toggle() }
    @objc func focusSearch() {
        sidebar.isHidden = false
        view.window?.makeFirstResponder(search)
    }

    @objc private func runSearch() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        resetSearch(clearField: false)
        guard !query.isEmpty else { return }
        searchActive = true
        searchRunning = true
        clearSearch.isHidden = false
        addPageButton?.isHidden = true
        deletePageButton?.isHidden = true
        section.stringValue = "Searching…"
        table.rowHeight = 46
        table.reloadData()
        document.pdf.beginFindString(query, withOptions: .caseInsensitive)
    }

    @objc private func clearSearchResults() { resetSearch(clearField: true) }

    private func resetSearch(clearField: Bool) {
        searchActive = false
        searchRunning = false
        document.pdf.cancelFindString()
        matches.removeAll()
        pdfView.highlightedSelections = nil
        if clearField { search.stringValue = "" }
        section.stringValue = "Pages"
        clearSearch.isHidden = true
        addPageButton?.isHidden = false
        deletePageButton?.isHidden = false
        table.rowHeight = 120
        table.reloadData()
        syncSidebar()
    }

    func didMatchString(_ instance: PDFSelection) {
        guard searchRunning else { return }
        instance.color = NSColor.systemYellow.withAlphaComponent(0.45)
        matches.append(instance)
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        guard searchRunning else { return }
        searchRunning = false
        section.stringValue = matches.isEmpty ? "No matches" : "\(matches.count) \(matches.count == 1 ? "match" : "matches")"
        pdfView.highlightedSelections = matches
        table.reloadData()
        if !matches.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        searchActive ? matches.count : document.pdf.pageCount
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard !searchActive, document.canAssemble, document.pdf.pageCount > 1,
              (0..<document.pdf.pageCount).contains(row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.pageDragType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard let source = draggedPage(from: info), pageDestination(from: source, dropRow: row) != nil else { return [] }
        tableView.setDropRow(row, dropOperation: .above)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard dropOperation == .above, let source = draggedPage(from: info) else { return false }
        return reorderPage(from: source, toGapBefore: row)
    }

    private func draggedPage(from info: NSDraggingInfo) -> Int? {
        guard info.draggingSource as? NSTableView === table,
              let row = info.draggingPasteboard.string(forType: Self.pageDragType) else { return nil }
        return Int(row)
    }

    private func pageDestination(from source: Int, dropRow: Int) -> Int? {
        let count = document.pdf.pageCount
        guard document.canAssemble, !searchActive, (0..<count).contains(source),
              (0...count).contains(dropRow) else { return nil }
        let destination = dropRow > source ? dropRow - 1 : dropRow
        return source == destination ? nil : destination
    }

    @discardableResult
    func reorderPage(from source: Int, toGapBefore row: Int) -> Bool {
        guard let destination = pageDestination(from: source, dropRow: row) else { return false }
        finishTextEdit()
        return document.movePage(from: source, to: destination)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if searchActive {
            let match = matches[row]
            let number = match.pages.first.map { document.pdf.index(for: $0) + 1 } ?? 1
            let location = NSTextField(labelWithString: String.localizedStringWithFormat(AppLanguage.text("Page %ld"), number))
            location.font = .systemFont(ofSize: 11, weight: .semibold)
            let context = match.string ?? ""
            let detail = NSTextField(labelWithString: context.components(separatedBy: .newlines).joined(separator: " "))
            detail.lineBreakMode = .byTruncatingTail
            detail.textColor = .secondaryLabelColor
            return makeCell([location, detail], alignment: .leading)
        }

        guard let page = document.pdf.page(at: row) else { return nil }
        let image = thumbnails[row] ?? pdfView.withNativeMarkup(on: page) {
            page.thumbnail(of: NSSize(width: 134, height: 96), for: .cropBox)
        }
        if thumbnails.count >= 140 { thumbnails.removeAll(keepingCapacity: true) }
        thumbnails[row] = image
        let preview = NSImageView(image: image)
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.widthAnchor.constraint(equalToConstant: 134).isActive = true
        preview.heightAnchor.constraint(equalToConstant: 94).isActive = true
        let label = NSTextField(labelWithString: String.localizedStringWithFormat(AppLanguage.text("Page %ld"), row + 1))
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        return makeCell([preview, label], alignment: .centerX)
    }

    private func makeCell(_ items: [NSView], alignment: NSLayoutConstraint.Attribute) -> NSView {
        let cell = NSTableCellView()
        let content = NSStackView(views: items)
        content.orientation = .vertical
        content.alignment = alignment
        content.spacing = 2
        content.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(content)
        AppLanguage.applyLayout(to: cell)
        NSLayoutConstraint.activate([
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            content.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0 else { return }
        if searchActive {
            guard matches.indices.contains(row) else { return }
            cancelPendingHighlight()
            isSelectingSearchResult = true
            pdfView.setCurrentSelection(matches[row], animate: false)
            isSelectingSearchResult = false
            pdfView.go(to: matches[row])
        } else if row != pageIndex, let page = document.pdf.page(at: row) {
            pdfView.go(to: page)
        }
    }

    @objc func nextMatch() { stepMatch(by: 1) }
    @objc func previousMatch() { stepMatch(by: -1) }

    private func stepMatch(by step: Int) {
        guard !matches.isEmpty else { return }
        let row = (max(table.selectedRow, 0) + step + matches.count) % matches.count
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func goToPage() {
        if let number = Int(pageField.stringValue), number > 0, number <= document.pdf.pageCount,
           let page = document.pdf.page(at: number - 1) {
            pdfView.go(to: page)
        } else { NSSound.beep() }
        pageChanged()
        view.window?.makeFirstResponder(pdfView)
    }

    @objc func previousPage() { pdfView.goToPreviousPage(nil) }
    @objc func nextPage() { pdfView.goToNextPage(nil) }
    @objc private func applyZoomPercentage() {
        var input = zoom.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.last == "%" { input.removeLast() }
        if let percentage = Int(input.trimmingCharacters(in: .whitespaces)), percentage > 0 {
            let scale = CGFloat(percentage) / 100
            if pdfView.autoScales || scale != pdfView.scaleFactor {
                pdfView.autoScales = false
                pdfView.scaleFactor = min(pdfView.maxScaleFactor, max(pdfView.minScaleFactor, scale))
            }
        }
        scaleChanged()
    }

    @objc func zoomIn() { pdfView.zoomIn(nil) }
    @objc func zoomOut() { pdfView.zoomOut(nil) }
    @objc func fitPage() { pdfView.autoScales = true }

    @objc private func toolChanged() {
        guard Self.basicTools.indices.contains(tools.selectedSegment) else { return }
        setTool(Self.basicTools[tools.selectedSegment])
    }

    private func setTool(_ tool: MarkupTool) {
        guard tool == .pointer || (tool == .replace ? canEditDocumentText : document.canAnnotate) else { return }
        stopWriting()
        cancelPendingHighlight()
        if tool != .replace || pdfView.tool != .replace { pdfView.finishInlineEdit() }
        if tool != .photo && tool != .signature { pendingImage = nil }
        pdfView.tool = tool
        signatureButton?.setActive(tool == .signature)
        signatureButton?.toolTip = tool == .signature ? "Cancel signature placement" : "Signature"
        photoButton?.setSelected(tool == .photo, forSegment: 0)
        photoButton?.setToolTip(tool == .photo ? "Cancel photo placement" : "Add Photo", forSegment: 0)
        penButton?.setActive(tool == .ink)
        penButton?.toolTip = tool == .ink ? "Turn off Pen" : "Choose a pen color"
        textButton?.setActive(tool == .text)
        textButton?.toolTip = tool == .text ? "Turn off Text" : "Choose a text color"
        eraserButton?.setActive(tool == .eraser)
        eraserButton?.toolTip = tool == .eraser ? "Turn off Erase" : "Choose an erase mode"
        tools.selectedSegment = Self.basicTools.firstIndex(of: tool) ?? -1
        updateToolStatus()
        if tool != .pointer { pdfView.clearSelection() }
        if tool == .replace, let page = pdfView.currentPage { startWriting(on: page) }
    }

    private func cancelPendingHighlight() {
        highlightTimer?.invalidate()
        highlightTimer = nil
    }

    private var canAutomaticallyHighlight: Bool {
        isHighlighting && pdfView.tool == .pointer && document.canAnnotate
    }

    private func setHighlighting(_ enabled: Bool) {
        isHighlighting = enabled
        if !enabled { cancelPendingHighlight() }
        highlightButton?.setActive(enabled)
        highlightButton?.toolTip = enabled ? "Turn off Highlight" : "Choose a highlight color"
        updateToolStatus()
    }

    private func updateToolStatus() {
        if activeWritingPage != nil {
            status.stringValue = AppLanguage.text("Type directly on the page. Use New Page to continue on another page.")
        } else if canAutomaticallyHighlight {
            status.stringValue = AppLanguage.text("Highlight is on. Select text to highlight it.")
        } else if pdfView.tool == .eraser, pdfView.eraseMode == .drag {
            status.stringValue = AppLanguage.text("Hold and drag across annotations to erase them.")
        } else {
            status.stringValue = document.canSave ? pdfView.tool.hint : AppLanguage.text("Read-only PDF")
        }
    }

    @objc func highlightSelection() {
        cancelPendingHighlight()
        highlightSelection(keepingSelection: canAutomaticallyHighlight)
    }

    private func highlightSelection(keepingSelection: Bool) {
        guard document.canAnnotate, let selection = pdfView.currentSelection,
              selection.string?.isEmpty == false else { return }
        let annotations = selection.selectionsByLine().flatMap { line in
            line.pages.compactMap { page -> (PDFPage, PDFAnnotation)? in
                let bounds = line.bounds(for: page)
                guard !bounds.isEmpty else { return nil }
                let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
                annotation.color = highlightColor.withAlphaComponent(0.6)
                let corners = [
                    CGPoint(x: 0, y: bounds.height), CGPoint(x: bounds.width, y: bounds.height),
                    .zero, CGPoint(x: bounds.width, y: 0)
                ]
                annotation.quadrilateralPoints = corners.map { NSValue(point: $0) }
                return (page, annotation)
            }
        }
        guard !annotations.isEmpty else { return }
        if keepingSelection {
            let regions = Dictionary(grouping: annotations) { document.pdf.index(for: $0.0) }
                .mapValues { $0.map { $0.1.bounds } }
            guard regions != lastHighlightedRegions else { return }
            lastHighlightedRegions = regions
        }
        document.addAnnotations(annotations, name: "Highlight Text")
        if !keepingSelection { pdfView.clearSelection() }
    }

    @objc private func choosePhoto() {
        guard document.canAnnotate, let window = view.window else {
            photoButton?.setSelected(false, forSegment: 0)
            return
        }
        if pdfView.tool == .photo {
            setTool(.pointer)
            return
        }
        pdfView.finishInlineEdit()
        photoButton?.setSelected(true, forSegment: 0)
        chooseImageFile(on: window, prompt: "Open Photo", types: [.image]) { [weak self] url in
            guard let self else { return }
            defer { self.photoButton?.setSelected(self.pdfView.tool == .photo, forSegment: 0) }
            guard let url else { return }
            do { try self.preparePhoto(from: url) }
            catch { self.presentError(error) }
        }
    }

    func preparePhoto(from url: URL) throws {
        let image = try ImageMarkup.load(url)
        prepareImage(try ImageMarkup.encode(image), image: image, kind: .photo)
    }

    private func chooseImageFile(on window: NSWindow, prompt: String, types: [UTType], completion: @escaping (URL?) -> Void) {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = types
        picker.prompt = prompt
        picker.canChooseDirectories = false
        picker.beginSheetModal(for: window) { response in
            completion(response == .OK ? picker.url : nil)
        }
    }

    private func prepareImage(_ data: Data, image: CGImage, kind: ImageMarkupKind) {
        guard document.canAnnotate else { return }
        let tool: MarkupTool = kind == .photo ? .photo : .signature
        setTool(tool)
        pendingImage = (kind, data, CGSize(width: image.width, height: image.height))
    }

    private struct PhotoTarget {
        let page: PDFPage
        let annotation: PDFAnnotation
    }

    private func currentPhoto(_ item: NSMenuItem) -> PhotoTarget? {
        guard document.canAnnotate, let target = item.representedObject as? PhotoTarget,
              target.page.document === document.pdf, target.annotation.imageMarkupKind == .photo,
              target.page.annotations.contains(where: { $0 === target.annotation }) else { return nil }
        return target
    }

    private func photoMenu(for annotation: PDFAnnotation, on page: PDFPage) -> NSMenu? {
        guard document.canAnnotate else { return nil }
        let menu = NSMenu()
        let target = PhotoTarget(page: page, annotation: annotation)
        let edit = NSMenuItem(title: AppLanguage.text("Edit Photo…"), action: #selector(editPhotoFromMenu(_:)), keyEquivalent: "")
        edit.image = NSImage(systemSymbolName: "crop", accessibilityDescription: nil)
        edit.target = self
        edit.representedObject = target
        menu.addItem(edit)
        let delete = NSMenuItem(title: AppLanguage.text("Delete Photo"), action: #selector(deletePhotoFromMenu(_:)), keyEquivalent: "")
        delete.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        delete.target = self
        delete.representedObject = target
        menu.addItem(delete)
        return menu
    }

    @objc private func editPhotoFromMenu(_ item: NSMenuItem) {
        guard let photo = currentPhoto(item) else { return }
        editPhoto(photo.annotation, on: photo.page)
    }

    @objc private func deletePhotoFromMenu(_ item: NSMenuItem) {
        guard let photo = currentPhoto(item) else { return }
        document.eraseAnnotations([(photo.page, photo.annotation)], name: "Delete Photo")
    }

    private func editPhoto(_ annotation: PDFAnnotation, on page: PDFPage) {
        guard let window = view.window, let encoded = annotation.imageMarkupData,
              let image = ImageMarkup.decode(encoded) else { return }
        VideoTutorial.photoEditing.showIfNeeded(on: window, preferences: tutorialPreferences) { [weak self, weak window] in
            guard let self, let window, page.document === self.document.pdf, annotation.page === page else { return }
            PhotoEditor(image: image, confirmTitle: "Apply") { [weak self] image in
                guard let self else { return }
                do {
                    let data = try ImageMarkup.encode(image)
                    self.document.editPhoto(annotation, on: page, data: data, size: CGSize(width: image.width, height: image.height))
                } catch { self.presentError(error) }
            }.show(on: window)
        }
    }

    private func pageMenu(on page: PDFPage, at point: CGPoint) -> NSMenu? {
        guard document.canAnnotate else { return nil }
        let menu = NSMenu()
        if document.pdf.allowsCopying, pdfView.currentSelection?.string?.isEmpty == false {
            let copy = NSMenuItem(title: AppLanguage.text("Copy"), action: #selector(copyPageSelection), keyEquivalent: "")
            copy.target = self
            copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
            menu.addItem(copy)
            menu.addItem(.separator())
        }
        let placement = PagePlacement(pageIndex: document.pdf.index(for: page), point: point)
        addSignatureOptions(to: menu, at: placement)
        return menu
    }

    private struct SignatureChoice {
        let entry: SavedSignature
        let placement: PagePlacement?
    }

    private func addSignatureOptions(to menu: NSMenu, at placement: PagePlacement?) {
        let entries = (try? signatureStore().signatures()) ?? []
        let hasSavedSignature = !entries.isEmpty
        if hasSavedSignature {
            let insert = NSMenuItem(title: AppLanguage.text("Insert Signature"), action: nil, keyEquivalent: "")
            insert.image = NSImage(systemSymbolName: "signature", accessibilityDescription: nil)
            let saved = NSMenu(title: AppLanguage.text("Insert Signature"))
            for entry in entries {
                let item = NSMenuItem(title: entry.name, action: #selector(insertSignature(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = SignatureChoice(entry: entry, placement: placement)
                saved.addItem(item)
            }
            insert.submenu = saved
            menu.addItem(insert)
            menu.addItem(.separator())
        }
        let draw = NSMenuItem(title: AppLanguage.text(hasSavedSignature ? "Draw New Signature…" : "Create Signature…"),
                              action: #selector(drawSignatureFromMenu(_:)), keyEquivalent: "")
        draw.target = self
        draw.image = NSImage(systemSymbolName: "signature", accessibilityDescription: nil)
        draw.representedObject = placement
        menu.addItem(draw)
        let file = NSMenuItem(title: AppLanguage.text("Import Signature…"), action: #selector(importSignatureFromMenu(_:)), keyEquivalent: "")
        file.target = self
        file.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
        file.representedObject = placement
        menu.addItem(file)
    }

    @objc private func showSignatureOptions(_ sender: NSButton) {
        if pdfView.tool == .signature { setTool(.pointer); return }
        let menu = NSMenu()
        addSignatureOptions(to: menu, at: nil)
        menu.popUp(positioning: nil, at: CGPoint(x: sender.bounds.minX, y: sender.bounds.maxY), in: sender)
    }

    @objc private func copyPageSelection() {
        NSApp.sendAction(#selector(NSText.copy(_:)), to: pdfView, from: self)
    }

    @objc private func insertSignature(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? SignatureChoice else { return }
        pdfView.finishInlineEdit()
        guard let image = ImageMarkup.decode(choice.entry.data.base64EncodedString()) else {
            presentError(PDFEditError("The saved signature could not be opened. Use the Signature menu to draw or import a new one."))
            return
        }
        placeSignature(choice.entry.data, image: image, at: choice.placement)
    }

    @objc private func insertSignatureFromTextToolbar(_ sender: NSButton) {
        guard let floatingPlacement else { return }
        let menu = NSMenu()
        addSignatureOptions(to: menu, at: floatingPlacement)
        menu.popUp(positioning: nil, at: CGPoint(x: sender.bounds.minX, y: sender.bounds.maxY), in: sender)
    }

    @objc private func drawSignatureFromMenu(_ item: NSMenuItem) {
        pdfView.finishInlineEdit()
        drawSignature(at: item.representedObject as? PagePlacement)
    }

    @objc private func importSignatureFromMenu(_ item: NSMenuItem) {
        guard document.canAnnotate, let window = view.window else { return }
        let placement = item.representedObject as? PagePlacement
        pdfView.finishInlineEdit()
        chooseImageFile(on: window, prompt: "Open Signature", types: [.image, .pdf, ImageMarkup.photoshopType]) { [weak self, weak window] url in
            guard let self, let window, let url else { return }
            do {
                let source = try ImageMarkup.loadSignature(url)
                PhotoEditor(image: source.image, confirmTitle: "Continue", title: "Import Signature", pdf: source.pdf) { [weak self] image in
                    self?.nameSignature(image, at: placement)
                }.show(on: window)
            } catch { self.presentError(error) }
        }
    }

    private func drawSignature(at placement: PagePlacement?) {
        guard document.canAnnotate, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = AppLanguage.text("Draw Signature")
        alert.informativeText = "Draw your signature with the mouse or trackpad. SioPDF saves it on this Mac for reuse."
        let save = alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        let pad = SignaturePad(frame: CGRect(x: 0, y: 27, width: 410, height: 120))
        pad.setAccessibilityLabel("Signature drawing area")
        let clear = NSButton(title: "Clear", target: nil, action: nil)
        clear.target = pad
        clear.action = #selector(SignaturePad.clear)
        clear.frame = CGRect(x: 0, y: 0, width: 66, height: 24)
        let accessory = NSView(frame: CGRect(x: 0, y: 0, width: 410, height: 147))
        accessory.addSubview(pad)
        accessory.addSubview(clear)
        alert.accessoryView = accessory
        save.isEnabled = false
        clear.isEnabled = false
        pad.onChange = { [weak save, weak clear] hasInk in
            save?.isEnabled = hasInk
            clear?.isEnabled = hasInk
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self, let image = pad.image() else { return }
            self.nameSignature(image, at: placement)
        }
    }

    private func nameSignature(_ image: CGImage, at placement: PagePlacement?,
                               previousName: String = "", validation: SignatureNameError? = nil) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = AppLanguage.text("Name Signature")
        alert.informativeText = validation?.localizedDescription ?? "Choose a name to find this signature later."
        alert.addButton(withTitle: "Save Signature")
        alert.addButton(withTitle: "Cancel")
        let name = NSTextField(frame: CGRect(x: 0, y: 0, width: 310, height: 24))
        name.placeholderString = "Signature name"
        name.setAccessibilityLabel("Signature name")
        name.stringValue = previousName
        alert.accessoryView = name
        alert.window.initialFirstResponder = name
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            do {
                let data = try ImageMarkup.encode(image)
                try self.signatureStore().save(data, named: name.stringValue)
                self.placeSignature(data, image: image, at: placement)
            } catch let invalid as SignatureNameError {
                self.nameSignature(image, at: placement, previousName: name.stringValue, validation: invalid)
            } catch { self.presentError(error) }
        }
    }

    private func placeSignature(_ data: Data, image: CGImage, at placement: PagePlacement?) {
        if let placement, let page = document.pdf.page(at: placement.pageIndex) {
            addImage(data, size: CGSize(width: image.width, height: image.height), kind: .signature,
                     on: page, at: placement.point)
        } else {
            prepareImage(data, image: image, kind: .signature)
        }
    }

    private func addImage(_ data: Data, size: CGSize, kind: ImageMarkupKind, on page: PDFPage, at point: CGPoint) {
        guard document.canAnnotate, page.document === document.pdf else { return }
        let pageBounds = page.bounds(for: pdfView.displayBox)
        guard !pageBounds.isEmpty else { return }
        let limit = kind == .photo
            ? CGSize(width: min(pageBounds.width, 196), height: min(pageBounds.height, 154))
            : CGSize(width: min(pageBounds.width, 155), height: min(pageBounds.height, 60))
        let fitted = ImageMarkup.fittedSize(size, in: limit)
        let bounds = pdfView.textBoxBounds(on: page, at: point, size: fitted)
        let annotation = ImageMarkup.makeAnnotation(data, kind: kind, bounds: bounds)
        document.addAnnotations([(page, annotation)], name: "Insert " + kind.title)
        setTool(.pointer)
        pdfView.selectMarkup(annotation, on: page)
    }

    private func placeMarkup(_ tool: MarkupTool, on page: PDFPage, at point: CGPoint) {
        if (tool == .photo || tool == .signature), let image = pendingImage {
            addImage(image.data, size: image.size, kind: image.kind, on: page, at: point)
            return
        }
        if tool == .text {
            pdfView.beginTextBox(on: page, at: point, color: textColor, style: newTextStyle)
            return
        }
        guard tool == .note, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = AppLanguage.text("Add Note")
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        input.placeholderString = AppLanguage.text("Note")
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        alert.beginSheetModal(for: window) { [weak self] response in
            let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response == .alertFirstButtonReturn, !text.isEmpty else { return }
            self?.addText(text, isNote: true, on: page, at: point)
        }
    }

    private func openNote(_ note: PDFAnnotation, at anchor: CGRect) {
        if notePopover.isShown { notePopover.close() }
        let scroll = NSTextView.scrollableTextView()
        if let text = scroll.documentView as? NSTextView {
            text.string = note.contents ?? ""
            text.font = .systemFont(ofSize: 13)
            text.textColor = .labelColor
            text.isEditable = false
            text.drawsBackground = false
            text.textContainerInset = NSSize(width: 10, height: 9)
            text.setAccessibilityLabel(AppLanguage.text("Note"))
        }
        scroll.drawsBackground = false
        let measured = ((note.contents ?? "") as NSString).boundingRect(
            with: NSSize(width: 238, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: 13)]
        ).height
        let content = NSViewController()
        content.view = scroll
        notePopover.contentViewController = content
        notePopover.contentSize = NSSize(width: 270, height: max(44, min(180, ceil(measured) + 22)))
        notePopover.behavior = .transient
        notePopover.show(relativeTo: anchor, of: pdfView, preferredEdge: .maxX)
    }

    var canEditDocumentText: Bool { document.canReplaceText || document.canEditBoxes }

    @objc func editDocumentText() {
        setTool(pdfView.tool == .replace ? .pointer : .replace)
    }

    func finishTextEdit() { pdfView.finishInlineEdit() }

    private func addText(_ text: String, isNote: Bool, on page: PDFPage, at point: CGPoint,
                         style: TextBoxStyle = TextBoxStyle()) {
        guard document.canAnnotate, page.document === document.pdf else { return }
        let pageBounds = page.bounds(for: pdfView.displayBox)
        let font = style.font()
        let richText = style.attributedText(text, color: textColor)
        let measured = richText.boundingRect(with: CGSize(width: pageBounds.width, height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading]).width
        let width = min(pageBounds.width, isNote ? 24 : max(70, min(280, ceil(measured) + 16)))
        let measuredHeight = richText.boundingRect(
            with: NSSize(width: max(1, width - 12), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        let height = min(pageBounds.height, isNote ? 24 : max(26, ceil(measuredHeight) + 14))
        let bounds = pdfView.textBoxBounds(on: page, at: point, size: CGSize(width: width, height: height))
        let annotation = PDFAnnotation(bounds: bounds, forType: isNote ? .text : .freeText, withProperties: nil)
        annotation.contents = text
        if isNote {
            annotation.iconType = .comment
            annotation.color = NSColor(calibratedRed: 1, green: 0.76, blue: 0.17, alpha: 1)
            annotation.setValue(true, forAnnotationKey: NoteAppearance.metadataKey)
        } else {
            annotation.font = font
            annotation.color = .clear
            let border = PDFBorder()
            border.lineWidth = 0
            annotation.border = border
            annotation.fontColor = textColor.withAlphaComponent(1)
            annotation.preserveTextAppearance()
            if style != TextBoxStyle() { annotation.applyTextBoxStyle(style) }
        }
        document.addAnnotations([(page, annotation)], name: isNote ? "Add Note" : "Add Text")
    }

    private func addInk(on page: PDFPage, points: [CGPoint]) {
        guard let first = points.first else { return }
        let padding = max(4, ceil(pdfView.inkWidth / 2) + 1)
        let bounds = points.reduce(CGRect(origin: first, size: CGSize(width: 1, height: 1))) {
            $0.union(CGRect(origin: $1, size: CGSize(width: 1, height: 1)))
        }.insetBy(dx: -padding, dy: -padding)
        let path = NSBezierPath()
        path.move(to: CGPoint(x: first.x - bounds.minX, y: first.y - bounds.minY))
        for point in points.dropFirst() {
            path.line(to: CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY))
        }
        let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        annotation.color = pdfView.inkColor
        let border = PDFBorder()
        border.lineWidth = pdfView.inkWidth
        annotation.border = border
        annotation.add(path)
        document.addAnnotations([(page, annotation)], name: "Draw Stroke")
    }

    @objc private func showPageActions(_ sender: NSButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let index = pageIndex ?? 0
        let canEdit = document.canAssemble
        let hasNext = index + 1 < document.pdf.pageCount
        let actions: [(String, Selector, Bool)] = [
            ("Rotate Left", #selector(rotateLeft), canEdit),
            ("Rotate Right", #selector(rotateRight), canEdit),
            ("Move Page Earlier", #selector(moveEarlier), canEdit && index > 0),
            ("Move Page Later", #selector(moveLater), canEdit && hasNext),
            ("Insert PDF After Page…", #selector(insertPDF), canEdit),
            ("Delete Current Page", #selector(deletePage), canEdit && document.pdf.pageCount > 1)
        ]
        for (title, action, enabled) in actions {
            let item = NSMenuItem(title: AppLanguage.text(title), action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    @objc func rotateLeft() {
        if let page = pdfView.currentPage { document.rotate(page, by: -90) }
    }
    @objc func rotateRight() {
        if let page = pdfView.currentPage { document.rotate(page, by: 90) }
    }
    @objc func moveEarlier() {
        finishTextEdit()
        if let index = pageIndex { document.movePage(from: index, to: index - 1) }
    }
    @objc func moveLater() {
        finishTextEdit()
        if let index = pageIndex { document.movePage(from: index, to: index + 1) }
    }
    @objc func deletePage() {
        finishTextEdit()
        if let index = pageIndex { document.deletePage(at: index) }
    }

    @objc func insertPDF() {
        guard document.canAssemble, let window = view.window, let index = pageIndex else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.message = "Choose a PDF to insert after page \(index + 1)."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                try self.document.insertPDF(Data(contentsOf: url), at: index + 1)
            } catch { self.presentError(error) }
        }
    }
}

extension NSSegmentedControl {
    static func folioIconSegment(_ symbol: String, label: String, target: AnyObject, action: Selector) -> NSSegmentedControl {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let control = NSSegmentedControl(images: [image], trackingMode: .selectOne, target: target, action: action)
        control.segmentStyle = .rounded
        control.setWidth(30, forSegment: 0)
        control.setToolTip(label, forSegment: 0)
        control.setAccessibilityLabel(AppLanguage.text(label))
        return control
    }
}

private final class MarkupToggleButton: NSButton {
    private static let buttonSize = NSSize(width: 32, height: 24)

    convenience init(symbol: String, label: String, target: AnyObject, action: Selector) {
        self.init(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label),
                  label: label, target: target, action: action)
    }

    init(image: NSImage?, label: String, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        self.image = image
        title = ""
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        isBordered = false
        self.target = target
        self.action = action
        setButtonType(.pushOnPushOff)
        setAccessibilityLabel(AppLanguage.text(label))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.buttonSize.width).isActive = true
        heightAnchor.constraint(equalToConstant: Self.buttonSize.height).isActive = true
        setActive(false)
    }

    // AppKit otherwise uses different alignment insets for symbol images and custom glyphs.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("MarkupToggleButton uses code-based layout") }

    func setActive(_ active: Bool) {
        state = active ? .on : .off
        contentTintColor = active ? .windowBackgroundColor : .labelColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = state == .on && isEnabled
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
        (active ? NSColor.labelColor : .windowBackgroundColor).setFill()
        shape.fill()
        if !active {
            NSColor.separatorColor.setStroke()
            shape.stroke()
        }
        super.draw(dirtyRect)
    }
}

private final class PenWidthPreview: NSView {
    private let dot = CAShapeLayer()
    private let diameter: CGFloat = 20
    private var previewWidth: NSLayoutConstraint!
    private var previewHeight: NSLayoutConstraint!

    init(color: NSColor) {
        super.init(frame: .zero)
        wantsLayer = true
        previewWidth = widthAnchor.constraint(equalToConstant: 26)
        previewHeight = heightAnchor.constraint(equalToConstant: 22)
        NSLayoutConstraint.activate([previewWidth, previewHeight])
        dot.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        dot.path = CGPath(ellipseIn: dot.bounds, transform: nil)
        dot.fillColor = color.cgColor
        layer?.addSublayer(dot)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("PenWidthPreview uses code-based layout") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    static func rowHeight(at zoom: CGFloat) -> CGFloat {
        max(22, ceil(MarkupView.maximumInkWidth * zoom) + 4)
    }

    func setZoom(_ zoom: CGFloat) {
        previewHeight.constant = Self.rowHeight(at: zoom)
        previewWidth.constant = max(26, previewHeight.constant)
    }

    func setDiameter(_ width: CGFloat, animate: Bool) {
        let scale = width / diameter
        guard scale != dot.transform.m11 else { return }
        let start = (dot.presentation() ?? dot).transform.m11
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.transform = CATransform3DMakeScale(scale, scale, 1)
        CATransaction.commit()
        if animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let animation = CABasicAnimation(keyPath: "transform.scale")
            animation.fromValue = start
            animation.toValue = scale
            animation.duration = 0.12
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            dot.add(animation, forKey: "width")
        }
    }
}

extension MarkupTool {
    var hint: String {
        switch self {
        case .replace: return AppLanguage.text("Click text to edit it. Return applies the change. Escape cancels.")
        case .pointer: return AppLanguage.text("Select text or click a printed answer box or circle to mark it.")
        case .note: return AppLanguage.text("Click the page to place a note.")
        case .text: return AppLanguage.text("Click the page and type. Press Return or click outside to finish.")
        case .ink: return AppLanguage.text("Drag on the page to draw.")
        case .eraser: return AppLanguage.text("Click an annotation to remove it.")
        case .photo: return AppLanguage.text("Click the page to place the photo.")
        case .signature: return AppLanguage.text("Click the page to place the signature.")
        }
    }
}


private final class TextFormattingBar: NSStackView {
    private enum Trait: Int, CaseIterable {
        case bold, italic, underline, strikethrough

        var key: WritableKeyPath<TextBoxStyle, Bool> {
            switch self {
            case .bold: return \.bold
            case .italic: return \.italic
            case .underline: return \.underline
            case .strikethrough: return \.strikethrough
            }
        }

        var icon: String {
            switch self {
            case .bold: return "bold"
            case .italic: return "italic"
            case .underline: return "underline"
            case .strikethrough: return "strikethrough"
            }
        }
    }

    private let compact: Bool
    private let presets = NSPopUpButton()
    private let families = NSPopUpButton()
    private let sizes = NSPopUpButton()
    private let regularSizes = [6, 8, 9, 10, 11, 12, 13, 14, 16, 18, 20, 22, 24, 26, 28, 32, 36, 48, 60, 72, 96, 120, 144]
    private let alignments: [TextBoxStyle.Alignment] = [.left, .center, .right, .justified]
    private let alignmentLabels = ["Align Left", "Align Center", "Align Right", "Justify"]
    private let listKinds: [TextBoxStyle.ListKind] = [.bullets, .numbers]
    private let listLabels = ["Bulleted List", "Numbered List"]
    private var traitButtons: [NSButton] = []
    private var alignmentButtons: [NSButton] = []
    private var listButtons: [NSButton] = []
    private var sizeButtons: [NSButton] = []
    private var style = TextBoxStyle()
    var onChange: ((TextBoxStyle) -> Void)?

    init(compact: Bool = false) {
        self.compact = compact
        super.init(frame: .zero)
        orientation = compact ? .vertical : .horizontal
        alignment = compact ? .leading : .centerY
        spacing = compact ? 3 : 6
        if !compact { edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12) }

        let fontRow = compact ? NSStackView() : self
        if compact {
            fontRow.orientation = .horizontal
            fontRow.alignment = .centerY
            fontRow.spacing = 5
            addArrangedSubview(fontRow)
        }
        configure(presets, label: "Text Style", width: compact ? 104 : 126, in: fontRow, action: #selector(changePreset))
        presets.addItems(withTitles: TextBoxStyle.Preset.allCases.map { AppLanguage.text($0.rawValue) })
        configure(families, label: "Font Family", width: compact ? 112 : 138, in: fontRow, action: #selector(changeFamily))
        families.addItems(withTitles: [AppLanguage.text("System")] + NSFontManager.shared.availableFontFamilies.sorted())
        configure(sizes, label: "Font Size", width: 56, in: fontRow, action: #selector(changeSize))
        sizes.addItems(withTitles: regularSizes.map(String.init))
        if compact {
            let decrease = FloatingIconButton(symbol: "minus", label: "Decrease Font Size", target: self,
                                              action: #selector(stepFontSize))
            decrease.tag = -1
            let increase = FloatingIconButton(symbol: "plus", label: "Increase Font Size", target: self,
                                              action: #selector(stepFontSize))
            increase.tag = 1
            sizeButtons = [decrease, increase]
            for button in sizeButtons { fontRow.addArrangedSubview(button) }
        }

        traitButtons = Trait.allCases.map { trait in
            control(trait.icon, label: trait.icon.capitalized, tag: trait.rawValue, action: #selector(toggleTrait))
        }
        let icons = ["text.alignleft", "text.aligncenter", "text.alignright", "text.justify"]
        alignmentButtons = alignments.indices.map { index in
            control(icons[index], label: alignmentLabels[index], tag: index, action: #selector(changeAlignment))
        }
        listButtons = [
            control("list.bullet", label: listLabels[0], tag: 0, action: #selector(changeList)),
            control("list.number", label: listLabels[1], tag: 1, action: #selector(changeList))
        ]
        let buttons = compact ? NSStackView() : self
        if compact {
            buttons.orientation = .horizontal
            buttons.alignment = .centerY
            buttons.spacing = 4
            addArrangedSubview(buttons)
        }
        buttons.addArrangedSubview(buttonGroup(traitButtons))
        buttons.addArrangedSubview(groupDivider())
        buttons.addArrangedSubview(buttonGroup(alignmentButtons))
        buttons.addArrangedSubview(groupDivider())
        buttons.addArrangedSubview(buttonGroup(listButtons))
        if !compact { addArrangedSubview(NSView()) }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("TextFormattingBar uses code-based layout") }

    private func buttonGroup(_ buttons: [NSButton]) -> NSStackView {
        let group = NSStackView(views: buttons)
        group.orientation = .horizontal
        group.alignment = .centerY
        group.spacing = 3
        return group
    }

    private func groupDivider() -> NSView {
        let divider = FormattingDivider()
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return divider
    }

    private func configure(_ popup: NSPopUpButton, label: String, width: CGFloat, in row: NSStackView, action: Selector) {
        popup.target = self
        popup.action = action
        popup.setAccessibilityLabel(AppLanguage.text(label))
        popup.toolTip = AppLanguage.text(label)
        popup.widthAnchor.constraint(equalToConstant: width).isActive = true
        row.addArrangedSubview(popup)
    }

    private func control(_ icon: String, label: String, tag: Int, action: Selector) -> NSButton {
        let button: NSButton
        if compact {
            button = FloatingIconButton(symbol: icon, label: label, target: self, action: action, showsSelection: true)
        } else {
            let image = NSImage(systemSymbolName: icon, accessibilityDescription: label) ?? NSImage()
            button = NSButton(image: image, target: self, action: action)
            button.bezelStyle = .texturedRounded
            button.setAccessibilityLabel(AppLanguage.text(label))
            button.toolTip = AppLanguage.text(label)
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
            button.setButtonType(.pushOnPushOff)
        }
        button.tag = tag
        return button
    }

    func update(_ style: TextBoxStyle, enabled: Bool) {
        self.style = style
        presets.selectItem(withTitle: AppLanguage.text(style.preset.rawValue))
        let family = style.family ?? AppLanguage.text("System")
        if families.indexOfItem(withTitle: family) < 0 { families.addItem(withTitle: family) }
        families.selectItem(withTitle: family)
        let size = String(format: "%g", style.size)
        if sizes.indexOfItem(withTitle: size) < 0 { sizes.addItem(withTitle: size) }
        sizes.selectItem(withTitle: size)
        for (index, trait) in Trait.allCases.enumerated() {
            traitButtons[index].state = style[keyPath: trait.key] ? .on : .off
        }
        for (index, alignment) in alignments.enumerated() {
            alignmentButtons[index].state = style.alignment == alignment ? .on : .off
        }
        for (index, kind) in listKinds.enumerated() {
            listButtons[index].state = style.listKind == kind ? .on : .off
        }
        let popups: [NSButton] = [presets, families, sizes]
        for control in popups + traitButtons + alignmentButtons + listButtons + sizeButtons { control.isEnabled = enabled }
    }

    @objc private func changePreset() {
        let choices = TextBoxStyle.Preset.allCases
        guard choices.indices.contains(presets.indexOfSelectedItem) else { return }
        style.apply(choices[presets.indexOfSelectedItem])
        onChange?(style)
    }

    @objc private func changeFamily() {
        style.family = families.indexOfSelectedItem == 0 ? nil : families.titleOfSelectedItem
        onChange?(style)
    }

    @objc private func changeSize() {
        guard let size = Double(sizes.titleOfSelectedItem ?? ""), size > 0 else { return }
        style.size = size
        onChange?(style)
    }

    @objc private func stepFontSize(_ sender: NSButton) {
        style.size = max(6, min(144, style.size + CGFloat(sender.tag)))
        onChange?(style)
    }

    @objc private func toggleTrait(_ sender: NSButton) {
        guard let trait = Trait(rawValue: sender.tag) else { return }
        style[keyPath: trait.key] = sender.state == .on
        onChange?(style)
    }

    @objc private func changeAlignment(_ sender: NSButton) {
        style.alignment = alignments[sender.tag]
        onChange?(style)
    }

    @objc private func changeList(_ sender: NSButton) {
        let kind = listKinds[sender.tag]
        style.listKind = style.listKind == kind ? nil : kind
        onChange?(style)
    }
}

private final class FloatingIconButton: NSButton {
    private let showsSelection: Bool

    init(symbol: String, label: String, target: AnyObject, action: Selector, showsSelection: Bool = false) {
        self.showsSelection = showsSelection
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        isBordered = false
        contentTintColor = .white
        setButtonType(showsSelection ? .pushOnPushOff : .momentaryLight)
        self.target = target
        self.action = action
        toolTip = AppLanguage.text(label)
        setAccessibilityLabel(AppLanguage.text(label))
        widthAnchor.constraint(equalToConstant: 28).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("FloatingIconButton uses code-based layout") }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        if !showsSelection {
            // Clear press feedback before an action can open a menu.
            state = .off
            highlight(false)
            needsDisplay = true
            displayIfNeeded()
        }
        return super.sendAction(action, to: target)
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = isEnabled && (cell?.isHighlighted == true || (showsSelection && state == .on))
        let background = active ? NSColor.controlAccentColor : NSColor(white: 0.35, alpha: isEnabled ? 0.8 : 0.4)
        background.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        super.draw(dirtyRect)
    }
}

private final class FormattingDivider: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        bounds.fill()
    }
}
