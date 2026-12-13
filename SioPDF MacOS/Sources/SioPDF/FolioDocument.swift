import AppKit
import CoreText
import PDFKit

enum FolioError: LocalizedError {
    case invalidPDF, failedToSave, cannotAssemble, cannotExportText, noExportableText

    var errorDescription: String? {
        switch self {
        case .invalidPDF: return "This file could not be opened as a PDF."
        case .failedToSave: return "SioPDF could not write this PDF."
        case .cannotAssemble: return "This PDF does not allow changes to its pages."
        case .cannotExportText: return "This PDF does not allow text extraction."
        case .noExportableText: return "There is no selectable text or added text to export."
        }
    }
}

@objc(FolioDocument)
final class FolioDocument: NSDocument {
    private(set) var pdf = PDFDocument()
    private(set) weak var reader: ReaderController?

    private var encryptedSource: Data?
    private var password = ""
    private var needsFontStreamRepair = false

    var canAnnotate: Bool { !pdf.isLocked && pdf.allowsCommenting }
    var canAssemble: Bool { !pdf.isLocked && pdf.allowsDocumentAssembly }
    var canReplaceText: Bool { !pdf.isLocked && pdf.allowsDocumentChanges }
    var canEditBoxes: Bool { !pdf.isLocked && (pdf.allowsFormFieldEntry || pdf.allowsCommenting) }
    var canSave: Bool { canAnnotate || canAssemble || canReplaceText || pdf.allowsFormFieldEntry }

    var requestPassword: (Bool) -> String? = FolioDocument.promptPassword

    static func blank() throws -> FolioDocument {
        var a4 = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &a4, nil) else { throw FolioError.failedToSave }
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()

        let document = FolioDocument()
        let type = "com.adobe.pdf"
        try document.read(from: data as Data, ofType: type)
        document.fileType = type
        if let page = document.pdf.page(at: 0) {
            page.addAnnotation(PageWritingBody.make(on: page))
        }
        return document
    }

    private static func promptPassword(retry: Bool) -> String? {
        let prompt = { () -> String? in
            let dialog = NSAlert()
            dialog.messageText = "Unlock PDF"
            dialog.informativeText = retry ? "That password did not unlock this PDF. Try again." : "Enter the password for this PDF."
            dialog.addButton(withTitle: "Unlock")
            dialog.addButton(withTitle: "Cancel")
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            dialog.accessoryView = field
            dialog.window.initialFirstResponder = field
            return dialog.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
        }
        return Thread.isMainThread ? prompt() : DispatchQueue.main.sync(execute: prompt)
    }

    private func openPDF(_ data: Data) throws -> (PDFDocument, String) {
        guard let document = PDFDocument(data: data) else { throw FolioError.invalidPDF }
        var password = ""
        var retry = false
        while document.isLocked {
            guard let input = requestPassword(retry) else { throw CocoaError(.userCancelled) }
            password = input
            _ = document.unlock(withPassword: input)
            retry = true
        }
        guard document.pageCount > 0 else { throw FolioError.invalidPDF }
        return (document, password)
    }

    override func read(from data: Data, ofType typeName: String) throws {
        let (document, credential) = try openPDF(data)
        PageWritingBody.expandLegacyMargins(in: document)
        pdf = document
        password = credential
        needsFontStreamRepair = false
        encryptedSource = document.isEncrypted ? data : nil
        reader?.reloadPDF()
    }

    private func preservingProtection(_ data: Data) throws -> Data {
        guard let source = encryptedSource else {
            return needsFontStreamRepair ? try PDFJob.run(data, extra: Data()) { _ in [:] } : data
        }
        let result = try PDFJob.run(data, extra: source) { path in
            ["copyEncryption": path, "encryptionFilePassword": password, "password": password]
        }
        guard let check = PDFDocument(data: result), check.isEncrypted else { throw FolioError.failedToSave }
        return result
    }

    override func save(_ sender: Any?) {
        reader?.finishTextEdit()
        super.save(sender)
    }

    override func saveAs(_ sender: Any?) {
        reader?.finishTextEdit()
        super.saveAs(sender)
    }

    func officeExportData(as format: OfficeDocumentConversion.Format) throws -> Data {
        reader?.finishTextEdit()
        guard !pdf.isLocked, !pdf.isEncrypted || pdf.allowsCopying else { throw FolioError.cannotExportText }

        let text = NSMutableAttributedString(string: "")
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index) else { continue }
            if index > 0 { text.append(NSAttributedString(string: "\n\n")) }
            if let pageText = page.attributedString {
                text.append(pageText)
            } else if let pageText = page.string {
                text.append(NSAttributedString(string: pageText))
            }

            let annotations = page.annotations.filter {
                $0.shouldDisplay && ($0.isWritingBody || $0.isFreeTextBox || ($0.isTextBoxWidget && !$0.isPasswordField))
            }.sorted {
                if $0.bounds.maxY != $1.bounds.maxY { return $0.bounds.maxY > $1.bounds.maxY }
                return $0.bounds.minX < $1.bounds.minX
            }
            for annotation in annotations {
                let content: NSAttributedString
                if annotation.isWritingBody {
                    content = PageWritingBody.richText(on: annotation)
                } else {
                    content = NSAttributedString(string: annotation.boxText ?? "")
                }
                guard !content.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                if text.length > 0 { text.append(NSAttributedString(string: "\n")) }
                text.append(content)
            }
        }

        guard !text.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FolioError.noExportableText
        }
        if format == .txt { return Data(text.string.utf8) }
        guard let rtf = text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:]) else {
            throw FolioError.failedToSave
        }
        return rtf
    }

    private func representation(of page: PDFPage? = nil) -> Data? {
        let encode = { [self] in
            if let page { return page.dataRepresentation }
            return pdf.dataRepresentation()
        }
        if let reader { return reader.withNativeMarkup(on: page, encode) }
        return encode()
    }

    override func data(ofType typeName: String) throws -> Data {
        guard canSave, let data = representation() else { throw FolioError.failedToSave }
        return try preservingProtection(withMarkupAppearances(data))
    }

    private var hasCustomMarkup: Bool {
        (0..<pdf.pageCount).contains { index in
            pdf.page(at: index)?.annotations.contains {
                $0.imageMarkupKind != nil || $0.usesVectorNote || ($0.isFreeTextBox && $0.savedTextStyle != nil)
                    || ($0.isWritingBody && $0.contents?.isEmpty == false)
            } == true
        }
    }

    private func withMarkupAppearances(_ data: Data) throws -> Data {
        try hasCustomMarkup ? MarkupAppearances.install(in: data, password: password) : data
    }

    override func makeWindowControllers() {
        let controller = ReaderController(document: self)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.contentMinSize = NSSize(width: 720, height: 480)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1100, height: 760))
        window.center()
        window.setFrameAutosaveName("FolioReader")
        reader = controller
        addWindowController(NSWindowController(window: window))
    }

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let info = printInfo.copy() as! NSPrintInfo
        info.dictionary().addEntries(from: printSettings)
        let printingDocument: PDFDocument
        if reader?.hasLiveMarkup == true || hasCustomMarkup {
            guard pdf.allowsPrinting, let data = representation(),
                  let snapshot = PDFDocument(data: try preservingProtection(withMarkupAppearances(data))),
                  !snapshot.isLocked || snapshot.unlock(withPassword: password) else {
                throw FolioError.failedToSave
            }
            if snapshot.isEncrypted && !password.isEmpty { _ = snapshot.unlock(withPassword: password) }
            printingDocument = snapshot
        } else {
            printingDocument = pdf
        }
        guard let operation = printingDocument.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true) else {
            throw FolioError.failedToSave
        }
        return operation
    }

    func writePageBody(_ rich: NSAttributedString, on page: PDFPage, annotation: PDFAnnotation) throws {
        let previous = PageWritingBody.richText(on: annotation)
        guard !previous.isEqual(to: rich) else { return }
        let data = rich.length == 0 ? nil : rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:])
        guard rich.length == 0 || data != nil else { throw FolioError.failedToSave }
        setPageBody(rich.string, encoded: data?.base64EncodedString(), on: page, annotation: annotation)
    }

    private func setPageBody(_ text: String, encoded: String?, on page: PDFPage, annotation: PDFAnnotation) {
        guard canAnnotate, page.document === pdf, annotation.page === page, annotation.isWritingBody else { return }
        let previousText = annotation.contents ?? ""
        let previousEncoded = annotation.value(forAnnotationKey: PageWritingBody.richTextKey) as? String
        guard previousText != text || previousEncoded != encoded else { return }
        annotation.contents = text
        if let encoded { annotation.setValue(encoded, forAnnotationKey: PageWritingBody.richTextKey) }
        else { annotation.removeValue(forAnnotationKey: PageWritingBody.richTextKey) }
        undoManager?.registerUndo(withTarget: self) { document in
            document.setPageBody(previousText, encoded: previousEncoded, on: page, annotation: annotation)
        }
        undoManager?.setActionName("Edit Page Text")
        reader?.pageBodyChanged(on: page, annotation: annotation)
    }

    func editTextBox(_ annotation: PDFAnnotation, on page: PDFPage, text: String) {
        if annotation.isFreeTextBox, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard page.document === pdf, page.annotations.contains(where: { $0 === annotation }) else { return }
            changeAnnotations([(page, annotation)], adding: false, name: "Delete Text Box")
            return
        }
        let rtl = annotation.savedTextStyle == nil && PDFTextDirection.isRightToLeft(text)
        let font = annotation.savedTextStyle == nil
            ? PDFTextDirection.font(for: text, preferred: annotation.font ?? .systemFont(ofSize: 12))
            : annotation.font
        applyTextBoxEdit(annotation, on: page, text: text, font: font, alignment: rtl ? .right : annotation.alignment)
    }

    func formatTextBox(_ annotation: PDFAnnotation, on page: PDFPage, style: TextBoxStyle,
                       storeStyle: Bool = true, bounds: CGRect? = nil) {
        let desiredStyle: TextBoxStyle? = storeStyle ? style : nil
        guard canAnnotate, page.document === pdf, annotation.isFreeTextBox,
              page.annotations.contains(where: { $0 === annotation }),
              annotation.savedTextStyle != desiredStyle else { return }
        let previous = annotation.textBoxStyle
        let hadStyle = annotation.savedTextStyle != nil
        let previousBounds = annotation.bounds
        annotation.bounds = bounds ?? boundsForStyledText(annotation, on: page, style: style)
        annotation.applyTextBoxStyle(style, storeStyle: storeStyle)
        undoManager?.registerUndo(withTarget: self) { document in
            document.formatTextBox(annotation, on: page, style: previous, storeStyle: hadStyle, bounds: previousBounds)
        }
        undoManager?.setActionName("Format Text Box")
        reader?.annotationsChanged(on: [page])
    }

    func colorTextBox(_ annotation: PDFAnnotation, on page: PDFPage, color: NSColor?) {
        guard canAnnotate, page.document === pdf, annotation.isFreeTextBox,
              page.annotations.contains(where: { $0 === annotation }), annotation.fontColor != color else { return }
        let previous = annotation.fontColor
        annotation.fontColor = color
        annotation.preserveTextAppearance()
        undoManager?.registerUndo(withTarget: self) { document in
            document.colorTextBox(annotation, on: page, color: previous)
        }
        undoManager?.setActionName("Change Text Color")
        reader?.annotationsChanged(on: [page])
    }

    private func boundsForStyledText(_ annotation: PDFAnnotation, on page: PDFPage, style: TextBoxStyle) -> CGRect {
        style.fittingTextBounds(annotation.contents ?? "", in: annotation.bounds, on: page.bounds(for: .cropBox),
                                minimumHeight: annotation.bounds.height)
    }

    func changeTextBoxWidth(_ annotation: PDFAnnotation, on page: PDFPage, to bounds: CGRect) {
        guard annotation.isFreeTextBox, !bounds.isEmpty else { return }
        setMarkupLayout(annotation, on: page, bounds: bounds, font: annotation.font, action: "Change Text Box Width")
    }

    func moveTextBox(_ annotation: PDFAnnotation, on page: PDFPage, to bounds: CGRect) {
        let title = annotation.imageMarkupKind?.title ?? "Text Box"
        setMarkupLayout(annotation, on: page, bounds: bounds, font: annotation.font, action: "Move " + title)
    }

    func resizeTextBox(_ annotation: PDFAnnotation, on page: PDFPage, to bounds: CGRect) {
        guard !annotation.bounds.isEmpty, !bounds.isEmpty, annotation.bounds != bounds else { return }
        if let kind = annotation.imageMarkupKind {
            setMarkupLayout(annotation, on: page, bounds: bounds, font: annotation.font, action: "Resize " + kind.title)
            return
        }
        let font = annotation.font ?? MarkupView.textBoxFont
        let size = max(1, (font.pointSize * bounds.width / annotation.bounds.width).rounded())
        let resized = font.fontName == MarkupView.textBoxFont.fontName
            ? NSFont.systemFont(ofSize: size)
            : CTFontCreateCopyWithAttributes(font as CTFont, size, nil, nil) as NSFont
        setMarkupLayout(annotation, on: page, bounds: bounds, font: resized, action: "Resize Text Box")
    }

    func editPhoto(_ annotation: PDFAnnotation, on page: PDFPage, data: Data, size: CGSize) {
        let oldBounds = annotation.bounds
        let fitted = ImageMarkup.fittedSize(size, in: oldBounds.size)
        let bounds = CGRect(x: oldBounds.minX, y: oldBounds.maxY - fitted.height,
                            width: fitted.width, height: fitted.height)
        setPhoto(annotation, on: page, encoded: data.base64EncodedString(), bounds: bounds)
    }

    private func setPhoto(_ annotation: PDFAnnotation, on page: PDFPage, encoded: String, bounds: CGRect) {
        guard canAnnotate, page.document === pdf, annotation.imageMarkupKind == .photo,
              page.annotations.contains(where: { $0 === annotation }),
              let previous = annotation.imageMarkupData, previous != encoded || annotation.bounds != bounds else { return }
        let previousBounds = annotation.bounds
        annotation.setValue(encoded, forAnnotationKey: ImageMarkup.dataKey)
        annotation.bounds = bounds
        undoManager?.registerUndo(withTarget: self) { document in
            document.setPhoto(annotation, on: page, encoded: previous, bounds: previousBounds)
        }
        undoManager?.setActionName("Edit Photo")
        reader?.annotationsChanged(on: [page])
    }

    private func setMarkupLayout(_ annotation: PDFAnnotation, on page: PDFPage, bounds: CGRect,
                                 font: NSFont?, action: String) {
        guard canAnnotate, page.document === pdf, annotation.isFreeTextBox || annotation.imageMarkupKind != nil,
              page.annotations.contains(where: { $0 === annotation }),
              annotation.bounds != bounds || annotation.font != font else { return }
        let previous = annotation.bounds
        let previousFont = annotation.font
        annotation.bounds = bounds
        if previousFont != font {
            if var style = annotation.savedTextStyle, let font {
                style.size = font.pointSize
                annotation.applyTextBoxStyle(style)
            } else {
                let color = annotation.fontColor
                annotation.font = font
                annotation.fontColor = color
                annotation.preserveTextAppearance()
            }
            if PDFTextDirection.isRightToLeft(annotation.contents ?? "") { needsFontStreamRepair = true }
        }
        undoManager?.registerUndo(withTarget: self) { document in
            document.setMarkupLayout(annotation, on: page, bounds: previous, font: previousFont, action: action)
        }
        undoManager?.setActionName(action)
        reader?.annotationsChanged(on: [page])
    }

    private func applyTextBoxEdit(_ annotation: PDFAnnotation, on page: PDFPage, text: String,
                                  font: NSFont?, alignment: NSTextAlignment, bounds: CGRect? = nil) {
        guard page.document === pdf, !pdf.isLocked, annotation.canEditBox(in: pdf),
              page.annotations.contains(where: { $0 === annotation }) else { return }
        let previous = annotation.boxText ?? ""
        guard text != previous else { return }
        let previousFont = annotation.font
        let previousAlignment = annotation.alignment
        let previousBounds = annotation.bounds
        if previousFont != font { annotation.font = font }
        if previousAlignment != alignment { annotation.alignment = alignment }
        if PDFTextDirection.isRightToLeft(text) { needsFontStreamRepair = true }
        if annotation.isTextBoxWidget {
            annotation.widgetStringValue = text
        } else {
            annotation.contents = text
            if let style = annotation.savedTextStyle {
                annotation.bounds = bounds ?? boundsForStyledText(annotation, on: page, style: style)
            }
        }
        undoManager?.registerUndo(withTarget: self) { document in
            document.applyTextBoxEdit(annotation, on: page, text: previous, font: previousFont,
                                      alignment: previousAlignment, bounds: previousBounds)
        }
        undoManager?.setActionName("Edit Text Box")
        reader?.annotationsChanged(on: [page])
    }

    func toggleAnswer(on page: PDFPage, in bounds: CGRect) {
        guard page.document === pdf else { return }
        if let mark = page.annotations.first(where: { PrintedAnswer.isMark($0) && $0.bounds == bounds }) {
            changeAnnotations([(page, mark)], adding: false, name: "Clear Answer")
        } else {
            addAnnotations([(page, PrintedAnswer.mark(in: bounds))], name: "Mark Answer")
        }
    }

    func addAnnotations(_ items: [(PDFPage, PDFAnnotation)], name: String) {
        changeAnnotations(items, adding: true, name: name)
    }

    func eraseAnnotations(_ items: [(PDFPage, PDFAnnotation)], name: String? = nil) {
        let current = items.filter { page, annotation in
            page.document === pdf && page.annotations.contains { $0 === annotation }
        }
        changeAnnotations(current, adding: false, name: name ?? (current.count == 1 ? "Erase Annotation" : "Erase Annotations"))
    }

    private func changeAnnotations(_ items: [(PDFPage, PDFAnnotation)], adding: Bool, name: String) {
        guard canAnnotate, !items.isEmpty else { return }
        for (page, annotation) in items {
            if adding { page.addAnnotation(annotation) } else { page.removeAnnotation(annotation) }
        }
        undoManager?.registerUndo(withTarget: self) { document in
            document.changeAnnotations(items, adding: !adding, name: name)
        }
        undoManager?.setActionName(name)
        reader?.annotationsChanged(on: items.map { $0.0 })
    }

    func rotate(_ page: PDFPage, by degrees: Int) {
        guard canAssemble else { return }
        reader?.prepareForPageChange()
        page.rotation = (page.rotation + degrees + 360) % 360
        undoManager?.registerUndo(withTarget: self) { document in
            document.rotate(page, by: -degrees)
        }
        undoManager?.setActionName("Rotate Page")
        reader?.pagesChanged(showing: page)
    }

    private func install(_ next: PDFDocument, showing index: Int, name: String) {
        let previous = pdf
        let previousIndex = reader?.currentPageIndex ?? 0
        pdf = next
        reader?.reloadPDF(showing: index)
        undoManager?.registerUndo(withTarget: self) { document in
            document.install(previous, showing: previousIndex, name: name)
        }
        undoManager?.setActionName(name)
    }

    private func install(_ data: Data, showing index: Int, name: String,
                         pageTextEdits: [Int: [PDFTextLine]] = [:]) throws {
        let protected = try preservingProtection(data)
        guard let next = PDFDocument(data: protected),
              !next.isLocked || next.unlock(withPassword: password), next.pageCount > 0 else {
            throw FolioError.failedToSave
        }
        // Restore owner access as well on encrypted documents that allow opening without a password.
        if next.isEncrypted && !password.isEmpty { _ = next.unlock(withPassword: password) }
        for (pageIndex, edits) in pageTextEdits {
            guard let page = next.page(at: pageIndex) else { throw FolioError.failedToSave }
            let replacedIDs = Set(edits.compactMap(\.recordID))
            for annotation in page.annotations {
                if let record = PageTextRecord.read(annotation), replacedIDs.contains(record.id) {
                    page.removeAnnotation(annotation)
                }
            }
            for edit in edits {
                if let record = PageTextRecord(line: edit) {
                    page.addAnnotation(try record.marker(in: edit.renderedBounds ?? edit.bounds))
                }
            }
        }
        PageWritingBody.expandLegacyMargins(in: next)
        install(next, showing: index, name: name)
    }

    private func assemble(_ parts: [[String: String]], extra: Data = Data(), showing index: Int, name: String) throws {
        guard canAssemble, let input = representation() else { throw FolioError.cannotAssemble }
        let merged = try PDFJob.run(input, extra: extra) { path in
            let pages = parts.map { part -> [String: String] in
                var entry = part
                if entry["file"] == "extra" { entry["file"] = path }
                return entry
            }
            return ["password": password, "pages": pages]
        }
        try install(merged, showing: index, name: name)
    }

    @discardableResult
    func movePage(from source: Int, to destination: Int) -> Bool {
        let count = pdf.pageCount
        guard canAssemble, source != destination, (0..<count).contains(source), (0..<count).contains(destination) else { return false }
        var order = Array(1...count)
        order.insert(order.remove(at: source), at: destination)
        do {
            try assemble([["file": ".", "range": order.map(String.init).joined(separator: ",")]], showing: destination, name: "Move Page")
            return true
        } catch {
            presentError(error)
            return false
        }
    }

    func deletePage(at index: Int) {
        let count = pdf.pageCount
        guard canAssemble, count > 1, (0..<count).contains(index) else { return }
        let order = (1...count).filter { $0 != index + 1 }.map(String.init).joined(separator: ",")
        do {
            try assemble([["file": ".", "range": order]], showing: min(index, count - 2), name: "Delete Page")
        } catch { presentError(error) }
    }

    func addWritingPage(at index: Int) throws {
        guard canAssemble else { throw FolioError.cannotAssemble }
        let blank = try Self.blank()
        guard let data = blank.pdf.dataRepresentation() else { throw FolioError.failedToSave }
        try insertPDF(data, at: index, action: "Add Page")
    }

    func insertPDF(_ data: Data, at index: Int, action: String = "Insert PDF") throws {
        guard canAssemble, (0...pdf.pageCount).contains(index) else { throw FolioError.cannotAssemble }
        let (source, credential) = try openPDF(data)
        guard source.allowsDocumentAssembly, source.allowsCopying else { throw FolioError.cannotAssemble }
        var parts: [[String: String]] = []
        if index > 0 { parts.append(["file": ".", "range": "1-\(index)"]) }
        parts.append(["file": "extra", "password": credential])
        if index < pdf.pageCount { parts.append(["file": ".", "range": "\(index + 1)-z"]) }
        try assemble(parts, extra: data, showing: index, name: action)
    }

    func replaceText(on page: PDFPage, in region: CGRect, with text: String,
                     attributes: [NSAttributedString.Key: Any]) throws {
        try replaceText(on: page, with: PDFTextLine(bounds: region, text: text, attributes: attributes))
    }

    func replaceText(on page: PDFPage, with line: PDFTextLine) throws {
        let index = pdf.index(for: page)
        try replaceText([index: [line]], showing: index)
    }

    func replaceText(_ edits: [Int: [PDFTextLine]], showing index: Int) throws {
        guard !edits.isEmpty else { return }
        guard canReplaceText, var result = representation() else { throw FolioError.failedToSave }
        var formattedEdits: [Int: [PDFTextLine]] = [:]
        for pageIndex in edits.keys.sorted() {
            guard (0..<pdf.pageCount).contains(pageIndex), let page = pdf.page(at: pageIndex),
                  let lines = edits[pageIndex], !lines.isEmpty else { throw FolioError.invalidPDF }
            let prepared = try preparePageText(lines, on: page)
            result = try replacePageText(prepared, on: page, at: pageIndex, in: result)
            formattedEdits[pageIndex] = prepared.filter { $0.style != nil || $0.recordID != nil }
        }
        try install(result, showing: index, name: "Edit PDF Text", pageTextEdits: formattedEdits)
    }

    private func preparePageText(_ lines: [PDFTextLine], on page: PDFPage) throws -> [PDFTextLine] {
        let crop = page.bounds(for: .cropBox)
        let widgets = page.annotations.filter { $0.type?.contains("Widget") == true }.map(\.bounds)
        let neighbors = lines.contains { $0.style != nil }
            ? PageText.lines(on: page).filter { candidate in
                !lines.contains { $0.bounds.insetBy(dx: -1, dy: -1).contains(candidate.bounds) }
            }.map(\.bounds) : []
        var occupied = widgets + neighbors
        return try lines.map { line in
            var edit = line
            edit.bounds = line.bounds.standardized.intersection(crop)
            guard !edit.bounds.isEmpty else { throw PDFEditError("Select an editable area on the page.") }
            if widgets.contains(where: { $0.intersects(edit.bounds) }) {
                throw PDFEditError("An edited line overlaps a form field. Use Select to edit the field.")
            }
            if edit.style != nil {
                edit.sourceBounds = edit.sourceBounds ?? edit.bounds
                let otherEdits = lines.filter { $0.bounds != line.bounds }.map(\.bounds)
                let bounds = try PageText.formattingBounds(for: edit, on: page, obstacles: occupied + otherEdits)
                edit.renderedBounds = bounds
                occupied.append(bounds)
            }
            return edit
        }
    }

    private func replacePageText(_ edits: [PDFTextLine], on page: PDFPage, at index: Int, in input: Data) throws -> Data {
        guard let singlePage = representation(of: page),
              let draft = PDFDocument(data: singlePage), let target = draft.page(at: 0) else {
            throw FolioError.failedToSave
        }
        // Apply redactions to an isolated page. Only its painting replaces the original page's painting.
        for annotation in target.annotations { target.removeAnnotation(annotation) }
        for edit in edits {
            let mark = PDFAnnotation(bounds: edit.bounds, forType: PDFAnnotationSubtype(rawValue: "Redact"), withProperties: nil)
            mark.markupType = .redact
            target.addAnnotation(mark)
        }
        guard let applied = draft.dataRepresentation(), let clean = PDFDocument(data: applied),
              let cleanedPage = clean.page(at: 0), cleanedPage.annotations.count == edits.count else {
            throw PDFEditError("SioPDF could not replace the selected content.")
        }
        for annotation in cleanedPage.annotations { cleanedPage.removeAnnotation(annotation) }
        guard let base = clean.dataRepresentation() else { throw FolioError.failedToSave }
        let stamp = try PageText.overlay(on: page, lines: edits)
        return try PDFJob.run(input, extra: base, replacement: (index, stamp)) { _ in ["password": password] }
    }
}
