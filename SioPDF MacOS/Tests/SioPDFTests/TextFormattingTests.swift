import AppKit
import PDFKit
import XCTest
@testable import SioPDF

final class TextFormattingTests: XCTestCase {
    @MainActor
    func testZoomedAddedTextStaysInsidePDFViewport() throws {
        _ = NSApplication.shared
        let url = try XCTUnwrap(Bundle.module.url(forResource: "base", withExtension: "pdf", subdirectory: "Fixtures"))
        let document = try XCTUnwrap(PDFDocument(url: url))
        let page = try XCTUnwrap(document.page(at: 0))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 370),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let canvas = try XCTUnwrap(window.contentView)
        let pdfView = MarkupView(frame: canvas.bounds)
        canvas.addSubview(pdfView)
        pdfView.addLiveMarkup(to: canvas)
        let overlay = try XCTUnwrap(canvas.subviews.last)
        pdfView.showDocument(document)
        pdfView.scaleFactor = 2.48
        canvas.layoutSubtreeIfNeeded()
        let pageBox = page.bounds(for: pdfView.displayBox)
        pdfView.go(to: PDFDestination(page: page, at: CGPoint(x: pageBox.midX, y: pageBox.midY)))
        canvas.layoutSubtreeIfNeeded()
        let viewport = overlay.bounds
        let x = viewport.midX - 100
        let visible = CGRect(x: x, y: viewport.maxY - 100, width: 200, height: 64)
        let above = CGRect(x: x, y: viewport.maxY + 10, width: 200, height: 64)
        let renderedPage = overlay.convert(pdfView.convert(pageBox, from: page), from: pdfView)
        XCTAssertTrue(renderedPage.contains(visible))
        XCTAssertTrue(renderedPage.contains(above))

        for rect in [visible, above] {
            let pdfRect = pdfView.convert(pdfView.convert(rect, from: overlay), to: page)
            let annotation = PDFAnnotation(bounds: pdfRect, forType: .freeText, withProperties: nil)
            annotation.contents = "merhaba"
            annotation.applyTextBoxStyle(TextBoxStyle())
            annotation.fontColor = .systemYellow
            page.addAnnotation(annotation)
        }
        pdfView.invalidateMarkup(on: [page])
        let dirtyRect = viewport.union(above)

        func containsInk(in sample: CGRect) throws -> Bool {
            let width = Int(sample.width), height = Int(sample.height)
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                   bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: -sample.minX, y: -sample.minY)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            overlay.draw(dirtyRect)
            let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            return (0..<(width * height)).contains { pixels[$0 * 4 + 3] != 0 }
        }

        XCTAssertTrue(try containsInk(in: visible))
        XCTAssertFalse(try containsInk(in: above), "Added text must stay below the toolbar")
    }

    func testFormattedAppearanceAndUndoRoundTrip() throws {
        let document = FolioDocument()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "base", withExtension: "pdf", subdirectory: "Fixtures"))
        try document.read(from: Data(contentsOf: url), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let box = PDFAnnotation(bounds: CGRect(x: 35, y: 45, width: 230, height: 50), forType: .freeText, withProperties: nil)
        box.contents = "A formatted line for the PDF"
        box.color = .clear
        box.font = .systemFont(ofSize: 14)
        box.fontColor = .systemBlue
        box.preserveTextAppearance()
        page.addAnnotation(box)
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false

        var style = TextBoxStyle()
        style.apply(.heading1)
        style.family = "Helvetica"
        style.italic = true
        style.underline = true
        style.strikethrough = true
        style.alignment = .right
        undo.beginUndoGrouping()
        document.formatTextBox(box, on: page, style: style)
        undo.endUndoGrouping()
        XCTAssertEqual(box.savedTextStyle, style)
        undo.undo()
        XCTAssertNil(box.savedTextStyle)
        undo.redo()
        XCTAssertEqual(box.savedTextStyle, style)

        let data = try document.data(ofType: "com.adobe.pdf")
        let saved = try XCTUnwrap(PDFDocument(data: data))
        let savedPage = try XCTUnwrap(saved.page(at: 0))
        let savedBox = try XCTUnwrap(savedPage.annotations.first { $0.isFreeTextBox })
        XCTAssertEqual(savedBox.savedTextStyle, style)
        XCTAssertEqual(savedBox.contents, box.contents)
        XCTAssertEqual(savedBox.font?.pointSize, style.size)
        XCTAssertTrue(savedBox.hasAppearanceStream)

        let rawPage = try XCTUnwrap(savedPage.pageRef?.dictionary)
        var annotations: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(rawPage, "Annots", &annotations))
        let annots = try XCTUnwrap(annotations)
        var matchingStream: CGPDFStreamRef?
        for index in 0..<CGPDFArrayGetCount(annots) {
            var annotation: CGPDFDictionaryRef?
            var subtype: UnsafePointer<CChar>?
            var appearance: CGPDFDictionaryRef?
            if CGPDFArrayGetDictionary(annots, index, &annotation), let annotation,
               CGPDFDictionaryGetName(annotation, "Subtype", &subtype), let subtype, String(cString: subtype) == "FreeText",
               CGPDFDictionaryGetDictionary(annotation, "AP", &appearance), let appearance {
                XCTAssertTrue(CGPDFDictionaryGetStream(appearance, "N", &matchingStream))
            }
        }
        var format = CGPDFDataFormat.raw
        let stamp = try XCTUnwrap(CGPDFStreamCopyData(try XCTUnwrap(matchingStream), &format)) as Data
        let operators = String(decoding: stamp, as: UTF8.self)
        XCTAssertTrue(operators.contains("BT"), operators)
        XCTAssertTrue(operators.contains("Tf"), operators)
        XCTAssertTrue(operators.contains(" re") || operators.contains(" l"), operators)
    }

    func testFormattedAnnotationKeepsPasswordProtection() throws {
        let document = FolioDocument()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "locked", withExtension: "pdf", subdirectory: "Fixtures"))
        document.requestPassword = { _ in "sample-user" }
        try document.read(from: Data(contentsOf: url), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let box = PDFAnnotation(bounds: CGRect(x: 35, y: 45, width: 200, height: 40), forType: .freeText, withProperties: nil)
        box.contents = "Password-protected appearance"
        box.font = .systemFont(ofSize: 14)
        box.fontColor = .systemBlue
        var style = TextBoxStyle()
        style.underline = true
        box.applyTextBoxStyle(style)
        page.addAnnotation(box)

        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        XCTAssertTrue(saved.isLocked)
        XCTAssertTrue(saved.unlock(withPassword: "sample-user"))
        let protectedBox = saved.page(at: 0)?.annotations.first { $0.isFreeTextBox }
        XCTAssertEqual(protectedBox?.savedTextStyle, style)
        XCTAssertTrue(protectedBox?.hasAppearanceStream == true)
    }

    func testListMarkersAndKindsRoundTrip() throws {
        let text = "First item\nSecond item"
        var bullets = TextBoxStyle()
        bullets.listKind = .bullets
        var numbers = bullets
        numbers.listKind = .numbers
        XCTAssertEqual(bullets.attributedText(text, color: .black).string, "•\tFirst item\n•\tSecond item")
        XCTAssertEqual(numbers.attributedText(text, color: .black).string, "1.\tFirst item\n2.\tSecond item")
        XCTAssertNil(try JSONDecoder().decode(TextBoxStyle.self, from: JSONEncoder().encode(TextBoxStyle())).listKind)

        let document = FolioDocument()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "base", withExtension: "pdf", subdirectory: "Fixtures"))
        try document.read(from: Data(contentsOf: url), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        for (index, style) in [bullets, numbers].enumerated() {
            let bounds = CGRect(x: 35, y: 45 + index * 65, width: 180, height: 45)
            let box = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
            box.contents = text
            box.applyTextBoxStyle(style)
            page.addAnnotation(box)
        }
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        let savedBoxes = try XCTUnwrap(saved.page(at: 0)).annotations.filter(\.isFreeTextBox)
        XCTAssertEqual(savedBoxes.compactMap { $0.savedTextStyle?.listKind }, [.bullets, .numbers])
        XCTAssertTrue(savedBoxes.allSatisfy { $0.contents == text && $0.hasAppearanceStream })
    }
}
