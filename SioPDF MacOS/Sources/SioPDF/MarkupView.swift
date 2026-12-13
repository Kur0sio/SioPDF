import AppKit
import PDFKit
import QuartzCore

enum MarkupTool: String, CaseIterable {
    case pointer = "Select"
    case note = "Note"
    case text = "Text"
    case replace = "Edit"
    case ink = "Pen"
    case eraser = "Erase"
    case photo = "Photo"
    case signature = "Signature"
}

enum EraseMode: String, CaseIterable {
    case click = "Erase by Click"
    case drag = "Erase by Drag"
}

final class MarkupView: PDFView, NSTextFieldDelegate, NSTextViewDelegate {
    static let defaultInkColor = NSColor(calibratedRed: 0.11, green: 0.31, blue: 0.74, alpha: 1)
    static let maximumInkWidth: CGFloat = 12
    static let textBoxFont = NSFont.systemFont(ofSize: 14)
    var inkColor = MarkupView.defaultInkColor
    var inkWidth: CGFloat = 2.5
    var displayedInkWidth: CGFloat { inkWidth * scaleFactor }

    var tool: MarkupTool = .pointer {
        didSet {
            textLayer.isHidden = tool != .replace && tool != .photo && inlineEdit == nil && writingEditor == nil
            if tool != oldValue {
                finishErasing(commit: false)
                markupDrag = nil
                pressedAnswer = nil
                selectedMarkup = nil
            }
            updatePhotoCursorTracking()
            window?.invalidateCursorRects(for: self)
            window?.invalidateCursorRects(for: textLayer)
        }
    }
    fileprivate lazy var textLayer = InlineTextLayer(pdfView: self)

    private lazy var liveMarkup = LiveMarkupView(pdfView: self)
    private weak var observedClip: NSClipView?
    private var annotationsDrawnLive: [PDFPage: [PDFAnnotation]] = [:]
    private var visibleImages: [PDFAnnotation: CGImage] = [:]
    private lazy var photoOptionsButton: PhotoOptionsControl = {
        let button = PhotoOptionsControl()
        button.target = self
        button.action = #selector(showPhotoOptions(_:))
        button.isHidden = true
        return button
    }()
    private weak var photoCursorWindow: NSWindow?
    private var previouslyAcceptedMouseMoves = false
    private var ownsPhotoCursor = false

    func addLiveMarkup(to container: NSView) {
        liveMarkup.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(liveMarkup, positioned: .above, relativeTo: self)
        NSLayoutConstraint.activate([
            liveMarkup.leadingAnchor.constraint(equalTo: leadingAnchor),
            liveMarkup.trailingAnchor.constraint(equalTo: trailingAnchor),
            liveMarkup.topAnchor.constraint(equalTo: topAnchor),
            liveMarkup.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        for name in [Notification.Name.PDFViewVisiblePagesChanged, .PDFViewScaleChanged, .PDFViewDisplayBoxChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshLiveMarkup), name: name, object: self)
        }
    }

    func addTextLayer(to container: NSView) {
        textLayer.isHidden = tool != .replace && tool != .photo && writingEditor == nil
        textLayer.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(textLayer, positioned: .above, relativeTo: liveMarkup.superview === container ? liveMarkup : self)
        NSLayoutConstraint.activate([
            textLayer.leadingAnchor.constraint(equalTo: leadingAnchor),
            textLayer.trailingAnchor.constraint(equalTo: trailingAnchor),
            textLayer.topAnchor.constraint(equalTo: topAnchor),
            textLayer.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        container.addSubview(photoOptionsButton, positioned: .above, relativeTo: textLayer)
    }

    override func layout() {
        super.layout()
        let clip = documentView?.enclosingScrollView?.contentView
        if observedClip !== clip {
            if let observedClip {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: observedClip)
            }
            observedClip = clip
            if let clip {
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(refreshLiveMarkup),
                                                       name: NSView.boundsDidChangeNotification, object: clip)
            }
        }
        refreshLiveMarkup()
    }

    func showDocument(_ document: PDFDocument?) {
        endPageWriting()
        finishErasing(commit: false)
        markupDrag = nil
        pressedAnswer = nil
        selectedMarkup = nil
        restoreNativeMarkup()
        self.document = document
        refreshLiveMarkup()
    }

    func invalidateMarkup(on pages: [PDFPage]) {
        if let selection = selectedMarkup,
           !selection.page.annotations.contains(where: { $0 === selection.annotation }) {
            selectedMarkup = nil
        }
        for page in pages {
            for annotation in annotationsDrawnLive[page] ?? [] { visibleImages.removeValue(forKey: annotation) }
        }
        updateLiveMarkup(including: pages)
        for page in pages { annotationsChanged(on: page) }
    }

    @objc private func refreshLiveMarkup() {
        updateLiveMarkup(including: [])
    }

    private func updateLiveMarkup(including changedPages: [PDFPage]) {
        guard liveMarkup.superview != nil else { return }
        let previous = annotationsDrawnLive
        let suppressed = Set(previous.values.joined())
        let viewport = visibleRect
        let reported = visiblePages
        var candidates = Set(reported)
        candidates.formUnion(changedPages)
        candidates.formUnion(previous.keys)
        // PDFKit can temporarily report no visible pages while updating a scrolled page.
        if reported.isEmpty, let document, !viewport.isEmpty {
            let top = CGPoint(x: viewport.midX, y: viewport.maxY - 0.5)
            let bottom = CGPoint(x: viewport.midX, y: viewport.minY + 0.5)
            if let first = page(for: top, nearest: true), let last = page(for: bottom, nearest: true) {
                let firstIndex = document.index(for: first)
                let lastIndex = document.index(for: last)
                if (0..<document.pageCount).contains(firstIndex), (0..<document.pageCount).contains(lastIndex) {
                    for index in min(firstIndex, lastIndex)...max(firstIndex, lastIndex) {
                        if let page = document.page(at: index) { candidates.insert(page) }
                    }
                }
            }
        }

        var current: [PDFPage: [PDFAnnotation]] = [:]
        for page in candidates where page.document === document
            && convert(page.bounds(for: displayBox), from: page).intersects(viewport) {
            let annotations = page.annotations.filter { annotation in
                guard annotation.type == "Ink" || annotation.isFreeTextBox || annotation.isWritingBody || annotation.usesVectorNote
                        || annotation.imageMarkupKind != nil else { return false }
                let flags = annotation.value(forAnnotationKey: .flags) as? Int ?? 0
                return flags & 0x18 == 0 && (annotation.shouldDisplay || suppressed.contains(annotation))
            }
            if !annotations.isEmpty { current[page] = annotations }
        }
        let visible = Set(current.values.joined())
        visibleImages = visibleImages.filter { visible.contains($0.key) }
        annotationsDrawnLive = current
        for annotation in suppressed.subtracting(visible) { annotation.shouldDisplay = true }
        for annotation in visible.subtracting(suppressed) { annotation.shouldDisplay = false }
        updateAnswerMarks()
        liveMarkup.needsDisplay = true
        positionInlineEditInLayer()
        positionPageWriting()
        updatePhotoOptionsButton()
        if let window = photoCursorWindow, window.isKeyWindow {
            updatePhotoPlacementCursor(at: window.mouseLocationOutsideOfEventStream)
        }
    }

    private func updateAnswerMarks() {
        let paths = CGMutablePath()
        for (page, annotations) in annotationsDrawnLive {
            for mark in annotations where PrintedAnswer.isMark(mark) && !eraseTargets.contains(mark) {
                let bounds = mark.bounds
                let width = (mark.border?.lineWidth ?? 1) * scaleFactor
                let check = CGMutablePath()
                let points = PrintedAnswer.markPoints(in: bounds.size).map { point in
                    let onPage = CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y)
                    return liveMarkup.convert(convert(onPage, from: page), from: self)
                }
                check.addLines(between: points)
                paths.addPath(check.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 2))
            }
        }
        liveMarkup.showAnswerMarks(paths)
    }

    private func restoreNativeMarkup() {
        for annotation in annotationsDrawnLive.values.joined() { annotation.shouldDisplay = true }
        annotationsDrawnLive.removeAll()
        visibleImages.removeAll()
        liveMarkup.showAnswerMarks(nil)
    }

    func withNativeMarkup<T>(on page: PDFPage? = nil, _ body: () -> T) -> T {
        let annotations = page.map { annotationsDrawnLive[$0] ?? [] } ?? Array(annotationsDrawnLive.values.joined())
        let temporarilyErased = pendingErase.compactMap { candidate, annotation in
            (page == nil || candidate === page) && eraseHiddenNative.contains(annotation) ? annotation : nil
        }
        // Save and print the original display flags while the viewer draws its own layer.
        let hidden = (annotations + temporarilyErased).filter { !$0.shouldDisplay }
        for annotation in hidden { annotation.shouldDisplay = true }
        defer { for annotation in hidden { annotation.shouldDisplay = false } }
        return body()
    }

    var hasLiveMarkup: Bool { !annotationsDrawnLive.isEmpty }

    deinit {
        stopPhotoCursorTracking()
        if let textBoxEventMonitor { NSEvent.removeMonitor(textBoxEventMonitor) }
        if let pageContextMonitor { NSEvent.removeMonitor(pageContextMonitor) }
        for annotation in eraseHiddenNative { annotation.shouldDisplay = true }
        for annotation in annotationsDrawnLive.values.joined() { annotation.shouldDisplay = true }
        NotificationCenter.default.removeObserver(self)
    }

    fileprivate func drawLiveMarkup(in overlay: NSView, dirtyRect: CGRect, context: CGContext) {
        let viewport = overlay.bounds.intersection(overlay.convert(visibleRect, from: self))
        let redraw = viewport.intersection(dirtyRect)
        guard !redraw.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: redraw)

        for (page, annotations) in annotationsDrawnLive {
            let box = page.bounds(for: displayBox)
            let frame = overlay.convert(convert(box, from: page), from: self)
            let clip = frame.intersection(redraw)
            guard !clip.isEmpty, !box.isEmpty else { continue }
            let rotatesAxes = page.rotation % 180 != 0
            let pageWidth = rotatesAxes ? box.height : box.width
            let pageHeight = rotatesAxes ? box.width : box.height
            context.saveGState()
            context.clip(to: clip)
            // PDFKit draws the annotation in rotated coordinates relative to the box.
            context.translateBy(x: frame.minX, y: frame.minY)
            context.scaleBy(x: frame.width / pageWidth, y: frame.height / pageHeight)
            for annotation in annotations where !PrintedAnswer.isMark(annotation)
                && !eraseTargets.contains(annotation) && annotation !== writingAnnotation {
                if let drag = markupDrag, drag.annotation === annotation, drag.mode == .width {
                    drawBoxOrAnnotation(annotation, on: page, in: overlay, frame: frame,
                                        scaleX: pageWidth / frame.width, scaleY: pageHeight / frame.height,
                                        context: context, layoutBounds: drag.bounds)
                } else if let drag = markupDrag, drag.annotation === annotation {
                    let original = overlay.convert(convert(annotation.bounds, from: page), from: self)
                    let preview = overlay.convert(convert(drag.bounds, from: page), from: self)
                    context.saveGState()
                    let scaleX = pageWidth / frame.width
                    let scaleY = pageHeight / frame.height
                    let factor = drag.bounds.width / annotation.bounds.width
                    context.translateBy(x: (preview.minX - frame.minX) * scaleX,
                                        y: (preview.minY - frame.minY) * scaleY)
                    context.scaleBy(x: factor, y: factor)
                    context.translateBy(x: (frame.minX - original.minX) * scaleX,
                                        y: (frame.minY - original.minY) * scaleY)
                    drawBoxOrAnnotation(annotation, on: page, in: overlay, frame: frame,
                                        scaleX: scaleX, scaleY: scaleY, context: context)
                    context.restoreGState()
                } else {
                    drawBoxOrAnnotation(annotation, on: page, in: overlay, frame: frame,
                                        scaleX: pageWidth / frame.width, scaleY: pageHeight / frame.height,
                                        context: context)
                }
            }
            context.restoreGState()
        }
        if let selection = selectedMarkup, visiblePages.contains(where: { $0 === selection.page }) {
            let bounds = markupDrag?.bounds ?? selection.annotation.bounds
            let frame = overlay.convert(convert(bounds, from: selection.page), from: self)
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(1.5)
            context.stroke(frame.insetBy(dx: -1, dy: -1))
            for handle in resizeHandles(for: selection.annotation, on: selection.page, bounds: bounds) {
                let frame = overlay.convert(handle.frame, from: self)
                context.setFillColor(NSColor.controlAccentColor.cgColor)
                context.fill(frame)
                context.setStrokeColor(NSColor.textBackgroundColor.cgColor)
                context.setLineWidth(1)
                context.stroke(frame.insetBy(dx: 0.5, dy: 0.5))
            }
        }
    }

    private func drawBoxOrAnnotation(_ annotation: PDFAnnotation, on page: PDFPage, in overlay: NSView,
                                     frame: CGRect, scaleX: CGFloat, scaleY: CGFloat, context: CGContext,
                                     layoutBounds: CGRect? = nil) {
        let bounds = layoutBounds ?? annotation.bounds
        let style = layoutBounds == nil ? annotation.savedTextStyle : annotation.textBoxStyle
        let image = image(for: annotation)
        guard !bounds.isEmpty, style != nil || annotation.isWritingBody || annotation.usesVectorNote || image != nil else {
            annotation.draw(with: displayBox, in: context)
            return
        }
        let origin = overlay.convert(convert(bounds.origin, from: page), from: self)
        let right = overlay.convert(convert(CGPoint(x: bounds.maxX, y: bounds.minY), from: page), from: self)
        let top = overlay.convert(convert(CGPoint(x: bounds.minX, y: bounds.maxY), from: page), from: self)
        context.saveGState()
        context.concatenate(CGAffineTransform(
            a: (right.x - origin.x) * scaleX / bounds.width, b: (right.y - origin.y) * scaleY / bounds.width,
            c: (top.x - origin.x) * scaleX / bounds.height, d: (top.y - origin.y) * scaleY / bounds.height,
            tx: (origin.x - frame.minX) * scaleX, ty: (origin.y - frame.minY) * scaleY
        ))
        let iconBounds = CGRect(origin: .zero, size: bounds.size)
        if let image {
            ImageMarkup.draw(image, in: iconBounds, context: context)
        } else if annotation.isWritingBody {
            PageWritingBody.draw(PageWritingBody.richText(on: annotation), in: iconBounds, context: context)
        } else if let style {
            style.draw(annotation.contents ?? "", color: annotation.fontColor ?? .black, in: iconBounds, context: context)
        } else {
            NoteAppearance.draw(in: iconBounds, context: context)
        }
        context.restoreGState()
    }

    private func image(for annotation: PDFAnnotation) -> CGImage? {
        if let cached = visibleImages[annotation] { return cached }
        guard annotation.imageMarkupKind != nil, let encoded = annotation.imageMarkupData,
              let image = ImageMarkup.decode(encoded) else { return nil }
        visibleImages[annotation] = image
        return image
    }

    var canMarkAnswers: (() -> Bool)?
    var onAnswerClick: ((PDFPage, CGRect) -> Void)?
    private var pressedAnswer: (page: PDFPage, bounds: CGRect, start: CGPoint, dragged: Bool)?

    private func printedAnswer(at point: CGPoint) -> (PDFPage, CGRect)? {
        guard tool == .pointer, canMarkAnswers?() == true, visibleRect.contains(point),
              resizeMode(at: point) == nil, movableMarkup(at: point) == nil, vectorNote(at: point) == nil,
              writingHit(at: point) == nil,
              let page = page(for: point, nearest: true),
              convert(page.bounds(for: displayBox), from: page).contains(point) else { return nil }
        let pagePoint = convert(point, to: page)
        let tolerance = min(3, 6 / scaleFactor)
        guard !page.annotations.contains(where: {
            ($0.type == "Widget" || $0.type == "Link") && $0.bounds.contains(pagePoint)
        }), let bounds = PrintedAnswer.bounds(at: pagePoint, on: page, tolerance: tolerance) else { return nil }
        return (page, bounds)
    }

    private func handlePrintedAnswerEvent(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        let point = convert(event.locationInWindow, from: nil)
        switch event.type {
        case .leftMouseDown:
            pressedAnswer = nil
            guard inlineEdit == nil,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  let (page, bounds) = printedAnswer(at: point) else { return false }
            pressedAnswer = (page, bounds, point, false)
            return true
        case .leftMouseDragged:
            guard let answer = pressedAnswer else { return false }
            if hypot(point.x - answer.start.x, point.y - answer.start.y) > 4 { pressedAnswer?.dragged = true }
            return true
        case .leftMouseUp:
            guard let answer = pressedAnswer else { return false }
            pressedAnswer = nil
            if !answer.dragged, hypot(point.x - answer.start.x, point.y - answer.start.y) <= 4,
               canMarkAnswers?() == true, answer.page.document === document {
                selectedMarkup = nil
                clearSelection()
                onAnswerClick?(answer.page, answer.bounds)
            }
            return true
        default:
            return false
        }
    }

    var onPoint: ((MarkupTool, PDFPage, CGPoint) -> Void)?
    var onNoteOpen: ((PDFAnnotation, CGRect) -> Void)?
    var onErase: (([(PDFPage, PDFAnnotation)]) -> Void)?
    var eraseMode: EraseMode = .click
    private var eraseFrom: CGPoint?
    private var pendingErase: [(PDFPage, PDFAnnotation)] = []
    private var eraseTargets: Set<PDFAnnotation> = []
    private var eraseHiddenNative: Set<PDFAnnotation> = []
    private static let erasableTypes: Set<String> = ["Highlight", "Text", "FreeText", "Ink"]
    var onStroke: ((PDFPage, [CGPoint]) -> Void)?
    var onTextEdit: ((PDFPage, PDFTextLine, String) -> Void)?
    var onBoxEdit: ((PDFPage, PDFAnnotation, String) -> Void)?
    var onBoxMove: ((PDFPage, PDFAnnotation, CGRect) -> Void)?
    var onBoxResize: ((PDFPage, PDFAnnotation, CGRect) -> Void)?
    var onBoxWidth: ((PDFPage, PDFAnnotation, CGRect) -> Void)?
    var onBoxAdd: ((PDFPage, CGPoint, String, TextBoxStyle) -> Void)?
    var onBoxFormat: ((PDFPage, PDFAnnotation, TextBoxStyle) -> Void)?
    var onBoxColor: ((PDFPage, PDFAnnotation, NSColor) -> Void)?
    var onPhotoMenu: ((PDFPage, PDFAnnotation) -> NSMenu?)?
    var onPageContextMenu: ((PDFPage, CGPoint) -> NSMenu?)?
    private var pageContextMonitor: Any?
    var onShowTextToolbar: ((CGPoint) -> Void)?
    var canEditPageText: (() -> Bool)?
    var onFormattingContextChanged: (() -> Void)?
    var isFormattingClick: ((NSEvent) -> Bool)?
    private struct InlineEdit {
        let page: PDFPage
        let sourceLine: PDFTextLine
        var line: PDFTextLine
        let annotation: PDFAnnotation?
        let placement: CGPoint?
        let field: NSTextField
        let initialStyle: TextBoxStyle?
        var style: TextBoxStyle?
        var replacementColor: NSColor? = nil
    }
    private var inlineEdit: InlineEdit?
    private var textBoxEventMonitor: Any?
    private var cachedPage: PDFPage?
    private var cachedLines: [PDFTextLine] = []

    private var strokePage: PDFPage?
    private var strokePoints: [CGPoint] = []
    private var preview: CAShapeLayer?
    private enum DragMode { case move, scale, width }

    private struct MarkupDrag {
        let page: PDFPage
        let annotation: PDFAnnotation
        let start: CGPoint
        let mode: DragMode
        var bounds: CGRect
    }
    private var selectedMarkup: (page: PDFPage, annotation: PDFAnnotation)? {
        didSet {
            updatePhotoOptionsButton()
            liveMarkup.needsDisplay = true
            onFormattingContextChanged?()
        }
    }
    private var markupDrag: MarkupDrag?

    func selectMarkup(_ annotation: PDFAnnotation, on page: PDFPage) {
        selectedMarkup = (page, annotation)
    }

    var formattingSelection: (page: PDFPage, annotation: PDFAnnotation)? {
        selectedMarkup.flatMap { $0.annotation.isFreeTextBox ? $0 : nil }
    }
    var inlineTextStyle: TextBoxStyle? { inlineEdit?.style }
    var inlineTextColor: NSColor? { inlineEdit?.field.textColor }
    var isEditingPageText: Bool { inlineEdit.map { $0.annotation == nil && $0.placement == nil } == true }
    var inlineUndoManager: UndoManager? { inlineEdit?.field.currentEditor()?.undoManager }

    private(set) var writingEditor: NSTextView?
    private var writingHost: NSView?
    private var writingFrame: CGRect?
    private var writingRotation: Int?
    private weak var writingPage: PDFPage?
    private weak var writingAnnotation: PDFAnnotation?
    var onBeginPageWriting: ((PDFPage, CGPoint) -> Bool)?
    private var committingWriting = false
    var onPageWritingChanged: ((PDFPage, PDFAnnotation, NSAttributedString) throws -> Void)?
    var onPageWritingFull: (() -> Void)?
    var onContinuePageWriting: ((PDFPage, [NSAttributedString.Key: Any]) -> Void)?

    var writingStyle: TextBoxStyle? {
        guard let editor = writingEditor else { return nil }
        let attributes = editor.typingAttributes
        var style = TextBoxStyle()
        if let font = attributes[.font] as? NSFont { style.readFont(font) }
        if let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle {
            style.alignment = TextBoxStyle.Alignment(paragraph.alignment)
            if let list = paragraph.textLists.last {
                style.listKind = list.markerFormat == .decimal ? .numbers : .bullets
            }
        }
        style.underline = (attributes[.underlineStyle] as? Int ?? 0) != 0
        style.strikethrough = (attributes[.strikethroughStyle] as? Int ?? 0) != 0
        return style
    }

    func beginPageWriting(on page: PDFPage, annotation: PDFAnnotation, at point: CGPoint? = nil,
                          typingAttributes: [NSAttributedString.Key: Any]? = nil) {
        if writingAnnotation === annotation {
            focusWriting(at: point)
            return
        }
        endPageWriting()
        finishInlineEdit()
        clearSelection()
        selectedMarkup = nil
        let editor = PageBodyEditor(size: annotation.bounds.size)
        editor.pdfView = self
        editor.setAccessibilityLabel("Page text")
        editor.isRichText = true
        editor.importsGraphics = false
        editor.allowsUndo = false
        editor.drawsBackground = false
        editor.textColor = .black
        editor.insertionPointColor = .black
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = false
        editor.textContainerInset = CGSize(width: PageWritingBody.inset, height: PageWritingBody.inset)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textStorage?.setAttributedString(PageWritingBody.richText(on: annotation))
        editor.typingAttributes = TextBoxStyle().attributes(color: .black)
        editor.delegate = self
        let host = NSView()
        host.clipsToBounds = true
        host.addSubview(editor)
        writingEditor = editor
        writingHost = host
        writingPage = page
        writingAnnotation = annotation
        textLayer.isHidden = false
        textLayer.addSubview(host)
        positionPageWriting()
        if point == nil { editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0)) }
        focusWriting(at: point)
        if let typingAttributes { editor.typingAttributes = typingAttributes }
        liveMarkup.needsDisplay = true
        onFormattingContextChanged?()
    }

    func endPageWriting() {
        guard let editor = writingEditor else { return }
        editor.delegate = nil
        if window?.firstResponder === editor { window?.makeFirstResponder(self) }
        writingHost?.removeFromSuperview()
        writingHost = nil
        writingFrame = nil
        writingRotation = nil
        writingEditor = nil
        writingPage = nil
        writingAnnotation = nil
        textLayer.isHidden = tool != .replace && tool != .photo && inlineEdit == nil
        liveMarkup.needsDisplay = true
        onFormattingContextChanged?()
    }

    func updatePageWriting(from annotation: PDFAnnotation) {
        guard !committingWriting, annotation === writingAnnotation, let editor = writingEditor else { return }
        let rich = PageWritingBody.richText(on: annotation)
        let insertion = min(editor.selectedRange().location, rich.length)
        editor.textStorage?.setAttributedString(rich)
        editor.setSelectedRange(NSRange(location: insertion, length: 0))
    }

    private func positionPageWriting() {
        guard let host = writingHost, let page = writingPage, let annotation = writingAnnotation else { return }
        let bounds = annotation.bounds
        let frame = textLayer.convert(convert(bounds, from: page), from: self)
        let rotation = page.rotation
        guard writingFrame != frame || writingRotation != rotation else { return }
        let size = rotation % 180 == 0 ? frame.size : CGSize(width: frame.height, height: frame.width)
        let layout = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                            width: size.width, height: size.height)
        host.frameCenterRotation = 0
        host.frame = layout
        host.bounds = CGRect(origin: .zero, size: bounds.size)
        if rotation != 0 { host.frameCenterRotation = CGFloat(-rotation) }
        // Align the editor's origin after AppKit applies zoom and rotation.
        let pageOrigin = textLayer.convert(convert(bounds.origin, from: page), from: self)
        let editorOrigin = host.convert(host.bounds.origin, to: textLayer)
        host.setFrameOrigin(CGPoint(x: host.frame.minX + pageOrigin.x - editorOrigin.x,
                                    y: host.frame.minY + pageOrigin.y - editorOrigin.y))
        writingFrame = frame
        writingRotation = rotation
    }

    private func focusWriting(at point: CGPoint?) {
        guard let editor = writingEditor else { return }
        window?.makeFirstResponder(editor)
        if let point, let bounds = writingAnnotation?.bounds {
            let local = CGPoint(x: point.x - bounds.minX, y: bounds.maxY - point.y)
            if let container = editor.textContainer { editor.layoutManager?.ensureLayout(for: container) }
            let index = editor.characterIndexForInsertion(at: local)
            editor.setSelectedRange(NSRange(location: min(index, editor.string.utf16.count), length: 0))
        }
    }

    private func writingHit(at point: CGPoint) -> (PDFPage, CGPoint)? {
        guard document?.allowsCommenting == true, let page = page(for: point, nearest: false) else { return nil }
        let spot = convert(point, to: page)
        guard page.annotations.contains(where: { $0.isWritingBody && $0.bounds.contains(spot) }) else { return nil }
        return (page, spot)
    }

    func formatPageWriting(_ style: TextBoxStyle) {
        guard let editor = writingEditor, let storage = editor.textStorage else { return }
        let color = editor.typingAttributes[.foregroundColor] as? NSColor ?? .black
        var attributes = style.attributes(color: color)
        if let listKind = style.listKind {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = style.alignment.native
            paragraph.textLists = [NSTextList(markerFormat: listKind == .bullets ? .disc : .decimal, options: 0)]
            attributes[.paragraphStyle] = paragraph
        }
        let selection = editor.selectedRange()
        if selection.length > 0 {
            storage.addAttributes(attributes, range: selection)
            editor.didChangeText()
        }
        editor.typingAttributes = attributes
    }

    fileprivate func continueWritingIfFull(in editor: NSTextView) -> Bool {
        guard editor === writingEditor, let page = writingPage, let annotation = writingAnnotation,
              let storage = editor.textStorage, editor.selectedRange() == NSRange(location: storage.length, length: 0),
              !editor.hasMarkedText(), let onContinuePageWriting else { return false }
        // A trailing newline has no glyph of its own on the next line. Measure it with a placeholder.
        let nextLine = NSMutableAttributedString(attributedString: storage)
        nextLine.append(NSAttributedString(string: "\n ", attributes: editor.typingAttributes))
        guard !writingFits(nextLine, in: annotation.bounds) else { return false }
        onContinuePageWriting(page, editor.typingAttributes)
        return true
    }

    private func writingFits(_ text: NSAttributedString, in bounds: CGRect) -> Bool {
        let area = bounds.insetBy(dx: PageWritingBody.inset, dy: PageWritingBody.inset)
        let fit = text.boundingRect(with: CGSize(width: area.width, height: .greatestFiniteMagnitude),
                                    options: [.usesLineFragmentOrigin, .usesFontLeading])
        return fit.height <= area.height
    }

    func textDidChange(_ notification: Notification) {
        guard let editor = writingEditor as? PageBodyEditor, notification.object as? NSTextView === editor,
              let page = writingPage, let annotation = writingAnnotation, let storage = editor.textStorage else { return }
        guard writingFits(storage, in: annotation.bounds) else {
            updatePageWriting(from: annotation)
            onPageWritingFull?()
            return
        }
        committingWriting = true
        defer { committingWriting = false }
        do {
            try onPageWritingChanged?(page, annotation, NSAttributedString(attributedString: storage))
            scrollWritingCaretIntoView(editor)
        } catch {
            committingWriting = false
            updatePageWriting(from: annotation)
            presentError(error)
        }
    }

    private func scrollWritingCaretIntoView(_ editor: PageBodyEditor) {
        guard let scrollView = documentView?.enclosingScrollView, let line = editor.insertionLine() else { return }
        let clip = scrollView.contentView
        let visible = clip.bounds
        let caret = clip.convert(line, from: editor)
        let below = clip.isFlipped ? caret.maxY - visible.maxY : visible.minY - caret.minY
        let above = clip.isFlipped ? visible.minY - caret.minY : caret.maxY - visible.maxY
        let step = line.height * scaleFactor * 3
        let direction: CGFloat = clip.isFlipped ? 1 : -1
        let offset: CGFloat
        if below >= 0 {
            offset = max(below, step) * direction
        } else if above > 0 {
            offset = -max(above, step) * direction
        } else {
            return
        }
        let next = visible.offsetBy(dx: 0, dy: offset)
        clip.scroll(to: clip.constrainBoundsRect(next).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard let editor = writingEditor as? PageBodyEditor, notification.object as? NSTextView === editor else { return }
        if window?.firstResponder === editor, editor.selectedRange().length == 0 {
            scrollWritingCaretIntoView(editor)
        }
        onFormattingContextChanged?()
    }

    func sendInlineTextAction(_ action: Selector) {
        _ = inlineEdit?.field.currentEditor()?.tryToPerform(action, with: nil)
    }

    func formatInlineText(_ style: TextBoxStyle) -> Bool {
        guard var edit = inlineEdit, edit.style != nil else { return false }
        edit.style = style
        if let point = edit.placement {
            let size = CGSize(width: 160, height: max(26, style.size * 1.6))
            edit.line = PDFTextLine(bounds: textBoxBounds(on: edit.page, at: point, size: size),
                                    text: edit.line.text, attributes: [.font: style.font()])
        }
        inlineEdit = edit
        configureListEditor(edit.field, isList: style.listKind != nil)
        positionInlineEditInLayer()
        applyEditorStyle()
        resizeInlineList(for: edit.field.currentEditor()?.string ?? edit.field.stringValue)
        onFormattingContextChanged?()
        return true
    }

    func colorInlineText(_ color: NSColor) -> Bool {
        guard var edit = inlineEdit, edit.style != nil else { return false }
        edit.replacementColor = color
        edit.field.textColor = color
        inlineEdit = edit
        applyEditorStyle()
        onFormattingContextChanged?()
        return true
    }

    private func configureListEditor(_ field: NSTextField, isList: Bool) {
        field.cell?.usesSingleLineMode = !isList
        field.cell?.isScrollable = !isList
        field.cell?.wraps = isList
        field.toolTip = isList
            ? "Shift-Return starts the next list item. Return finishes the list."
            : "Press Return or click outside to finish. Escape cancels."
    }

    private func resizeInlineList(for text: String) {
        guard var edit = inlineEdit, let style = edit.style, style.listKind != nil else { return }
        let original = edit.annotation?.bounds ?? edit.line.bounds
        let anchor = edit.placement ?? CGPoint(x: original.minX, y: original.maxY)
        let width = original.width
        // Measuring a trailing empty line makes space for the next item as soon as it is started.
        let measuredText = text.hasSuffix("\n") ? text + " " : text
        let formatted = style.attributedText(measuredText, color: .black)
        let measured = formatted.boundingRect(with: CGSize(width: max(1, width - 8), height: .greatestFiniteMagnitude),
                                              options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        let height = max(edit.annotation?.bounds.height ?? 26, ceil(measured) + 10)
        let bounds = textBoxBounds(on: edit.page, at: anchor, size: CGSize(width: width, height: height))
        guard bounds != edit.line.bounds else { return }
        edit.line = PDFTextLine(bounds: bounds, text: edit.line.text, attributes: edit.line.attributes)
        inlineEdit = edit
        positionInlineEditInLayer()
    }

    private func applyEditorStyle() {
        guard let edit = inlineEdit, let style = edit.style,
              let editor = edit.field.currentEditor() as? NSTextView else { return }
        let color = edit.field.textColor ?? .textColor
        let attributes = style.attributes(color: color, scale: scaleFactor)
        editor.typingAttributes = attributes
        if let storage = editor.textStorage {
            storage.addAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
    }

    private func resizeHandles(for annotation: PDFAnnotation, on page: PDFPage, bounds: CGRect)
        -> [(mode: DragMode, frame: CGRect)] {
        guard (tool == .pointer || tool == .text), inlineEdit == nil, !bounds.isEmpty else { return [] }
        let corner = convert(CGPoint(x: bounds.maxX, y: bounds.minY), from: page)
        let cornerHandle = CGRect(x: corner.x - 4, y: corner.y - 4, width: 8, height: 8)
        guard annotation.isFreeTextBox else { return [(.scale, cornerHandle)] }

        let edge = convert(CGPoint(x: bounds.maxX, y: bounds.midY), from: page)
        let size = page.rotation % 180 == 0 ? CGSize(width: 5, height: 12) : CGSize(width: 12, height: 5)
        let widthHandle = CGRect(x: edge.x - size.width / 2, y: edge.y - size.height / 2,
                                 width: size.width, height: size.height)
        return [(.scale, cornerHandle), (.width, widthHandle)]
    }

    private func resizeMode(at point: CGPoint) -> DragMode? {
        guard let box = selectedMarkup else { return nil }
        return resizeHandles(for: box.annotation, on: box.page, bounds: box.annotation.bounds)
            .first { $0.frame.insetBy(dx: -3, dy: -3).contains(point) }?.mode
    }

    private func movableMarkup(at point: CGPoint) -> (PDFPage, PDFAnnotation)? {
        guard let document, let page = page(for: point, nearest: false) else { return nil }
        let pagePoint = convert(point, to: page)
        let annotation = page.annotations.reversed().first {
            let editable = $0.isFreeTextBox ? $0.canEditBox(in: document)
                : $0.imageMarkupKind != nil && !document.isLocked && document.allowsCommenting
            return editable && $0.bounds.contains(pagePoint)
                && ($0.shouldDisplay || annotationsDrawnLive[page]?.contains($0) == true)
        }
        return annotation.map { (page, $0) }
    }

    private func updatePhotoOptionsButton() {
        guard let host = photoOptionsButton.superview, let selection = selectedMarkup,
              selection.annotation.imageMarkupKind == .photo, (tool == .pointer || tool == .text),
              visiblePages.contains(where: { $0 === selection.page }) else {
            photoOptionsButton.isHidden = true
            return
        }
        let bounds = markupDrag?.bounds ?? selection.annotation.bounds
        let photo = host.convert(convert(bounds, from: selection.page), from: self)
        let viewport = host.convert(visibleRect, from: self)
        let size = photoOptionsButton.intrinsicContentSize
        guard viewport.intersects(photo), viewport.width >= size.width, viewport.height >= size.height else {
            photoOptionsButton.isHidden = true
            return
        }
        let x = min(max(photo.maxX - size.width, viewport.minX), viewport.maxX - size.width)
        let y = host.isFlipped ? photo.minY - size.height - 4 : photo.maxY + 4
        photoOptionsButton.frame = CGRect(x: x, y: min(max(y, viewport.minY), viewport.maxY - size.height),
                                          width: size.width, height: size.height)
        photoOptionsButton.isHidden = false
    }

    @objc private func showPhotoOptions(_ sender: NSSegmentedControl) {
        photoOptionsButton.setMenuOpen(true)
        defer { photoOptionsButton.setMenuOpen(false) }
        guard let selection = selectedMarkup, selection.annotation.imageMarkupKind == .photo,
              let menu = onPhotoMenu?(selection.page, selection.annotation) else { return }
        let y = sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY
        menu.popUp(positioning: nil, at: CGPoint(x: sender.bounds.minX, y: y), in: sender)
    }

    func photoMenu(at point: CGPoint) -> NSMenu? {
        guard let (_, photo) = movableMarkup(at: point), photo.imageMarkupKind == .photo else { return nil }
        finishInlineEdit()
        guard let (page, annotation) = movableMarkup(at: point), annotation.imageMarkupKind == .photo,
              let menu = onPhotoMenu?(page, annotation) else { return nil }
        selectMarkup(annotation, on: page)
        return menu
    }

    private func vectorNote(at point: CGPoint) -> (PDFPage, PDFAnnotation)? {
        guard let page = page(for: point, nearest: false) else { return nil }
        let location = convert(point, to: page)
        return annotationsDrawnLive[page]?.reversed().first { $0.usesVectorNote && $0.bounds.contains(location) }
            .map { (page, $0) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePhotoCursorTracking()
        if let pageContextMonitor { NSEvent.removeMonitor(pageContextMonitor) }
        pageContextMonitor = nil
        pressedAnswer = nil
        guard window != nil else { return }
        let events: NSEvent.EventTypeMask = [
            .rightMouseDown, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved, .cursorUpdate, .mouseExited
        ]
        pageContextMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .mouseMoved, .cursorUpdate, .mouseExited:
                if let window = self.photoCursorWindow {
                    let point = event.window === window ? event.locationInWindow : nil
                    if self.updatePhotoPlacementCursor(at: point), event.type != .mouseExited { return nil }
                }
            default:
                if self.inlineEdit == nil, self.isContextClick(event), self.showPageContext(for: event) { return nil }
                // Intercept answer clicks before PDFKit's internal page view can select the table cell.
                if self.handlePrintedAnswerEvent(event) { return nil }
            }
            return event
        }
    }

    private func updatePhotoCursorTracking() {
        let target = tool == .photo ? window : nil
        guard target !== photoCursorWindow else { return }
        stopPhotoCursorTracking()
        guard let target else { return }
        photoCursorWindow = target
        previouslyAcceptedMouseMoves = target.acceptsMouseMovedEvents
        target.acceptsMouseMovedEvents = true
        if target.isKeyWindow { updatePhotoPlacementCursor(at: target.mouseLocationOutsideOfEventStream) }
    }

    private func stopPhotoCursorTracking() {
        updatePhotoPlacementCursor(at: nil)
        photoCursorWindow?.acceptsMouseMovedEvents = previouslyAcceptedMouseMoves
        photoCursorWindow = nil
    }

    @discardableResult
    private func updatePhotoPlacementCursor(at windowPoint: CGPoint?) -> Bool {
        guard let window = photoCursorWindow else { return false }
        if let windowPoint {
            let point = convert(windowPoint, from: nil)
            if visibleRect.contains(point), page(for: point, nearest: false) != nil {
                // Suspend PDFKit's cursor rectangles only while the pointer is over the placement area.
                if window.areCursorRectsEnabled {
                    window.disableCursorRects()
                    ownsPhotoCursor = true
                }
                NSCursor.crosshair.set()
                return true
            }
        }
        if ownsPhotoCursor {
            ownsPhotoCursor = false
            window.enableCursorRects()
            NSCursor.arrow.set()
        }
        return false
    }

    private func isContextClick(_ event: NSEvent) -> Bool {
        event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
    }

    private func showPageContext(for event: NSEvent) -> Bool {
        guard event.window === window, isFormattingClick?(event) != true else { return false }
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point), let page = page(for: point, nearest: false),
              let index = document?.index(for: page) else { return false }
        if let writingEditor, writingEditor.bounds.contains(writingEditor.convert(event.locationInWindow, from: nil)) {
            return false
        }
        if let menu = photoMenu(at: point) {
            photoOptionsButton.setMenuOpen(true)
            defer { photoOptionsButton.setMenuOpen(false) }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return true
        }
        let placement = convert(point, to: page)
        if showTextToolbar(at: event.locationInWindow) { return true }
        guard let current = document?.page(at: index), let menu = onPageContextMenu?(current, placement) else { return false }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        return true
    }

    func showTextToolbar(at windowPoint: CGPoint) -> Bool {
        guard tool == .replace || tool == .pointer || tool == .text, let onShowTextToolbar else { return false }
        let insideEditor = inlineEdit.map { $0.field.bounds.contains($0.field.convert(windowPoint, from: nil)) } == true
        if !insideEditor {
            if tool == .replace {
                selectInlineText(at: windowPoint)
            } else {
                let point = convert(windowPoint, from: nil)
                guard let (page, annotation) = movableMarkup(at: point), annotation.isFreeTextBox else { return false }
                let pagePoint = convert(point, to: page)
                finishInlineEdit()
                guard page.document === document, annotation.page === page else { return false }
                beginInlineEdit(on: page, at: pagePoint, annotation: annotation)
            }
        }
        guard inlineEdit?.style != nil else { return false }
        onShowTextToolbar(windowPoint)
        return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let target = super.hitTest(point)
        guard target != nil, tool != .replace else { return target }
        let location = convert(point, from: superview)
        if resizeMode(at: location) != nil { return self }
        if tool == .pointer {
            return movableMarkup(at: location) != nil || vectorNote(at: location) != nil || writingHit(at: location) != nil
                ? self : target
        }
        return page(for: location, nearest: false) == nil ? target : self
    }

    override func resetCursorRects() {
        if tool == .pointer || tool == .photo { super.resetCursorRects() }
        else { addCursorRect(visibleRect, cursor: (tool == .text || tool == .replace) ? .iBeam : .crosshair) }
    }

    override func scrollWheel(with event: NSEvent) {
        if let scroll = documentView?.enclosingScrollView {
            scroll.scrollWheel(with: event)
            positionInlineEditInLayer()
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let wasPlacingText = inlineEdit?.placement != nil
        let wasEditingTextBox = inlineEdit?.annotation?.isFreeTextBox == true
        finishInlineEdit()
        if wasPlacingText { return }
        let point = convert(event.locationInWindow, from: nil)
        if tool == .eraser {
            if eraseMode == .drag {
                eraseFrom = point
                previewErasing(from: point, to: point)
            } else if let hit = erasableAnnotation(at: point) {
                onErase?([hit])
            }
            return
        }
        if let mode = resizeMode(at: point), let box = selectedMarkup {
            markupDrag = MarkupDrag(page: box.page, annotation: box.annotation,
                                    start: convert(point, to: box.page), mode: mode, bounds: box.annotation.bounds)
            return
        }
        if (tool == .pointer || tool == .text), let (page, annotation) = movableMarkup(at: point) {
            clearSelection()
            selectMarkup(annotation, on: page)
            let pagePoint = convert(point, to: page)
            if event.clickCount == 2, annotation.isFreeTextBox {
                beginInlineEdit(on: page, at: pagePoint, annotation: annotation)
            } else {
                window?.makeFirstResponder(self)
                markupDrag = MarkupDrag(page: page, annotation: annotation, start: pagePoint,
                                        mode: .move, bounds: annotation.bounds)
            }
            return
        }
        selectedMarkup = nil
        if tool == .pointer, let (page, note) = vectorNote(at: point) {
            onNoteOpen?(note, convert(note.bounds, from: page))
            return
        }
        guard tool != .pointer else {
            if let (page, spot) = writingHit(at: point), onBeginPageWriting?(page, spot) == true { return }
            super.mouseDown(with: event)
            return
        }
        guard !(wasEditingTextBox && tool == .text), let page = page(for: point, nearest: false) else { return }
        let pagePoint = convert(point, to: page)
        guard tool == .ink else {
            onPoint?(tool, page, pagePoint)
            return
        }
        strokePage = page
        strokePoints = [pagePoint]
        wantsLayer = true
        let shape = CAShapeLayer()
        shape.frame = bounds
        shape.fillColor = nil
        shape.strokeColor = inkColor.cgColor
        shape.lineWidth = displayedInkWidth
        shape.lineCap = .round
        shape.lineJoin = .round
        layer?.addSublayer(shape)
        preview = shape
    }

    private func erasableAnnotation(at point: CGPoint) -> (PDFPage, PDFAnnotation)? {
        guard let page = page(for: point, nearest: false) else { return nil }
        let location = convert(point, to: page)
        let annotation = page.annotations.reversed().first { annotation in
            guard !annotation.isWritingBody, let type = annotation.type?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) else { return false }
            return (Self.erasableTypes.contains(type) || annotation.imageMarkupKind == .signature)
                && annotation.bounds.contains(location) && !eraseTargets.contains(annotation)
                && (annotation.shouldDisplay || annotationsDrawnLive[page]?.contains(annotation) == true)
        }
        return annotation.map { (page, $0) }
    }

    private func previewErasing(from start: CGPoint, to end: CGPoint) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let steps = max(1, Int(ceil(hypot(dx, dy) / 3)))
        var dirtyPages: Set<PDFPage> = []
        for step in 1...steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            guard let (page, annotation) = erasableAnnotation(at: CGPoint(x: start.x + dx * fraction,
                                                                          y: start.y + dy * fraction)) else { continue }
            eraseTargets.insert(annotation)
            pendingErase.append((page, annotation))
            if annotation.shouldDisplay {
                eraseHiddenNative.insert(annotation)
                annotation.shouldDisplay = false
                dirtyPages.insert(page)
            }
        }
        for page in dirtyPages { annotationsChanged(on: page) }
        updateAnswerMarks()
        liveMarkup.needsDisplay = true
    }

    private func finishErasing(commit: Bool) {
        guard eraseFrom != nil else { return }
        let items = pendingErase
        let hidden = eraseHiddenNative
        eraseFrom = nil
        pendingErase.removeAll()
        eraseTargets.removeAll()
        eraseHiddenNative.removeAll()
        for annotation in hidden { annotation.shouldDisplay = true }
        if commit && !items.isEmpty {
            onErase?(items)
        } else {
            for page in Set(items.filter { hidden.contains($0.1) }.map { $0.0 }) { annotationsChanged(on: page) }
        }
        updateAnswerMarks()
        liveMarkup.needsDisplay = true
    }

    func textBoxBounds(on page: PDFPage, at point: CGPoint, size: CGSize) -> CGRect {
        let pageBounds = page.bounds(for: displayBox)
        let width = min(size.width, pageBounds.width)
        let height = min(size.height, pageBounds.height)
        return CGRect(x: min(max(point.x, pageBounds.minX), pageBounds.maxX - width),
                      y: min(max(point.y - height, pageBounds.minY), pageBounds.maxY - height),
                      width: width, height: height)
    }

    func beginTextBox(on page: PDFPage, at point: CGPoint, color: NSColor, style: TextBoxStyle) {
        let bounds = textBoxBounds(on: page, at: point, size: CGSize(width: 160, height: max(26, style.size * 1.6)))
        let line = PDFTextLine(bounds: bounds, text: "", attributes: [.font: style.font()])
        showInlineEditor(for: line, on: page, placement: point, color: color, style: style)
    }

    fileprivate func selectInlineText(at location: CGPoint) {
        let point = convert(location, from: nil)
        if movableMarkup(at: point) == nil, let (page, spot) = writingHit(at: point),
           onBeginPageWriting?(page, spot) == true { return }
        guard let page = page(for: point, nearest: false), let index = document?.index(for: page) else {
            finishInlineEdit()
            return
        }
        let pagePoint = convert(point, to: page)
        finishInlineEdit()
        // Applying the previous edit can replace the PDFDocument and its page objects.
        if let current = document?.page(at: index) { beginInlineEdit(on: current, at: pagePoint) }
    }

    private func beginInlineEdit(on page: PDFPage, at point: CGPoint, annotation target: PDFAnnotation? = nil) {
        let annotation = target ?? page.annotations.reversed().first {
            $0.bounds.contains(point) && ($0.isTextBoxWidget || $0.isFreeTextBox)
        }
        let line: PDFTextLine
        if let annotation {
            guard let document, annotation.canEditBox(in: document) else { return }
            var attributes: [NSAttributedString.Key: Any] = [:]
            if let font = annotation.font { attributes[.font] = font }
            line = PDFTextLine(bounds: annotation.bounds, text: annotation.boxText ?? "", attributes: attributes)
        } else {
            guard canEditPageText?() ?? (document?.allowsDocumentChanges == true) else { return }
            if cachedPage !== page {
                cachedPage = page
                cachedLines = PageText.lines(on: page)
            }
            guard let hit = PageText.line(at: point, in: cachedLines, scale: scaleFactor),
                  !page.annotations.contains(where: { $0.type?.contains("Widget") == true && $0.bounds.intersects(hit.bounds) }) else { return }
            line = hit
        }
        if let annotation, annotation.isFreeTextBox {
            selectMarkup(annotation, on: page)
        } else {
            selectedMarkup = nil
        }
        let style = annotation == nil ? line.editorStyle : annotation.flatMap { $0.isFreeTextBox ? $0.textBoxStyle : nil }
        let color = annotation == nil ? line.color : annotation?.fontColor
        showInlineEditor(for: line, on: page, annotation: annotation, color: color, style: style)
    }

    private func showInlineEditor(for line: PDFTextLine, on page: PDFPage, annotation: PDFAnnotation? = nil,
                                  placement: CGPoint? = nil, color: NSColor? = nil, style: TextBoxStyle? = nil) {
        guard let window else { return }
        let field: NSTextField
        if placement != nil {
            let draft = DraftTextField(frame: .zero)
            draft.isBezeled = false
            draft.isBordered = false
            draft.drawsBackground = false
            draft.backgroundColor = .clear
            draft.textColor = color
            draft.placeholderString = "Type here"
            field = draft
        } else {
            field = NSTextField(string: line.text)
        }
        if let color, style != nil { field.textColor = color }
        field.allowsEditingTextAttributes = style != nil
        field.alignment = PDFTextDirection.isRightToLeft(line.text) ? .right : .natural
        field.isEditable = true
        field.isSelectable = true
        field.isEnabled = true
        configureListEditor(field, isList: style?.listKind != nil)
        field.focusRingType = .none
        field.delegate = self
        field.setAccessibilityLabel(placement == nil ? "Edit PDF text on page" : "Add text on page")
        inlineEdit = InlineEdit(page: page, sourceLine: line, line: line, annotation: annotation, placement: placement, field: field,
                                initialStyle: style, style: style)
        textLayer.isHidden = false
        textLayer.addSubview(field)
        positionInlineEditInLayer()
        if window.makeFirstResponder(field) {
            if let editor = field.currentEditor() {
                editor.baseWritingDirection = PDFTextDirection.isRightToLeft(line.text) ? .rightToLeft : .natural
                editor.selectedRange = NSRange(location: 0, length: (line.text as NSString).length)
            }
            if style != nil { watchTextBoxEvents(in: window) }
            if let editor = field.currentEditor() as? NSTextView { editor.allowsUndo = true }
            applyEditorStyle()
            resizeInlineList(for: line.text)
            onFormattingContextChanged?()
        } else {
            discardInlineEdit()
        }
    }

    private func watchTextBoxEvents(in window: NSWindow) {
        NotificationCenter.default.addObserver(self, selector: #selector(finishInlineEdit),
                                               name: NSWindow.didResignKeyNotification, object: window)
        textBoxEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, let field = self.inlineEdit?.field else { return event }
            if event.type == .keyDown {
                let modifiers = event.modifierFlags.intersection([.shift, .command, .control, .option])
                if event.window === field.window, modifiers == .shift,
                   event.keyCode == 36 || event.keyCode == 76,
                   self.inlineEdit?.style?.listKind != nil, let editor = field.currentEditor() as? NSTextView {
                    editor.insertText("\n", replacementRange: editor.selectedRange())
                    return nil
                }
                return event
            }
            if self.isFormattingClick?(event) == true { return event }
            if event.window === self.window {
                if self.isContextClick(event), self.showPageContext(for: event) {
                    return nil
                }
                if field.bounds.contains(field.convert(event.locationInWindow, from: nil)) { return event }
                // Let the canvas finish editing before handling its own click.
                if event.type == .leftMouseDown, let parent = self.superview,
                   self.hitTest(parent.convert(event.locationInWindow, from: nil)) === self { return event }
            }
            self.finishInlineEdit()
            return event
        }
    }

    func positionInlineEditInLayer() {
        guard let edit = inlineEdit, let host = edit.field.superview else { return }
        let rect = host.convert(convert(edit.line.bounds, from: edit.page), from: self)
        let rotated = edit.page.rotation % 180 != 0
        let lineWidth = rotated ? rect.height : rect.width
        let lineHeight = rotated ? rect.width : rect.height
        let fontHeight = (edit.style?.size ?? 0) * scaleFactor * 1.42
        let height = edit.placement == nil ? max(20, lineHeight + 6, fontHeight) : lineHeight
        let width = edit.placement == nil ? max(125, lineWidth + 10) : lineWidth
        let extraWidth = (width - lineWidth) / 2
        let angle = CGFloat(-edit.page.rotation)
        let offset: CGPoint
        switch edit.page.rotation {
        case 90: offset = CGPoint(x: 0, y: host.isFlipped ? extraWidth : -extraWidth)
        case 180: offset = CGPoint(x: -extraWidth, y: 0)
        case 270: offset = CGPoint(x: 0, y: host.isFlipped ? -extraWidth : extraWidth)
        default: offset = CGPoint(x: extraWidth, y: 0)
        }
        edit.field.frameCenterRotation = 0
        edit.field.frame = NSRect(x: rect.midX - width / 2 + offset.x, y: rect.midY - height / 2 + offset.y,
                                  width: width, height: height)
        edit.field.frameCenterRotation = angle
        let size = (edit.line.attributes[.font] as? NSFont)?.pointSize ?? edit.line.bounds.height * 0.82
        edit.field.font = edit.style?.font(scale: scaleFactor) ?? .systemFont(ofSize: max(11, size * scaleFactor))
    }

    @objc func finishInlineEdit() {
        guard let edit = inlineEdit else { return }
        let value = edit.field.currentEditor()?.string ?? edit.field.stringValue
        let text = value.components(separatedBy: .newlines).joined(separator: " ")
        discardInlineEdit()
        if let placement = edit.placement {
            let body = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty, let style = edit.style { onBoxAdd?(edit.page, placement, body, style) }
        } else if let annotation = edit.annotation {
            if value != edit.line.text { onBoxEdit?(edit.page, annotation, value) }
            if let style = edit.style, style != edit.initialStyle { onBoxFormat?(edit.page, annotation, style) }
            if let color = edit.replacementColor { onBoxColor?(edit.page, annotation, color) }
        } else if value != edit.sourceLine.text || edit.style != edit.initialStyle || edit.replacementColor != nil {
            var line = edit.sourceLine
            if let style = edit.style, line.style != nil || style != edit.initialStyle || edit.replacementColor != nil {
                line.style = style
                if let color = edit.replacementColor { line.attributes[.foregroundColor] = color }
                onTextEdit?(edit.page, line, value)
            } else {
                onTextEdit?(edit.page, line, text)
            }
        }
    }

    func discardInlineEdit() {
        guard let field = inlineEdit?.field else { return }
        inlineEdit = nil
        if let textBoxEventMonitor {
            NSEvent.removeMonitor(textBoxEventMonitor)
            self.textBoxEventMonitor = nil
        }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: field.window)
        field.delegate = nil
        field.abortEditing()
        field.removeFromSuperview()
        liveMarkup.needsDisplay = true
        textLayer.isHidden = tool != .replace && tool != .photo && writingEditor == nil
        onFormattingContextChanged?()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === inlineEdit?.field,
              let editor = field.currentEditor() else { return }
        let rtl = PDFTextDirection.isRightToLeft(editor.string)
        let direction: NSWritingDirection = rtl ? .rightToLeft : .natural
        if editor.baseWritingDirection != direction {
            editor.baseWritingDirection = direction
            editor.alignment = rtl ? .right : .natural
        }
        resizeInlineList(for: editor.string)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if notification.object as? NSTextField === inlineEdit?.field { finishInlineEdit() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        let isEditingList = inlineEdit?.style?.listKind != nil
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): discardInlineEdit()
        case #selector(NSResponder.insertNewline(_:)): finishInlineEdit()
        case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            guard isEditingList else { return false }
            textView.insertText("\n", replacementRange: textView.selectedRange())
        default: return false
        }
        return true
    }

    override func mouseDragged(with event: NSEvent) {
        if let start = eraseFrom {
            let point = convert(event.locationInWindow, from: nil)
            if point != start { previewErasing(from: start, to: point) }
            eraseFrom = point
            return
        }
        if var drag = markupDrag {
            let point = convert(convert(event.locationInWindow, from: nil), to: drag.page)
            let dx = point.x - drag.start.x
            let dy = point.y - drag.start.y
            let original = drag.annotation.bounds
            guard drag.bounds != original || hypot(dx, dy) * scaleFactor >= 3 else { return }
            let pageBounds = drag.page.bounds(for: displayBox)
            switch drag.mode {
            case .width:
                let available = max(1, pageBounds.maxX - original.minX)
                let width = min(available, max(min(original.width, 24), original.width + dx))
                if width == original.width {
                    drag.bounds = original
                } else {
                    let style = drag.annotation.textBoxStyle
                    let proposed = CGRect(origin: original.origin, size: CGSize(width: width, height: original.height))
                    drag.bounds = style.fittingTextBounds(drag.annotation.contents ?? "", in: proposed,
                                                          on: pageBounds, minimumHeight: max(26, style.size * 1.6))
                }
            case .scale:
                let width = original.width
                let height = original.height
                let fontSize = drag.annotation.font?.pointSize ?? Self.textBoxFont.pointSize
                let minimum = drag.annotation.imageMarkupKind == nil
                    ? min(1, 6 / fontSize) : min(1, 12 / max(width, height))
                let maximum = max(1, min((pageBounds.maxX - original.minX) / width,
                                         (original.maxY - pageBounds.minY) / height))
                let scale = 1 + (dx * width - dy * height) / (width * width + height * height)
                let factor = max(minimum, min(scale, maximum))
                drag.bounds = CGRect(x: original.minX, y: original.maxY - height * factor,
                                     width: width * factor, height: height * factor)
            case .move:
                drag.bounds.origin = CGPoint(
                    x: max(pageBounds.minX, min(original.minX + dx, pageBounds.maxX - original.width)),
                    y: max(pageBounds.minY, min(original.minY + dy, pageBounds.maxY - original.height))
                )
            }
            markupDrag = drag
            updatePhotoOptionsButton()
            liveMarkup.needsDisplay = true
            return
        }
        guard let page = strokePage, let first = strokePoints.first else {
            if tool == .pointer { super.mouseDragged(with: event) }
            return
        }
        let point = convert(convert(event.locationInWindow, from: nil), to: page)
        let pageBounds = page.bounds(for: displayBox)
        let position = CGPoint(
            x: min(max(point.x, pageBounds.minX), pageBounds.maxX),
            y: min(max(point.y, pageBounds.minY), pageBounds.maxY)
        )
        guard strokePoints.last != position else { return }
        strokePoints.append(position)
        let path = CGMutablePath()
        path.move(to: convert(first, from: page))
        path.addLines(between: strokePoints.map { convert($0, from: page) })
        preview?.path = path
    }

    override func mouseUp(with event: NSEvent) {
        if eraseFrom != nil {
            mouseDragged(with: event)
            finishErasing(commit: true)
            return
        }
        if markupDrag != nil {
            mouseDragged(with: event)
            if let drag = markupDrag {
                markupDrag = nil
                switch drag.mode {
                case .move: onBoxMove?(drag.page, drag.annotation, drag.bounds)
                case .scale: onBoxResize?(drag.page, drag.annotation, drag.bounds)
                case .width: onBoxWidth?(drag.page, drag.annotation, drag.bounds)
                }
                updatePhotoOptionsButton()
                liveMarkup.needsDisplay = true
            }
            return
        }
        guard let page = strokePage else {
            if tool == .pointer, inlineEdit == nil { super.mouseUp(with: event) }
            return
        }
        mouseDragged(with: event)
        let points = strokePoints
        strokePage = nil
        strokePoints.removeAll(keepingCapacity: true)
        preview?.removeFromSuperlayer()
        preview = nil
        if points.count > 1 { onStroke?(page, points) }
    }
}

private final class PhotoOptionsControl: NSSegmentedControl {
    init() {
        super.init(frame: .zero)
        segmentCount = 1
        trackingMode = .selectOne
        segmentStyle = .rounded
        setImage(NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Photo Options"), forSegment: 0)
        setWidth(30, forSegment: 0)
        setToolTip("Photo Options", forSegment: 0)
        setAccessibilityLabel("Photo Options")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("PhotoOptionsControl uses code-based layout") }

    func setMenuOpen(_ open: Bool) {
        setSelected(open, forSegment: 0)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected(forSegment: 0) {
            super.draw(dirtyRect)
            return
        }

        NSColor(white: 0.35, alpha: 0.8).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
        NSColor.white.setFill()
        for offset: CGFloat in [-4, 0, 4] {
            NSBezierPath(ovalIn: CGRect(x: bounds.midX + offset - 1.25, y: bounds.midY - 1.25,
                                        width: 2.5, height: 2.5)).fill()
        }
    }
}

private final class DraftTextField: NSTextField {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let frame = bounds.insetBy(dx: 1, dy: 1)
        guard frame.width > 2, frame.height > 2 else { return }
        let outline = NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3)
        outline.lineWidth = 2
        outline.setLineDash([4, 2], count: 2, phase: 0)
        NSColor(white: 0.74, alpha: 1).setStroke()
        outline.stroke()
    }
}

extension PDFAnnotation {
    var isTextBoxWidget: Bool { type == "Widget" && widgetFieldType == .text }
    var isFreeTextBox: Bool { type == "FreeText" && !isWritingBody }
    var boxText: String? { isTextBoxWidget ? widgetStringValue : contents }

    func preserveTextAppearance() {
        if let appearance = value(forAnnotationKey: .defaultAppearance) as? String, appearance.hasPrefix("/") {
            // A leading slash makes PDFKit write this string as a PDF name.
            setValue(" " + appearance, forAnnotationKey: .defaultAppearance)
        }
    }

    func canEditBox(in document: PDFDocument) -> Bool {
        if isTextBoxWidget {
            return document.allowsFormFieldEntry && !isReadOnly && !isPasswordField
        }
        return isFreeTextBox && document.allowsCommenting
    }
}

private final class PageBodyEditor: NSTextView {
    weak var pdfView: MarkupView?
    private let pageStorage = NSTextStorage()

    init(size: CGSize) {
        let layout = NSLayoutManager()
        let inset = PageWritingBody.inset * 2
        let container = NSTextContainer(size: CGSize(width: max(1, size.width - inset),
                                                     height: max(1, size.height - inset)))
        layout.addTextContainer(container)
        pageStorage.addLayoutManager(layout)
        super.init(frame: CGRect(origin: .zero, size: size), textContainer: container)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("PageBodyEditor uses code-based layout") }

    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() || pdfView?.continueWritingIfFull(in: self) != true { super.insertNewline(sender) }
    }

    func insertionLine() -> CGRect? {
        guard let layoutManager, let textContainer, let textStorage else { return nil }
        let index = NSMaxRange(selectedRange())
        layoutManager.ensureLayout(for: textContainer)
        let line: CGRect
        if index == textStorage.length, layoutManager.extraLineFragmentTextContainer === textContainer {
            line = layoutManager.extraLineFragmentRect
        } else {
            guard textStorage.length > 0 else { return nil }
            let glyph = layoutManager.glyphIndexForCharacter(at: min(index, textStorage.length - 1))
            guard NSLocationInRange(glyph, layoutManager.glyphRange(for: textContainer)) else { return nil }
            line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        return line.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    override func scrollWheel(with event: NSEvent) {
        pdfView?.scrollWheel(with: event)
    }
}

private final class LiveMarkupView: NSView {
    private weak var pdfView: MarkupView?
    private var answerLayer: CAShapeLayer?

    init(pdfView: MarkupView) {
        self.pdfView = pdfView
        super.init(frame: .zero)
    }

    func showAnswerMarks(_ path: CGPath?) {
        if answerLayer == nil, let path, !path.isEmpty {
            let marks = NSView(frame: bounds)
            marks.autoresizingMask = [.width, .height]
            marks.wantsLayer = true
            marks.layer?.masksToBounds = true
            let layer = CAShapeLayer()
            layer.fillColor = MarkupView.defaultInkColor.cgColor
            marks.layer?.addSublayer(layer)
            addSubview(marks)
            answerLayer = layer
        }
        guard let answerLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        answerLayer.frame = bounds
        answerLayer.path = path
        CATransaction.commit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("LiveMarkupView uses code-based layout") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        pdfView?.drawLiveMarkup(in: self, dirtyRect: dirtyRect, context: context)
    }
}

final class InlineTextLayer: NSView {
    private weak var pdfView: MarkupView?

    init(pdfView: MarkupView) {
        self.pdfView = pdfView
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("InlineTextLayer uses code-based layout") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let target = super.hitTest(point) else { return nil }
        guard target === self else { return target }
        guard let pdfView, !(pdfView.hitTest(point) is NSScroller) else { return nil }
        if pdfView.tool == .replace { return self }
        if pdfView.tool == .photo, pdfView.page(for: pdfView.convert(point, from: superview), nearest: false) != nil {
            return self
        }
        return nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        if pdfView?.tool == .replace { addCursorRect(visibleRect, cursor: .iBeam) }
    }

    override func mouseDown(with event: NSEvent) {
        guard let pdfView else { return }
        if pdfView.tool == .photo {
            pdfView.mouseDown(with: event)
            return
        }
        if event.modifierFlags.contains(.control), pdfView.showTextToolbar(at: event.locationInWindow) { return }
        pdfView.selectInlineText(at: event.locationInWindow)
    }

    override func rightMouseDown(with event: NSEvent) {
        if pdfView?.showTextToolbar(at: event.locationInWindow) != true { super.rightMouseDown(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        pdfView?.scrollWheel(with: event)
    }

    override func layout() {
        super.layout()
        pdfView?.positionInlineEditInLayer()
    }
}

enum PrintedAnswer {
    private static let markName = "FolioPDF Answer Checkmark"
    private static let symbols: Set<UInt16> = [
        0x25A1, 0x25AB, 0x25FB, 0x25FD, 0x2610, 0x2B1C, // Empty squares and ballot box
        0x25CB, 0x25EF, 0x2B58, 0x2B55                 // Empty circles
    ]

    static func isMark(_ annotation: PDFAnnotation) -> Bool {
        annotation.type == "Ink" && annotation.contents == markName
    }

    static func bounds(at point: CGPoint, on page: PDFPage, tolerance: CGFloat) -> CGRect? {
        if let mark = page.annotations.first(where: {
            isMark($0) && $0.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }) {
            return mark.bounds
        }

        // PDFKit's selection bounds follow the extracted string order, which can differ
        // from the drawing order used by characterBounds(at:).
        let text = (page.string ?? "") as NSString
        var nearest: CGRect?
        var distance = CGFloat.infinity
        for index in 0..<min(text.length, page.numberOfCharacters) where symbols.contains(text.character(at: index)) {
            guard let selection = page.selection(for: NSRange(location: index, length: 1)) else { continue }
            let bounds = selection.bounds(for: page)
            guard !bounds.isEmpty, bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { continue }
            let offset = hypot(bounds.midX - point.x, bounds.midY - point.y)
            if offset < distance {
                distance = offset
                nearest = bounds
            }
        }
        if let shape = outline(at: point, on: page, tolerance: tolerance, rejectText: nearest == nil) { return shape }
        guard let nearest, nearest.width <= 30, nearest.height <= 36 else { return nil }
        return nearest
    }

    static func hasTarget(on page: PDFPage) -> Bool {
        guard !page.annotations.contains(where: \.isWritingBody) else { return false }
        let blocked = page.annotations.filter { isMark($0) || $0.type == "Widget" || $0.type == "Link" }
        func isMarkable(_ point: CGPoint) -> Bool {
            !blocked.contains { $0.bounds.contains(point) } && bounds(at: point, on: page, tolerance: 0) != nil
        }

        let text = (page.string ?? "") as NSString
        for index in 0..<min(text.length, page.numberOfCharacters) where symbols.contains(text.character(at: index)) {
            if let selection = page.selection(for: NSRange(location: index, length: 1)) {
                let box = selection.bounds(for: page)
                if box.width >= 6, box.height >= 6, isMarkable(CGPoint(x: box.midX, y: box.midY)) { return true }
            }
        }
        return scanOutlines(on: page, accepting: isMarkable)
    }

    static func mark(in bounds: CGRect) -> PDFAnnotation {
        let points = markPoints(in: bounds.size)
        let path = NSBezierPath()
        path.move(to: points[0])
        for point in points.dropFirst() { path.line(to: point) }
        let mark = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        mark.contents = markName
        mark.color = MarkupView.defaultInkColor
        let border = PDFBorder()
        border.lineWidth = min(2.6, max(0.8, min(bounds.width, bounds.height) * 0.17))
        mark.border = border
        mark.add(path)
        return mark
    }

    static func markPoints(in size: CGSize) -> [CGPoint] {
        let height = min(size.height, size.width * 1.15)
        let bottom = (size.height - height) / 2
        return [
            CGPoint(x: size.width * 0.18, y: bottom + height * 0.48),
            CGPoint(x: size.width * 0.43, y: bottom + height * 0.22),
            CGPoint(x: size.width * 0.85, y: bottom + height * 0.81)
        ]
    }
}

private extension PrintedAnswer {
    static func scanOutlines(on page: PDFPage, accepting accepts: (CGPoint) -> Bool) -> Bool {
        guard let pageRef = page.pageRef else { return false }
        let crop = page.bounds(for: .cropBox)
        let largestSide = max(crop.width, crop.height)
        guard largestSide.isFinite, crop.width > 0, crop.height > 0 else { return false }
        let scale = min(2, 2_048 / largestSide)
        let width = Int(ceil(crop.width * scale))
        let height = Int(ceil(crop.height * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return false }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -crop.minX, y: -crop.minY)
        context.drawPDFPage(pageRef)
        let stride = context.bytesPerRow
        let pixels = data.assumingMemoryBound(to: UInt8.self)

        // Visit each light component in horizontal runs, preserving the raster for the outline check.
        var visited = [Bool](repeating: false, count: width * height)
        func isUnvisitedLight(_ x: Int, _ row: Int) -> Bool {
            !visited[row * width + x] && pixels[row * stride + x] > 175
        }
        var runs: [(left: Int, right: Int, row: Int)] = []
        func consumeRun(at x: Int, row: Int) -> Int {
            let base = row * width
            var left = x
            var right = x
            while left > 0 && isUnvisitedLight(left - 1, row) { left -= 1 }
            while right + 1 < width && isUnvisitedLight(right + 1, row) { right += 1 }
            for column in left...right { visited[base + column] = true }
            runs.append((left, right, row))
            return right + 1
        }

        for row in 0..<height {
            for column in 0..<width where isUnvisitedLight(column, row) {
                runs.removeAll(keepingCapacity: true)
                _ = consumeRun(at: column, row: row)
                var left = column, right = column, top = row, bottom = row, count = 0, next = 0
                while next < runs.count {
                    let run = runs[next]
                    next += 1
                    left = min(left, run.left)
                    right = max(right, run.right)
                    top = min(top, run.row)
                    bottom = max(bottom, run.row)
                    count += run.right - run.left + 1
                    for neighbor in [run.row - 1, run.row + 1] where (0..<height).contains(neighbor) {
                        var x = run.left
                        while x <= run.right {
                            if isUnvisitedLight(x, neighbor) {
                                x = consumeRun(at: x, row: neighbor)
                            } else {
                                x += 1
                            }
                        }
                    }
                }
                let w = right - left + 1, h = bottom - top + 1
                guard CGFloat(min(w, h)) >= 6 * scale,
                      Double(min(w, h)) / Double(max(w, h)) >= 0.83,
                      isAnswerOutline(width: w, height: h, area: count, scale: scale) else { continue }

                let density = Double(count) / Double(w * h)
                let circle = (0.73...0.86).contains(density)
                guard circle || density >= 0.92 else { continue }
                let pixelBounds = CGRect(x: left, y: top, width: w, height: h)
                guard isIsolatedOutline(pixelBounds, circle: circle, scale: scale,
                                        rasterWidth: width, rasterHeight: height,
                                        isLight: { pixels[$1 * stride + $0] > 175 }) else { continue }

                let center = CGPoint(x: crop.minX + pixelBounds.midX / scale,
                                     y: crop.minY + (CGFloat(height) - pixelBounds.midY) / scale)
                if accepts(center) { return true }
            }
        }
        return false
    }

    static func isIsolatedOutline(_ bounds: CGRect, circle: Bool, scale: CGFloat, rasterWidth: Int, rasterHeight: Int,
                                  isLight: (Int, Int) -> Bool) -> Bool {
        // A standalone outline has a narrow strip of paper around it. Connected table rules and artwork cross this strip.
        let strokeAllowance = max(1.25 * scale, min(bounds.width, bounds.height) * 0.10)
        let outside = strokeAllowance + max(1.5, 1.25 * scale)
        let region = bounds.insetBy(dx: -outside, dy: -outside).integral
        guard region.minX >= 0, region.minY >= 0, region.maxX <= CGFloat(rasterWidth),
              region.maxY <= CGFloat(rasterHeight) else { return false }

        let halfWidth = bounds.width / 2
        let halfHeight = bounds.height / 2
        let radius = min(halfWidth, halfHeight)
        var light = 0, count = 0
        for y in Int(region.minY)..<Int(region.maxY) {
            let dy = abs(CGFloat(y) + 0.5 - bounds.midY)
            for x in Int(region.minX)..<Int(region.maxX) {
                let dx = abs(CGFloat(x) + 0.5 - bounds.midX)
                let edgeDistance = circle
                    ? (hypot(dx / halfWidth, dy / halfHeight) - 1) * radius
                    : max(dx - halfWidth, dy - halfHeight)
                guard edgeDistance >= strokeAllowance, edgeDistance <= outside else { continue }
                count += 1
                if isLight(x, y) { light += 1 }
            }
        }
        return count > 0 && count - light <= max(1, count / 200)
    }

    static func isAnswerOutline(width: Int, height: Int, area: Int, scale: CGFloat) -> Bool {
        let sides = (2.5 * scale)...(25 * scale)
        return sides.contains(CGFloat(width)) && sides.contains(CGFloat(height))
            && Double(min(width, height)) / Double(max(width, height)) >= 0.72
            && Double(area) / Double(width * height) >= 0.68
    }

    static func outline(at point: CGPoint, on page: PDFPage, tolerance: CGFloat, rejectText: Bool) -> CGRect? {
        guard let pageRef = page.pageRef else { return nil }
        let pixelsPerPoint: CGFloat = 4
        let side = 192
        let center = side / 2
        let radius = CGFloat(center) / pixelsPerPoint
        let origin = CGPoint(x: point.x - radius, y: point.y - radius)
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.scaleBy(x: pixelsPerPoint, y: pixelsPerPoint)
        context.translateBy(x: -origin.x, y: -origin.y)
        context.drawPDFPage(pageRef)

        // An empty printed outline encloses a light region. Flood-fill that region
        // so nearby text, table rules, and the page background cannot act as targets.
        let pixels = data.bindMemory(to: UInt8.self, capacity: side * side)
        let reach = Int(ceil((tolerance + 1) * pixelsPerPoint))
        var visited = [Bool](repeating: false, count: side * side)
        for y in (center - reach)...(center + reach) {
            for x in (center - reach)...(center + reach) {
                let start = y * side + x
                guard !visited[start], pixels[start] > 175 else { continue }
                var region = [start]
                visited[start] = true
                var head = 0
                var minX = x, maxX = x, minY = y, maxY = y
                while head < region.count {
                    let pixel = region[head]
                    head += 1
                    let column = pixel % side
                    let row = pixel / side
                    minX = min(minX, column)
                    maxX = max(maxX, column)
                    minY = min(minY, row)
                    maxY = max(maxY, row)
                    guard column > 0, column < side - 1, row > 0, row < side - 1 else { continue }
                    for next in [pixel - 1, pixel + 1, pixel - side, pixel + side] {
                        if !visited[next], pixels[next] > 175 {
                            visited[next] = true
                            region.append(next)
                        }
                    }
                }
                let width = maxX - minX + 1
                let height = maxY - minY + 1
                guard minX > 0, minY > 0, maxX < side - 1, maxY < side - 1,
                      isAnswerOutline(width: width, height: height, area: region.count, scale: pixelsPerPoint) else { continue }
                let bounds = CGRect(x: origin.x + CGFloat(minX) / pixelsPerPoint,
                                    y: origin.y + CGFloat(side - maxY - 1) / pixelsPerPoint,
                                    width: CGFloat(width) / pixelsPerPoint,
                                    height: CGFloat(height) / pixelsPerPoint).insetBy(dx: -0.5, dy: -0.5)
                guard bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { continue }
                if rejectText, let text = page.selection(for: bounds)?.string?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty, !text.utf16.allSatisfy(symbols.contains) {
                    // PDFKit can associate a small box in a tagged table with the surrounding cell's text.
                    // Require the rendered shape to be an isolated square before overriding that text hit.
                    let pixelBounds = CGRect(x: minX, y: minY, width: width, height: height)
                    guard Double(min(width, height)) / Double(max(width, height)) >= 0.83,
                          Double(region.count) / Double(width * height) >= 0.92,
                          isIsolatedOutline(pixelBounds, circle: false, scale: pixelsPerPoint,
                                            rasterWidth: side, rasterHeight: side,
                                            isLight: { pixels[$1 * side + $0] > 175 }) else { continue }
                }
                return bounds
            }
        }
        return nil
    }
}
