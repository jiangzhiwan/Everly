import Foundation

/// A strict comma-separated state machine. Quoted cells may contain commas, quotes and line breaks.
enum CSVDocumentExtractor {
    private enum State { case start, plain, quoted, closed }

    static func extract(_ text: String) throws -> (chunks: [DocumentTextChunk], units: Int) {
        var state = State.start
        var cell = ""
        var cells: [String] = []
        var chunks: [DocumentTextChunk] = []
        var row = 1
        var rowHasInput = false
        var skipLF = false
        var scalarsProcessed = 0
        var cellScalarCount = 0
        var hasContent = false

        func finishCell() throws {
            guard cells.count < DocumentExtractionLimits.maximumCSVColumns else {
                throw DocumentParsingError.structureLimitExceeded
            }
            cells.append(cell)
            if !cell.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { hasContent = true }
            cell = ""
            cellScalarCount = 0
            state = .start
        }

        func finishRow() throws {
            guard row <= DocumentExtractionLimits.maximumCSVRows else {
                throw DocumentParsingError.structureLimitExceeded
            }
            try finishCell()
            var buffer = ""
            var firstColumn = 1
            var lastColumn = 1
            func flush() throws {
                guard !buffer.isEmpty else { return }
                guard chunks.count < DocumentExtractionLimits.maximumChunks else {
                    throw DocumentParsingError.structureLimitExceeded
                }
                chunks.append(DocumentTextChunk(
                    ordinal: chunks.count,
                    position: .csv(row: row, startColumn: firstColumn, endColumn: lastColumn), text: buffer
                ))
                buffer = ""
            }
            // Column labels disambiguate empty cells and quoted line breaks without dropping data.
            for (columnOffset, value) in cells.enumerated() {
                let column = columnOffset + 1
                var remainder = "[Column \(column)]\n\(value)"[...]
                if !buffer.isEmpty {
                    if buffer.count + 1 + remainder.count > DocumentExtractionLimits.chunkCharacters {
                        try flush()
                    } else { buffer += "\n" }
                }
                repeat {
                    if buffer.isEmpty { firstColumn = column }
                    lastColumn = column
                    let part = remainder.prefix(DocumentExtractionLimits.chunkCharacters - buffer.count)
                    buffer += part
                    remainder = remainder.dropFirst(part.count)
                    if !remainder.isEmpty { try flush() }
                } while !remainder.isEmpty
            }
            try flush()
            cells = []
            row += 1
            rowHasInput = false
        }

        for scalar in text.unicodeScalars {
            scalarsProcessed += 1
            if scalarsProcessed % 1_024 == 0 { try Task.checkCancellation() }
            if skipLF {
                skipLF = false
                if scalar == "\n" { continue }
            }
            if state == .quoted {
                if scalar == "\"" { state = .closed }
                else { cell.unicodeScalars.append(scalar); cellScalarCount += 1 }
            } else if scalar == "," {
                try finishCell()
                rowHasInput = true
            } else if scalar == "\r" || scalar == "\n" {
                try finishRow()
                skipLF = scalar == "\r"
            } else if scalar == "\"" {
                switch state {
                case .start: state = .quoted
                case .closed: cell.append("\""); cellScalarCount += 1; state = .quoted
                default: throw DocumentParsingError.malformedCSV
                }
                rowHasInput = true
            } else {
                guard state != .closed else { throw DocumentParsingError.malformedCSV }
                cell.unicodeScalars.append(scalar)
                cellScalarCount += 1
                state = .plain
                rowHasInput = true
            }
            guard cellScalarCount <= DocumentExtractionLimits.maximumCSVCellCharacters else {
                throw DocumentParsingError.structureLimitExceeded
            }
        }
        guard state != .quoted else { throw DocumentParsingError.malformedCSV }
        if rowHasInput || !cells.isEmpty || !cell.isEmpty { try finishRow() }
        guard hasContent else {
            throw DocumentParsingError.empty
        }
        try Task.checkCancellation()
        return (chunks, row - 1)
    }
}
