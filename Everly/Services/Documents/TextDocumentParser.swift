import Foundation

protocol DocumentParsing: Sendable {
    /// Parses untrusted bytes off the UI actor; errors never contain source content.
    func parse(data: Data, metadata: DocumentAttachmentMetadata) async throws -> DocumentExtraction
    /// PDF-only continuation window; parsers without OCR windows ignore the hint.
    func parse(
        data: Data, metadata: DocumentAttachmentMetadata, startingOCRAt firstOCRPage: Int,
        reportProgress: DocumentProgressReporter?
    ) async throws -> DocumentExtraction
}

extension DocumentParsing {
    func parse(
        data: Data, metadata: DocumentAttachmentMetadata, startingOCRAt firstOCRPage: Int,
        reportProgress: DocumentProgressReporter?
    ) async throws -> DocumentExtraction {
        try await parse(data: data, metadata: metadata)
    }
}

/// One bounded parse at a time. This service performs no persistence or provider requests.
actor TextDocumentParser: DocumentParsing {
    func parse(data: Data, metadata: DocumentAttachmentMetadata) async throws -> DocumentExtraction {
        try Task.checkCancellation()
        guard metadata.hasValidFilename else { throw DocumentParsingError.unsupportedFormat }
        guard !data.isEmpty else { throw DocumentParsingError.empty }
        guard data.count <= DocumentAttachmentLimits.maximumBytes else { throw DocumentParsingError.tooLarge }
        guard [.plainText, .markdown, .json, .sourceText, .csv].contains(metadata.format) else {
            throw DocumentParsingError.unsupportedFormat
        }
        let decoded = try DocumentTextDecoder.decode(data)
        try Task.checkCancellation()
        guard !decoded.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DocumentParsingError.empty
        }
        if metadata.format == .json {
            do {
                _ = try JSONSerialization.jsonObject(with: Data(decoded.text.utf8), options: [.fragmentsAllowed])
            } catch { throw DocumentParsingError.invalidJSON }
        }
        let result: (chunks: [DocumentTextChunk], units: Int)
        if metadata.format == .csv {
            result = try CSVDocumentExtractor.extract(decoded.text)
        } else {
            result = try Self.lineChunks(decoded.text)
        }
        try Task.checkCancellation()
        return DocumentExtraction(
            attachmentID: metadata.id, version: DocumentExtractionLimits.version, format: metadata.format,
            encoding: decoded.encoding, chunks: result.chunks, sourceUnitCount: result.units
        )
    }

    private static func lineChunks(_ original: String) throws -> (chunks: [DocumentTextChunk], units: Int) {
        let text = original.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var chunks: [DocumentTextChunk] = []
        var buffer = ""
        var firstLine = 1
        var lastLine = 1
        var lineCount = 0
        func flush() throws {
            guard !buffer.isEmpty else { return }
            guard chunks.count < DocumentExtractionLimits.maximumChunks else {
                throw DocumentParsingError.structureLimitExceeded
            }
            chunks.append(DocumentTextChunk(
                ordinal: chunks.count, position: .lines(start: firstLine, end: lastLine), text: buffer
            ))
            buffer = ""
        }
        for (offset, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            try Task.checkCancellation()
            let lineNumber = offset + 1
            lineCount = lineNumber
            var remaining = line[...]
            if !buffer.isEmpty {
                if buffer.count + 1 + remaining.count > DocumentExtractionLimits.chunkCharacters {
                    try flush()
                } else {
                    buffer += "\n"
                }
            }
            repeat {
                if buffer.isEmpty { firstLine = lineNumber }
                lastLine = lineNumber
                let available = DocumentExtractionLimits.chunkCharacters - buffer.count
                let part = remaining.prefix(available)
                buffer += part
                remaining = remaining.dropFirst(part.count)
                if !remaining.isEmpty { try flush() }
            } while !remaining.isEmpty
        }
        try flush()
        guard chunks.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw DocumentParsingError.empty
        }
        return (chunks, lineCount)
    }
}

private enum DocumentTextDecoder {
    static func decode(_ data: Data) throws -> (text: String, encoding: String) {
        let signatures: [[UInt8]] = [
            [0x25, 0x50, 0x44, 0x46, 0x2D], [0x50, 0x4B, 0x03, 0x04],
            [0x89, 0x50, 0x4E, 0x47], [0xFF, 0xD8, 0xFF], [0x7F, 0x45, 0x4C, 0x46]
        ]
        guard !signatures.contains(where: { data.starts(with: $0) }) else { throw DocumentParsingError.binaryContent }
        let encoding: String.Encoding
        let label: String
        let skip: Int
        if data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            (encoding, label, skip) = (.utf32BigEndian, "UTF-32BE", 4)
        } else if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) {
            (encoding, label, skip) = (.utf32LittleEndian, "UTF-32LE", 4)
        } else if data.starts(with: [0xFE, 0xFF]) {
            (encoding, label, skip) = (.utf16BigEndian, "UTF-16BE", 2)
        } else if data.starts(with: [0xFF, 0xFE]) {
            (encoding, label, skip) = (.utf16LittleEndian, "UTF-16LE", 2)
        } else {
            encoding = .utf8
            label = "UTF-8"
            skip = data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        }
        let body = data.dropFirst(skip)
        guard let text = String(data: body, encoding: encoding),
              text.data(using: encoding) == body else { throw DocumentParsingError.invalidEncoding }
        guard text.utf8.count <= DocumentExtractionLimits.maximumTextBytes else {
            throw DocumentParsingError.textLimitExceeded
        }
        guard text.unicodeScalars.allSatisfy({ scalar in
            // Format characters such as ZWJ are valid text (for example, emoji sequences).
            let value = scalar.value
            return (value >= 32 && !(127...159).contains(value)) || [9, 10, 12, 13].contains(value)
        }) else { throw DocumentParsingError.binaryContent }
        return (text, label)
    }
}
