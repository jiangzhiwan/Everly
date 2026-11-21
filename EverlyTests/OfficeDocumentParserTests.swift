import Foundation
import XCTest
@testable import Everly

final class OfficeDocumentParserTests: XCTestCase {
    private let parser = OfficeDocumentParser()

    private func metadata(_ filename: String, format: DocumentFormat) -> DocumentAttachmentMetadata {
        DocumentAttachmentMetadata(
            attachmentID: "office-\(format.rawValue)", originalFilename: filename,
            format: format, importedAt: .now
        )
    }

    private func xml(_ body: String) -> Data {
        Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n\(body)".utf8)
    }

    // MARK: - DOCX

    func testDOCXExtractsParagraphsAndTableRowsWithSourcePositions() async throws {
        let document = xml(
            "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>" +
            "<w:p><w:r><w:t>季度总结</w:t></w:r></w:p>" +
            "<w:p><w:r><w:instrText>PAGE \\* MERGEFORMAT</w:instrText></w:r><w:r><w:t>第二段</w:t></w:r>" +
            "<w:r><w:br/><w:t>换行内容</w:t></w:r></w:p>" +
            "<w:tbl>" +
            "<w:tr><w:tc><w:p><w:r><w:t>名称</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>数量</w:t></w:r></w:p></w:tc></w:tr>" +
            "<w:tr><w:tc><w:p><w:r><w:t>笔记本</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>3</w:t></w:r></w:p></w:tc></w:tr>" +
            "</w:tbl></w:body></w:document>"
        )
        let archive = OfficeZipFixture.archive([
            ZipEntry(name: "[Content_Types].xml", data: Data("<Types/>".utf8)),
            ZipEntry(name: "word/document.xml", data: document, compress: true)
        ])

        let extraction = try await parser.parse(data: archive, metadata: metadata("summary.docx", format: .docx))

        XCTAssertEqual(extraction.format, .docx)
        XCTAssertEqual(extraction.encoding, "UTF-8")
        XCTAssertEqual(extraction.sourceUnitCount, 4)
        let positions = extraction.chunks.map(\.position)
        XCTAssertEqual(positions.first, .docxParagraph(start: 1, end: 2))
        XCTAssertTrue(extraction.chunks.contains { $0.text == "季度总结\n第二段\n换行内容" })
        // Field instructions are structure, never content.
        XCTAssertFalse(extraction.chunks.contains { $0.text.contains("MERGEFORMAT") })
        XCTAssertTrue(extraction.chunks.contains {
            $0.position == .docxTable(row: 1) && $0.text == "名称 | 数量"
        })
        XCTAssertTrue(extraction.chunks.contains {
            $0.position == .docxTable(row: 2) && $0.text == "笔记本 | 3"
        })
        XCTAssertEqual(extraction.chunks.map(\.ordinal), Array(extraction.chunks.indices))
    }

    func testDOCXWithoutBodyPartFailsAsInvalidOOXML() async throws {
        let archive = OfficeZipFixture.archive([
            ZipEntry(name: "[Content_Types].xml", data: Data("<Types/>".utf8))
        ])
        do {
            _ = try await parser.parse(data: archive, metadata: metadata("empty.docx", format: .docx))
            XCTFail("Expected a missing body part to fail")
        } catch {
            XCTAssertEqual(error as? DocumentParsingError, .invalidOOXML)
        }
    }

    // MARK: - XLSX

    func testXLSXExtractsWorkbookOrderSharedStringsAndSparseRows() async throws {
        let workbook = xml(
            "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" " +
            "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">" +
            "<sheets><sheet name=\"预算\" sheetId=\"1\" r:id=\"rId1\"/><sheet name=\"Notes\" sheetId=\"2\" r:id=\"rId2\"/></sheets></workbook>"
        )
        let relationships = xml(
            "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" +
            "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/>" +
            "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet2.xml\"/>" +
            "</Relationships>"
        )
        let shared = xml(
            "<sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">" +
            "<si><t>苹果</t></si>" +
            "<si><r><t>富文本</t></r><r><t>拼接</t></r></si>" +
            "</sst>"
        )
        let sheet1 = xml(
            "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>" +
            "<row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"s\"><v>1</v></c></row>" +
            "<row r=\"2\"><c r=\"A2\"><v>12.5</v></c><c r=\"C2\" t=\"inlineStr\"><is><t>备注</t></is></c></row>" +
            "<row r=\"3\"></row>" +
            "</sheetData></worksheet>"
        )
        let sheet2 = xml(
            "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>" +
            "<row r=\"1\"><c r=\"A1\" t=\"b\"><v>1</v></c></row>" +
            "</sheetData></worksheet>"
        )
        let archive = OfficeZipFixture.archive([
            ZipEntry(name: "xl/workbook.xml", data: workbook),
            ZipEntry(name: "xl/_rels/workbook.xml.rels", data: relationships),
            ZipEntry(name: "xl/sharedStrings.xml", data: shared),
            ZipEntry(name: "xl/worksheets/sheet1.xml", data: sheet1),
            ZipEntry(name: "xl/worksheets/sheet2.xml", data: sheet2)
        ])

        let extraction = try await parser.parse(data: archive, metadata: metadata("budget.xlsx", format: .xlsx))

        XCTAssertEqual(extraction.sourceUnitCount, 4)
        let rowTexts = extraction.chunks.map { chunk -> String in
            guard case .xlsx(_, _, let row) = chunk.position else { return "" }
            return "\(row):\(chunk.text)"
        }
        XCTAssertTrue(rowTexts.contains { $0.hasPrefix("1:") && $0.contains("苹果") && $0.contains("富文本拼接") })
        XCTAssertTrue(rowTexts.contains { $0.hasPrefix("2:") && $0.contains("[Column 1]") && $0.contains("12.5") && $0.contains("[Column 3]") && $0.contains("备注") })
        XCTAssertTrue(rowTexts.contains { $0.contains("TRUE") })
        // Empty rows produce no chunks; sheet names land in the positions.
        XCTAssertEqual(extraction.chunks.count, 3)
        guard case .xlsx(1, "预算", _)? = extraction.chunks.first?.position else {
            XCTFail("Expected the first chunk to cite sheet 1 预算")
            return
        }
        XCTAssertTrue(extraction.chunks.contains {
            if case .xlsx(2, "Notes", _) = $0.position { return true }
            return false
        })
    }

    func testXLSXWithMissingWorksheetPartFailsAsInvalidOOXML() async throws {
        let workbook = xml(
            "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" " +
            "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">" +
            "<sheets><sheet name=\"A\" sheetId=\"1\" r:id=\"rId9\"/></sheets></workbook>"
        )
        let archive = OfficeZipFixture.archive([ZipEntry(name: "xl/workbook.xml", data: workbook)])
        do {
            _ = try await parser.parse(data: archive, metadata: metadata("broken.xlsx", format: .xlsx))
            XCTFail("Expected a dangling sheet relationship to fail")
        } catch {
            XCTAssertEqual(error as? DocumentParsingError, .invalidOOXML)
        }
    }

    // MARK: - PPTX

    func testPPTXFollowsPresentationSlideOrderNotFileNames() async throws {
        let presentation = xml(
            "<p:presentation xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" " +
            "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">" +
            "<p:sldIdLst><p:sldId id=\"256\" r:id=\"rId2\"/><p:sldId id=\"257\" r:id=\"rId1\"/></p:sldIdLst></p:presentation>"
        )
        let relationships = xml(
            "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" +
            "<Relationship Id=\"rId1\" Target=\"slides/slide1.xml\"/>" +
            "<Relationship Id=\"rId2\" Target=\"slides/slide2.xml\"/>" +
            "</Relationships>"
        )
        let slide1 = xml(
            "<p:sld xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" " +
            "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\">" +
            "<p:cSld><p:txBody><a:p><a:r><a:t>文件名在前</a:t></a:r></a:p>" +
            "<a:p><a:r><a:t>要点列表</a:t></a:r></a:p></p:txBody></p:cSld></p:sld>"
        )
        let slide2 = xml(
            "<p:sld xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" " +
            "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\">" +
            "<p:cSld><p:txBody><a:p><a:r><a:t>声明顺序第一页</a:t></a:r></a:p></p:txBody></p:cSld></p:sld>"
        )
        let archive = OfficeZipFixture.archive([
            ZipEntry(name: "ppt/presentation.xml", data: presentation),
            ZipEntry(name: "ppt/_rels/presentation.xml.rels", data: relationships),
            ZipEntry(name: "ppt/slides/slide1.xml", data: slide1),
            ZipEntry(name: "ppt/slides/slide2.xml", data: slide2)
        ])

        let extraction = try await parser.parse(data: archive, metadata: metadata("deck.pptx", format: .pptx))

        XCTAssertEqual(extraction.sourceUnitCount, 2)
        XCTAssertEqual(extraction.chunks.count, 2)
        XCTAssertEqual(extraction.chunks[0].position, .pptxSlide(slide: 1))
        XCTAssertEqual(extraction.chunks[0].text, "声明顺序第一页")
        XCTAssertEqual(extraction.chunks[1].position, .pptxSlide(slide: 2))
        XCTAssertEqual(extraction.chunks[1].text, "文件名在前\n要点列表")
    }

    // MARK: - Archive safety

    func testRejectsTraversalEncryptedOversizedAndCorruptArchives() async throws {
        let document = xml(
            "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">" +
            "<w:body><w:p><w:r><w:t>正文</w:t></w:r></w:p></w:body></w:document>"
        )
        let traversal = OfficeZipFixture.archive([
            ZipEntry(name: "../evil.xml", data: document)
        ])
        let encrypted = OfficeZipFixture.archive([
            ZipEntry(name: "word/document.xml", data: document, encrypted: true)
        ])
        let oversized = OfficeZipFixture.archive([
            ZipEntry(name: "word/document.xml", data: document, overrideUncompressedSize: 64 * 1_024 * 1_024)
        ])
        let corrupt = Data("definitely not a zip archive".utf8)

        for (name, data) in [("traversal", traversal), ("encrypted", encrypted), ("oversized", oversized), ("corrupt", corrupt)] {
            do {
                _ = try await parser.parse(data: data, metadata: metadata("attack.docx", format: .docx))
                XCTFail("Expected the \(name) archive to be rejected")
            } catch let error as DocumentParsingError {
                XCTAssertTrue([.invalidOOXML, .structureLimitExceeded].contains(error), name)
            }
        }
    }

    func testSlidesBeyondLimitFailWithStructureError() async throws {
        let slideBody = xml(
            "<p:sld xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" " +
            "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\">" +
            "<p:cSld><p:txBody><a:p><a:r><a:t>页</a:t></a:r></a:p></p:txBody></p:cSld></p:sld>"
        )
        let slideCount = DocumentExtractionLimits.maximumOfficeSlides + 1
        var slideIDs = ""
        var relEntries = ""
        var entries = [ZipEntry]()
        for index in 1...slideCount {
            slideIDs += "<p:sldId id=\"\(256 + index)\" r:id=\"rId\(index)\"/>"
            relEntries += "<Relationship Id=\"rId\(index)\" Target=\"slides/slide\(index).xml\"/>"
            entries.append(ZipEntry(name: "ppt/slides/slide\(index).xml", data: slideBody))
        }
        entries.append(ZipEntry(name: "ppt/presentation.xml", data: xml(
            "<p:presentation xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" " +
            "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">" +
            "<p:sldIdLst>\(slideIDs)</p:sldIdLst></p:presentation>"
        )))
        entries.append(ZipEntry(name: "ppt/_rels/presentation.xml.rels", data: xml(
            "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(relEntries)</Relationships>"
        )))

        let archive = OfficeZipFixture.archive(entries)
        do {
            _ = try await parser.parse(data: archive, metadata: metadata("huge.pptx", format: .pptx))
            XCTFail("Expected the slide cap to reject the deck")
        } catch {
            XCTAssertEqual(error as? DocumentParsingError, .structureLimitExceeded)
        }
    }

    // MARK: - Import integration

    func testImportGatewayAcceptsOfficeContentAndRejectsLegacyAndMismatchedFiles() async throws {
        let document = xml(
            "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">" +
            "<w:body><w:p><w:r><w:t>导入验证正文</w:t></w:r></w:p></w:body></w:document>"
        )
        let docx = OfficeZipFixture.archive([
            ZipEntry(name: "word/document.xml", data: document, compress: true)
        ])
        let importService = DocumentImportService()

        XCTAssertTrue(importService.supportedTypes().contains {
            $0.preferredFilenameExtension == "docx" || $0.identifier == "com.microsoft.word.docx"
        })

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let docxURL = root.appendingPathComponent("verified.docx")
        try docx.write(to: docxURL)
        let pending = try await importService.prepareDocument(at: docxURL)
        XCTAssertEqual(pending.format, .docx)
        let extraction = try await importService.parse(pending, attachmentID: "import-office")
        XCTAssertEqual(extraction.format, .docx)
        XCTAssertTrue(extraction.chunks.contains { $0.text == "导入验证正文" })

        for (name, bytes) in [
            ("legacy.doc", Data("old binary word".utf8)),
            ("legacy.xls", Data("old binary sheet".utf8)),
            ("generic.zip", docx), // a plain archive keeps the .zip rejection
            ("mismatch.docx", Data("plain text pretending to be office".utf8))
        ] {
            let url = root.appendingPathComponent(name)
            try bytes.write(to: url)
            do {
                _ = try await importService.prepareDocument(at: url)
                XCTFail("Expected \(name) to be rejected")
            } catch {
                XCTAssertEqual(error as? DocumentImportError, .unsupportedFormat, name)
            }
        }
    }
}
