//
//  DocumentTextExtractor.swift
//  QuestionBank
//
//  从 PDF、图片、Word 文档、RTF 与纯文本中提取文字。
//  PDF / 图片走本地 Vision OCR；DOCX 优先解析 XML 以保留自动编号。
//

import Foundation
import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

struct ImportRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
    let initialBankID: UUID?

    static var supportedTypes: [UTType] {
        var types: [UTType] = [
            .pdf, .png, .jpeg, .tiff, .heic, .bmp, .webP,
            .plainText, .rtf
        ]
        for ext in ["doc", "docx", "rtfd", "html", "htm"] {
            if let type = UTType(filenameExtension: ext) {
                types.append(type)
            }
        }
        return types
    }
}

enum ImportError: LocalizedError {
    case unsupportedFile(String)
    case cannotRead(String)
    case noText(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unsupportedFile(let name):
            return "不支持的文件类型：\(name)"
        case .cannotRead(let name):
            return "无法读取文件：\(name)"
        case .noText(let name):
            return "没有从 \(name) 中识别到文字。"
        case .cancelled:
            return "已取消。"
        }
    }
}

enum ImportFileKind {
    case pdf
    case image
    case document
    case plainText

    init?(url: URL) {
        switch url.pathExtension.lowercased() {
        case "pdf":
            self = .pdf
        case "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "bmp", "webp":
            self = .image
        case "doc", "docx", "rtf", "rtfd", "html", "htm":
            self = .document
        case "txt", "text", "md":
            self = .plainText
        default:
            return nil
        }
    }
}

enum DocumentTextExtractor {
    static func extract(
        from url: URL,
        progress: @Sendable (Double, String) -> Void
    ) async throws -> String {
        guard let kind = ImportFileKind(url: url) else {
            throw ImportError.unsupportedFile(url.lastPathComponent)
        }
        let name = url.lastPathComponent

        switch kind {
        case .pdf:
            return try await extractPDF(url: url, name: name, progress: progress)

        case .image:
            progress(0.1, "正在识别 \(name)")
            guard let image = loadImage(url) else {
                throw ImportError.cannotRead(name)
            }
            let text = try await OCRService.recognizeText(in: image)
            progress(1, "识别完成")
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ImportError.noText(name)
            }
            return text

        case .plainText:
            progress(0.2, "正在读取 \(name)")
            let text = try readPlainText(url, name: name)
            progress(1, "读取完成")
            return text

        case .document:
            progress(0.15, "正在转换 \(name)")
            let text = try extractDocument(url: url, name: name)
            progress(1, "转换完成")
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ImportError.noText(name)
            }
            return text
        }
    }

    // MARK: - PDF / 图片

    private static func extractPDF(
        url: URL,
        name: String,
        progress: @Sendable (Double, String) -> Void
    ) async throws -> String {
        guard let document = PDFDocument(url: url) else {
            throw ImportError.cannotRead(name)
        }
        let pageCount = document.pageCount
        guard pageCount > 0 else { throw ImportError.noText(name) }

        let pageTexts: [String?] = (0..<pageCount).map { index in
            guard let page = document.page(at: index) else { return nil }
            let text = visualText(from: page)
            return text.isEmpty ? nil : text
        }
        let hasTextLayer = pageTexts.contains { $0 != nil }

        var pages: [String] = []

        for index in 0..<pageCount {
            try Task.checkCancellation()
            let stage = hasTextLayer ? "解析" : "识别"
            progress(Double(index) / Double(pageCount), "\(stage) \(name)：第 \(index + 1)/\(pageCount) 页")

            if hasTextLayer, let text = pageTexts[index], !text.isEmpty {
                pages.append(text)
                progress(Double(index + 1) / Double(pageCount), "\(stage) \(name)：第 \(index + 1)/\(pageCount) 页")
                continue
            }

            guard let page = document.page(at: index), let image = render(page: page) else { continue }
            let text = try await OCRService.recognizeText(in: image)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                pages.append(trimmed)
            }
            progress(Double(index + 1) / Double(pageCount), "识别 \(name)：第 \(index + 1)/\(pageCount) 页")
        }

        guard !pages.isEmpty else { throw ImportError.noText(name) }
        return pages.joined(separator: "\n\n")
    }

    // MARK: - PDF 文字层排版

    private struct PDFTextFragment {
        let text: String
        let box: CGRect
    }

    /// 把 PDF 文字层按视觉位置重排成行：
    /// 同一水平线上的文字片段合并，公式的上下标仍会保留字符本身。
    private static func visualText(from page: PDFPage) -> String {
        let bounds = page.bounds(for: .mediaBox)
        let fragments = pdfTextFragments(page: page)
        guard fragments.count >= 3 else { return "" }

        let tolerance = max(7, bounds.height * 0.011)
        let lines: [String]
        if let columns = splitPDFColumns(fragments, pageWidth: bounds.width) {
            lines = rowsText(columns.left, tolerance: tolerance)
                + rowsText(columns.right, tolerance: tolerance)
        } else {
            lines = rowsText(fragments, tolerance: tolerance)
        }

        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count >= 40 ? text : ""
    }

    private static func splitPDFColumns(
        _ fragments: [PDFTextFragment],
        pageWidth: CGFloat
    ) -> (left: [PDFTextFragment], right: [PDFTextFragment])? {
        guard fragments.count >= 8 else { return nil }
        let left = fragments.filter { $0.box.maxX <= pageWidth * 0.53 }
        let right = fragments.filter { $0.box.minX >= pageWidth * 0.47 }
        guard left.count + right.count == fragments.count else { return nil }
        guard left.count >= max(3, fragments.count / 4),
              right.count >= max(3, fragments.count / 4),
              let leftMax = left.map(\.box.maxX).max(),
              let rightMin = right.map(\.box.minX).min(),
              leftMax < rightMin - pageWidth * 0.015 else { return nil }
        return (left, right)
    }

    private static func rowsText(_ fragments: [PDFTextFragment], tolerance: CGFloat) -> [String] {
        let sorted = fragments.sorted { $0.box.midY > $1.box.midY }
        var rows: [[PDFTextFragment]] = []

        for fragment in sorted {
            if let last = rows.last, let first = last.first,
               abs(first.box.midY - fragment.box.midY) < tolerance {
                rows[rows.count - 1].append(fragment)
            } else {
                rows.append([fragment])
            }
        }

        return rows.map { row in
            row.sorted { lhs, rhs in
                if abs(lhs.box.minX - rhs.box.minX) < 1 {
                    return lhs.box.midY > rhs.box.midY
                }
                return lhs.box.minX < rhs.box.minX
            }
            .map { $0.text.replacingOccurrences(of: "\n", with: " ") }
            .joined(separator: " ")
        }
    }

    private static func pdfTextFragments(page: PDFPage) -> [PDFTextFragment] {
        guard let selection = page.selection(for: page.bounds(for: .mediaBox)) else { return [] }
        return selection.selectionsByLine().compactMap { line in
            guard let text = line.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return PDFTextFragment(text: text, box: line.bounds(for: page))
        }
    }

    private static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func render(page: PDFPage, scale: CGFloat = 2.4) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let width = Int(bounds.width * scale)
        let height = Int(bounds.height * scale)
        guard width > 0, height > 0,
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }

    // MARK: - 文档

    private static func extractDocument(url: URL, name: String) throws -> String {
        let workingURL = try copyToTemporary(url: url)
        defer { try? FileManager.default.removeItem(at: workingURL.deletingLastPathComponent()) }

        let ext = url.pathExtension.lowercased()

        if ext == "docx", let text = DocxTextExtractor.extract(url: workingURL),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }

        if let text = readWithAttributedString(workingURL, ext: ext),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }

        return try textutilText(workingURL)
    }

    private static func copyToTemporary(url: URL) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuestionBankImport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: target)
        return target
    }

    private static func readWithAttributedString(_ url: URL, ext: String) -> String? {
        let type: NSAttributedString.DocumentType
        switch ext {
        case "docx":
            type = .officeOpenXML
        case "doc":
            type = .docFormat
        case "rtf":
            type = .rtf
        case "rtfd":
            type = .rtfd
        case "html", "htm":
            type = .html
        default:
            type = .plain
        }

        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: type,
            .characterEncoding: String.Encoding.utf8.rawValue
        ]
        return try? NSAttributedString(
            url: url,
            options: options,
            documentAttributes: nil
        ).string
    }

    private static func textutilText(_ url: URL) throws -> String {
        let output = url.deletingPathExtension().appendingPathExtension("txt")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        process.arguments = [
            "-convert", "txt",
            "-encoding", "UTF-8",
            "-output", output.path,
            url.path
        ]
        let errorPipe = Pipe()
        process.standardError = errorPipe

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0,
              let text = try? String(contentsOf: output, encoding: .utf8) else {
            let detail = String(
                data: errorPipe.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            ) ?? ""
            throw ImportError.cannotRead(url.lastPathComponent + (detail.isEmpty ? "" : "：\(detail)"))
        }
        return text
    }

    private static func readPlainText(_ url: URL, name: String) throws -> String {
        let data = try Data(contentsOf: url)
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if let text = NSString(data: data, encoding: gb18030) as String? {
            return text
        }
        throw ImportError.cannotRead(name)
    }
}

// MARK: - DOCX 解析

enum DocxTextExtractor {
    static func extract(url: URL) -> String? {
        guard let documentXML = unzipEntry(url, name: "word/document.xml") else { return nil }
        let numberingXML = unzipEntry(url, name: "word/numbering.xml")
        return parse(documentXML: documentXML, numberingXML: numberingXML)
    }

    static func parse(documentXML: Data, numberingXML: Data?) -> String? {
        let paragraphParser = DocxDocumentParser()
        let xmlParser = XMLParser(data: documentXML)
        xmlParser.delegate = paragraphParser
        guard xmlParser.parse() else { return nil }
        guard !paragraphParser.paragraphs.isEmpty else { return nil }

        var levels: [String: [Int: DocxNumberingParser.Level]] = [:]
        var numToAbstract: [String: String] = [:]
        if let numberingXML {
            let numberingParser = DocxNumberingParser()
            let parser = XMLParser(data: numberingXML)
            parser.delegate = numberingParser
            _ = parser.parse()
            levels = numberingParser.levels
            numToAbstract = numberingParser.numToAbstract
        }

        var counters: [String: [Int: Int]] = [:]
        var output: [String] = []

        for paragraph in paragraphParser.paragraphs {
            guard let numId = paragraph.numId, numId != "0",
                  let abstractId = numToAbstract[numId],
                  let levelDefinitions = levels[abstractId] else {
                output.append(paragraph.text)
                continue
            }

            let level = max(0, min(8, paragraph.ilvl))
            var counter = counters[numId] ?? [:]
            counter[level] = (counter[level] ?? ((levelDefinitions[level]?.start ?? 1) - 1)) + 1
            for deeper in (level + 1)...8 {
                counter[deeper] = nil
            }
            counters[numId] = counter

            let definition = levelDefinitions[level]
            if definition?.numFmt == "bullet" {
                output.append("• \(paragraph.text)")
                continue
            }

            var prefix = definition?.lvlText ?? "%\(level + 1)."
            for number in 1...9 {
                if let value = counter[number - 1], value > 0 {
                    let format = levelDefinitions[number - 1]?.numFmt ?? "decimal"
                    prefix = prefix.replacingOccurrences(
                        of: "%\(number)",
                        with: formattedNumber(value, format: format)
                    )
                }
            }
            prefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)

            let alreadyNumbered = paragraph.text.range(
                of: #"^\s*\d+\s*[.、．]"#,
                options: .regularExpression
            ) != nil
            if prefix.isEmpty || alreadyNumbered {
                output.append(paragraph.text)
            } else {
                output.append("\(prefix) \(paragraph.text)")
            }
        }

        return output.joined(separator: "\n")
    }

    private static func unzipEntry(_ url: URL, name: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, name]
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            return nil
        }

        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard !data.isEmpty else { return nil }
        return data
    }

    private static func formattedNumber(_ value: Int, format: String) -> String {
        switch format {
        case "lowerLetter":
            return letter(value).lowercased()
        case "upperLetter":
            return letter(value)
        case "lowerRoman":
            return roman(value).lowercased()
        case "upperRoman":
            return roman(value)
        case "chineseCounting", "chineseCountingThousand", "japaneseCounting":
            return chineseNumber(value)
        default:
            return "\(value)"
        }
    }

    private static func letter(_ value: Int) -> String {
        guard value > 0 else { return "" }
        let index = (value - 1) % 26
        let scalar = UnicodeScalar(UInt8(65 + index))
        return String(scalar)
    }

    private static func roman(_ value: Int) -> String {
        guard value > 0, value < 4000 else { return "\(value)" }
        let table: [(Int, String)] = [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"),
            (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
            (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
        ]
        var remaining = value
        var result = ""
        for (number, symbol) in table {
            while remaining >= number {
                result += symbol
                remaining -= number
            }
        }
        return result
    }

    private static func chineseNumber(_ value: Int) -> String {
        let digits = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        if value <= 0 { return "零" }
        if value < 10 { return digits[value] }
        if value == 10 { return "十" }
        if value < 20 { return "十" + digits[value - 10] }
        if value < 100 {
            let tens = value / 10
            let ones = value % 10
            return (tens > 1 ? digits[tens] : "") + "十" + (ones > 0 ? digits[ones] : "")
        }
        return "\(value)"
    }
}

private struct DocxParagraph {
    var text: String
    var numId: String?
    var ilvl: Int
}

private final class DocxDocumentParser: NSObject, XMLParserDelegate {
    var paragraphs: [DocxParagraph] = []

    private var inParagraph = false
    private var inNumberingProperties = false
    private var currentText = ""
    private var currentNumId: String?
    private var currentIlvl = 0

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch localName(elementName) {
        case "p":
            inParagraph = true
            currentText = ""
            currentNumId = nil
            currentIlvl = 0
        case "numPr":
            inNumberingProperties = true
        case "ilvl":
            if inNumberingProperties {
                currentIlvl = Int(attributeDict["w:val"] ?? attributeDict["val"] ?? "") ?? 0
            }
        case "numId":
            if inNumberingProperties {
                currentNumId = attributeDict["w:val"] ?? attributeDict["val"]
            }
        case "tab":
            if inParagraph {
                currentText += "\t"
            }
        case "br":
            if inParagraph {
                currentText += "\n"
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inParagraph {
            currentText += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch localName(elementName) {
        case "numPr":
            inNumberingProperties = false
        case "p":
            if inParagraph {
                let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    paragraphs.append(DocxParagraph(text: text, numId: currentNumId, ilvl: currentIlvl))
                }
                inParagraph = false
            }
        default:
            break
        }
    }

    private func localName(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init) ?? name
    }
}

private final class DocxNumberingParser: NSObject, XMLParserDelegate {
    struct Level {
        var numFmt = "decimal"
        var lvlText = "%1."
        var start = 1
    }

    var levels: [String: [Int: Level]] = [:]
    var numToAbstract: [String: String] = [:]

    private var currentAbstractId: String?
    private var currentLevelIndex: Int?
    private var currentLevel = Level()
    private var currentNumId: String?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch localName(elementName) {
        case "abstractNum":
            currentAbstractId = attributeDict["w:abstractNumId"] ?? attributeDict["abstractNumId"]
            if let id = currentAbstractId {
                levels[id] = [:]
            }
        case "lvl":
            currentLevelIndex = Int(attributeDict["w:ilvl"] ?? attributeDict["ilvl"] ?? "0") ?? 0
            currentLevel = Level()
        case "numFmt":
            if currentLevelIndex != nil {
                currentLevel.numFmt = attributeDict["w:val"] ?? attributeDict["val"] ?? "decimal"
            }
        case "lvlText":
            if currentLevelIndex != nil {
                currentLevel.lvlText = attributeDict["w:val"] ?? attributeDict["val"] ?? "%1."
            }
        case "start":
            if currentLevelIndex != nil {
                currentLevel.start = Int(attributeDict["w:val"] ?? attributeDict["val"] ?? "") ?? 1
            }
        case "num":
            currentNumId = attributeDict["w:numId"] ?? attributeDict["numId"]
        case "abstractNumId":
            if let numId = currentNumId,
               let abstractId = attributeDict["w:val"] ?? attributeDict["val"] {
                numToAbstract[numId] = abstractId
            }
        default:
            break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch localName(elementName) {
        case "lvl":
            if let abstractId = currentAbstractId, let index = currentLevelIndex {
                levels[abstractId, default: [:]][index] = currentLevel
            }
            currentLevelIndex = nil
        case "abstractNum":
            currentAbstractId = nil
        case "num":
            currentNumId = nil
        default:
            break
        }
    }

    private func localName(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init) ?? name
    }
}
