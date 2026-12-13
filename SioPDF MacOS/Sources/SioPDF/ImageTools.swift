import AppKit
import AVKit
import CoreImage
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

enum ImageMarkupKind: String {
    case photo, signature

    var title: String { self == .photo ? "Photo" : "Signature" }
}

enum ImageMarkup {
    static let dataKey = PDFAnnotationKey(rawValue: "/FolioImageData")
    static let kindKey = PDFAnnotationKey(rawValue: "/FolioImageKind")
    static let maximumDimension = 2400

    static func load(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumDimension
              ] as CFDictionary) else { throw PDFEditError("This image could not be opened.") }
        return image
    }

    static let photoshopType = UTType(importedAs: "com.adobe.photoshop-image", conformingTo: .image)

    static func loadSignature(_ url: URL) throws -> (image: CGImage, pdf: PDFDocument?) {
        let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        if type?.conforms(to: .pdf) == true || url.pathExtension.lowercased() == "pdf" {
            guard let pdf = PDFDocument(url: url), !pdf.isLocked, pdf.pageCount > 0 else {
                throw PDFEditError("Open an unlocked PDF containing the signature.")
            }
            return (try renderSignaturePage(pdf, index: 0), pdf)
        }
        do { return (try load(url), nil) }
        catch where url.pathExtension.lowercased() == "psd" {
            throw PDFEditError("SioPDF couldn't open the Photoshop composite. Save the PSD with Maximize Compatibility or export it as a PNG.")
        }
    }

    static func renderSignaturePage(_ document: PDFDocument, index: Int) throws -> CGImage {
        guard let page = document.page(at: index) else { throw PDFEditError("This PDF page could not be opened.") }
        let box = page.bounds(for: .cropBox)
        let size = page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            throw PDFEditError("This PDF page has an invalid size.")
        }
        let limit = CGFloat(maximumDimension)
        let fitted = fittedSize(size, in: CGSize(width: limit, height: limit))
        let width = max(1, Int(fitted.width.rounded()))
        let height = max(1, Int(fitted.height.rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw PDFEditError("This PDF page could not be rendered.")
        }
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        page.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { throw PDFEditError("This PDF page could not be rendered.") }
        return image
    }

    static func encode(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw PDFEditError("This image could not be prepared for the PDF.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw PDFEditError("This image could not be prepared for the PDF.")
        }
        return data as Data
    }

    static func decode(_ encoded: String) -> CGImage? {
        guard let data = Data(base64Encoded: encoded),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension
        ] as CFDictionary)
    }

    static func makeAnnotation(_ imageData: Data, kind: ImageMarkupKind, bounds: CGRect) -> PDFAnnotation {
        let annotation = PDFAnnotation(bounds: bounds, forType: .stamp, withProperties: nil)
        annotation.shouldPrint = true
        annotation.contents = kind.title
        annotation.setValue(kind.rawValue, forAnnotationKey: kindKey)
        annotation.setValue(imageData.base64EncodedString(), forAnnotationKey: dataKey)
        return annotation
    }

    static func draw(_ image: CGImage, in bounds: CGRect, context: CGContext) {
        context.saveGState()
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        context.restoreGState()
    }

    static func removingBackground(from image: CGImage) throws -> CGImage {
        if #available(macOS 14, *), let foreground = try? isolateForeground(image) { return foreground }
        return try clearingEdgeBackground(from: image)
    }

    @available(macOS 14, *)
    private static func isolateForeground(_ image: CGImage) throws -> CGImage? {
        let handler = VNImageRequestHandler(cgImage: image)
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else { return nil }
        let buffer = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler,
                                                    croppedToInstancesExtent: false)
        let output = CIImage(cvPixelBuffer: buffer)
        return CIContext().createCGImage(output, from: output.extent)
    }

    // Clear similar pixels that connect to the image edges. Leave enclosed areas alone.
    static func clearingEdgeBackground(from image: CGImage) throws -> CGImage {
        let width = image.width
        let height = image.height
        let count = width * height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { throw PDFEditError("The image could not be processed.") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: count * 4)
        // A dominant corner color is a safer fallback than deleting every color touching the edges.
        let corners = [0, width - 1, count - width, count - 1].map { index in
            (Int(pixels[index * 4]), Int(pixels[index * 4 + 1]), Int(pixels[index * 4 + 2]))
        }
        func close(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Bool {
            max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2)) <= 32
        }
        let candidate = corners.max { a, b in
            corners.filter { close(a, $0) }.count < corners.filter { close(b, $0) }.count
        }
        guard let candidate, corners.filter({ close(candidate, $0) }).count >= 3 else {
            throw PDFEditError("SioPDF couldn't separate the background. Try cropping the photo around the subject first.")
        }
        var visited = [Bool](repeating: false, count: count)
        var queue: [Int] = []
        func enqueue(_ index: Int) {
            guard !visited[index] else { return }
            visited[index] = true
            let offset = index * 4
            if close(candidate, (Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]))) {
                queue.append(index)
            }
        }
        for x in 0..<width { enqueue(x); enqueue(count - width + x) }
        for y in 0..<height { enqueue(y * width); enqueue(y * width + width - 1) }
        var head = 0
        while head < queue.count {
            let index = queue[head]
            head += 1
            let x = index % width
            if x > 0 { enqueue(index - 1) }
            if x + 1 < width { enqueue(index + 1) }
            if index >= width { enqueue(index - width) }
            if index + width < count { enqueue(index + width) }
            let offset = index * 4
            for channel in 0..<4 { pixels[offset + channel] = 0 }
        }
        guard !queue.isEmpty, queue.count < count, let cleared = context.makeImage() else {
            throw PDFEditError("SioPDF couldn't identify a separate foreground in this photo.")
        }
        return cleared
    }
}

extension PDFAnnotation {
    var imageMarkupKind: ImageMarkupKind? {
        guard type == "Stamp", let raw = value(forAnnotationKey: ImageMarkup.kindKey) as? String else { return nil }
        return ImageMarkupKind(rawValue: raw)
    }

    var imageMarkupData: String? { value(forAnnotationKey: ImageMarkup.dataKey) as? String }
}

struct SavedSignature: Codable {
    let id: UUID
    let name: String
    let data: Data
}

enum SignatureNameError: LocalizedError {
    case empty, duplicate

    var errorDescription: String? {
        switch self {
        case .empty: return "Enter a name for this signature."
        case .duplicate: return "A signature with that name already exists. Choose a different name."
        }
    }
}

struct SavedSignatureStore {
    // The old single-signature file is imported into the library on its first write.
    let file: URL
    private var library: URL { file.deletingLastPathComponent().appendingPathComponent("signatures.json") }
    private static let legacyID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))

    static func local() throws -> SavedSignatureStore {
        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        return SavedSignatureStore(file: folder.appendingPathComponent("FolioPDF", isDirectory: true)
            .appendingPathComponent("signature.png"))
    }

    func signatures() throws -> [SavedSignature] {
        if let data = try read(library) { return try JSONDecoder().decode([SavedSignature].self, from: data) }
        guard let legacy = try read(file) else { return [] }
        return [SavedSignature(id: Self.legacyID, name: "Signature", data: legacy)]
    }

    private func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    func save(_ data: Data, named name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw SignatureNameError.empty }
        var entries = try signatures()
        guard !entries.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw SignatureNameError.duplicate
        }
        entries.append(SavedSignature(id: UUID(), name: name, data: data))
        let encoded = try JSONEncoder().encode(entries)
        let fm = FileManager.default
        let directory = library.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let candidate = directory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? fm.removeItem(at: candidate) }
        guard fm.createFile(atPath: candidate.path, contents: encoded, attributes: [.posixPermissions: 0o600]) else {
            throw PDFEditError("The signature could not be saved.")
        }
        if fm.fileExists(atPath: library.path) {
            _ = try fm.replaceItemAt(library, withItemAt: candidate, backupItemName: nil, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: candidate, to: library)
        }
    }
}

extension ImageMarkup {
    static func fittedSize(_ size: CGSize, in limit: CGSize) -> CGSize {
        let factor = min(limit.width / size.width, limit.height / size.height)
        return CGSize(width: size.width * factor, height: size.height * factor)
    }
}

enum VideoTutorial {
    case photoEditing
    case printedAnswers

    var optOutKey: String {
        switch self {
        case .photoEditing: return "hidePhotoEditingTutorial"
        case .printedAnswers: return "hidePrintedAnswersTutorial"
        }
    }

    var videoURL: URL? {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        return bundle.url(forResource: self == .photoEditing ? "PhotoEditingTutorial" : "PrintedAnswersTutorial",
                          withExtension: "mp4")
    }

    func showIfNeeded(on window: NSWindow, preferences: UserDefaults = .standard,
                      then proceed: @escaping () -> Void = {}) {
        guard !preferences.bool(forKey: optOutKey), let videoURL else {
            proceed()
            return
        }

        let alert = NSAlert()
        switch self {
        case .photoEditing:
            alert.messageText = AppLanguage.text("Photo Editing Tutorial")
            alert.informativeText = AppLanguage.text("See how to crop a photo, remove its background, and apply the changes.")
            alert.addButton(withTitle: "Edit Photo")
        case .printedAnswers:
            alert.messageText = AppLanguage.text("Marking Boxes and Circles")
            alert.informativeText = AppLanguage.text("In Select mode, click a printed box or circle to mark it. Click it again to remove the mark.")
            alert.addButton(withTitle: "Continue to PDF")
        }
        let player = AVPlayer(url: videoURL)
        let video = AVPlayerView(frame: CGRect(x: 0, y: 28, width: 528, height: 297))
        video.controlsStyle = .inline
        video.showsSharingServiceButton = false
        video.player = player
        video.setAccessibilityLabel(alert.messageText + " video")
        let dismissTutorial = NSButton(checkboxWithTitle: "Don’t show again", target: nil, action: nil)
        dismissTutorial.frame = CGRect(x: 0, y: 0, width: 210, height: 22)
        let accessory = NSView(frame: CGRect(x: 0, y: 0, width: 528, height: 325))
        accessory.addSubview(video)
        accessory.addSubview(dismissTutorial)
        alert.accessoryView = accessory

        alert.beginSheetModal(for: window) { response in
            player.pause()
            if dismissTutorial.state == .on { preferences.set(true, forKey: optOutKey) }
            if response == .alertFirstButtonReturn { proceed() }
        }
        player.play()
    }
}

final class PhotoEditor: NSViewController {
    private var original: CGImage
    private let preview: PhotoCropView
    private let status = NSTextField(wrappingLabelWithString: "")
    private lazy var crop = NSButton(title: AppLanguage.text("Crop"), target: self, action: #selector(cropPhoto))
    private lazy var remove = NSButton(title: AppLanguage.text("Remove Background"), target: self, action: #selector(removeBackground))
    private lazy var reset = NSButton(title: AppLanguage.text("Reset"), target: self, action: #selector(resetPhoto))
    private lazy var confirm = NSButton(title: AppLanguage.text(confirmTitle), target: self, action: #selector(apply))
    private let confirmTitle: String
    private let sheetTitle: String
    private let pdf: PDFDocument?
    private var pageIndex = 0
    private let completion: (CGImage) -> Void
    private weak var sheetParent: NSWindow?
    private static let instruction = "Drag over the part you want to keep, then click Crop."

    init(image: CGImage, confirmTitle: String, title: String = "Edit Photo", pdf: PDFDocument? = nil,
         completion: @escaping (CGImage) -> Void) {
        original = image
        self.sheetTitle = title
        self.pdf = pdf
        preview = PhotoCropView(image: image)
        self.confirmTitle = confirmTitle
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("PhotoEditor uses code-based layout") }

    func show(on parent: NSWindow) {
        self.sheetParent = parent
        let sheet = NSWindow(contentViewController: self)
        sheet.title = sheetTitle
        sheet.styleMask = [.titled]
        sheet.setContentSize(view.fittingSize)
        parent.beginSheet(sheet)
    }

    override func loadView() {
        preview.setAccessibilityLabel("Photo crop area")
        preview.widthAnchor.constraint(equalToConstant: 480).isActive = true
        preview.heightAnchor.constraint(equalToConstant: 300).isActive = true
        preview.onSelectionChange = { [weak self] in self?.crop.isEnabled = $0 }
        crop.isEnabled = false
        status.stringValue = Self.instruction
        status.maximumNumberOfLines = 2
        status.preferredMaxLayoutWidth = 480
        let cancel = NSButton(title: AppLanguage.text("Cancel"), target: self, action: #selector(dismissSheet))
        cancel.keyEquivalent = "\u{1b}"
        confirm.keyEquivalent = "\r"
        let tools = NSStackView(views: [crop, remove, reset, NSView(), cancel, confirm])
        let content = NSStackView(views: [preview, status, tools])
        if let pdf, pdf.pageCount > 1 {
            let pageNumber = NSTextField(string: "1")
            pageNumber.target = self
            pageNumber.action = #selector(changePDFPage(_:))
            pageNumber.alignment = .center
            pageNumber.widthAnchor.constraint(equalToConstant: 52).isActive = true
            pageNumber.setAccessibilityLabel("Source PDF page number")
            let pages = NSStackView(views: [NSTextField(labelWithString: AppLanguage.text("PDF page")), pageNumber,
                                            NSTextField(labelWithString: String.localizedStringWithFormat(AppLanguage.text("of %ld"), pdf.pageCount))])
            content.insertArrangedSubview(pages, at: 0)
        }
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        tools.widthAnchor.constraint(equalTo: preview.widthAnchor).isActive = true
        AppLanguage.applyLayout(to: content, excluding: preview)
        view = content
    }

    @objc private func changePDFPage(_ sender: NSTextField) {
        guard preview.acceptsSelection, let pdf, let number = Int(sender.stringValue),
              (1...pdf.pageCount).contains(number) else {
            sender.integerValue = pageIndex + 1
            return
        }
        guard number != pageIndex + 1 else { return }
        do {
            original = try ImageMarkup.renderSignaturePage(pdf, index: number - 1)
            pageIndex = number - 1
            resetPhoto()
        } catch {
            sender.integerValue = pageIndex + 1
            status.stringValue = error.localizedDescription
        }
    }

    @objc private func cropPhoto() {
        guard let result = preview.croppedImage() else { return }
        preview.image = result
        status.stringValue = Self.instruction
    }

    @objc private func resetPhoto() {
        preview.image = original
        status.stringValue = Self.instruction
    }

    @objc private func removeBackground() {
        let image = preview.image
        preview.acceptsSelection = false
        for button in [crop, remove, reset, confirm] { button.isEnabled = false }
        status.stringValue = "Removing background…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try ImageMarkup.removingBackground(from: image) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sheetParent != nil else { return }
                self.preview.acceptsSelection = true
                for button in [self.remove, self.reset, self.confirm] { button.isEnabled = true }
                self.crop.isEnabled = self.preview.hasCrop
                switch result {
                case .success(let cleared):
                    self.preview.image = cleared
                    self.status.stringValue = "Background removed."
                case .failure(let error):
                    self.status.stringValue = error.localizedDescription
                }
            }
        }
    }

    @objc private func dismissSheet() {
        guard let sheetParent, let sheet = view.window else { return }
        self.sheetParent = nil
        sheetParent.endSheet(sheet)
    }

    @objc private func apply() {
        dismissSheet()
        completion(preview.image)
    }
}

final class PhotoCropView: NSView {
    var image: CGImage {
        didSet { selection = nil; needsDisplay = true }
    }
    var onSelectionChange: ((Bool) -> Void)?
    var acceptsSelection = true
    private var start: CGPoint?
    private var selection: CGRect? {
        didSet { onSelectionChange?(hasCrop); needsDisplay = true }
    }
    var hasCrop: Bool { selection.map { $0.width >= 3 && $0.height >= 3 } ?? false }

    init(image: CGImage) {
        self.image = image
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("PhotoCropView uses code-based layout") }

    private var imageRect: CGRect {
        let size = ImageMarkup.fittedSize(CGSize(width: image.width, height: image.height), in: bounds.size)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    func croppedImage() -> CGImage? {
        guard hasCrop, let selection else { return nil }
        let rect = imageRect
        let xScale = CGFloat(image.width) / rect.width
        let yScale = CGFloat(image.height) / rect.height
        let pixels = CGRect(x: (selection.minX - rect.minX) * xScale,
                            y: (rect.maxY - selection.maxY) * yScale,
                            width: selection.width * xScale, height: selection.height * yScale)
        return image.cropping(to: pixels.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = imageRect
        context.setFillColor(NSColor.windowBackgroundColor.cgColor)
        context.fill(bounds)
        guard !rect.isEmpty else { return }
        context.saveGState()
        context.clip(to: rect)
        context.setFillColor(CGColor(gray: 0.95, alpha: 1))
        context.fill(rect)
        context.setFillColor(CGColor(gray: 0.80, alpha: 1))
        let tile: CGFloat = 9
        for row in 0..<Int(ceil(rect.height / tile)) {
            for column in stride(from: row % 2, to: Int(ceil(rect.width / tile)), by: 2) {
                context.fill(CGRect(x: rect.minX + CGFloat(column) * tile, y: rect.minY + CGFloat(row) * tile,
                                    width: tile, height: tile))
            }
        }
        ImageMarkup.draw(image, in: rect, context: context)
        if hasCrop, let selection {
            context.addRect(rect)
            context.addRect(selection)
            context.setFillColor(CGColor(gray: 0, alpha: 0.32))
            context.drawPath(using: .eoFill)
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineWidth(2)
            context.stroke(selection)
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineDash(phase: 0, lengths: [4, 4])
            context.stroke(selection)
        }
        context.restoreGState()
    }

    override func mouseDown(with event: NSEvent) {
        guard acceptsSelection else { return }
        let point = convert(event.locationInWindow, from: nil)
        start = imageRect.contains(point) ? point : nil
        selection = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard acceptsSelection, let start else { return }
        let rect = imageRect
        let end = convert(event.locationInWindow, from: nil)
        let x = min(max(end.x, rect.minX), rect.maxX)
        let y = min(max(end.y, rect.minY), rect.maxY)
        selection = CGRect(x: min(start.x, x), y: min(start.y, y), width: abs(start.x - x), height: abs(start.y - y))
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        start = nil
    }
}

final class SignaturePad: NSView {
    var onChange: ((Bool) -> Void)?
    private var strokes: [[CGPoint]] = []
    private static let lineWidth: CGFloat = 2.5

    @objc func clear() {
        strokes.removeAll()
        needsDisplay = true
        onChange?(false)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.white.cgColor)
        context.fill(bounds)
        context.setStrokeColor(NSColor.separatorColor.cgColor)
        context.stroke(bounds.insetBy(dx: 0.5, dy: 0.5))
        drawStrokes(in: context)
    }

    override func mouseDown(with event: NSEvent) {
        strokes.append([position(of: event)])
        needsDisplay = true
        onChange?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let index = strokes.indices.last else { return }
        let point = position(of: event)
        guard strokes[index].last != point else { return }
        strokes[index].append(point)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) { mouseDragged(with: event) }

    private func position(of event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(point.x, bounds.minX + 2), bounds.maxX - 2),
                       y: min(max(point.y, bounds.minY + 2), bounds.maxY - 2))
    }

    private func drawStrokes(in context: CGContext) {
        context.setStrokeColor(NSColor.black.cgColor)
        context.setFillColor(NSColor.black.cgColor)
        context.setLineWidth(Self.lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for stroke in strokes {
            guard let first = stroke.first else { continue }
            if stroke.count == 1 {
                let radius = Self.lineWidth / 2
                context.fillEllipse(in: CGRect(x: first.x - radius, y: first.y - radius,
                                               width: Self.lineWidth, height: Self.lineWidth))
            } else {
                context.addLines(between: stroke)
                context.strokePath()
            }
        }
    }

    func image() -> CGImage? {
        let points = strokes.flatMap { $0 }
        guard let left = points.map(\.x).min(), let right = points.map(\.x).max(),
              let bottom = points.map(\.y).min(), let top = points.map(\.y).max() else { return nil }
        let area = CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
            .insetBy(dx: -4, dy: -4).integral
        let scale: CGFloat = 3
        guard let context = CGContext(data: nil, width: Int(area.width * scale), height: Int(area.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -area.minX, y: -area.minY)
        drawStrokes(in: context)
        return context.makeImage()
    }
}
