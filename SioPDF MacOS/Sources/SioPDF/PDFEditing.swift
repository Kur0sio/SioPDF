import AppKit
import CoreText
import PDFKit
import OSLog
import Vision

struct PDFEditError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// qpdf jobs receive passwords over stdin. Each job owns its scratch files.
enum PDFJob {
    private static let logger = Logger(subsystem: "app.foliopdf.desktop", category: "PDFEditing")

    static func run(_ input: Data, extra: Data, replacement: (index: Int, stamp: Data)? = nil, configure: (String) -> [String: Any]) throws -> Data {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("Folio-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let source = dir.appendingPathComponent("input.pdf")
        let attachment = dir.appendingPathComponent("extra.pdf")
        let output = dir.appendingPathComponent("output.pdf")
        try input.write(to: source)
        try extra.write(to: attachment)
        var job = configure(attachment.path)
        job["inputFile"] = source.path
        job["outputFile"] = output.path
        #if SWIFT_PACKAGE
        let helper = Bundle.module.url(forResource: "folio-pdf", withExtension: nil, subdirectory: "QPDF")
        #else
        let bundledHelper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/folio-pdf")
        let helper = fm.fileExists(atPath: bundledHelper.path) ? bundledHelper
            : Bundle.main.url(forResource: "folio-pdf", withExtension: nil, subdirectory: "QPDF")
        #endif
        guard let helper, fm.isExecutableFile(atPath: helper.path) else {
            throw PDFEditError("The bundled PDF editing helper is missing or cannot be executed. Reinstall SioPDF.")
        }
        var arguments: [String] = []
        if let replacement {
            let stamp = dir.appendingPathComponent("replacement.pdf")
            try replacement.stamp.write(to: stamp)
            arguments = ["replace-page-painting", String(replacement.index), attachment.path, stamp.path]
        }
        let diagnostics = dir.appendingPathComponent("diagnostics.txt")
        let status = try invoke(helper, arguments: arguments, job: job, diagnostics: diagnostics)
        if status == 0 {
            return try Data(contentsOf: output)
        }
        if status == 3 {
            if replacement != nil {
                // A warning may describe the input qpdf repaired. Check the written PDF independently.
                let password = job["password"] as? String ?? ""
                let check: [String: Any] = [
                    "inputFile": output.path, "password": password,
                    "check": "", "suppressRecovery": ""
                ]
                let checkStatus = try invoke(helper, job: check, diagnostics: dir.appendingPathComponent("validation.txt"))
                if checkStatus == 0, let result = try? Data(contentsOf: output),
                   preservesDocumentStructure(input: input, result: result, password: password) {
                    logger.info("Accepted PDF text edit after a clean validation pass.")
                    return result
                }
                logger.error("Edited PDF failed validation after helper warnings (check code \(checkStatus)).")
                throw PDFEditError("The edited PDF did not pass validation. The current document was kept.")
            }
            if recoveredPDFKitStreamLengths(at: diagnostics, input: source) {
                return try Data(contentsOf: output)
            }
        }
        logger.error("PDF helper exited with status \(status).")
        throw PDFEditError("The PDF editing helper rejected the change (code \(status)). The current document was kept.")
    }

    private static func preservesDocumentStructure(input: Data, result: Data, password: String) -> Bool {
        guard let original = PDFDocument(data: input), let edited = PDFDocument(data: result),
              original.isEncrypted == edited.isEncrypted,
              !original.isLocked || original.unlock(withPassword: password),
              !edited.isLocked || edited.unlock(withPassword: password) else { return false }
        return original.pageCount > 0 && original.pageCount == edited.pageCount
    }

    private static func invoke(_ helper: URL, arguments: [String] = [], job: [String: Any], diagnostics: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = helper
        process.arguments = arguments
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        guard FileManager.default.createFile(atPath: diagnostics.path, contents: nil) else { throw FolioError.failedToSave }
        let errorOutput = try FileHandle(forWritingTo: diagnostics)
        defer { try? errorOutput.close() }
        process.standardError = errorOutput
        let request = try JSONSerialization.data(withJSONObject: job)
        do {
            try process.run()
        } catch {
            logger.error("PDF helper launch failed with system error \((error as NSError).code).")
            throw PDFEditError("macOS could not start the PDF editing helper. Reinstall SioPDF and try again.")
        }
        do {
            try stdin.fileHandleForWriting.write(contentsOf: request)
            try stdin.fileHandleForWriting.close()
        } catch {
            try? stdin.fileHandleForWriting.close()
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit else {
            logger.error("PDF helper interrupted by signal \(process.terminationStatus).")
            throw PDFEditError("The PDF editing helper was interrupted by macOS (signal \(process.terminationStatus)). The current document was kept.")
        }
        return process.terminationStatus
    }

    // PDFKit can omit the stream length for embedded fonts in form appearances.
    // qpdf repairs it. Other warnings still fail the job.
    private static func recoveredPDFKitStreamLengths(at log: URL, input: URL) -> Bool {
        guard let diagnostics = try? String(contentsOf: log, encoding: .utf8) else { return false }
        let warnings = diagnostics.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("qpdf: operation succeeded with warnings;") }
        let missing = warnings.filter { $0.hasSuffix("stream dictionary lacks /Length key") }.count
        let attempts = warnings.filter { $0.hasSuffix("attempting to recover stream length") }.count
        let recovered = warnings.filter { $0.contains(": recovered stream length: ") }.count
        return recovered > 0 && missing == recovered && attempts == recovered && warnings.count == recovered * 3
            && warnings.allSatisfy { $0.hasPrefix("WARNING: " + input.path + " (object ") }
    }

}

struct PDFTextLine {
    var bounds: CGRect
    var text: String
    var attributes: [NSAttributedString.Key: Any]
    var style: TextBoxStyle?
    var sourceBounds: CGRect?
    var renderedBounds: CGRect?
    var recordID: UUID?
    var isScan = false

    var color: NSColor { attributes[.foregroundColor] as? NSColor ?? .black }

    var editorStyle: TextBoxStyle {
        if let style { return style }
        var result = TextBoxStyle()
        result.readFont(attributes[.font] as? NSFont ?? .systemFont(ofSize: max(1, bounds.height * 0.82)))
        if let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle {
            result.alignment = TextBoxStyle.Alignment(paragraph.alignment)
        }
        result.underline = (attributes[.underlineStyle] as? Int ?? 0) != 0
        result.strikethrough = (attributes[.strikethroughStyle] as? Int ?? 0) != 0
        return result
    }
}

struct PageTextRecord: Codable {
    private static let key = PDFAnnotationKey(rawValue: "/FolioPageTextEdit")
    let id: UUID
    let sourceBounds: CGRect
    let text: String
    let style: TextBoxStyle
    let rgb: [CGFloat]

    init?(line: PDFTextLine) {
        guard let style = line.style, let color = line.color.usingColorSpace(.deviceRGB), !line.text.isEmpty else { return nil }
        id = line.recordID ?? UUID()
        sourceBounds = line.sourceBounds ?? line.bounds
        text = line.text
        self.style = style
        rgb = [color.redComponent, color.greenComponent, color.blueComponent]
    }

    static func read(_ annotation: PDFAnnotation) -> PageTextRecord? {
        guard let stored = annotation.value(forAnnotationKey: key) as? String,
              let bytes = Data(base64Encoded: stored), let record = try? JSONDecoder().decode(Self.self, from: bytes),
              record.rgb.count == 3 else { return nil }
        return record
    }

    func line(in bounds: CGRect) -> PDFTextLine {
        let color = NSColor(deviceRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        return PDFTextLine(bounds: bounds, text: text, attributes: style.attributes(color: color),
                           style: style, sourceBounds: sourceBounds, recordID: id)
    }

    func marker(in bounds: CGRect) throws -> PDFAnnotation {
        let marker = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
        marker.color = .clear
        let border = PDFBorder()
        border.lineWidth = 0
        marker.border = border
        // Keep the edit metadata out of the page display and print output.
        marker.setValue(2 | 32, forAnnotationKey: .flags)
        marker.shouldDisplay = false
        marker.shouldPrint = false
        marker.setValue(try JSONEncoder().encode(self).base64EncodedString(), forAnnotationKey: Self.key)
        return marker
    }
}

enum PDFTextDirection {
    private static let firstStrong = try! NSRegularExpression(pattern: #"[\p{Bidi_Class=L}\p{Bidi_Class=R}\p{Bidi_Class=AL}]"#)
    private static let rightToLeft = try! NSRegularExpression(pattern: #"[\p{Bidi_Class=R}\p{Bidi_Class=AL}]"#)
    private static let fallbackScript = try! NSRegularExpression(pattern: #"(?:\p{Script=Arabic}|\p{Script=Hebrew}|\p{Script=Han}|\p{Script=Hiragana}|\p{Script=Katakana}|\p{Script=Hangul}|\p{Script=Georgian}|\p{Script=Cyrillic})"#)

    static func isRightToLeft(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        guard let first = firstStrong.firstMatch(in: text, range: range) else { return false }
        return rightToLeft.firstMatch(in: text, range: first.range) != nil
    }

    static func font(for text: String, preferred: NSFont) -> NSFont {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = fallbackScript.firstMatch(in: text, range: range) else { return preferred }
        let font = CTFontCreateForString(preferred, text as CFString, CFRange(location: match.range.location, length: match.range.length))
        return font as NSFont
    }
}

enum PageText {
    private static let words = try! NSRegularExpression(pattern: #"\S+"#)

    private struct Fragment {
        let bounds: CGRect
        let text: String
        let order: Int
        var attributes: [NSAttributedString.Key: Any] = [:]

        // Comparing approximate baselines keeps mixed font sizes on the same row.
        var baseline: CGFloat { bounds.minY + bounds.height * 0.2 }

        func hasWideGap(before next: Fragment) -> Bool {
            let height = min(bounds.height, next.bounds.height)
            return next.bounds.minX - bounds.maxX > max(6, height * 1.15)
        }
    }

    static func line(at point: CGPoint, in lines: [PDFTextLine], scale: CGFloat) -> PDFTextLine? {
        if let edited = lines.first(where: { $0.recordID != nil && $0.bounds.contains(point) }) { return edited }
        return lines.filter { line in
            let padding = min(3 / max(scale, 0.05), line.bounds.height / 4)
            return line.bounds.insetBy(dx: -padding, dy: -padding).contains(point)
        }.min { distance(from: point, to: $0.bounds) < distance(from: point, to: $1.bounds) }
    }

    private static func distance(from point: CGPoint, to bounds: CGRect) -> CGFloat {
        let dx = max(bounds.minX - point.x, 0, point.x - bounds.maxX)
        let dy = max(bounds.minY - point.y, 0, point.y - bounds.maxY)
        return hypot(dx, dy) + abs(bounds.midY - point.y) * 0.01
    }

    static func lines(on page: PDFPage) -> [PDFTextLine] {
        let crop = page.bounds(for: .cropBox)
        let edited = page.annotations.compactMap { annotation in PageTextRecord.read(annotation)?.line(in: annotation.bounds) }
        let text = page.string ?? ""
        // Range selections follow the reading order of the extracted string, including RTL text.
        let range = NSRange(location: 0, length: min((text as NSString).length, page.numberOfCharacters))
        let fragments: [Fragment] = words.matches(in: text, range: range).compactMap { match in
            guard let selection = page.selection(for: match.range),
                  let attributed = selection.attributedString, attributed.length > 0 else { return nil }
            let bounds = selection.bounds(for: page).intersection(crop)
            let word = attributed.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bounds.isEmpty, !word.isEmpty else { return nil }
            return Fragment(bounds: bounds, text: word, order: match.range.location,
                            attributes: attributed.attributes(at: 0, effectiveRange: nil))
        }
        if fragments.isEmpty && edited.isEmpty { return recognizedLines(on: page, in: crop) }
        return edited + groupedLines(fragments.filter { fragment in
            !edited.contains { $0.bounds.insetBy(dx: -1, dy: -1).contains(fragment.bounds) }
        })
    }

    private static func groupedLines(_ fragments: [Fragment], isScan: Bool = false) -> [PDFTextLine] {
        var rows: [[Fragment]] = []
        for fragment in fragments.sorted(by: { $0.baseline > $1.baseline }) {
            if let index = rows.indices.reversed().first(where: { index in
                guard let anchor = rows[index].first else { return false }
                return abs(anchor.baseline - fragment.baseline) <= min(anchor.bounds.height, fragment.bounds.height) * 0.45
            }) {
                rows[index].append(fragment)
            } else {
                rows.append([fragment])
            }
        }

        return rows.flatMap { row in
            let spatial = row.sorted { $0.bounds.minX < $1.bounds.minX }
            var groups: [[Fragment]] = []
            var previousWasSeparator = false
            for index in spatial.indices {
                let fragment = spatial[index]
                let gapBefore = index > 0 && spatial[index - 1].hasWideGap(before: fragment)
                let gapAfter = index + 1 < spatial.count && fragment.hasWideGap(before: spatial[index + 1])
                // A colon after a column gap belongs to the layout, even if it is close to the value.
                let isSeparator = fragment.text == ":" && (gapBefore || gapAfter)
                if groups.isEmpty || gapBefore || isSeparator || previousWasSeparator {
                    groups.append([fragment])
                } else {
                    groups[groups.count - 1].append(fragment)
                }
                previousWasSeparator = isSeparator
            }
            return groups.compactMap { group -> PDFTextLine? in
                let ordered = group.sorted { $0.order < $1.order }
                guard let first = ordered.first else { return nil }
                let bounds = ordered.reduce(CGRect.null) { $0.union($1.bounds) }
                return PDFTextLine(bounds: bounds, text: ordered.map(\.text).joined(separator: " "),
                                   attributes: first.attributes, isScan: isScan)
            }
        }
    }

    static func formattingBounds(for line: PDFTextLine, on page: PDFPage, obstacles: [CGRect]) throws -> CGRect {
        guard let style = line.style, !line.text.isEmpty else { return line.bounds }
        let crop = page.bounds(for: .cropBox)
        let source = (line.sourceBounds ?? line.bounds).intersection(crop)
        let maxWidth = crop.maxX - source.minX
        guard !source.isEmpty, maxWidth > 4 else { throw PDFEditError("There is not enough room to format this text here.") }
        let body = style.attributedText(line.text, color: line.color)
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let natural = body.boundingRect(with: CGSize(width: maxWidth - 4, height: CGFloat.greatestFiniteMagnitude),
                                       options: options)
        let preferred = min(maxWidth, max(source.width, ceil(natural.width) + 4))
        for width in [preferred, maxWidth, min(preferred, source.width)] where width > 4 {
            let measured = body.boundingRect(with: CGSize(width: width - 4, height: CGFloat.greatestFiniteMagnitude), options: options)
            let height = max(source.height, ceil(measured.height) + 4)
            guard height <= crop.height else { continue }
            for top in [source.maxY, source.midY + height / 2, source.minY + height] {
                let y = min(crop.maxY - height, max(crop.minY, top - height))
                let area = CGRect(x: source.minX, y: y, width: width, height: height)
                let interior = area.insetBy(dx: 0.5, dy: 0.5)
                if !obstacles.contains(where: { $0.intersects(interior) }) { return area }
            }
        }
        throw PDFEditError("This format would overlap nearby text or a form field. Try a smaller font size.")
    }

    // OCR is limited to the region the user selected, in unrotated PDF page coordinates.
    static func recognize(on page: PDFPage, in rect: CGRect) -> String {
        recognizedLines(on: page, in: rect).map(\.text).joined(separator: " ")
    }

    private static func recognizedLines(on page: PDFPage, in rect: CGRect) -> [PDFTextLine] {
        guard let ref = page.pageRef, rect.width > 0, rect.height > 0 else { return [] }
        let scale = min(3, 2400 / max(rect.width, rect.height))
        // Give tightly cropped glyphs a white border without recognizing anything outside the selection.
        let padding = 24
        let width = Int(ceil(rect.width * scale)) + 2 * padding
        let height = Int(ceil(rect.height * scale)) + 2 * padding
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        bitmap.setFillColor(NSColor.white.cgColor)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.translateBy(x: CGFloat(padding), y: CGFloat(padding))
        bitmap.scaleBy(x: scale, y: scale)
        bitmap.translateBy(x: -rect.minX, y: -rect.minY)
        bitmap.clip(to: rect)
        bitmap.drawPDFPage(ref)
        guard let image = bitmap.makeImage() else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        if let supported = try? request.supportedRecognitionLanguages() {
            let preferences = [AppLanguage.active] + Locale.preferredLanguages + ["en", "ar"]
            var preferred: [String] = []
            for language in preferences {
                let base = language.split(separator: "-").first
                let match = supported.first { $0 == language }
                    ?? supported.first { $0.split(separator: "-").first == base }
                if let match, !preferred.contains(match) { preferred.append(match) }
            }
            if !preferred.isEmpty { request.recognitionLanguages = preferred }
        }
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            // Some Vision revisions reject particular combinations of explicit languages.
            request.recognitionLanguages = []
            try? VNImageRequestHandler(cgImage: image).perform([request])
        }
        func pageBounds(for box: CGRect) -> CGRect {
            CGRect(x: rect.minX + (box.minX * CGFloat(width) - CGFloat(padding)) / scale,
                   y: rect.minY + (box.minY * CGFloat(height) - CGFloat(padding)) / scale,
                   width: box.width * CGFloat(width) / scale,
                   height: box.height * CGFloat(height) / scale).intersection(rect)
        }

        var fragments: [Fragment] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string
            let matches = words.matches(in: text, range: NSRange(text.startIndex..., in: text))
            let parts: [Fragment] = matches.enumerated().compactMap { index, match in
                guard let range = Range(match.range, in: text),
                      let region = try? candidate.boundingBox(for: range) else { return nil }
                let bounds = pageBounds(for: region.boundingBox)
                guard !bounds.isEmpty else { return nil }
                return Fragment(bounds: bounds, text: String(text[range]), order: fragments.count + index)
            }
            if !parts.isEmpty && parts.count == matches.count {
                fragments.append(contentsOf: parts)
            } else if !text.isEmpty {
                fragments.append(Fragment(bounds: pageBounds(for: observation.boundingBox),
                                          text: text, order: fragments.count))
            }
        }
        return groupedLines(fragments, isScan: true)
    }

    static func overlay(on page: PDFPage, lines: [PDFTextLine]) throws -> Data {
        var box = page.pageRef?.getBoxRect(.mediaBox) ?? page.bounds(for: .mediaBox)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw FolioError.failedToSave }
        context.beginPDFPage(nil)
        for line in lines {
            let rect = line.bounds
            if line.style == nil || line.isScan {
                context.setFillColor(NSColor.white.cgColor)
                context.fill(rect)
            }
            guard !line.text.isEmpty else { continue }
            if let style = line.style {
                style.draw(line.text, color: line.color, in: line.renderedBounds ?? rect, context: context)
                continue
            }
            let preferred = line.attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: rect.height * 0.82)
            let original = PDFTextDirection.font(for: line.text, preferred: preferred)
            let rtl = PDFTextDirection.isRightToLeft(line.text)
            let paragraph = NSMutableParagraphStyle()
            paragraph.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
            let color = line.attributes[.foregroundColor] as? NSColor ?? NSColor.black
            func makeLine(_ font: NSFont) -> CTLine {
                CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]))
            }
            let length = max(1, CTLineGetTypographicBounds(makeLine(original), nil, nil, nil))
            let scale = min(1, rect.width / length, rect.height / max(1, original.ascender - original.descender))
            let font = NSFontManager.shared.convert(original, toSize: original.pointSize * scale)
            let shaped = makeLine(font)
            let width = CTLineGetTypographicBounds(shaped, nil, nil, nil)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: rtl ? rect.maxX - width : rect.minX,
                                           y: rect.midY - (font.ascender + font.descender) / 2)
            CTLineDraw(shaped, context)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

struct TextBoxStyle: Codable, Equatable {
    enum ListKind: String, Codable {
        case bullets, numbers
    }

    enum Preset: String, Codable, CaseIterable {
        case normal = "Normal Text"
        case title = "Title"
        case heading1 = "Heading 1"
        case heading2 = "Heading 2"
        case caption = "Caption"

        var size: CGFloat {
            switch self {
            case .normal: return 14
            case .title: return 28
            case .heading1: return 22
            case .heading2: return 18
            case .caption: return 10
            }
        }

        var bold: Bool { self == .title || self == .heading1 || self == .heading2 }
    }

    enum Alignment: Int, Codable, CaseIterable {
        case left, center, right, justified, natural

        var native: NSTextAlignment {
            switch self {
            case .left: return .left
            case .center: return .center
            case .right: return .right
            case .justified: return .justified
            case .natural: return .natural
            }
        }

        init(_ native: NSTextAlignment) {
            self = Self.allCases.first { $0.native == native } ?? .natural
        }
    }

    static let metadataKey = PDFAnnotationKey(rawValue: "/FolioTextStyle")
    var preset: Preset = .normal
    var family: String?
    var size: CGFloat = 14
    var bold = false
    var italic = false
    var underline = false
    var strikethrough = false
    var alignment: Alignment = .natural
    var listKind: ListKind?

    mutating func readFont(_ font: NSFont) {
        size = font.pointSize
        family = font.familyName == NSFont.systemFont(ofSize: font.pointSize).familyName ? nil : font.familyName
        let traits = NSFontManager.shared.traits(of: font)
        bold = traits.contains(.boldFontMask)
        italic = traits.contains(.italicFontMask)
    }

    mutating func apply(_ preset: Preset) {
        self.preset = preset
        size = preset.size
        bold = preset.bold
        italic = false
        underline = false
        strikethrough = false
    }

    func font(scale: CGFloat = 1) -> NSFont {
        let points = max(1, size * scale)
        var traits: NSFontTraitMask = []
        if bold { traits.insert(.boldFontMask) }
        if italic { traits.insert(.italicFontMask) }
        let manager = NSFontManager.shared
        if let family, let font = manager.font(withFamily: family, traits: traits, weight: bold ? 9 : 5, size: points) {
            return font
        }
        let system = NSFont.systemFont(ofSize: points, weight: bold ? .bold : .regular)
        return italic ? manager.convert(system, toHaveTrait: .italicFontMask) : system
    }

    func attributes(color: NSColor, scale: CGFloat = 1) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment.native
        return [
            .font: font(scale: scale), .foregroundColor: color, .paragraphStyle: paragraph,
            .underlineStyle: underline ? NSUnderlineStyle.single.rawValue : 0,
            .strikethroughStyle: strikethrough ? NSUnderlineStyle.single.rawValue : 0
        ]
    }

    func attributedText(_ text: String, color: NSColor) -> NSAttributedString {
        var attributes = attributes(color: color)
        guard let listKind else { return NSAttributedString(string: text, attributes: attributes) }
        let lines = text.components(separatedBy: "\n")
        let marker = listKind == .bullets ? "•" : "\(lines.count)."
        let indent = ceil((marker as NSString).size(withAttributes: [.font: font()]).width) + size * 0.55
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment.native
        paragraph.headIndent = indent
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
        attributes[.paragraphStyle] = paragraph
        var number = 0
        let content = lines.map { line in
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return "" }
            number += 1
            return (listKind == .bullets ? "•" : "\(number).") + "\t" + line
        }.joined(separator: "\n")
        return NSAttributedString(string: content, attributes: attributes)
    }

    func fittingTextBounds(_ text: String, in bounds: CGRect, on page: CGRect, minimumHeight: CGFloat) -> CGRect {
        let rich = attributedText(text, color: .black)
        let measured = rich.boundingRect(with: CGSize(width: max(1, bounds.width - 4), height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        let height = min(page.height, max(minimumHeight, ceil(measured) + 8))
        return CGRect(x: bounds.minX, y: max(page.minY, min(bounds.maxY, page.maxY) - height),
                      width: bounds.width, height: height)
    }

    func draw(_ text: String, color: NSColor, in bounds: CGRect, context: CGContext) {
        PageWritingBody.draw(attributedText(text, color: color), in: bounds, context: context)
    }
}

enum PageWritingBody {
    static let marker = PDFAnnotationKey(rawValue: "/FolioWritingPage")
    static let richTextKey = PDFAnnotationKey(rawValue: "/FolioWritingRTF")
    static let inset: CGFloat = 2

    private static func margin(for crop: CGRect) -> CGFloat {
        min(54, min(crop.width, crop.height) / 4)
    }

    private static func writingBounds(in crop: CGRect) -> CGRect {
        crop.insetBy(dx: margin(for: crop), dy: min(4, crop.height / 4))
    }

    static func expandLegacyMargins(in document: PDFDocument) {
        guard document.allowsCommenting else { return }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let crop = page.bounds(for: .cropBox)
            let margin = margin(for: crop)
            let legacy = crop.insetBy(dx: margin, dy: margin)
            for annotation in page.annotations where annotation.isWritingBody {
                let current = annotation.bounds
                // Only expand Folio's old default rectangle, allowing for PDF coordinate rounding.
                if abs(current.minX - legacy.minX) < 0.05 && abs(current.minY - legacy.minY) < 0.05
                    && abs(current.maxX - legacy.maxX) < 0.05 && abs(current.maxY - legacy.maxY) < 0.05 {
                    annotation.bounds = writingBounds(in: crop)
                }
            }
        }
    }

    static func make(on page: PDFPage) -> PDFAnnotation {
        let bounds = writingBounds(in: page.bounds(for: .cropBox))
        let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        annotation.setValue(true, forAnnotationKey: marker)
        annotation.contents = ""
        annotation.font = TextBoxStyle().font()
        annotation.fontColor = .black
        annotation.color = .clear
        let border = PDFBorder()
        border.lineWidth = 0
        annotation.border = border
        annotation.shouldPrint = true
        return annotation
    }

    static func richText(on annotation: PDFAnnotation) -> NSAttributedString {
        if let encoded = annotation.value(forAnnotationKey: richTextKey) as? String,
           let rich = decode(encoded) { return rich }
        return NSAttributedString(string: annotation.contents ?? "", attributes: TextBoxStyle().attributes(color: .black))
    }

    static func decode(_ encoded: String) -> NSAttributedString? {
        guard let data = Data(base64Encoded: encoded) else { return nil }
        return NSAttributedString(rtf: data, documentAttributes: nil)
    }

    static func draw(_ rich: NSAttributedString, in bounds: CGRect, context: CGContext) {
        guard rich.length > 0 else { return }
        context.saveGState()
        context.clip(to: bounds)
        context.translateBy(x: bounds.minX, y: bounds.maxY)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        rich.draw(with: CGRect(origin: .zero, size: bounds.size).insetBy(dx: inset, dy: inset),
                  options: [.usesLineFragmentOrigin, .usesFontLeading])
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
    }
}

extension PDFAnnotation {
    var isWritingBody: Bool {
        type == "FreeText" && value(forAnnotationKey: PageWritingBody.marker) as? Bool == true
    }

    var savedTextStyle: TextBoxStyle? {
        guard let raw = value(forAnnotationKey: TextBoxStyle.metadataKey) as? String,
              let data = Data(base64Encoded: raw) else { return nil }
        return try? JSONDecoder().decode(TextBoxStyle.self, from: data)
    }

    var textBoxStyle: TextBoxStyle {
        if let savedTextStyle { return savedTextStyle }
        var style = TextBoxStyle()
        if let font { style.readFont(font) }
        style.alignment = TextBoxStyle.Alignment(alignment)
        return style
    }

    func applyTextBoxStyle(_ style: TextBoxStyle, storeStyle: Bool = true) {
        if storeStyle, let data = try? JSONEncoder().encode(style) {
            setValue(data.base64EncodedString(), forAnnotationKey: TextBoxStyle.metadataKey)
        } else {
            removeValue(forAnnotationKey: TextBoxStyle.metadataKey)
        }
        let color = fontColor
        font = style.font()
        alignment = style.alignment == .justified ? .left : style.alignment.native
        fontColor = color
        preserveTextAppearance()
    }
}

enum NoteAppearance {
    static let metadataKey = PDFAnnotationKey(rawValue: "/FolioVectorNote")

    static func draw(in bounds: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: bounds.minX, y: bounds.minY)
        context.scaleBy(x: bounds.width / 24, y: bounds.height / 24)
        let bubble = CGMutablePath()
        bubble.move(to: CGPoint(x: 4, y: 5.5))
        bubble.addLine(to: CGPoint(x: 7.5, y: 5.5))
        bubble.addLine(to: CGPoint(x: 7.5, y: 2.5))
        bubble.addLine(to: CGPoint(x: 12, y: 5.5))
        bubble.addLine(to: CGPoint(x: 20, y: 5.5))
        bubble.addQuadCurve(to: CGPoint(x: 22, y: 7.5), control: CGPoint(x: 22, y: 5.5))
        bubble.addLine(to: CGPoint(x: 22, y: 19.5))
        bubble.addQuadCurve(to: CGPoint(x: 20, y: 21.5), control: CGPoint(x: 22, y: 21.5))
        bubble.addLine(to: CGPoint(x: 4, y: 21.5))
        bubble.addQuadCurve(to: CGPoint(x: 2, y: 19.5), control: CGPoint(x: 2, y: 21.5))
        bubble.addLine(to: CGPoint(x: 2, y: 7.5))
        bubble.addQuadCurve(to: CGPoint(x: 4, y: 5.5), control: CGPoint(x: 2, y: 5.5))
        bubble.closeSubpath()
        context.addPath(bubble)
        context.setFillColor(red: 1, green: 0.78, blue: 0.22, alpha: 1)
        context.setStrokeColor(red: 0.49, green: 0.29, blue: 0.06, alpha: 1)
        context.setLineWidth(1)
        context.drawPath(using: .fillStroke)
        context.setLineCap(.round)
        for (y, end) in [(16.5, 17.5), (13.5, 17.5), (10.5, 13.5)] {
            context.move(to: CGPoint(x: 6.5, y: y))
            context.addLine(to: CGPoint(x: end, y: y))
        }
        context.strokePath()
        context.restoreGState()
    }
}

extension PDFAnnotation {
    var usesVectorNote: Bool {
        type == "Text" && value(forAnnotationKey: NoteAppearance.metadataKey) as? Bool == true
    }
}

// Use vector appearance streams for rich FreeText boxes and Folio's note icon.
enum MarkupAppearances {
    private typealias Object = [String: Any]

    private struct PDFObjects {
        let header: Object
        let objects: Object

        init(_ data: Data, password: String = "", includeStreams: Bool = false) throws {
            let json = try PDFJob.run(data, extra: Data()) { _ in
                ["password": password, "jsonOutput": "2", "jsonStreamData": includeStreams ? "inline" : "none"]
            }
            guard let root = try JSONSerialization.jsonObject(with: json) as? Object,
                  let sections = root["qpdf"] as? [Object], sections.count == 2 else {
                throw FolioError.failedToSave
            }
            header = sections[0]
            objects = sections[1]
        }

        func dictionary(for reference: String) -> Object? {
            (objects["obj:" + reference] as? Object)?["value"] as? Object
        }
    }

    private struct Appearance {
        let object: String
        var annotation: Object
        let style: TextBoxStyle?
        let size: CGSize
        let text: String
        let image: CGImage?
        let writing: NSAttributedString?

        init?(object: String, value: Any) {
            guard let wrapper = value as? Object, let annotation = wrapper["value"] as? Object,
                  let rect = annotation["/Rect"] as? [Double], rect.count == 4 else { return nil }
            writing = (annotation[PageWritingBody.richTextKey.rawValue] as? String)
                .flatMap { $0.hasPrefix("u:") ? PageWritingBody.decode(String($0.dropFirst(2))) : nil }
            switch annotation["/Subtype"] as? String {
            case "/Text" where annotation[NoteAppearance.metadataKey.rawValue] as? Bool == true:
                style = nil
                text = ""
                image = nil
            case "/Stamp":
                guard let kind = annotation[ImageMarkup.kindKey.rawValue] as? String,
                      kind.hasPrefix("u:"), ImageMarkupKind(rawValue: String(kind.dropFirst(2))) != nil,
                      let encoded = annotation[ImageMarkup.dataKey.rawValue] as? String,
                      encoded.hasPrefix("u:"), let decoded = ImageMarkup.decode(String(encoded.dropFirst(2))) else { return nil }
                style = nil
                text = ""
                image = decoded
            case "/FreeText" where annotation[PageWritingBody.marker.rawValue] as? Bool == true:
                let contents = annotation["/Contents"] as? String ?? ""
                text = contents.hasPrefix("u:") ? String(contents.dropFirst(2)) : ""
                guard !text.isEmpty || (writing?.length ?? 0) > 0 else { return nil }
                style = TextBoxStyle()
                image = nil
            case "/FreeText":
                guard let styleString = annotation[TextBoxStyle.metadataKey.rawValue] as? String,
                      styleString.hasPrefix("u:"), let styleData = Data(base64Encoded: String(styleString.dropFirst(2))),
                      let decoded = try? JSONDecoder().decode(TextBoxStyle.self, from: styleData),
                      let contents = annotation["/Contents"] as? String, contents.hasPrefix("u:") else { return nil }
                style = decoded
                text = String(contents.dropFirst(2))
                image = nil
            default:
                return nil
            }
            let size = CGSize(width: abs(rect[2] - rect[0]), height: abs(rect[3] - rect[1]))
            guard size.width > 0, size.height > 0 else { return nil }
            self.object = object
            self.annotation = annotation
            self.size = size
        }

        var color: NSColor {
            let appearance = annotation["/DA"] as? String ?? ""
            let tokens = appearance.split(whereSeparator: \.isWhitespace)
            for (index, token) in tokens.enumerated().reversed() {
                if token == "rg", index >= 3 {
                    let rgb = tokens[(index - 3)..<index].compactMap { Double($0) }
                    if rgb.count == 3 { return NSColor(deviceRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1) }
                } else if token == "g", index >= 1, let white = Double(tokens[index - 1]) {
                    return NSColor(deviceWhite: white, alpha: 1)
                } else if token == "k", index >= 4 {
                    let cmyk = tokens[(index - 4)..<index].compactMap { Double($0) }
                    if cmyk.count == 4 {
                        return NSColor(deviceCyan: cmyk[0], magenta: cmyk[1], yellow: cmyk[2], black: cmyk[3], alpha: 1)
                    }
                }
            }
            return .black
        }
    }

    static func install(in data: Data, password: String) throws -> Data {
        let destination = try PDFObjects(data, password: password)
        let boxes = destination.objects.compactMap { Appearance(object: $0.key, value: $0.value) }
        guard !boxes.isEmpty else { return data }
        let stamp = try PDFObjects(makeStamp(boxes), includeStreams: true)
        guard let maximumID = destination.header["maxobjectid"] as? Int,
              let trailer = (stamp.objects["trailer"] as? Object)?["value"] as? Object,
              let rootRef = trailer["/Root"] as? String, let root = stamp.dictionary(for: rootRef),
              let pageTree = root["/Pages"] as? String, let pages = stamp.dictionary(for: pageTree),
              let pageRefs = pages["/Kids"] as? [String], pageRefs.count == boxes.count else {
            throw FolioError.failedToSave
        }

        var references: [String: String] = [:]
        for (index, key) in stamp.objects.keys.filter({ $0.hasPrefix("obj:") }).enumerated() {
            references[String(key.dropFirst(4))] = "\(maximumID + index + 1) 0 R"
        }
        var updates: Object = [:]
        for (old, new) in references {
            guard let object = stamp.objects["obj:" + old] else { throw FolioError.failedToSave }
            updates["obj:" + new] = remap(object, references: references)
        }
        var nextID = maximumID + references.count + 1
        for (box, pageRef) in zip(boxes, pageRefs) {
            guard let page = stamp.dictionary(for: pageRef), let contents = page["/Contents"] as? String,
                  let newContents = references[contents],
                  let wrapper = updates["obj:" + newContents] as? Object,
                  var stream = wrapper["stream"] as? Object,
                  var dictionary = stream["dict"] as? Object else { throw FolioError.failedToSave }
            dictionary["/Type"] = "/XObject"
            dictionary["/Subtype"] = "/Form"
            dictionary["/BBox"] = [0, 0, box.size.width, box.size.height]
            dictionary["/Resources"] = remap(page["/Resources"] ?? [:], references: references)
            stream["dict"] = dictionary
            let formRef = "\(nextID) 0 R"
            nextID += 1
            updates["obj:" + formRef] = ["stream": stream]
            var annotation = box.annotation
            annotation["/AP"] = ["/N": formRef]
            updates[box.object] = ["value": annotation]
        }
        // qpdf reads inline base64 directly from the JSON file, so its slashes must remain literal.
        let json = try JSONSerialization.data(withJSONObject: ["qpdf": [["jsonversion": 2], updates]],
                                              options: .withoutEscapingSlashes)
        return try PDFJob.run(data, extra: json) { path in ["password": password, "updateFromJson": path] }
    }

    private static func remap(_ value: Any, references: [String: String]) -> Any {
        if let dictionary = value as? Object { return dictionary.mapValues { remap($0, references: references) } }
        if let array = value as? [Any] { return array.map { remap($0, references: references) } }
        if let string = value as? String, let replacement = references[string] { return replacement }
        return value
    }

    private static func makeStamp(_ boxes: [Appearance]) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw FolioError.failedToSave }
        for box in boxes {
            var bounds = CGRect(origin: .zero, size: box.size)
            let mediaBox = Data(bytes: &bounds, count: MemoryLayout<CGRect>.size)
            context.beginPDFPage([kCGPDFContextMediaBox: mediaBox] as CFDictionary)
            if let rich = box.writing {
                PageWritingBody.draw(rich, in: bounds, context: context)
            } else if let image = box.image {
                ImageMarkup.draw(image, in: bounds, context: context)
            } else if let style = box.style {
                style.draw(box.text, color: box.color, in: bounds, context: context)
            } else {
                NoteAppearance.draw(in: bounds, context: context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
