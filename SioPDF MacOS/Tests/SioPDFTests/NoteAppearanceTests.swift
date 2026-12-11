import PDFKit
import XCTest
@testable import SioPDF

final class NoteAppearanceTests: XCTestCase {
    func testSavedNoteUsesVectorPathAndKeepsContents() throws {
        let file = try XCTUnwrap(Bundle.module.url(forResource: "base", withExtension: "pdf", subdirectory: "Fixtures"))
        let document = FolioDocument()
        try document.read(from: Data(contentsOf: file), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let note = PDFAnnotation(bounds: CGRect(x: 35, y: 65, width: 24, height: 24), forType: .text, withProperties: nil)
        note.iconType = .comment
        note.contents = "Keep this note text."
        note.setValue(true, forAnnotationKey: NoteAppearance.metadataKey)
        page.addAnnotation(note)

        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        let savedPage = try XCTUnwrap(saved.page(at: 0))
        let savedNote = try XCTUnwrap(savedPage.annotations.first { $0.usesVectorNote })
        XCTAssertEqual(savedNote.contents, note.contents)

        let dictionary = try XCTUnwrap(savedPage.pageRef?.dictionary)
        var annotations: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(dictionary, "Annots", &annotations))
        let entries = try XCTUnwrap(annotations)
        var stream: CGPDFStreamRef?
        for index in 0..<CGPDFArrayGetCount(entries) {
            var object: CGPDFDictionaryRef?
            var subtype: UnsafePointer<CChar>?
            var appearance: CGPDFDictionaryRef?
            if CGPDFArrayGetDictionary(entries, index, &object), let object,
               CGPDFDictionaryGetName(object, "Subtype", &subtype), let subtype, String(cString: subtype) == "Text",
               CGPDFDictionaryGetDictionary(object, "AP", &appearance), let appearance {
                XCTAssertTrue(CGPDFDictionaryGetStream(appearance, "N", &stream))
            }
        }
        var format = CGPDFDataFormat.raw
        let contents = try XCTUnwrap(CGPDFStreamCopyData(try XCTUnwrap(stream), &format)) as Data
        let drawingCommands = String(decoding: contents, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        XCTAssertTrue(drawingCommands.contains("c"))
        XCTAssertTrue(drawingCommands.contains("S"))
        XCTAssertFalse(drawingCommands.contains("Do"))
    }
}
