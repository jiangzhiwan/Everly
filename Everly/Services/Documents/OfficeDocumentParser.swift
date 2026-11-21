import Compression
import Foundation

/// Parses Office Open XML documents (docx/xlsx/pptx) into sourced text chunks.
/// The container is unzipped by `OOXMLZipArchive` and the XML members are read
/// with the system XMLParser. Extraction never executes embedded code or
/// macros: only text runs from the fixed logical parts are collected, with
/// every chunk carrying a stable source position for model citations.
actor OfficeDocumentParser: DocumentParsing {
    func parse(data: Data, metadata: DocumentAttachmentMetadata) async throws -> DocumentExtraction {
        try Task.checkCancellation()
        guard metadata.hasValidFilename else { throw DocumentParsingError.unsupportedFormat }
        guard !data.isEmpty else { throw DocumentParsingError.empty }
        guard data.count <= DocumentAttachmentLimits.maximumBytes else { throw DocumentParsingError.tooLarge }
        guard [.docx, .xlsx, .pptx].contains(metadata.format) else {
            throw DocumentParsingError.unsupportedFormat
        }

        let archive = try OOXMLZipArchive.parse(data)
        let built: (chunks: [DocumentTextChunk], units: Int)
        switch metadata.format {
        case .docx:
            built = try Self.extractDOCX(from: archive)
        case .xlsx:
            built = try Self.extractXLSX(from: archive)
        case .pptx:
            built = try Self.extractPPTX(from: archive)
        default:
            throw DocumentParsingError.unsupportedFormat
        }
        try Task.checkCancellation()
        guard built.chunks.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw DocumentParsingError.empty
        }

        var textBytes = 0
        for chunk in built.chunks {
            textBytes += chunk.text.utf8.count
            guard textBytes <= DocumentExtractionLimits.maximumTextBytes else {
                throw DocumentParsingError.textLimitExceeded
            }
        }

        return DocumentExtraction(
            attachmentID: metadata.id,
            version: DocumentExtractionLimits.version,
            format: metadata.format,
            encoding: "UTF-8",
            chunks: built.chunks,
            sourceUnitCount: built.units
        )
    }

    // MARK: - DOCX

    /// Body paragraphs merge into bounded chunks; one chunk per table row.
    private static func extractDOCX(from archive: OOXMLZipArchive) throws -> (chunks: [DocumentTextChunk], units: Int) {
        guard let member = archive.member(named: "word/document.xml") else {
            throw DocumentParsingError.invalidOOXML
        }
        let data = try archive.contents(of: member)
        let delegate = try XMLDocumentWalk.parse(data, delegate: DOCXDelegate())
        guard !delegate.limitExceeded else { throw DocumentParsingError.structureLimitExceeded }

        var chunks: [DocumentTextChunk] = []
        let paragraphs = delegate.paragraphs.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        var buffer = ""
        var firstParagraph = 0
        var lastParagraph = 0
        func flush() throws {
            guard !buffer.isEmpty else { return }
            guard chunks.count < DocumentExtractionLimits.maximumChunks else {
                throw DocumentParsingError.structureLimitExceeded
            }
            chunks.append(DocumentTextChunk(
                ordinal: chunks.count,
                position: .docxParagraph(start: firstParagraph, end: lastParagraph),
                text: buffer
            ))
            buffer = ""
        }
        // Paragraph indices count non-empty body paragraphs so citations stay stable.
        for (offset, paragraph) in paragraphs.enumerated() {
            try Task.checkCancellation()
            let number = offset + 1
            if !buffer.isEmpty {
                if buffer.count + 1 + paragraph.count > DocumentExtractionLimits.chunkCharacters {
                    try flush()
                } else {
                    buffer += "\n"
                }
            }
            if buffer.isEmpty { firstParagraph = number }
            lastParagraph = number
            var remaining = paragraph[...]
            repeat {
                let part = remaining.prefix(DocumentExtractionLimits.chunkCharacters - buffer.count)
                buffer += part
                remaining = remaining.dropFirst(part.count)
                if !remaining.isEmpty { try flush() }
            } while !remaining.isEmpty
        }
        try flush()

        for (rowOffset, cells) in delegate.tableRows.enumerated() {
            try Task.checkCancellation()
            let text = cells
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: " | ")
            guard !text.isEmpty else { continue }
            var remaining = text[...]
            repeat {
                guard chunks.count < DocumentExtractionLimits.maximumChunks else {
                    throw DocumentParsingError.structureLimitExceeded
                }
                let part = remaining.prefix(DocumentExtractionLimits.chunkCharacters)
                chunks.append(DocumentTextChunk(
                    ordinal: chunks.count,
                    position: .docxTable(row: rowOffset + 1),
                    text: String(part)
                ))
                remaining = remaining.dropFirst(part.count)
            } while !remaining.isEmpty
        }

        return (chunks, paragraphs.count + delegate.tableRows.count)
    }

    // MARK: - XLSX

    /// One chunk per non-empty row; cells keep their column labels so sparse
    /// sheets stay unambiguous. Sheets follow the workbook declaration order.
    private static func extractXLSX(from archive: OOXMLZipArchive) throws -> (chunks: [DocumentTextChunk], units: Int) {
        guard let workbookMember = archive.member(named: "xl/workbook.xml") else {
            throw DocumentParsingError.invalidOOXML
        }
        let workbookData = try archive.contents(of: workbookMember)
        let workbook = try XMLDocumentWalk.parse(workbookData, delegate: WorkbookDelegate())
        guard workbook.sheets.count <= DocumentExtractionLimits.maximumXLSXSheets else {
            throw DocumentParsingError.structureLimitExceeded
        }

        let relationships = try readRelationships(archive: archive, partPath: "xl/workbook.xml", required: false)

        var sharedStrings: [String] = []
        if let sharedMember = archive.member(named: "xl/sharedStrings.xml") {
            let sharedData = try archive.contents(of: sharedMember)
            let shared = try XMLDocumentWalk.parse(sharedData, delegate: SharedStringsDelegate())
            sharedStrings = shared.strings
        }

        var chunks: [DocumentTextChunk] = []
        var totalRows = 0
        for (sheetOffset, sheet) in workbook.sheets.enumerated() {
            try Task.checkCancellation()
            let memberPath = resolveTarget(sheet.relationshipID, in: relationships, base: "xl/")
            guard let path = memberPath, let member = archive.member(named: path) else {
                throw DocumentParsingError.invalidOOXML
            }
            let sheetData = try archive.contents(of: member)
            let worksheet = try XMLDocumentWalk.parse(sheetData, delegate: WorksheetDelegate(sharedStrings: sharedStrings))
            guard !worksheet.limitExceeded else { throw DocumentParsingError.structureLimitExceeded }

            for (rowOffset, row) in worksheet.rows.enumerated() {
                let cells = row.cells.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                guard !cells.isEmpty else { continue }
                let text = cells
                    .map { "[Column \($0.column)]\n\($0.value)" }
                    .joined(separator: "\n")
                var remaining = text[...]
                repeat {
                    try Task.checkCancellation()
                    guard chunks.count < DocumentExtractionLimits.maximumChunks else {
                        throw DocumentParsingError.structureLimitExceeded
                    }
                    let part = remaining.prefix(DocumentExtractionLimits.chunkCharacters)
                    chunks.append(DocumentTextChunk(
                        ordinal: chunks.count,
                        position: .xlsx(sheet: sheetOffset + 1, sheetName: sheet.name, row: rowOffset + 1),
                        text: String(part)
                    ))
                    remaining = remaining.dropFirst(part.count)
                } while !remaining.isEmpty
            }
            totalRows += worksheet.rows.count
        }
        return (chunks, totalRows)
    }

    // MARK: - PPTX

    /// Slides follow the presentation declaration order; one chunk per slide.
    private static func extractPPTX(from archive: OOXMLZipArchive) throws -> (chunks: [DocumentTextChunk], units: Int) {
        guard let presentationMember = archive.member(named: "ppt/presentation.xml") else {
            throw DocumentParsingError.invalidOOXML
        }
        let presentationData = try archive.contents(of: presentationMember)
        let presentation = try XMLDocumentWalk.parse(presentationData, delegate: PresentationDelegate())
        guard presentation.slideRelationshipIDs.count <= DocumentExtractionLimits.maximumOfficeSlides else {
            throw DocumentParsingError.structureLimitExceeded
        }

        let relationships = try readRelationships(archive: archive, partPath: "ppt/presentation.xml", required: true)

        var chunks: [DocumentTextChunk] = []
        for (slideOffset, relationshipID) in presentation.slideRelationshipIDs.enumerated() {
            try Task.checkCancellation()
            let memberPath = resolveTarget(relationshipID, in: relationships, base: "ppt/")
            guard let path = memberPath, let member = archive.member(named: path) else {
                throw DocumentParsingError.invalidOOXML
            }
            let slideData = try archive.contents(of: member)
            let slide = try XMLDocumentWalk.parse(slideData, delegate: SlideDelegate())
            guard !slide.limitExceeded else { throw DocumentParsingError.structureLimitExceeded }

            let text = slide.paragraphs
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            guard !text.isEmpty else { continue }
            var remaining = text[...]
            repeat {
                guard chunks.count < DocumentExtractionLimits.maximumChunks else {
                    throw DocumentParsingError.structureLimitExceeded
                }
                let part = remaining.prefix(DocumentExtractionLimits.chunkCharacters)
                chunks.append(DocumentTextChunk(
                    ordinal: chunks.count,
                    position: .pptxSlide(slide: slideOffset + 1),
                    text: String(part)
                ))
                remaining = remaining.dropFirst(part.count)
            } while !remaining.isEmpty
        }
        return (chunks, presentation.slideRelationshipIDs.count)
    }

    // MARK: - Relationship targets

    private static func readRelationships(
        archive: OOXMLZipArchive, partPath: String, required: Bool
    ) throws -> [String: String] {
        let directory = (partPath as NSString).deletingLastPathComponent
        let relsPath = "\(directory)/_rels/\((partPath as NSString).lastPathComponent).rels"
        guard let member = archive.member(named: relsPath) else {
            if required { throw DocumentParsingError.invalidOOXML }
            return [:]
        }
        let data = try archive.contents(of: member)
        let walk = try XMLDocumentWalk.parse(data, delegate: RelationshipsDelegate())
        return walk.targets
    }

    /// Resolves an OPC relationship target ("worksheets/sheet1.xml",
    /// "../slides/slide1.xml" or "/xl/...") against the part base directory.
    /// Returns a normalized member path without a leading slash.
    private static func resolveTarget(
        _ relationshipID: String, in relationships: [String: String], base: String
    ) -> String? {
        guard let target = relationships[relationshipID] else { return nil }
        let combined = target.hasPrefix("/") ? String(target.dropFirst()) : base + target
        var resolved: [String] = []
        for component in combined.split(separator: "/") {
            if component == ".." {
                guard !resolved.isEmpty else { return nil }
                resolved.removeLast()
            } else if component != "." {
                resolved.append(String(component))
            }
        }
        return resolved.isEmpty ? nil : resolved.joined(separator: "/")
    }
}

// MARK: - XML walking helpers

/// Runs one XMLParser pass and converts parser failures into typed errors.
private enum XMLDocumentWalk {
    static func parse<T: NSObject & XMLParserDelegate>(_ data: Data, delegate: T) throws -> T {
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldReportNamespacePrefixes = true
        guard parser.parse(), parser.parserError == nil else {
            throw DocumentParsingError.invalidOOXML
        }
        return delegate
    }
}

/// Shared local-name helper: OOXML prefixes are conventional but not contractual.
private func ooxmlLocalName(_ name: String) -> String {
    name.split(separator: ":", omittingEmptySubsequences: false).last.map(String.init) ?? name
}

// MARK: - DOCX delegate

private final class DOCXDelegate: NSObject, XMLParserDelegate {
    private(set) var paragraphs: [String] = []
    private(set) var tableRows: [[String]] = []
    private(set) var limitExceeded = false

    private var stack: [String] = []
    private var tableDepth = 0
    private var buffer = ""
    private var cells: [String] = []

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        let local = ooxmlLocalName(elementName)
        stack.append(local)
        switch local {
        case "tbl":
            tableDepth += 1
        case "tr" where tableDepth == 1:
            cells = []
        case "tc" where tableDepth == 1:
            buffer = ""
        case "p" where tableDepth == 0:
            buffer = ""
        case "p" where tableDepth == 1 && !buffer.isEmpty:
            buffer += "\n"
        case "br" where tableDepth == 0:
            buffer += "\n"
        case "tab" where tableDepth == 0:
            buffer += "\t"
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        // Only text runs are content; field instructions and tracked deletions stay out.
        guard let current = stack.last, current == "t" else { return }
        buffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = ooxmlLocalName(elementName)
        switch local {
        case "p" where tableDepth == 0:
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                if paragraphs.count >= DocumentExtractionLimits.maximumCSVRows { limitExceeded = true }
                else { paragraphs.append(text) }
            }
            buffer = ""
        case "p" where tableDepth == 1:
            // Paragraph ends inside a cell keep the newline separation already added.
            break
        case "tc" where tableDepth == 1:
            cells.append(buffer)
            buffer = ""
        case "tr" where tableDepth == 1:
            if cells.count > DocumentExtractionLimits.maximumCSVColumns
                || tableRows.count >= DocumentExtractionLimits.maximumCSVRows {
                limitExceeded = true
            } else {
                tableRows.append(cells)
            }
            cells = []
        case "tbl":
            tableDepth = max(0, tableDepth - 1)
        default:
            break
        }
        if !stack.isEmpty { stack.removeLast() }
    }
}

// MARK: - XLSX delegates

private final class WorkbookDelegate: NSObject, XMLParserDelegate {
    struct Sheet {
        let name: String
        let relationshipID: String
    }

    private(set) var sheets: [Sheet] = []

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        guard ooxmlLocalName(elementName) == "sheet" else { return }
        let relationshipID = attributeDict.first {
            ooxmlLocalName($0.key) == "id" && $0.key.contains(":")
        }?.value ?? attributeDict["id"] ?? ""
        sheets.append(Sheet(name: attributeDict["name"] ?? "", relationshipID: relationshipID))
    }
}

private final class RelationshipsDelegate: NSObject, XMLParserDelegate {
    private(set) var targets: [String: String] = [:]

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        guard ooxmlLocalName(elementName) == "Relationship" else { return }
        guard attributeDict["TargetMode"] != "External",
              let id = attributeDict["Id"],
              let target = attributeDict["Target"] else { return }
        targets[id] = target
    }
}

private final class SharedStringsDelegate: NSObject, XMLParserDelegate {
    private(set) var strings: [String] = []

    private var buffer = ""
    private var insideItem = false
    private var phoneticDepth = 0
    private var isCapturingText = false

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        let local = ooxmlLocalName(elementName)
        if local == "si" {
            insideItem = true
            buffer = ""
        } else if local == "rPh" {
            // Phonetic readings duplicate pronunciation text, not cell content.
            phoneticDepth += 1
        }
        isCapturingText = local == "t" && insideItem && phoneticDepth == 0
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard isCapturingText else { return }
        buffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = ooxmlLocalName(elementName)
        isCapturingText = false
        if local == "rPh" {
            phoneticDepth = max(0, phoneticDepth - 1)
        } else if local == "si" {
            strings.append(buffer)
            buffer = ""
            insideItem = false
        }
    }
}

private final class WorksheetDelegate: NSObject, XMLParserDelegate {
    struct Cell {
        let column: Int
        let value: String
    }

    struct Row {
        let cells: [Cell]
    }

    private(set) var rows: [Row] = []
    private(set) var limitExceeded = false

    private let sharedStrings: [String]
    private var stack: [String] = []
    private var cellType = ""
    private var cellReference = ""
    private var valueBuffer = ""
    private var inlineBuffer = ""
    private var rowCells: [Cell] = []
    private var sequentialColumn = 0
    private var isCapturingValue = false

    init(sharedStrings: [String]) {
        self.sharedStrings = sharedStrings
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        let local = ooxmlLocalName(elementName)
        stack.append(local)
        switch local {
        case "row":
            rowCells = []
            sequentialColumn = 0
        case "c":
            cellType = attributeDict["t"] ?? "n"
            cellReference = attributeDict["r"] ?? ""
            valueBuffer = ""
            inlineBuffer = ""
            sequentialColumn += 1
        case "v", "t":
            isCapturingValue = stack.contains("c")
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard isCapturingValue, let current = stack.last, current == "v" || current == "t" else { return }
        if current == "v" { valueBuffer += string } else { inlineBuffer += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = ooxmlLocalName(elementName)
        isCapturingValue = false
        switch local {
        case "c":
            let column = Self.columnIndex(from: cellReference) ?? sequentialColumn
            let value = resolvedValue
            if column > DocumentExtractionLimits.maximumCSVColumns
                || value.utf8.count > DocumentExtractionLimits.maximumCSVCellCharacters {
                limitExceeded = true
            } else {
                rowCells.append(Cell(column: column, value: value))
            }
        case "row":
            if rows.count >= DocumentExtractionLimits.maximumCSVRows { limitExceeded = true }
            else { rows.append(Row(cells: rowCells)) }
            rowCells = []
        default:
            break
        }
        if !stack.isEmpty { stack.removeLast() }
    }

    private var resolvedValue: String {
        switch cellType {
        case "s":
            guard let index = Int(valueBuffer.trimmingCharacters(in: .whitespacesAndNewlines)),
                  sharedStrings.indices.contains(index) else { return "" }
            return sharedStrings[index]
        case "inlineStr":
            return inlineBuffer
        case "b":
            return valueBuffer.trimmingCharacters(in: .whitespacesAndNewlines) == "1" ? "TRUE" : "FALSE"
        default:
            return valueBuffer
        }
    }

    /// "A1" -> 1, "AB12" -> 28; nil when the reference is absent or malformed.
    private static func columnIndex(from reference: String) -> Int? {
        let letters = reference.prefix(while: { $0.isLetter })
        guard !letters.isEmpty, letters.count <= 3 else { return nil }
        var index = 0
        for letter in letters.uppercased().unicodeScalars {
            guard letter.value >= 65, letter.value <= 90 else { return nil }
            index = index * 26 + Int(letter.value - 65) + 1
        }
        return index
    }
}

// MARK: - PPTX delegates

private final class PresentationDelegate: NSObject, XMLParserDelegate {
    private(set) var slideRelationshipIDs: [String] = []

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        guard ooxmlLocalName(elementName) == "sldId" else { return }
        let relationshipID = attributeDict.first {
            ooxmlLocalName($0.key) == "id" && $0.key.contains(":")
        }?.value ?? attributeDict["id"] ?? ""
        guard !relationshipID.isEmpty else { return }
        slideRelationshipIDs.append(relationshipID)
    }
}

private final class SlideDelegate: NSObject, XMLParserDelegate {
    private(set) var paragraphs: [String] = []
    private(set) var limitExceeded = false

    private var buffer = ""
    private var isCapturingText = false

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        let local = ooxmlLocalName(elementName)
        isCapturingText = local == "t"
        if local == "p" { buffer = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard isCapturingText else { return }
        buffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = ooxmlLocalName(elementName)
        isCapturingText = false
        if local == "p" {
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                if paragraphs.count >= DocumentExtractionLimits.maximumCSVRows { limitExceeded = true }
                else { paragraphs.append(text) }
            }
            buffer = ""
        }
    }
}
