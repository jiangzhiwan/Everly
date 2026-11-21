import Compression
import Foundation

/// Shared OOXML fixture writer for tests: minimal single-disk ZIP archives
/// with stored and raw-DEFLATE entries plus injectable header fields, so
/// parser and live-provider tests exercise Office formats without binary
/// resources.
struct ZipEntry {
    let name: String
    let data: Data
    var compress: Bool = false
    var encrypted: Bool = false
    var overrideUncompressedSize: Int? = nil
}

enum OfficeZipFixture {
    static func archive(_ entries: [ZipEntry]) -> Data {
        var body = Data()
        var central = Data()
        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let payload: Data
            let method: UInt16
            if entry.compress, let deflated = deflate(entry.data), !deflated.isEmpty {
                payload = deflated
                method = 8
            } else {
                payload = entry.data
                method = 0
            }
            let localOffset = body.count
            body += little32(0x0403_4B50)
            body += little16(20)
            body += little16(entry.encrypted ? 1 : 0)
            body += little16(method)
            body += little16(0)
            body += little16(0x2200)
            body += little32(crc32(entry.data))
            body += little32(UInt32(payload.count))
            body += little32(UInt32(entry.overrideUncompressedSize ?? entry.data.count))
            body += little16(UInt16(nameData.count))
            body += little16(0)
            body += nameData
            body += payload

            central += little32(0x0201_4B50)
            central += little16(20)
            central += little16(20)
            central += little16(entry.encrypted ? 1 : 0)
            central += little16(method)
            central += little16(0)
            central += little16(0x2200)
            central += little32(crc32(entry.data))
            central += little32(UInt32(payload.count))
            central += little32(UInt32(entry.overrideUncompressedSize ?? entry.data.count))
            central += little16(UInt16(nameData.count))
            central += little16(0)
            central += little16(0)
            central += little16(0)
            central += little16(0)
            central += little32(0)
            central += little32(UInt32(localOffset))
            central += nameData
        }
        let directoryOffset = body.count
        body += central
        body += little32(0x0605_4B50)
        body += little16(0)
        body += little16(0)
        body += little16(UInt16(entries.count))
        body += little16(UInt16(entries.count))
        body += little32(UInt32(central.count))
        body += little32(UInt32(directoryOffset))
        body += little16(0)
        return body
    }

    /// DOCX with one plain paragraph per entry.
    static func docx(paragraphs: [String]) -> Data {
        let body = paragraphs
            .map { "<w:p><w:r><w:t>\(escaped($0))</w:t></w:r></w:p>" }
            .joined()
        let document = xml(
            "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">" +
            "<w:body>\(body)</w:body></w:document>"
        )
        return archive([
            ZipEntry(name: "[Content_Types].xml", data: Data("<Types/>".utf8)),
            ZipEntry(name: "word/document.xml", data: document, compress: true)
        ])
    }

    /// XLSX where numeric cells stay numeric and text cells use inline strings.
    static func xlsx(sheets: [(name: String, rows: [[String]])]) -> Data {
        var sheetNames = ""
        var relationships = ""
        var members = [ZipEntry]()
        for (sheetOffset, sheet) in sheets.enumerated() {
            let id = sheetOffset + 1
            sheetNames += "<sheet name=\"\(escaped(sheet.name))\" sheetId=\"\(id)\" r:id=\"rId\(id)\"/>"
            relationships += "<Relationship Id=\"rId\(id)\" " +
                "Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" " +
                "Target=\"worksheets/sheet\(id).xml\"/>"
            let rows = sheet.rows.enumerated().map { rowOffset, cells -> String in
                let rowNumber = rowOffset + 1
                let cellXML = cells.enumerated().map { columnOffset, value -> String in
                    let reference = "\(columnLetter(columnOffset))\(rowNumber)"
                    if let number = Double(value) {
                        return "<c r=\"\(reference)\"><v>\(value)</v></c>"
                    }
                    return "<c r=\"\(reference)\" t=\"inlineStr\"><is><t>\(escaped(value))</t></is></c>"
                }.joined()
                return "<row r=\"\(rowNumber)\">\(cellXML)</row>"
            }.joined()
            members.append(ZipEntry(name: "xl/worksheets/sheet\(id).xml", data: xml(
                "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">" +
                "<sheetData>\(rows)</sheetData></worksheet>"
            )))
        }
        members.append(ZipEntry(name: "xl/workbook.xml", data: xml(
            "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" " +
            "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">" +
            "<sheets>\(sheetNames)</sheets></workbook>"
        )))
        members.append(ZipEntry(name: "xl/_rels/workbook.xml.rels", data: xml(
            "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" +
            "\(relationships)</Relationships>"
        )))
        return archive(members)
    }

    /// PPTX with one paragraph list per slide, in presentation order.
    static func pptx(slides: [[String]]) -> Data {
        var slideIDs = ""
        var relationships = ""
        var members = [ZipEntry]()
        for (slideOffset, paragraphs) in slides.enumerated() {
            let id = slideOffset + 1
            slideIDs += "<p:sldId id=\"\(255 + id)\" r:id=\"rId\(id)\"/>"
            relationships += "<Relationship Id=\"rId\(id)\" Target=\"slides/slide\(id).xml\"/>"
            let body = paragraphs
                .map { "<a:p><a:r><a:t>\(escaped($0))</a:t></a:r></a:p>" }
                .joined()
            members.append(ZipEntry(name: "ppt/slides/slide\(id).xml", data: xml(
                "<p:sld xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" " +
                "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\">" +
                "<p:cSld><p:txBody>\(body)</p:txBody></p:cSld></p:sld>"
            )))
        }
        members.append(ZipEntry(name: "ppt/presentation.xml", data: xml(
            "<p:presentation xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" " +
            "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">" +
            "<p:sldIdLst>\(slideIDs)</p:sldIdLst></p:presentation>"
        )))
        members.append(ZipEntry(name: "ppt/_rels/presentation.xml.rels", data: xml(
            "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" +
            "\(relationships)</Relationships>"
        )))
        return archive(members)
    }

    private static func xml(_ body: String) -> Data {
        Data("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n\(body)".utf8)
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func columnLetter(_ index: Int) -> String {
        var value = index
        var letters = ""
        repeat {
            letters.insert(Character(UnicodeScalar(65 + value % 26)!), at: letters.startIndex)
            value = value / 26 - 1
        } while value >= 0
        return letters
    }

    private static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count + 4_096
        var destination = Data(count: capacity)
        let written = data.withUnsafeBytes { sourceBuffer in
            destination.withUnsafeMutableBytes { destinationBuffer in
                compression_encode_buffer(
                    destinationBuffer.baseAddress!.assumingMemoryBound(to: UInt8.self), capacity,
                    sourceBuffer.baseAddress!.assumingMemoryBound(to: UInt8.self), data.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        guard written > 0 else { return nil }
        return destination.prefix(written)
    }

    private static func little16(_ value: UInt16) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private static func little32(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static let table: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var value = UInt32(index)
            for _ in 0..<8 {
                value = (value & 1) != 0 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
            }
            return value
        }
    }()
}
