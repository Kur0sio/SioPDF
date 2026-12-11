import AppKit
import PDFKit
import XCTest
@testable import SioPDF

final class PageTextFormattingTests: XCTestCase {
    func testOriginalTextFormattingRemainsSearchableAndEditable() throws {
        let document = FolioDocument()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "base", withExtension: "pdf", subdirectory: "Fixtures"))
        try document.read(from: Data(contentsOf: url), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        var original = try XCTUnwrap(PageText.lines(on: page).first { $0.text.contains("Original") })
        var style = original.editorStyle
        style.size = 22
        style.family = "Helvetica"
        style.bold = true
        style.italic = true
        style.underline = true
        style.strikethrough = true
        style.alignment = .center
        style.listKind = .numbers
        original.style = style
        original.attributes[.foregroundColor] = NSColor.systemRed
        original.text = "New searchable text"
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        try document.replaceText(on: page, with: original)
        undo.endUndoGrouping()
        XCTAssertTrue(document.pdf.findString("Original", withOptions: []).isEmpty)
        XCTAssertFalse(document.pdf.findString("searchable text", withOptions: []).isEmpty)
        XCTAssertEqual(document.pdf.page(at: 0)?.annotations.first { $0.isTextBoxWidget }?.fieldName, "reference")
        undo.undo()
        XCTAssertFalse(document.pdf.findString("Original", withOptions: []).isEmpty)
        undo.redo()
        XCTAssertFalse(document.pdf.findString("searchable text", withOptions: []).isEmpty)

        let saved = try document.data(ofType: "com.adobe.pdf")
        let reopened = FolioDocument()
        try reopened.read(from: saved, ofType: "com.adobe.pdf")
        let changedPage = try XCTUnwrap(reopened.pdf.page(at: 0))
        let marker = try XCTUnwrap(changedPage.annotations.first { PageTextRecord.read($0) != nil })
        XCTAssertFalse(marker.shouldDisplay)
        XCTAssertFalse(marker.shouldPrint)
        let drawn = try XCTUnwrap(reopened.pdf.findString("New searchable text", withOptions: []).first?.attributedString)
        let drawnFont = try XCTUnwrap(drawn.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(drawnFont.pointSize, 22, accuracy: 0.5)
        var styledLine = try XCTUnwrap(PageText.lines(on: changedPage).first { $0.recordID != nil })
        XCTAssertEqual(styledLine.text, "New searchable text")
        XCTAssertEqual(styledLine.style, style)
        let color = try XCTUnwrap(styledLine.color.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(color.redComponent, color.blueComponent + 0.3)

        styledLine.style?.size = 18
        styledLine.style?.listKind = nil
        styledLine.text = "Formatted again"
        try reopened.replaceText(on: changedPage, with: styledLine)
        XCTAssertTrue(reopened.pdf.findString("searchable text", withOptions: []).isEmpty)
        XCTAssertFalse(reopened.pdf.findString("Formatted again", withOptions: []).isEmpty)
        let editedAgain = try XCTUnwrap(reopened.pdf.page(at: 0))
        XCTAssertEqual(PageText.lines(on: editedAgain).filter { $0.recordID != nil }.count, 1)
    }
}
