import AppKit
import AVKit
import PDFKit
import XCTest
@testable import SioPDF

final class ImageMarkupTests: XCTestCase {
    private func sample() throws -> CGImage {
        let context = try bitmap(width: 80, height: 60)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 20, y: 30, width: 40, height: 20))
        return try XCTUnwrap(context.makeImage())
    }

    private func bitmap(width: Int, height: Int) throws -> CGContext {
        try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let context = try bitmap(width: 1, height: 1)
        context.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: 4))
    }

    func testBackgroundRemovalAndCropPreserveSubjectAndTransparency() throws {
        let original = try sample()
        let subject = try pixel(original, x: 40, y: 40)
        let image = try ImageMarkup.clearingEdgeBackground(from: original)
        XCTAssertEqual(try pixel(image, x: 2, y: 2), [0, 0, 0, 0])
        XCTAssertEqual(try pixel(image, x: 40, y: 40), subject)
        let preview = PhotoCropView(image: image)
        preview.frame = CGRect(x: 0, y: 0, width: 160, height: 120)
        preview.mouseDown(with: try event(.leftMouseDown, x: 40, y: 60))
        preview.mouseUp(with: try event(.leftMouseUp, x: 120, y: 100))
        let cropped = try XCTUnwrap(preview.croppedImage())
        XCTAssertEqual(cropped.width, 40)
        XCTAssertEqual(cropped.height, 20)
        XCTAssertEqual(try pixel(cropped, x: 20, y: 10), subject)
    }

    func testPhotoEditorOpensAndConfirmsPlacement() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 660, height: 550),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var confirmed: CGImage?
        let editor = PhotoEditor(image: try sample(), confirmTitle: "Place Photo") { confirmed = $0 }
        editor.show(on: window)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let content = try XCTUnwrap(sheet.contentView)
        XCTAssertGreaterThanOrEqual(content.bounds.width, 480)
        XCTAssertGreaterThanOrEqual(content.bounds.height, 300)
        let button = try XCTUnwrap(findButton(named: "Place Photo", in: content))
        button.performClick(nil)
        XCTAssertEqual(confirmed?.width, 80)
        XCTAssertEqual(confirmed?.height, 60)
    }

    @MainActor
    func testPhotoTutorialRepeatsUntilUserOptsOut() async throws {
        _ = NSApplication.shared
        let videoURL = try XCTUnwrap(VideoTutorial.photoEditing.videoURL)
        let duration = try await AVURLAsset(url: videoURL).load(.duration)
        XCTAssertEqual(duration.seconds, 18, accuracy: 0.1)

        let suite = "FolioPhotoTutorialTests." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        var editorOpens = 0
        for optOut in [false, false, true] {
            VideoTutorial.photoEditing.showIfNeeded(on: window, preferences: preferences) { editorOpens += 1 }
            let sheet = try XCTUnwrap(window.sheets.last)
            let content = try XCTUnwrap(sheet.contentView)
            XCTAssertNotNil(findView(AVPlayerView.self, in: content)?.player)
            let checkbox = try XCTUnwrap(findButton(named: "Don’t show again", in: content))
            XCTAssertEqual(checkbox.state, .off)
            if optOut { checkbox.performClick(nil) }
            let proceed = try XCTUnwrap(findButton(named: "Edit Photo", in: content))
            proceed.performClick(nil)
            XCTAssertEqual(preferences.bool(forKey: VideoTutorial.photoEditing.optOutKey), optOut)
        }
        XCTAssertEqual(editorOpens, 3)

        let sheetsBefore = window.sheets.count
        let reloaded = try XCTUnwrap(UserDefaults(suiteName: suite))
        VideoTutorial.photoEditing.showIfNeeded(on: window, preferences: reloaded) { editorOpens += 1 }
        XCTAssertEqual(editorOpens, 4)
        XCTAssertEqual(window.sheets.count, sheetsBefore)
    }

    func testPrintedAnswerDetectionIgnoresTableCellsArtworkAndExistingMarks() throws {
        var media = CGRect(x: 0, y: 0, width: 400, height: 550)
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
        context.setLineWidth(1)
        context.beginPDFPage(nil)
        context.stroke(CGRect(x: 30, y: 440, width: 45, height: 15))
        for x in [45.0, 60.0] {
            context.move(to: CGPoint(x: x, y: 440))
            context.addLine(to: CGPoint(x: x, y: 455))
        }
        context.strokePath()
        context.endPDFPage()

        context.beginPDFPage(nil)
        context.strokeEllipse(in: CGRect(x: 100, y: 340, width: 14, height: 14))
        context.move(to: CGPoint(x: 112, y: 342))
        context.addLine(to: CGPoint(x: 122, y: 332))
        context.strokePath()
        context.endPDFPage()

        context.beginPDFPage(nil)
        context.stroke(CGRect(x: 100, y: 340, width: 14, height: 14))
        context.stroke(CGRect(x: 140, y: 340, width: 14, height: 14))
        context.endPDFPage()
        context.closePDF()

        let pdf = try XCTUnwrap(PDFDocument(data: data as Data))
        XCTAssertFalse(PrintedAnswer.hasTarget(on: try XCTUnwrap(pdf.page(at: 0))))
        XCTAssertFalse(PrintedAnswer.hasTarget(on: try XCTUnwrap(pdf.page(at: 1))))
        let answerPage = try XCTUnwrap(pdf.page(at: 2))
        XCTAssertTrue(PrintedAnswer.hasTarget(on: answerPage))
        func mark(at x: CGFloat) throws {
            let target = try XCTUnwrap(PrintedAnswer.bounds(at: CGPoint(x: x, y: 347), on: answerPage, tolerance: 0))
            answerPage.addAnnotation(PrintedAnswer.mark(in: target))
        }
        try mark(at: 107)
        XCTAssertTrue(PrintedAnswer.hasTarget(on: answerPage))
        try mark(at: 147)
        XCTAssertFalse(PrintedAnswer.hasTarget(on: answerPage))
    }

    @MainActor
    func testPrintedAnswerTutorialOnOpenAndIndependentOptOut() async throws {
        _ = NSApplication.shared
        let tutorial = VideoTutorial.printedAnswers
        let video = try XCTUnwrap(tutorial.videoURL)
        let duration = try await AVURLAsset(url: video).load(.duration)
        XCTAssertEqual(duration.seconds, 12, accuracy: 0.1)

        func makePDF(withBoxes: Bool) throws -> Data {
            var rect = CGRect(x: 0, y: 0, width: 400, height: 550)
            let data = NSMutableData()
            let consumer = try XCTUnwrap(CGDataConsumer(data: data))
            let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &rect, nil))
            context.beginPDFPage(nil)
            context.setStrokeColor(gray: 0, alpha: 1)
            context.stroke(CGRect(x: 40, y: 430, width: 300, height: 28))
            context.stroke(CGRect(x: 40, y: 380, width: 45, height: 15))
            for x in [55.0, 70.0] {
                context.move(to: CGPoint(x: x, y: 380))
                context.addLine(to: CGPoint(x: x, y: 395))
            }
            context.strokePath()
            context.endPDFPage()
            if withBoxes {
                context.beginPDFPage(nil)
                context.stroke(CGRect(x: 45, y: 360, width: 13, height: 13))
                context.endPDFPage()
                context.beginPDFPage(nil)
                context.strokeEllipse(in: CGRect(x: 200, y: 240, width: 13, height: 13))
                context.endPDFPage()
            }
            context.closePDF()
            return data as Data
        }

        let plainPDF = try makePDF(withBoxes: false)
        let answerPDF = try makePDF(withBoxes: true)
        let detected = try XCTUnwrap(PDFDocument(data: answerPDF))
        XCTAssertFalse(PrintedAnswer.hasTarget(on: try XCTUnwrap(detected.page(at: 0))))
        XCTAssertTrue(PrintedAnswer.hasTarget(on: try XCTUnwrap(detected.page(at: 1))))
        XCTAssertTrue(PrintedAnswer.hasTarget(on: try XCTUnwrap(detected.page(at: 2))))
        let suite = "FolioPrintedAnswersTutorialTests." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }

        func open(_ data: Data, shouldShow: Bool, optOut: Bool = false) async throws {
            let document = FolioDocument()
            try document.read(from: data, ofType: "com.adobe.pdf")
            let reader = ReaderController(document: document, tutorialPreferences: preferences)
            let window = NSWindow(contentViewController: reader)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.makeKeyAndOrderFront(nil)
            for _ in 0..<30 where window.attachedSheet == nil { try await Task.sleep(nanoseconds: 20_000_000) }
            if shouldShow {
                let sheet = try XCTUnwrap(window.attachedSheet)
                let content = try XCTUnwrap(sheet.contentView)
                XCTAssertNotNil(findView(AVPlayerView.self, in: content)?.player)
                let checkbox = try XCTUnwrap(findButton(named: "Don’t show again", in: content))
                XCTAssertEqual(checkbox.state, .off)
                if optOut { checkbox.performClick(nil) }
                try XCTUnwrap(findButton(named: "Continue to PDF", in: content)).performClick(nil)
            } else {
                XCTAssertNil(window.attachedSheet)
            }
        }

        try await open(plainPDF, shouldShow: false)
        try await open(answerPDF, shouldShow: true)
        XCTAssertFalse(preferences.bool(forKey: tutorial.optOutKey))
        try await open(answerPDF, shouldShow: true, optOut: true)
        XCTAssertTrue(preferences.bool(forKey: tutorial.optOutKey))
        XCTAssertFalse(preferences.bool(forKey: VideoTutorial.photoEditing.optOutKey))
        try await open(answerPDF, shouldShow: false)
    }

    func testSignatureEditorQueuesBehindAnExistingSheet() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 660, height: 550),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let picker = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 360, height: 170),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(picker)
        var confirmed: CGImage?
        PhotoEditor(image: try sample(), confirmTitle: "Save Signature", title: "Import Signature") { confirmed = $0 }
            .show(on: window)
        XCTAssertTrue(window.attachedSheet === picker)
        window.endSheet(picker)
        let editor = try XCTUnwrap(window.sheets.first { $0.title == "Import Signature" })
        let save = try XCTUnwrap(findButton(named: "Save Signature", in: try XCTUnwrap(editor.contentView)))
        save.performClick(nil)
        XCTAssertEqual(confirmed?.width, 80)
    }

    func testRightClickMenuCanReuseSavedSignature() throws {
        _ = NSApplication.shared
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "base", withExtension: "pdf", subdirectory: "Fixtures"))
        let document = FolioDocument()
        try document.read(from: Data(contentsOf: fixture), ofType: "com.adobe.pdf")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedSignatureStore(file: directory.appendingPathComponent("signature.png"))
        let personal = try ImageMarkup.encode(sample())
        let work = try ImageMarkup.encode(ImageMarkup.clearingEdgeBackground(from: sample()))
        try store.save(personal, named: "Personal")
        try store.save(work, named: "Work")
        let controller = ReaderController(document: document, signatureStore: { store })
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let pdfView = try XCTUnwrap(findView(MarkupView.self, in: controller.view))
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let point = CGPoint(x: 96, y: 116)
        let contextMenu = try XCTUnwrap(pdfView.onPageContextMenu?(page, point))
        XCTAssertNotNil(contextMenu.item(withTitle: "Import Signature…"))
        let insert = try XCTUnwrap(contextMenu.item(withTitle: "Insert Signature"))
        XCTAssertNotNil(insert.image)
        let saved = try XCTUnwrap(insert.submenu)
        XCTAssertEqual(saved.items.map(\.title), ["Personal", "Work"])
        let choice = try XCTUnwrap(saved.item(withTitle: "Work"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(choice.action), to: choice.target, from: choice))
        let stamp = try XCTUnwrap(page.annotations.first { $0.imageMarkupKind == .signature })
        XCTAssertEqual(stamp.imageMarkupData, work.base64EncodedString())
    }

    func testDrawingAnotherSignaturePromptsForAName() throws {
        _ = NSApplication.shared
        let document = try FolioDocument.blank()
        let location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: location) }
        let store = SavedSignatureStore(file: location.appendingPathComponent("signature.png"))
        let first = try ImageMarkup.encode(sample())
        try store.save(first, named: "Existing")
        let controller = ReaderController(document: document, signatureStore: { store })
        let window = NSWindow(contentViewController: controller)
        window.setContentSize(CGSize(width: 980, height: 720))
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let pdfView = try XCTUnwrap(findView(MarkupView.self, in: controller.view))
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let menu = try XCTUnwrap(pdfView.onPageContextMenu?(page, CGPoint(x: 120, y: 200)))
        let draw = try XCTUnwrap(menu.item(withTitle: "Draw New Signature…"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(draw.action), to: draw.target, from: draw))
        let drawSheet = try XCTUnwrap(window.attachedSheet?.contentView)
        let pad = try XCTUnwrap(findView(SignaturePad.self, in: drawSheet))
        let start = pad.convert(CGPoint(x: 28, y: 30), to: nil)
        let end = pad.convert(CGPoint(x: 120, y: 48), to: nil)
        pad.mouseDown(with: try event(.leftMouseDown, x: start.x, y: start.y))
        pad.mouseUp(with: try event(.leftMouseUp, x: end.x, y: end.y))
        let proceed = try XCTUnwrap(findButton(named: "Continue", in: drawSheet))
        XCTAssertTrue(proceed.isEnabled)
        proceed.performClick(nil)

        let namingSheet = try XCTUnwrap(window.sheets.last?.contentView)
        let field = try XCTUnwrap(findInput(labeled: "Signature name", in: namingSheet))
        field.stringValue = "New drawing"
        try XCTUnwrap(findButton(named: "Save Signature", in: namingSheet)).performClick(nil)

        let names = try store.signatures()
        XCTAssertEqual(names.map(\.name), ["Existing", "New drawing"])
        XCTAssertEqual(names.first?.data, first)
        XCTAssertEqual(page.annotations.first { $0.imageMarkupKind == .signature }?.imageMarkupData,
                       names.last?.data.base64EncodedString())
    }

    private func findInput(labeled label: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.accessibilityLabel() == label { return field }
        for subview in view.subviews {
            if let field = findInput(labeled: label, in: subview) { return field }
        }
        return nil
    }

    func testOpenedPhotoCanBeEditedAndDeletedFromItsContextMenu() throws {
        _ = NSApplication.shared
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "base", withExtension: "pdf", subdirectory: "Fixtures"))
        let document = FolioDocument()
        try document.read(from: Data(contentsOf: fixture), ofType: "com.adobe.pdf")
        document.makeWindowControllers()
        let window = try XCTUnwrap(document.windowControllers.first?.window)
        let controller = try XCTUnwrap(window.contentViewController as? ReaderController)
        window.setContentSize(CGSize(width: 980, height: 720))
        window.isReleasedWhenClosed = false
        defer { window.close() }
        controller.view.layoutSubtreeIfNeeded()
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false

        let photo = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: photo) }
        try ImageMarkup.encode(sample()).write(to: photo)
        let pdfView = try XCTUnwrap(findView(MarkupView.self, in: controller.view))
        let page = try XCTUnwrap(pdfView.currentPage)
        let box = page.bounds(for: .cropBox)
        let location = pdfView.convert(pdfView.convert(CGPoint(x: box.midX, y: box.midY), from: page), to: nil)

        let photoTool = try XCTUnwrap(findSegment(named: "Add Photo", in: controller.view))
        XCTAssertFalse(photoTool.isSelected(forSegment: 0))
        let acceptedMouseMoves = window.acceptsMouseMovedEvents
        try controller.preparePhoto(from: photo)
        XCTAssertEqual(pdfView.tool, .photo)
        XCTAssertTrue(photoTool.isSelected(forSegment: 0))
        XCTAssertTrue(window.acceptsMouseMovedEvents)
        for offset in [-15.0, 0.0, 15.0] {
            NSApp.sendEvent(try event(.mouseMoved, x: location.x + offset, y: location.y,
                                      windowNumber: window.windowNumber))
            XCTAssertFalse(window.areCursorRectsEnabled)
            XCTAssertEqual(NSCursor.current, .crosshair)
        }
        NSApp.sendEvent(try event(.mouseMoved, x: -1, y: -1, windowNumber: window.windowNumber))
        XCTAssertTrue(window.areCursorRectsEnabled)
        NSApp.sendEvent(try event(.mouseMoved, x: location.x, y: location.y, windowNumber: window.windowNumber))
        XCTAssertFalse(window.areCursorRectsEnabled)
        XCTAssertNil(window.attachedSheet)
        let input = try XCTUnwrap(findView(InlineTextLayer.self, in: controller.view))
        let canvasPoint = try XCTUnwrap(input.superview).convert(location, from: nil)
        XCTAssertFalse(input.isHidden)
        XCTAssertTrue(input.hitTest(canvasPoint) === input)
        undo.beginUndoGrouping()
        input.mouseDown(with: try event(.leftMouseDown, x: location.x, y: location.y))
        undo.endUndoGrouping()
        XCTAssertTrue(input.isHidden)
        XCTAssertTrue(window.areCursorRectsEnabled)
        XCTAssertEqual(window.acceptsMouseMovedEvents, acceptedMouseMoves)
        let added = try XCTUnwrap(page.annotations.first { $0.imageMarkupKind == .photo })
        XCTAssertEqual(pdfView.tool, .pointer)
        XCTAssertFalse(photoTool.isSelected(forSegment: 0))

        let button = try XCTUnwrap(findSegment(named: "Photo Options", in: controller.view))
        let host = try XCTUnwrap(button.superview)
        let rect = host.convert(pdfView.convert(added.bounds, from: page), from: pdfView)
        XCTAssertFalse(button.isHidden)
        XCTAssertEqual(photoTool.segmentStyle, .rounded)
        XCTAssertEqual(button.segmentStyle, photoTool.segmentStyle)
        XCTAssertEqual(button.controlSize, photoTool.controlSize)
        XCTAssertEqual(button.trackingMode, photoTool.trackingMode)
        XCTAssertEqual(button.frame.size, button.intrinsicContentSize)
        XCTAssertFalse(button.isSelected(forSegment: 0))
        let surface = try bitmap(width: Int(button.bounds.width), height: Int(button.bounds.height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: surface, flipped: false)
        button.draw(button.bounds)
        NSGraphicsContext.restoreGraphicsState()
        let idleButton = try XCTUnwrap(surface.makeImage())
        let gray = try pixel(idleButton, x: 4, y: idleButton.height / 2)
        XCTAssertEqual(gray[0], gray[1])
        XCTAssertEqual(gray[1], gray[2])
        XCTAssertGreaterThan(gray[0], 0)
        XCTAssertLessThan(gray[0], gray[3])
        XCTAssertEqual(gray[3], 204, "Inactive background is 80% opaque")
        let dot = try pixel(idleButton, x: idleButton.width / 2, y: idleButton.height / 2)
        XCTAssertGreaterThan(dot[0], 240)
        XCTAssertGreaterThan(dot[3], 245)
        XCTAssertGreaterThanOrEqual(button.frame.minY, rect.maxY)
        let buttonAction = try XCTUnwrap(button.action)
        let makeMenu = pdfView.onPhotoMenu
        pdfView.onPhotoMenu = { _, _ in
            XCTAssertTrue(button.isSelected(forSegment: 0))
            return nil
        }
        XCTAssertTrue(NSApp.sendAction(buttonAction, to: button.target, from: button))
        XCTAssertFalse(button.isSelected(forSegment: 0))
        pdfView.onPhotoMenu = makeMenu
        let hitPoint = host.convert(CGPoint(x: button.frame.midX, y: button.frame.midY), to: host.superview)
        XCTAssertTrue(host.hitTest(hitPoint) === button)

        let point = pdfView.convert(CGPoint(x: added.bounds.midX, y: added.bounds.midY), from: page)
        let center = pdfView.convert(point, to: nil)
        pdfView.mouseDown(with: try event(.leftMouseDown, x: center.x, y: center.y, clicks: 2))
        pdfView.mouseUp(with: try event(.leftMouseUp, x: center.x, y: center.y, clicks: 2))
        XCTAssertNil(window.attachedSheet)

        // Both eraser modes must skip the photo and still reach an erasable overlay.
        let signature = ImageMarkup.makeAnnotation(try ImageMarkup.encode(sample()), kind: .signature, bounds: added.bounds)
        pdfView.tool = .eraser
        for mode in EraseMode.allCases {
            page.removeAnnotation(added)
            page.addAnnotation(signature)
            page.addAnnotation(added)
            controller.annotationsChanged(on: [page])
            pdfView.eraseMode = mode
            undo.beginUndoGrouping()
            pdfView.mouseDown(with: try event(.leftMouseDown, x: center.x, y: center.y))
            if mode == .drag {
                pdfView.mouseDragged(with: try event(.leftMouseDragged, x: center.x + 10, y: center.y))
            }
            pdfView.mouseUp(with: try event(.leftMouseUp, x: center.x, y: center.y))
            undo.endUndoGrouping()
            XCTAssertFalse(page.annotations.contains { $0 === signature }, mode.rawValue)
            XCTAssertTrue(page.annotations.contains { $0 === added }, mode.rawValue)
        }
        pdfView.tool = .pointer
        let menu = try XCTUnwrap(pdfView.photoMenu(at: point))
        let edit = try XCTUnwrap(menu.item(withTitle: "Edit Photo…"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(edit.action), to: edit.target, from: edit))
        if let tutorial = window.attachedSheet?.contentView,
           let proceed = findButton(named: "Edit Photo", in: tutorial) {
            proceed.performClick(nil)
        }
        let editor = try XCTUnwrap(window.sheets.first { $0.title == "Edit Photo" })
        XCTAssertNotNil(findButton(named: "Crop", in: try XCTUnwrap(editor.contentView)))
        window.endSheet(editor)

        let delete = try XCTUnwrap(menu.item(withTitle: "Delete Photo"))
        undo.beginUndoGrouping()
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(delete.action), to: delete.target, from: delete))
        undo.endUndoGrouping()
        XCTAssertFalse(page.annotations.contains { $0 === added })
        XCTAssertTrue(button.isHidden)
        XCTAssertNil(pdfView.photoMenu(at: point))
        undo.undo()
        XCTAssertTrue(page.annotations.contains { $0 === added })
        undo.redo()
        XCTAssertFalse(page.annotations.contains { $0 === added })
    }

    private func findSegment(named label: String, in view: NSView) -> NSSegmentedControl? {
        if let control = view as? NSSegmentedControl, control.accessibilityLabel() == label { return control }
        for subview in view.subviews {
            if let control = findSegment(named: label, in: subview) { return control }
        }
        return nil
    }

    func testSignatureImportsPNGPhotoshopCompositeAndSelectedPDFPage() throws {
        let location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: location) }

        let pngURL = location.appendingPathComponent("signature.png")
        try ImageMarkup.encode(ImageMarkup.clearingEdgeBackground(from: sample())).write(to: pngURL)
        let png = try ImageMarkup.loadSignature(pngURL)
        XCTAssertNil(png.pdf)
        XCTAssertEqual(try pixel(png.image, x: 1, y: 1)[3], 0)

        let psdURL = location.appendingPathComponent("signature.psd")
        let psd = Data([
            0x38, 0x42, 0x50, 0x53, 0, 1, 0, 0, 0, 0, 0, 0, // PSD signature, version, reserved
            0, 3, 0, 0, 0, 8, 0, 0, 0, 16, 0, 8, 0, 3, // RGB, 16 by 8, 8 bits per channel
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 // Empty sections and raw composite
        ] + Array(repeating: 255, count: 128) + Array(repeating: 0, count: 256))
        try psd.write(to: psdURL)
        let importedPSD = try ImageMarkup.loadSignature(psdURL)
        XCTAssertNil(importedPSD.pdf)
        XCTAssertEqual(importedPSD.image.width, 16)
        XCTAssertEqual(importedPSD.image.height, 8)
        let red = try pixel(importedPSD.image, x: 4, y: 4)
        XCTAssertGreaterThan(red[0], red[1])
        XCTAssertGreaterThan(red[0], red[2])

        let url = location.appendingPathComponent("signature.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 160, height: 80)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &bounds, nil))
        for color in [NSColor.systemBlue, NSColor.black] {
            context.beginPDFPage(nil)
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: 80, y: 10, width: 40, height: 20))
            context.endPDFPage()
        }
        context.closePDF()
        let first = try ImageMarkup.loadSignature(url)
        let source = try XCTUnwrap(first.pdf)
        XCTAssertEqual(source.pageCount, 2)
        let second = try ImageMarkup.renderSignaturePage(source, index: 1)
        XCTAssertEqual(second.width, 2400)
        XCTAssertEqual(second.height, 1200)
        XCTAssertEqual(try pixel(first.image, x: 12, y: 12)[3], 0)
        let firstInk = try pixel(first.image, x: 1500, y: 300)
        let secondInk = try pixel(second, x: 1500, y: 300)
        XCTAssertEqual(firstInk[3], 255)
        XCTAssertEqual(secondInk[3], 255)
        XCTAssertGreaterThan(firstInk[2], secondInk[2])
        let rotated = try XCTUnwrap(source.page(at: 1))
        rotated.rotation = 90
        let rotatedImage = try ImageMarkup.renderSignaturePage(source, index: 1)
        XCTAssertEqual(rotatedImage.width, 1200)
        XCTAssertEqual(rotatedImage.height, 2400)
        XCTAssertEqual(try pixel(rotatedImage, x: 300, y: 900)[3], 255)
    }

    private func findView<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews {
            if let match = findView(type, in: subview) { return match }
        }
        return nil
    }

    private func findButton(named title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        for subview in view.subviews {
            if let button = findButton(named: title, in: subview) { return button }
        }
        return nil
    }

    func testNamedSignaturesKeepLegacyAndEarlierEntries() throws {
        let pad = SignaturePad(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        XCTAssertNil(pad.image())
        pad.mouseDown(with: try event(.leftMouseDown, x: 20, y: 20))
        pad.mouseDragged(with: try event(.leftMouseDragged, x: 55, y: 45))
        pad.mouseUp(with: try event(.leftMouseUp, x: 95, y: 32))
        let signature = try XCTUnwrap(pad.image())
        XCTAssertEqual(try pixel(signature, x: 0, y: 0), [0, 0, 0, 0])
        let png = try ImageMarkup.encode(signature)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("signature.png")
        let store = SavedSignatureStore(file: file)
        XCTAssertTrue(try store.signatures().isEmpty)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png.write(to: file)
        let legacy = try XCTUnwrap(store.signatures().first)
        XCTAssertEqual(legacy.name, "Signature")
        let next = try ImageMarkup.encode(sample())
        try store.save(next, named: "Work")
        try store.save(png, named: "Personal")
        XCTAssertThrowsError(try store.save(next, named: "  work  "))
        XCTAssertThrowsError(try store.save(next, named: " "))
        let reopened = try SavedSignatureStore(file: file).signatures()
        XCTAssertEqual(reopened.map(\.name), ["Signature", "Work", "Personal"])
        XCTAssertEqual(reopened.first?.id, legacy.id)
        XCTAssertEqual(reopened.map(\.data), [png, next, png])
        let library = folder.appendingPathComponent("signatures.json")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: library.path)[.posixPermissions] as? Int, 0o600)
        pad.clear()
        XCTAssertNil(pad.image())
    }

    func testPhotoAndSignatureRemainEditableAndHaveImageAppearancesAfterSaving() throws {
        let file = try XCTUnwrap(Bundle.module.url(forResource: "base", withExtension: "pdf", subdirectory: "Fixtures"))
        let document = FolioDocument()
        try document.read(from: Data(contentsOf: file), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let image = try ImageMarkup.clearingEdgeBackground(from: sample())
        let png = try ImageMarkup.encode(image)
        let photo = ImageMarkup.makeAnnotation(png, kind: .photo, bounds: CGRect(x: 40, y: 90, width: 80, height: 60))
        let signature = ImageMarkup.makeAnnotation(png, kind: .signature, bounds: CGRect(x: 40, y: 155, width: 40, height: 30))
        page.addAnnotation(photo)
        page.addAnnotation(signature)
        let moved = CGRect(x: 53, y: 84, width: 80, height: 60)
        document.moveTextBox(photo, on: page, to: moved)
        XCTAssertEqual(photo.bounds, moved)
        let resized = CGRect(x: 53, y: 114, width: 40, height: 30)
        document.resizeTextBox(photo, on: page, to: resized)
        XCTAssertEqual(photo.bounds, resized)
        let crop = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: 0, width: 50, height: 60)))
        document.editPhoto(photo, on: page, data: try ImageMarkup.encode(crop), size: CGSize(width: 50, height: 60))
        XCTAssertEqual(photo.bounds.size, CGSize(width: 25, height: 30))

        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        let savedPage = try XCTUnwrap(saved.page(at: 0))
        let imageMarkups = savedPage.annotations.filter { $0.imageMarkupKind != nil }
        XCTAssertEqual(imageMarkups.count, 2)
        let savedPhoto = try XCTUnwrap(imageMarkups.first { $0.imageMarkupKind == .photo })
        XCTAssertEqual(savedPhoto.bounds, photo.bounds)
        XCTAssertTrue(imageMarkups.allSatisfy { $0.hasAppearanceStream && $0.shouldPrint && $0.shouldDisplay })
        let savedImage = try XCTUnwrap(ImageMarkup.decode(try XCTUnwrap(savedPhoto.imageMarkupData)))
        XCTAssertEqual(savedImage.width, 50)
        XCTAssertEqual(try pixel(savedImage, x: 0, y: 0), [0, 0, 0, 0])

        var annotations: CGPDFArrayRef?
        let dictionary = try XCTUnwrap(savedPage.pageRef?.dictionary)
        XCTAssertTrue(CGPDFDictionaryGetArray(dictionary, "Annots", &annotations))
        let entries = try XCTUnwrap(annotations)
        var imageForms = 0
        for index in 0..<CGPDFArrayGetCount(entries) {
            var object: CGPDFDictionaryRef?
            var appearance: CGPDFDictionaryRef?
            var stream: CGPDFStreamRef?
            var resources: CGPDFDictionaryRef?
            var xobjects: CGPDFDictionaryRef?
            if CGPDFArrayGetDictionary(entries, index, &object), let object,
               CGPDFDictionaryGetDictionary(object, "AP", &appearance), let appearance,
               CGPDFDictionaryGetStream(appearance, "N", &stream), let stream,
               let form = CGPDFStreamGetDictionary(stream),
               CGPDFDictionaryGetDictionary(form, "Resources", &resources), let resources,
               CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects,
               CGPDFDictionaryGetCount(xobjects) > 0 {
                imageForms += 1
            }
        }
        XCTAssertEqual(imageForms, 2)
    }

    private func event(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat, clicks: Int = 1,
                       windowNumber: Int = 0) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
                                       timestamp: 0, windowNumber: windowNumber, context: nil,
                                       eventNumber: 1, clickCount: clicks, pressure: 1))
    }
}
