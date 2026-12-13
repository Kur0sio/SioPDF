import CoreText
import PDFKit
import XCTest
@testable import SioPDF

final class EditingTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "pdf", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    @MainActor
    func testWelcomeShowsRecentsAndCreatesAnEditableBlankPDF() throws {
        _ = NSApplication.shared
        let app = FolioApp()
        let welcome = app.makeWelcome()
        defer { welcome.close() }
        let root = try XCTUnwrap(welcome.contentView)
        func subviews(in view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap { subviews(in: $0) }
        }
        let views = subviews(in: root)
        let buttons = views.compactMap { $0 as? NSButton }
        let open = try XCTUnwrap(buttons.first { $0.title == AppLanguage.text("Open File…") })
        let create = try XCTUnwrap(buttons.first { $0.title == AppLanguage.text("Create New PDF") })
        XCTAssertFalse(buttons.contains { $0.title == AppLanguage.text("Recent PDFs") })
        let table = try XCTUnwrap(views.first { $0 is NSTableView } as? NSTableView)
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        let empty = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first { $0.stringValue == AppLanguage.text("No recent PDFs") })
        app.refreshRecentPDFs([])
        XCTAssertTrue(scroll.isHidden)
        XCTAssertFalse(empty.isHidden)

        let recents = (1...14).map { URL(fileURLWithPath: "/tmp/Example \($0).pdf") }
        app.refreshRecentPDFs(recents)
        root.layoutSubtreeIfNeeded()
        XCTAssertFalse(scroll.isHidden)
        XCTAssertTrue(empty.isHidden)
        XCTAssertEqual(table.numberOfRows, 12)
        XCTAssertLessThan(root.convert(scroll.bounds, from: scroll).maxY, root.convert(open.bounds, from: open).minY)
        let row = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        XCTAssertTrue(subviews(in: row).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Example 1.pdf" })
        XCTAssertTrue(table.target === app)
        XCTAssertNotNil(table.action)

        let documents = NSDocumentController.shared
        let before = documents.documents
        create.performClick(nil)
        let created = try XCTUnwrap(documents.documents.first { candidate in !before.contains { $0 === candidate } } as? FolioDocument)
        defer { created.close() }
        XCTAssertNil(created.fileURL)
        XCTAssertEqual(created.fileType, "com.adobe.pdf")
        XCTAssertEqual(created.pdf.pageCount, 1)
        let page = try XCTUnwrap(created.pdf.page(at: 0))
        XCTAssertTrue((page.string ?? "").isEmpty)
        let createdWindow = try XCTUnwrap(created.windowControllers.first?.window)
        let canvas = try XCTUnwrap(createdWindow.contentView)
        canvas.layoutSubtreeIfNeeded()
        let first = try XCTUnwrap(subviews(in: canvas).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "Page text" })
        XCTAssertTrue(createdWindow.firstResponder === first)
        first.insertText("First paragraph.\nSecond paragraph.", replacementRange: NSRange(location: 0, length: 0))
        let firstBody = try XCTUnwrap(page.annotations.first(where: \.isWritingBody))
        XCTAssertEqual(firstBody.contents, "First paragraph.\nSecond paragraph.")
        let pdfView = try XCTUnwrap(subviews(in: canvas).first { $0 is MarkupView } as? MarkupView)
        let controller = try XCTUnwrap(createdWindow.contentViewController as? ReaderController)
        let crop = first.bounds
        let bitmap = try XCTUnwrap(first.bitmapImageRepForCachingDisplay(in: crop))
        first.cacheDisplay(in: crop, to: bitmap)
        var darkPixels = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<min(180, bitmap.pixelsWide) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.7 else { continue }
                if color.redComponent < 0.25 && color.greenComponent < 0.25 && color.blueComponent < 0.25 {
                    darkPixels += 1
                }
            }
        }
        XCTAssertGreaterThan(darkPixels, 40, "Text must draw while typing, before switching to Edit")
        XCTAssertLessThan(darkPixels, 5000)
        XCTAssertFalse(subviews(in: canvas).compactMap { $0 as? NSButton }.contains {
            $0.title == "Write on Page" || $0.title == "Done Writing"
        })

        controller.editDocumentText()
        let editMode = try XCTUnwrap(pdfView.writingEditor)
        XCTAssertTrue(createdWindow.firstResponder === editMode)
        XCTAssertEqual(editMode.string, "First paragraph.\nSecond paragraph.")
        controller.editDocumentText()
        XCTAssertNil(pdfView.writingEditor)
        let spot = CGPoint(x: firstBody.bounds.minX + 8, y: firstBody.bounds.maxY - 12)
        let location = pdfView.convert(pdfView.convert(spot, from: page), to: nil)
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: location,
                                                  modifierFlags: [], timestamp: 0, windowNumber: createdWindow.windowNumber,
                                                  context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        pdfView.mouseDown(with: down)
        let reopened = try XCTUnwrap(pdfView.writingEditor)
        let caretPoint = reopened.convert(location, from: nil)
        XCTAssertEqual(caretPoint.x, 8, accuracy: 1)
        XCTAssertEqual(caretPoint.y, 12, accuracy: 1)
        XCTAssertLessThan(reopened.selectedRange().location, 5)
        reopened.insertText("Edited", replacementRange: NSRange(location: 0, length: 5))
        reopened.setSelectedRange(NSRange(location: 0, length: 6))
        var titleStyle = TextBoxStyle()
        titleStyle.bold = true
        pdfView.formatPageWriting(titleStyle)

        let add = try XCTUnwrap(subviews(in: canvas).compactMap { $0 as? NSButton }
            .first { $0.accessibilityLabel() == "New Page" })
        add.performClick(nil)
        XCTAssertEqual(created.pdf.pageCount, 2)
        let secondPage = try XCTUnwrap(created.pdf.page(at: 1))
        let second = try XCTUnwrap(pdfView.writingEditor)
        XCTAssertTrue(createdWindow.firstResponder === second)
        XCTAssertTrue(pdfView.currentPage === secondPage)
        second.insertText("New page text.", replacementRange: NSRange(location: 0, length: 0))

        let saved = try XCTUnwrap(PDFDocument(data: created.data(ofType: "com.adobe.pdf")))
        XCTAssertEqual(saved.pageCount, 2)
        let savedBody = try XCTUnwrap(saved.page(at: 0)?.annotations.first(where: \.isWritingBody))
        XCTAssertEqual(savedBody.contents, "Edited paragraph.\nSecond paragraph.")
        XCTAssertTrue(savedBody.hasAppearanceStream)
        let rich = PageWritingBody.richText(on: savedBody)
        let font = try XCTUnwrap(rich.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
        XCTAssertEqual(saved.page(at: 1)?.annotations.first(where: \.isWritingBody)?.contents, "New page text.")

        created.rotate(secondPage, by: 90)
        controller.editDocumentText()
        let rotated = try XCTUnwrap(pdfView.writingEditor)
        let rotatedBody = try XCTUnwrap(secondPage.annotations.first(where: \.isWritingBody))
        let rotatedSpot = CGPoint(x: rotatedBody.bounds.minX + 8, y: rotatedBody.bounds.maxY - 12)
        let rotatedPoint = rotated.convert(pdfView.convert(rotatedSpot, from: secondPage), from: pdfView)
        XCTAssertEqual(rotatedPoint.x, 8, accuracy: 1)
        XCTAssertEqual(rotatedPoint.y, 12, accuracy: 1)
    }

    @MainActor
    func testSelectModeMarksSmallPrintedCheckboxesInsideTable() throws {
        _ = NSApplication.shared
        var media = CGRect(x: 0, y: 0, width: 360, height: 260)
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.beginPDFPage(nil)
        context.setFillColor(gray: 0.95, alpha: 1)
        context.fill(CGRect(x: 20, y: 160, width: 320, height: 36))
        context.setStrokeColor(gray: 0.81, alpha: 1)
        context.stroke(CGRect(x: 20, y: 160, width: 320, height: 36))
        for x in [160.0, 205.0, 250.0, 295.0] {
            context.move(to: CGPoint(x: x, y: 160))
            context.addLine(to: CGPoint(x: x, y: 196))
        }
        context.strokePath()
        func printCharacter(_ character: String, x: CGFloat) -> CGPoint {
            let font = CTFontCreateWithName("Apple Symbols" as CFString, 12, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: character, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font
            ]))
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let baseline = CGPoint(x: x - ink.midX, y: 178 - ink.midY)
            context.textPosition = baseline
            CTLineDraw(line, context)
            return CGPoint(x: x, y: 178)
        }

        let glyph = printCharacter("◻", x: 182)
        let letter = printCharacter("O", x: 227)
        let thinBox = CGRect(x: 268, y: 174, width: 8, height: 8)
        context.setStrokeColor(gray: 0.08, alpha: 1)
        context.setLineWidth(0.55)
        context.stroke(thinBox)
        context.endPDFPage()
        context.closePDF()

        let document = FolioDocument()
        try document.read(from: data as Data, ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 1))
        XCTAssertTrue((page.string ?? "").contains("◻"))
        XCTAssertNil(PrintedAnswer.bounds(at: letter, on: page, tolerance: 1))
        XCTAssertNil(PrintedAnswer.bounds(at: CGPoint(x: 315, y: 178), on: page, tolerance: 1))

        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 650, height: 510),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let canvas = try XCTUnwrap(window.contentView)
        let view = MarkupView(frame: canvas.bounds)
        canvas.addSubview(view)
        view.addLiveMarkup(to: canvas)
        let overlay = try XCTUnwrap(canvas.subviews.last)
        XCTAssertFalse(overlay === view)
        view.displayMode = .singlePageContinuous
        view.document = document.pdf
        view.autoScales = false
        view.scaleFactor = 2.48
        view.canMarkAnswers = { document.canAnnotate }
        view.onAnswerClick = { [weak view] page, bounds in
            document.toggleAnswer(on: page, in: bounds)
            view?.invalidateMarkup(on: [page])
        }
        window.makeKeyAndOrderFront(nil)
        canvas.layoutSubtreeIfNeeded()
        view.go(to: page)
        for target in [glyph, thinBox.center] {
            let bounds = try XCTUnwrap(PrintedAnswer.bounds(at: target, on: page, tolerance: 1))
            view.go(to: bounds.insetBy(dx: -8, dy: -8), on: page)
            func bluePixels() throws -> Int {
                let frame = overlay.convert(view.convert(bounds, from: page), from: view)
                XCTAssertTrue(overlay.bounds.contains(frame))
                let bitmap = try XCTUnwrap(overlay.bitmapImageRepForCachingDisplay(in: frame))
                overlay.cacheDisplay(in: frame, to: bitmap)
                var count = 0
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                              color.alphaComponent > 0.4, color.blueComponent > color.redComponent + 0.3 else { continue }
                        count += 1
                    }
                }
                return count
            }
            func click() throws {
                let location = view.convert(view.convert(target, from: page), to: nil)
                func event(_ type: NSEvent.EventType) throws -> NSEvent {
                    try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                }
                NSApp.postEvent(try event(.mouseMoved), atStart: true)
                let moved = try XCTUnwrap(NSApp.nextEvent(matching: .mouseMoved, until: .distantPast,
                                                         inMode: .default, dequeue: true))
                NSApp.sendEvent(moved)
                NSApp.postEvent(try event(.leftMouseUp), atStart: true)
                NSApp.sendEvent(try event(.leftMouseDown))
                if let release = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast,
                                                 inMode: .default, dequeue: true) {
                    NSApp.sendEvent(release)
                }
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            }
            try click()
            let mark = try XCTUnwrap(page.annotations.first(where: PrintedAnswer.isMark))
            XCTAssertTrue(mark.bounds.contains(target))
            XCTAssertLessThan(mark.bounds.width, 16)
            XCTAssertLessThan(mark.bounds.height, 16)
            XCTAssertGreaterThan(try bluePixels(), 3)
            view.go(to: try XCTUnwrap(document.pdf.page(at: 0)))
            view.go(to: bounds.insetBy(dx: -25, dy: -25), on: page)
            canvas.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(try bluePixels(), 3)
            try click()
            XCTAssertFalse(page.annotations.contains(where: PrintedAnswer.isMark))
            XCTAssertEqual(try bluePixels(), 0)
        }
    }

    func testIsolatedCheckboxRemainsMarkableWhenPDFKitReportsTableText() throws {
        var media = CGRect(x: 0, y: 0, width: 240, height: 220)
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
        let checkbox = CGRect(x: 100, y: 140, width: 5, height: 5)
        let circle = CGRect(x: 130, y: 140, width: 5, height: 5)
        context.beginPDFPage(nil)
        context.setStrokeColor(gray: 0.08, alpha: 1)
        context.setLineWidth(0.45)
        context.stroke(checkbox)
        context.strokeEllipse(in: circle)
        context.endPDFPage()
        context.closePDF()

        // Model a tagged page where PDFKit maps a region to text from its table cell.
        final class CellSelection: PDFSelection {
            override var string: String? { "Other cell text" }
        }
        final class TaggedPage: PDFPage {
            let source: PDFPage
            let cell: PDFSelection

            init(source: PDFPage, document: PDFDocument) {
                self.source = source
                cell = CellSelection(document: document)
                super.init()
            }

            override var pageRef: CGPDFPage? { source.pageRef }
            override func selection(for rect: CGRect) -> PDFSelection? { cell }
        }
        let pdf = try XCTUnwrap(PDFDocument(data: data as Data))
        let page = TaggedPage(source: try XCTUnwrap(pdf.page(at: 0)), document: pdf)
        let point = CGPoint(x: checkbox.midX + 1, y: checkbox.midY + 1)
        let found = try XCTUnwrap(PrintedAnswer.bounds(at: point, on: page, tolerance: 1.2))
        XCTAssertTrue(found.contains(checkbox.center))
        XCTAssertLessThan(found.width, 7)
        XCTAssertNil(PrintedAnswer.bounds(at: circle.center, on: page, tolerance: 1.2))
    }

    @MainActor
    func testWritablePagesUseTopAndBottomMarginsIncludingSavedLegacyPages() throws {
        let document = try FolioDocument.blank()
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let body = try XCTUnwrap(page.annotations.first(where: \.isWritingBody))
        let crop = page.bounds(for: .cropBox)
        XCTAssertEqual(body.bounds.minY - crop.minY, 4, accuracy: 0.01)
        XCTAssertEqual(crop.maxY - body.bounds.maxY, 4, accuracy: 0.01)
        XCTAssertEqual(body.bounds.minX - crop.minX, 54, accuracy: 0.01)

        body.bounds = crop.insetBy(dx: 54, dy: 54)
        let original = NSAttributedString(string: "Existing text", attributes: [.font: NSFont.boldSystemFont(ofSize: 18)])
        try document.writePageBody(original, on: page, annotation: body)
        let oldPDF = try document.data(ofType: "com.adobe.pdf")
        let reopened = FolioDocument()
        try reopened.read(from: oldPDF, ofType: "com.adobe.pdf")
        let writable = try XCTUnwrap(reopened.pdf.page(at: 0)?.annotations.first(where: \.isWritingBody))
        XCTAssertEqual(writable.bounds.minY - crop.minY, 4, accuracy: 0.01)
        XCTAssertEqual(crop.maxY - writable.bounds.maxY, 4, accuracy: 0.01)
        XCTAssertEqual(PageWritingBody.richText(on: writable).string, "Existing text")
        let font = try XCTUnwrap(PageWritingBody.richText(on: writable).attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
        let saved = try XCTUnwrap(PDFDocument(data: reopened.data(ofType: "com.adobe.pdf")))
        let savedBody = try XCTUnwrap(saved.page(at: 0)?.annotations.first(where: \.isWritingBody))
        XCTAssertEqual(savedBody.bounds, writable.bounds)
        XCTAssertTrue(savedBody.hasAppearanceStream)
    }

    @MainActor
    func testSelectModeScrollsOverWritablePageWithoutStartingEditor() throws {
        _ = NSApplication.shared
        let document = try FolioDocument.blank()
        document.makeWindowControllers()
        defer { document.close() }
        document.showWindows()
        let window = try XCTUnwrap(document.windowControllers.first?.window)
        let canvas = try XCTUnwrap(window.contentView)
        let controller = try XCTUnwrap(window.contentViewController as? ReaderController)
        func subviews(in view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { subviews(in: $0) } }
        let pdfView = try XCTUnwrap(subviews(in: canvas).compactMap { $0 as? MarkupView }.first)
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.6
        canvas.layoutSubtreeIfNeeded()
        controller.editDocumentText()
        controller.editDocumentText()
        XCTAssertEqual(pdfView.tool, .pointer)
        XCTAssertNil(pdfView.writingEditor)
        let page = try XCTUnwrap(pdfView.currentPage)
        let scroll = try XCTUnwrap(pdfView.documentView?.enclosingScrollView)
        let clip = scroll.contentView
        let body = try XCTUnwrap(page.annotations.first(where: \.isWritingBody))
        let visibleBody = pdfView.convert(body.bounds, from: page).intersection(pdfView.bounds)
        XCTAssertFalse(visibleBody.isEmpty)
        let spot = CGPoint(x: visibleBody.midX, y: visibleBody.midY)
        XCTAssertTrue(pdfView.hitTest(pdfView.convert(spot, to: pdfView.superview)) === pdfView)

        func scrollBy(_ pixels: Int32) throws {
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                              wheelCount: 1, wheel1: pixels, wheel2: 0, wheel3: 0))
            pdfView.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        }
        let top = clip.bounds.minY
        try scrollBy(-50)
        let lower = clip.bounds.minY
        XCTAssertGreaterThan(clip.isFlipped ? lower - top : top - lower, 1)
        try scrollBy(24)
        XCTAssertGreaterThan(clip.isFlipped ? lower - clip.bounds.minY : clip.bounds.minY - lower, 1)
        XCTAssertNil(pdfView.writingEditor)
    }

    @MainActor
    func testWritingScrollsThreeLinesAndReturnContinuesOnNewPage() throws {
        _ = NSApplication.shared
        let document = try FolioDocument.blank()
        try document.addWritingPage(at: 1)
        let otherPage = try XCTUnwrap(document.pdf.page(at: 1))
        let otherBody = try XCTUnwrap(otherPage.annotations.first(where: \.isWritingBody))
        try document.writePageBody(NSAttributedString(string: "Existing second page"), on: otherPage, annotation: otherBody)
        document.makeWindowControllers()
        defer { document.close() }
        document.showWindows()
        let window = try XCTUnwrap(document.windowControllers.first?.window)
        let canvas = try XCTUnwrap(window.contentView)
        canvas.layoutSubtreeIfNeeded()
        func subviews(in view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { subviews(in: $0) } }
        let pdfView = try XCTUnwrap(subviews(in: canvas).compactMap { $0 as? MarkupView }.first)
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.6
        canvas.layoutSubtreeIfNeeded()
        let editor = try XCTUnwrap(pdfView.writingEditor)
        let clip = try XCTUnwrap(pdfView.documentView?.enclosingScrollView?.contentView)
        let layout = try XCTUnwrap(editor.layoutManager)
        var style = TextBoxStyle()
        style.bold = true
        pdfView.formatPageWriting(style)

        var scrolled = false
        for _ in 0..<90 where pdfView.writingEditor === editor {
            editor.insertText("Line", replacementRange: editor.selectedRange())
            let before = clip.bounds.minY
            let written = editor.string
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            if pdfView.writingEditor === editor {
                XCTAssertEqual(editor.string, written + "\n")
                let scroll = abs(clip.bounds.minY - before)
                if !scrolled && scroll > 0.5 {
                    let lineHeight = layout.extraLineFragmentRect.height
                    XCTAssertEqual(scroll, lineHeight * pdfView.scaleFactor * 3, accuracy: 2)
                    scrolled = true
                    let lower = clip.bounds.origin
                    let end = editor.selectedRange()
                    let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                                      wheelCount: 1, wheel1: 24, wheel2: 0, wheel3: 0))
                    editor.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
                    XCTAssertGreaterThan(clip.isFlipped ? lower.y - clip.bounds.minY : clip.bounds.minY - lower.y, 1)
                    XCTAssertEqual(editor.selectedRange(), end)
                    clip.scroll(to: lower)
                    editor.doCommand(by: #selector(NSResponder.moveToBeginningOfDocument(_:)))
                    XCTAssertEqual(editor.selectedRange().location, 0)
                    XCTAssertGreaterThan(clip.isFlipped ? lower.y - clip.bounds.minY : clip.bounds.minY - lower.y, 1)
                    editor.setSelectedRange(end)
                }
            } else {
                let lastLine = layout.lineFragmentRect(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil)
                let available = try XCTUnwrap(editor.textContainer).containerSize.height
                XCTAssertLessThan(available - lastLine.maxY, lastLine.height + 1)
            }
        }

        XCTAssertTrue(scrolled)
        XCTAssertEqual(document.pdf.pageCount, 3)
        let next = try XCTUnwrap(pdfView.writingEditor)
        XCTAssertFalse(editor === next)
        XCTAssertTrue(window.firstResponder === next)
        XCTAssertTrue(pdfView.currentPage === document.pdf.page(at: 1))
        XCTAssertEqual(next.string, "")
        XCTAssertEqual(document.pdf.page(at: 0)?.annotations.first(where: \.isWritingBody)?.contents, editor.string)
        XCTAssertEqual(document.pdf.page(at: 2)?.annotations.first(where: \.isWritingBody)?.contents, "Existing second page")
        XCTAssertTrue(pdfView.writingStyle?.bold == true)
        next.insertText("Continued", replacementRange: next.selectedRange())
        XCTAssertEqual(document.pdf.page(at: 1)?.annotations.first(where: \.isWritingBody)?.contents, "Continued")
    }

    @MainActor
    func testSidebarCanReorderAndDeleteAddedPages() throws {
        _ = NSApplication.shared
        let document = try FolioDocument.blank()
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        try document.addWritingPage(at: 1)
        try document.addWritingPage(at: 2)
        for (index, word) in ["One", "Two", "Three"].enumerated() {
            let page = try XCTUnwrap(document.pdf.page(at: index))
            let body = try XCTUnwrap(page.annotations.first(where: \.isWritingBody))
            try document.writePageBody(NSAttributedString(string: word), on: page, annotation: body)
        }
        undo.endUndoGrouping()
        document.makeWindowControllers()
        let window = try XCTUnwrap(document.windowControllers.first?.window)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let controller = try XCTUnwrap(window.contentViewController as? ReaderController)
        controller.view.layoutSubtreeIfNeeded()

        func find<T: NSView>(_ kind: T.Type, in view: NSView, where matches: (T) -> Bool) -> T? {
            if let typed = view as? T, matches(typed) { return typed }
            for subview in view.subviews {
                if let item = find(kind, in: subview, where: matches) { return item }
            }
            return nil
        }

        let table = try XCTUnwrap(find(NSTableView.self, in: controller.view) { _ in true })
        XCTAssertNotNil(controller.tableView(table, pasteboardWriterForRow: 2))
        XCTAssertFalse(controller.reorderPage(from: 1, toGapBefore: 2))
        func order() -> [String] {
            (0..<document.pdf.pageCount).compactMap { document.pdf.page(at: $0)?.annotations.first(where: \.isWritingBody)?.contents }
        }
        undo.beginUndoGrouping()
        XCTAssertTrue(controller.reorderPage(from: 0, toGapBefore: 3))
        undo.endUndoGrouping()
        XCTAssertEqual(order(), ["Two", "Three", "One"])
        undo.undo()
        XCTAssertEqual(order(), ["One", "Two", "Three"])

        undo.beginUndoGrouping()
        XCTAssertTrue(controller.reorderPage(from: 2, toGapBefore: 0))
        undo.endUndoGrouping()
        XCTAssertEqual(order(), ["Three", "One", "Two"])
        let delete = try XCTUnwrap(find(NSButton.self, in: controller.view) { $0.accessibilityLabel() == "Delete Page" })
        XCTAssertTrue(delete.isEnabled)
        XCTAssertEqual(controller.currentPageIndex, 0)
        undo.beginUndoGrouping()
        delete.performClick(nil)
        undo.endUndoGrouping()
        XCTAssertEqual(order(), ["One", "Two"])
        undo.undo()
        XCTAssertEqual(order(), ["Three", "One", "Two"])
    }

    func testReplaceRotatedWordAndUndo() throws {
        let document = FolioDocument()
        try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        page.rotation = 90
        page.setBounds(CGRect(x: 10, y: 35, width: 370, height: 255), for: .cropBox)
        let selection = try XCTUnwrap(document.pdf.findString("120", withOptions: []).first)
        let rect = selection.bounds(for: page)
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        try document.replaceText(on: page, in: rect, with: "985", attributes: [:])
        undo.endUndoGrouping()
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        let editedPage = try XCTUnwrap(saved.page(at: 0))
        XCTAssertEqual(editedPage.rotation, 90)
        XCTAssertTrue(saved.findString("120", withOptions: []).isEmpty)
        let edited = try XCTUnwrap(saved.findString("985", withOptions: []).first)
        XCTAssertTrue(rect.insetBy(dx: -1, dy: -1).contains(edited.bounds(for: editedPage).center))
        XCTAssertEqual(editedPage.annotations.first?.fieldName, "reference")
        undo.undo()
        XCTAssertFalse(document.pdf.findString("120", withOptions: []).isEmpty)
        undo.redo()
        XCTAssertFalse(document.pdf.findString("985", withOptions: []).isEmpty)
    }

    @MainActor
    func testZoomControlsStayOnFooterRightAcrossWindowsAndResizing() throws {
        _ = NSApplication.shared

        for widths: [CGFloat] in [[1100, 1710, 720], [1710, 1100]] {
            let document = FolioDocument()
            try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
            let controller = ReaderController(document: document)
            let window = NSWindow(contentViewController: controller)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let root = controller.view
            func descendants(of parent: NSView) -> [NSView] {
                parent.subviews + parent.subviews.flatMap { descendants(of: $0) }
            }
            let views = descendants(of: root)
            func button(_ label: String) throws -> NSButton {
                try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == AppLanguage.text(label) }, label)
            }
            func frame(_ view: NSView) -> CGRect { root.convert(view.bounds, from: view) }
            let open = try button("Open File")
            let redo = try button("Redo")
            let highlight = try button("Highlight")
            let actions = try button("Page Actions")
            let next = try button("Next Page")
            let fit = try button("Fit to Window")
            let zoomOut = try button("Zoom Out")
            let zoomIn = try button("Zoom In")
            let zoom = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first {
                $0.accessibilityLabel() == "Zoom percentage"
            })

            var wideOffsets: [CGFloat] = []
            for width in widths {
                window.setContentSize(CGSize(width: width, height: 600))
                root.layoutSubtreeIfNeeded()
                XCTAssertEqual(frame(open).minX, 12, accuracy: 4)
                XCTAssertGreaterThan(frame(highlight).minX, frame(redo).maxX)
                XCTAssertEqual(root.bounds.width - frame(actions).maxX, 12, accuracy: 4)
                XCTAssertEqual(frame(fit).midY, frame(next).midY, accuracy: 2)
                XCTAssertLessThan(frame(fit).midY, frame(actions).midY)
                XCTAssertLessThan(frame(fit).maxX, frame(zoomOut).minX)
                XCTAssertLessThan(frame(zoomOut).maxX, frame(zoom).minX)
                XCTAssertLessThan(frame(zoom).maxX, frame(zoomIn).minX)
                XCTAssertEqual(root.bounds.width - frame(zoomIn).maxX, 14, accuracy: 4)
                if width >= 1100 { wideOffsets.append(frame(actions).maxX - frame(highlight).minX) }
            }
            XCTAssertEqual(try XCTUnwrap(wideOffsets.first), try XCTUnwrap(wideOffsets.last), accuracy: 2)

            let pdf = try XCTUnwrap(views.compactMap { $0 as? MarkupView }.first)
            XCTAssertTrue(zoom.isEditable)
            zoom.selectText(nil)
            let editor = try XCTUnwrap(zoom.currentEditor() as? NSTextView)
            editor.insertText("175%", replacementRange: editor.selectedRange())
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            XCTAssertEqual(pdf.scaleFactor, 1.75, accuracy: 0.001)
            XCTAssertFalse(pdf.autoScales)
            XCTAssertEqual(zoom.stringValue, "175%")

            func enter(_ text: String) {
                zoom.stringValue = text
                zoom.sendAction(zoom.action, to: zoom.target)
            }
            enter("125")
            XCTAssertEqual(pdf.scaleFactor, 1.25, accuracy: 0.001)
            enter("invalid")
            XCTAssertEqual(zoom.stringValue, "125%")
            pdf.maxScaleFactor = 4
            enter("999")
            XCTAssertEqual(pdf.scaleFactor, pdf.maxScaleFactor, accuracy: 0.001)
            zoomOut.performClick(nil)
            XCTAssertLessThan(pdf.scaleFactor, pdf.maxScaleFactor)
            XCTAssertEqual(zoom.stringValue, "\(Int((pdf.scaleFactor * 100).rounded()))%")
            let reduced = pdf.scaleFactor
            zoomIn.performClick(nil)
            XCTAssertGreaterThan(pdf.scaleFactor, reduced)
            fit.performClick(nil)
            XCTAssertTrue(pdf.autoScales)
        }
    }

    @MainActor
    func testInlineTextFieldInPDFCanvas() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let canvas = try XCTUnwrap(window.contentView)
        let view = MarkupView(frame: canvas.bounds)
        canvas.addSubview(view)
        view.addTextLayer(to: canvas)
        view.tool = .replace
        let pdf = try XCTUnwrap(PDFDocument(data: fixture("base")))
        view.document = pdf
        view.autoScales = true
        canvas.layoutSubtreeIfNeeded()
        let page = try XCTUnwrap(pdf.page(at: 0))
        view.go(to: page)
        let word = try XCTUnwrap(pdf.findString("120", withOptions: []).first)
        let point = view.convert(view.convert(word.bounds(for: page).center, from: page), to: nil)
        let layer = try XCTUnwrap(canvas.hitTest(canvas.convert(point, from: nil)) as? InlineTextLayer)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                                   modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        layer.mouseDown(with: click)
        let field = try XCTUnwrap(layer.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(field.currentEditor()?.string, "Original total 120 dollars.")
        XCTAssertNil(window.attachedSheet)
        var committed: String?
        view.onTextEdit = { _, _, text in committed = text }
        field.currentEditor()?.string = "Revised total 985 dollars."
        view.finishInlineEdit()
        XCTAssertEqual(committed, "Revised total 985 dollars.")
        XCTAssertNil(layer.subviews.compactMap { $0 as? NSTextField }.first)

        let widget = try XCTUnwrap(page.annotations.first { $0.isTextBoxWidget })
        let widgetPoint = view.convert(view.convert(widget.bounds.center, from: page), to: nil)
        let widgetClick = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: widgetPoint,
                                                         modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                         context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        layer.mouseDown(with: widgetClick)
        let box = try XCTUnwrap(layer.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(box.currentEditor()?.string, "A-102")
        var editedWidget: PDFAnnotation?
        view.onBoxEdit = { _, annotation, value in
            editedWidget = annotation
            committed = value
        }
        box.currentEditor()?.string = "A-203"
        view.finishInlineEdit()
        XCTAssertTrue(editedWidget === widget)
        XCTAssertEqual(committed, "A-203")
    }

    @MainActor
    func testSelectModeOpensFloatingFormattingForAddedText() throws {
        _ = NSApplication.shared
        let document = FolioDocument()
        try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
        document.makeWindowControllers()
        let window = try XCTUnwrap(document.windowControllers.first?.window)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let controller = try XCTUnwrap(window.contentViewController as? ReaderController)
        controller.view.layoutSubtreeIfNeeded()

        func firstSubview<T: NSView>(in view: NSView, matching predicate: (T) -> Bool) -> T? {
            if let match = view as? T, predicate(match) { return match }
            for subview in view.subviews {
                if let match = firstSubview(in: subview, matching: predicate) { return match }
            }
            return nil
        }

        let pdfView = try XCTUnwrap(firstSubview(in: controller.view) { (_: MarkupView) in true })
        let page = try XCTUnwrap(pdfView.currentPage)
        let bounds = page.bounds(for: .cropBox)
        let annotation = PDFAnnotation(bounds: CGRect(x: bounds.midX - 60, y: bounds.midY - 13, width: 120, height: 26),
                                       forType: .freeText, withProperties: nil)
        annotation.contents = "Added text"
        annotation.applyTextBoxStyle(TextBoxStyle())
        page.addAnnotation(annotation)
        controller.annotationsChanged(on: [page])

        func click(_ type: NSEvent.EventType, on point: CGPoint, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            let location = pdfView.convert(pdfView.convert(point, from: page), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifiers,
                                                  timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  eventNumber: 1, clickCount: 1, pressure: 1))
        }

        let word = try XCTUnwrap(document.pdf.findString("120", withOptions: []).first)
        let originalClick = try click(.rightMouseDown, on: word.bounds(for: page).center)
        XCTAssertFalse(pdfView.showTextToolbar(at: originalClick.locationInWindow))
        XCTAssertNil(pdfView.inlineTextStyle)

        pdfView.mouseDown(with: try click(.leftMouseDown, on: annotation.bounds.center))
        pdfView.mouseUp(with: try click(.leftMouseUp, on: annotation.bounds.center))
        XCTAssertTrue(pdfView.formattingSelection?.annotation === annotation)
        NSApp.sendEvent(try click(.rightMouseDown, on: annotation.bounds.center))

        XCTAssertEqual(pdfView.tool, .pointer)
        XCTAssertFalse(pdfView.isEditingPageText)
        let panel = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSVisualEffectView }.first)
        panel.layoutSubtreeIfNeeded()
        for label in ["Bold", "Italic", "Underline", "Strikethrough", "Align Left", "Align Center", "Align Right",
                      "Justify", "Bulleted List", "Numbered List", "Decrease Font Size", "Increase Font Size",
                      "Cut", "Copy", "Paste", "Insert Signature"] {
            let icon = try XCTUnwrap(firstSubview(in: panel) { (button: NSButton) in button.toolTip == label })
            XCTAssertFalse(icon.isBordered, label)
            XCTAssertEqual(icon.contentTintColor, .white, label)
            XCTAssertEqual(icon.bounds.height, 24, label)
        }
        let bold = try XCTUnwrap(firstSubview(in: panel) { (button: NSButton) in button.toolTip == "Bold" })
        let mainBold = try XCTUnwrap(firstSubview(in: controller.view) { (button: NSButton) in
            button.toolTip == "Bold" && !button.isDescendant(of: panel)
        })
        XCTAssertTrue(mainBold.isBordered)
        let width = Int(bold.bounds.width)
        let height = Int(bold.bounds.height)
        func render(_ draw: () -> Void) throws -> [UInt8] {
            let bitmap = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
            draw()
            let pixels = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: pixels, count: width * height * 4))
        }

        let backdrop = (height / 2 * width + 3) * 4
        let actionRecorder = PopupActionRecorder()
        for label in ["Cut", "Copy", "Paste", "Insert Signature", "Decrease Font Size", "Increase Font Size"] {
            let icon = try XCTUnwrap(firstSubview(in: panel) { (button: NSButton) in button.toolTip == label })
            let action = icon.action
            let target = icon.target
            icon.target = actionRecorder
            icon.action = #selector(PopupActionRecorder.record(_:))
            let released = try render { icon.draw(icon.bounds) }
            icon.highlight(true)
            let pressed = try render { icon.draw(icon.bounds) }
            XCTAssertEqual(pressed[backdrop + 3], 255, label)
            XCTAssertEqual(released[backdrop + 3], 204, label)
            icon.highlight(false)
            icon.state = .on
            let afterHighlight = try render { icon.draw(icon.bounds) }
            XCTAssertEqual(afterHighlight[backdrop + 3], 204, label)
            let previousCount = actionRecorder.count
            icon.performClick(nil)
            XCTAssertEqual(actionRecorder.count, previousCount + 1, label)
            XCTAssertEqual(icon.state, .off, label)
            XCTAssertFalse(actionRecorder.wasHighlighted, label)
            icon.target = target
            icon.action = action
        }
        let increase = try XCTUnwrap(firstSubview(in: panel) { (button: NSButton) in button.toolTip == "Increase Font Size" })
        let decrease = try XCTUnwrap(firstSubview(in: panel) { (button: NSButton) in button.toolTip == "Decrease Font Size" })
        let size = try XCTUnwrap(pdfView.inlineTextStyle?.size)
        increase.performClick(nil)
        increase.performClick(nil)
        XCTAssertEqual(pdfView.inlineTextStyle?.size, size + 2)
        decrease.performClick(nil)
        decrease.performClick(nil)
        XCTAssertEqual(pdfView.inlineTextStyle?.size, size)

        let idle = try render { bold.draw(bold.bounds) }
        XCTAssertEqual(idle[3], 0, "The backdrop should have rounded corners")
        XCTAssertEqual(idle[backdrop], idle[backdrop + 1])
        XCTAssertEqual(idle[backdrop + 1], idle[backdrop + 2])
        XCTAssertEqual(idle[backdrop + 3], 204, "The inactive gray matches the photo's three-dot button")
        bold.performClick(nil)
        XCTAssertEqual(pdfView.inlineTextStyle?.bold, true)
        let selected = try render { bold.draw(bold.bounds) }
        let accent = try render {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(rect: bold.bounds).fill()
        }
        XCTAssertEqual(selected[backdrop..<(backdrop + 4)], accent[backdrop..<(backdrop + 4)])
        pdfView.finishInlineEdit()
        XCTAssertEqual(annotation.savedTextStyle?.bold, true)
        XCTAssertNil(panel.superview)

        NSApp.sendEvent(try click(.leftMouseDown, on: annotation.bounds.center, modifiers: .control))
        XCTAssertEqual(pdfView.inlineTextStyle?.bold, true)
        XCTAssertEqual(pdfView.tool, .pointer)
        pdfView.discardInlineEdit()

        pdfView.tool = .text
        NSApp.sendEvent(try click(.rightMouseDown, on: annotation.bounds.center))
        XCTAssertNotNil(controller.view.subviews.first { $0 is NSVisualEffectView })
        XCTAssertEqual(pdfView.inlineTextStyle?.bold, true)
        XCTAssertEqual(pdfView.tool, .text)
        pdfView.discardInlineEdit()
    }

    @MainActor
    func testDraggingTextSideHandleChangesWidthWithoutScalingFont() throws {
        _ = NSApplication.shared
        let document = FolioDocument()
        try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let crop = page.bounds(for: .cropBox)
        let original = CGRect(x: crop.minX + 30, y: crop.midY, width: 230, height: 26)
        let annotation = PDFAnnotation(bounds: original, forType: .freeText, withProperties: nil)
        annotation.contents = "A long line of added text that wraps when the box is narrower."
        let style = TextBoxStyle()
        annotation.applyTextBoxStyle(style)
        page.addAnnotation(annotation)

        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 660, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let canvas = try XCTUnwrap(window.contentView)
        let view = MarkupView(frame: canvas.bounds)
        canvas.addSubview(view)
        view.addLiveMarkup(to: canvas)
        view.showDocument(document.pdf)
        view.autoScales = true
        canvas.layoutSubtreeIfNeeded()
        view.selectMarkup(annotation, on: page)
        view.onBoxWidth = { page, annotation, bounds in
            document.changeTextBoxWidth(annotation, on: page, to: bounds)
        }

        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            let location = view.convert(view.convert(point, from: page), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                  timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  eventNumber: 1, clickCount: 1, pressure: 1))
        }

        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        let side = CGPoint(x: original.maxX, y: original.midY)
        let narrower = CGPoint(x: side.x - 140, y: side.y)
        view.mouseDown(with: try event(.leftMouseDown, side))
        view.mouseDragged(with: try event(.leftMouseDragged, narrower))
        view.mouseUp(with: try event(.leftMouseUp, narrower))
        undo.endUndoGrouping()

        let resized = annotation.bounds
        XCTAssertEqual(resized.width, 90, accuracy: 0.05)
        XCTAssertEqual(resized.maxY, original.maxY, accuracy: 0.05)
        XCTAssertGreaterThan(resized.height, original.height)
        XCTAssertEqual(annotation.savedTextStyle, style)
        XCTAssertEqual(annotation.font?.pointSize, style.size)
        undo.undo()
        XCTAssertEqual(annotation.bounds, original)
        undo.redo()
        XCTAssertEqual(annotation.bounds, resized)

        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        let savedBox = try XCTUnwrap(saved.page(at: 0)?.annotations.first { $0.isFreeTextBox })
        XCTAssertEqual(savedBox.bounds.width, resized.width, accuracy: 0.05)
        XCTAssertEqual(savedBox.savedTextStyle, style)
    }

    func testSelectInlineTextByPagePosition() throws {
        let pdf = try XCTUnwrap(PDFDocument(data: fixture("base")))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let word = try XCTUnwrap(pdf.findString("120", withOptions: []).first)
        let position = word.bounds(for: page).center
        let lines = PageText.lines(on: page)
        let line = try XCTUnwrap(PageText.line(at: position, in: lines, scale: 2))
        XCTAssertTrue(line.text.contains("120"))
        XCTAssertNil(PageText.line(at: CGPoint(x: 0, y: 0), in: lines, scale: 2))
    }

    func testEditGroupsCloseWordsAndSeparatesColumnGaps() throws {
        var pageBox = CGRect(x: 0, y: 0, width: 600, height: 600)
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &pageBox, nil))
        context.beginPDFPage(nil)

        func draw(_ text: String, at x: CGFloat, _ y: CGFloat, bold: Bool = false) {
            let font = NSFont(name: bold ? "Times New Roman Bold" : "Times New Roman", size: 14) ?? .systemFont(ofSize: 14)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
        }

        draw("Field name", at: 40, 540, bold: true)
        draw(":", at: 235, 540)
        draw("Separate value", at: 246, 540)
        draw("Nearby", at: 40, 490)
        draw("words stay together", at: 86, 490)
        draw("Next row", at: 40, 468, bold: true)
        draw("Standalone", at: 246, 468)
        draw("مرحبا بالعالم", at: 350, 420)
        context.endPDFPage()
        context.closePDF()

        let document = FolioDocument()
        try document.read(from: data as Data, ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let native = page.selection(for: pageBox)?.selectionsByLine()
        XCTAssertTrue(native?.contains { $0.string?.contains("Field name : Separate value") == true } == true)
        let groups = PageText.lines(on: page)

        func at(_ x: CGFloat, _ y: CGFloat, scale: CGFloat = 1) -> PDFTextLine? {
            PageText.line(at: CGPoint(x: x, y: y), in: groups, scale: scale)
        }

        XCTAssertEqual(at(66, 542)?.text, "Field name")
        XCTAssertEqual(at(237, 542)?.text, ":")
        XCTAssertNil(at(180, 542))
        XCTAssertNil(at(180, 542, scale: 0.05))
        for scale in [0.5, 1, 2.48] {
            XCTAssertEqual(at(270, 542, scale: scale)?.text, "Separate value")
            XCTAssertEqual(at(320, 542, scale: scale)?.text, "Separate value")
            XCTAssertEqual(at(45, 491, scale: scale)?.text, "Nearby words stay together")
            XCTAssertEqual(at(174, 491, scale: scale)?.text, "Nearby words stay together")
        }
        XCTAssertEqual(at(265, 470)?.text, "Standalone")
        XCTAssertEqual(at(378, 422)?.text.precomposedStringWithCompatibilityMapping, "مرحبا بالعالم")

        var value = try XCTUnwrap(at(273, 542))
        let separator = try XCTUnwrap(at(237, 542))
        XCTAssertFalse(value.bounds.intersects(separator.bounds))
        value.text = "Updated value"
        try document.replaceText(on: page, with: value)
        let output = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        XCTAssertTrue(output.findString("Separate value", withOptions: []).isEmpty)
        XCTAssertFalse(output.findString("Updated value", withOptions: []).isEmpty)
        XCTAssertFalse(output.findString("Field name", withOptions: []).isEmpty)
        XCTAssertFalse(output.findString(":", withOptions: []).isEmpty)
        XCTAssertFalse(output.findString("Standalone", withOptions: []).isEmpty)
    }

    func testTextEditAcceptsARepairedCrossReferenceAfterValidation() throws {
        let original = try fixture("base")
        let pdf = try XCTUnwrap(PDFDocument(data: original))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let start = try XCTUnwrap(original.range(of: Data("startxref".utf8), options: .backwards))
        let end = try XCTUnwrap(original.range(of: Data("%%EOF".utf8), in: start.upperBound..<original.endIndex))
        var damaged = original
        damaged.replaceSubrange(start.upperBound..<end.lowerBound, with: Data("\n1\n".utf8))
        let stamp = try PageText.overlay(on: page, lines: [
            PDFTextLine(bounds: CGRect(x: 50, y: 50, width: 200, height: 20), text: "Validated repair", attributes: [:])
        ])

        XCTAssertThrowsError(try PDFJob.run(damaged, extra: Data()) { _ in [:] }) {
            XCTAssertTrue($0.localizedDescription.contains("code 3"))
        }
        let editedData = try PDFJob.run(damaged, extra: original, replacement: (0, stamp)) { _ in [:] }
        let edited = try XCTUnwrap(PDFDocument(data: editedData))
        XCTAssertEqual(edited.pageCount, pdf.pageCount)
        XCTAssertFalse(edited.findString("Validated repair", withOptions: []).isEmpty)
    }

    func testApplyEditsAcrossPages() throws {
        let document = FolioDocument()
        try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
        let selection = try XCTUnwrap(document.pdf.findString("120", withOptions: []).first)
        let original = try XCTUnwrap(document.pdf.findString("Original", withOptions: []).first)
        let firstPage = try XCTUnwrap(document.pdf.page(at: 0))
        XCTAssertTrue(PageText.lines(on: firstPage).contains { $0.text.contains("120") })
        try document.replaceText([
            0: [PDFTextLine(bounds: selection.bounds(for: firstPage), text: "985", attributes: [:]),
                PDFTextLine(bounds: original.bounds(for: firstPage), text: "Revised", attributes: [:])],
            1: [PDFTextLine(bounds: CGRect(x: 112, y: 210, width: 32, height: 23), text: "555", attributes: [:])]
        ], showing: 0)
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        XCTAssertTrue(saved.findString("120", withOptions: []).isEmpty)
        XCTAssertTrue(saved.findString("Original", withOptions: []).isEmpty)
        XCTAssertFalse(saved.findString("985", withOptions: []).isEmpty)
        XCTAssertFalse(saved.findString("Revised", withOptions: []).isEmpty)
        XCTAssertEqual(saved.findString("555", withOptions: []).first?.pages.first, saved.page(at: 1))
    }

    func testArabicPageTextAndFormRoundTrip() throws {
        XCTAssertTrue(PDFTextDirection.isRightToLeft("2026 — مرحبا بالعالم"))
        XCTAssertFalse(PDFTextDirection.isRightToLeft("Reference — مرحبا"))
        let document = FolioDocument()
        try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let widget = try XCTUnwrap(page.annotations.first { $0.isTextBoxWidget })
        document.editTextBox(widget, on: page, text: "الاسم أحمد")
        let line = try XCTUnwrap(PageText.lines(on: page).first)
        let replacement = "مرحبا بالعالم ١٢٣"
        try document.replaceText(on: page, in: line.bounds, with: replacement, attributes: line.attributes)
        let data = try document.data(ofType: "com.adobe.pdf")
        let saved = try XCTUnwrap(PDFDocument(data: data))
        let savedPage = try XCTUnwrap(saved.page(at: 0))
        XCTAssertEqual(savedPage.annotations.first { $0.isTextBoxWidget }?.widgetStringValue, "الاسم أحمد")
        XCTAssertTrue((savedPage.string ?? "").contains(replacement), String(reflecting: savedPage.string))
    }

    func testSaveTextBoxValues() throws {
        let document = FolioDocument()
        try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let widget = try XCTUnwrap(page.annotations.first { $0.isTextBoxWidget })
        let textBox = PDFAnnotation(bounds: CGRect(x: 32, y: 30, width: 120, height: 30),
                                    forType: .freeText, withProperties: nil)
        textBox.contents = "Old caption"
        page.addAnnotation(textBox)
        document.editTextBox(widget, on: page, text: "A-203")
        document.editTextBox(textBox, on: page, text: "New caption")
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        let annotations = try XCTUnwrap(saved.page(at: 0)).annotations
        XCTAssertEqual(annotations.first { $0.isTextBoxWidget }?.widgetStringValue, "A-203")
        XCTAssertEqual(annotations.first { $0.isFreeTextBox }?.contents, "New caption")
    }

    func testReplaceTextOnImageOnlyPage() throws {
        let document = FolioDocument()
        try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 1))
        let rect = CGRect(x: 112, y: 210, width: 32, height: 23)
        XCTAssertEqual(PageText.recognize(on: page, in: rect), "340")
        try document.replaceText(on: page, in: rect, with: "555", attributes: [:])
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        XCTAssertFalse(saved.findString("555", withOptions: []).isEmpty)
        let edited = try XCTUnwrap(saved.page(at: 1))
        XCTAssertEqual(PageText.recognize(on: edited, in: rect), "555")
    }

    func testInsertIntoPasswordProtectedForm() throws {
        let document = FolioDocument()
        document.requestPassword = { retry in retry ? "sample-user" : "incorrect" }
        try document.read(from: fixture("locked"), ofType: "com.adobe.pdf")
        try document.insertPDF(fixture("extra"), at: 1)
        let output = try document.data(ofType: "com.adobe.pdf")
        for password in ["sample-user", "sample-owner"] {
            let saved = try XCTUnwrap(PDFDocument(data: output))
            XCTAssertTrue(saved.isLocked)
            XCTAssertTrue(saved.unlock(withPassword: password))
            let page = try XCTUnwrap(saved.page(at: 1))
            let field = try XCTUnwrap(page.annotations.first)
            XCTAssertEqual(field.fieldName, "extra")
            XCTAssertEqual(field.widgetStringValue, "B-203")
            var form: CGPDFDictionaryRef?
            var fields: CGPDFArrayRef?
            let catalog = try XCTUnwrap(saved.documentRef?.catalog)
            XCTAssertTrue(CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form))
            XCTAssertTrue(CGPDFDictionaryGetArray(try XCTUnwrap(form), "Fields", &fields))
            XCTAssertEqual(CGPDFArrayGetCount(try XCTUnwrap(fields)), 2)
        }
    }

    func testRestrictedAndCancelledOpen() throws {
        let document = FolioDocument()
        document.requestPassword = { _ in "reader" }
        try document.read(from: fixture("restricted"), ofType: "com.adobe.pdf")
        XCTAssertFalse(document.canReplaceText)
        XCTAssertFalse(document.canAnnotate)
        XCTAssertFalse(document.canAssemble)
        document.requestPassword = { _ in nil }
        XCTAssertThrowsError(try document.read(from: fixture("locked"), ofType: "com.adobe.pdf")) { error in
            XCTAssertEqual((error as NSError).code, NSUserCancelledError)
        }
    }
}

private final class PopupActionRecorder: NSObject {
    private(set) var count = 0
    private(set) var wasHighlighted = false

    @objc func record(_ sender: NSButton) {
        count += 1
        wasHighlighted = sender.cell?.isHighlighted == true
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
