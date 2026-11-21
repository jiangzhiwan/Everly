import Foundation
import NaturalLanguage

struct DocumentEmbeddingSignature: Codable, Equatable, Sendable {
    let model: String
    let language: String
    let revision: Int
    let dimension: Int
}

/// A model stays on the excerpt selector's actor for the duration of a pass.
protocol DocumentEmbeddingModel {
    var signature: DocumentEmbeddingSignature { get }
    func acceptsQuery(_ text: String) -> Bool
    func vector(for text: String) -> [Float]?
}

protocol DocumentEmbeddingProviding: Sendable {
    func model(for documentSample: String) -> (any DocumentEmbeddingModel)?
}

struct NaturalLanguageDocumentEmbedding: DocumentEmbeddingProviding {
    var prefersChineseWordEmbeddings = false

    func model(for documentSample: String) -> (any DocumentEmbeddingModel)? {
        guard let language = NLLanguageRecognizer.dominantLanguage(for: documentSample) else { return nil }
        if prefersChineseWordEmbeddings, language == .simplifiedChinese || language == .traditionalChinese,
           let embedding = NLEmbedding.wordEmbedding(for: .simplifiedChinese) {
            // Both scripts share one index signature and comparable vectors.
            return SystemModel(
                embedding: embedding, language: .simplifiedChinese, isSentenceModel: false,
                normalizesTraditionalChinese: true
            )
        }
        if let model = systemModel(for: language) { return model }
        guard language == .traditionalChinese else { return nil }
        return systemModel(for: .simplifiedChinese, normalizesTraditionalChinese: true)
    }

    private func systemModel(
        for language: NLLanguage, normalizesTraditionalChinese: Bool = false
    ) -> SystemModel? {
        if let embedding = NLEmbedding.sentenceEmbedding(for: language) {
            return SystemModel(
                embedding: embedding, language: language, isSentenceModel: true,
                normalizesTraditionalChinese: normalizesTraditionalChinese
            )
        }
        if let embedding = NLEmbedding.wordEmbedding(for: language) {
            return SystemModel(
                embedding: embedding, language: language, isSentenceModel: false,
                normalizesTraditionalChinese: normalizesTraditionalChinese
            )
        }
        return nil
    }

    private struct SystemModel: DocumentEmbeddingModel {
        let embedding: NLEmbedding
        let language: NLLanguage
        let isSentenceModel: Bool
        let normalizesTraditionalChinese: Bool

        var signature: DocumentEmbeddingSignature {
            let model = isSentenceModel ? "apple.naturallanguage.sentence" : "apple.naturallanguage.word-mean"
            return DocumentEmbeddingSignature(
                model: normalizesTraditionalChinese ? model + ".traditional-to-simplified.v1" : model,
                language: language.rawValue,
                revision: embedding.revision,
                dimension: embedding.dimension
            )
        }

        func acceptsQuery(_ text: String) -> Bool {
            guard let detected = NLLanguageRecognizer.dominantLanguage(for: text) else { return true }
            return detected == language || (normalizesTraditionalChinese && detected == .traditionalChinese)
        }

        func vector(for text: String) -> [Float]? {
            let input: String
            if normalizesTraditionalChinese {
                let transform = StringTransform("Traditional-Simplified")
                guard let converted = text.applyingTransform(transform, reverse: false) else { return nil }
                input = converted
            } else {
                input = text
            }
            if isSentenceModel { return embedding.vector(for: input)?.map(Float.init) }

            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = input
            tokenizer.setLanguage(language)
            let maximumTokens = 128
            var visited = 0
            var count = 0
            var sum = [Float](repeating: 0, count: embedding.dimension)
            tokenizer.enumerateTokens(in: input.startIndex..<input.endIndex) { range, _ in
                visited += 1
                let word = String(input[range]).lowercased()
                if let vector = embedding.vector(for: word), vector.count == sum.count {
                    for index in sum.indices { sum[index] += Float(vector[index]) }
                    count += 1
                }
                return visited < maximumTokens && !Task.isCancelled
            }
            // Normalization removes the scaling factor from the average.
            return count > 0 ? sum : nil
        }
    }
}

/// One checkpoint per extraction. Ordinals are meaningful only within that extraction.
struct DocumentSemanticIndex: Codable {
    static let maximumDimension = 1_024
    static let chunksPerPass = 128

    struct Entry: Codable {
        let ordinal: Int
        let vector: Data
    }

    let signature: DocumentEmbeddingSignature
    var nextOffset = 0
    var entries: [Entry] = []

    static func restore(
        _ payload: Data?,
        signature: DocumentEmbeddingSignature,
        chunks: [DocumentTextChunk]
    ) -> DocumentSemanticIndex {
        let empty = DocumentSemanticIndex(signature: signature)
        guard let payload, payload.count <= DocumentIndexSnapshot.maximumPayloadBytes,
              let decoded = try? PropertyListDecoder().decode(DocumentSemanticIndex.self, from: payload),
              decoded.signature == signature,
              (0...chunks.count).contains(decoded.nextOffset),
              decoded.entries.count <= decoded.nextOffset else { return empty }
        let indexedOrdinals = Set(chunks.prefix(decoded.nextOffset).map(\.ordinal))
        var seenOrdinals: Set<Int> = []
        guard decoded.entries.allSatisfy({
            indexedOrdinals.contains($0.ordinal) && seenOrdinals.insert($0.ordinal).inserted
                && $0.vector.count == signature.dimension * MemoryLayout<UInt32>.size
        }) else { return empty }
        return decoded
    }

    mutating func advance(chunks: [DocumentTextChunk], model: any DocumentEmbeddingModel) throws -> Data? {
        guard nextOffset < chunks.count else { return nil }
        let end = min(nextOffset + Self.chunksPerPass, chunks.count)
        for chunk in chunks[nextOffset..<end] {
            try Task.checkCancellation()
            if let vector = Self.normalized(model.vector(for: chunk.text), dimension: signature.dimension) {
                let bits = vector.map { $0.bitPattern.littleEndian }
                entries.append(Entry(ordinal: chunk.ordinal, vector: bits.withUnsafeBytes { Data($0) }))
            }
        }
        try Task.checkCancellation()
        nextOffset = end
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(self)
    }

    func rankedOrdinals(question: String, model: any DocumentEmbeddingModel) throws -> [Int] {
        guard !entries.isEmpty, model.acceptsQuery(question),
              let query = Self.normalized(model.vector(for: question), dimension: signature.dimension) else { return [] }
        var scores: [(ordinal: Int, score: Float)] = []
        for entry in entries {
            try Task.checkCancellation()
            let score = entry.vector.withUnsafeBytes { bytes in
                query.indices.reduce(Float.zero) { sum, index in
                    let bits = bytes.loadUnaligned(
                        fromByteOffset: index * MemoryLayout<UInt32>.size, as: UInt32.self
                    )
                    return sum + Float(bitPattern: UInt32(littleEndian: bits)) * query[index]
                }
            }
            if score.isFinite, score > 0 { scores.append((entry.ordinal, score)) }
        }
        return scores.sorted {
            $0.score == $1.score ? $0.ordinal < $1.ordinal : $0.score > $1.score
        }.map(\.ordinal)
    }

    private static func normalized(_ vector: [Float]?, dimension: Int) -> [Float]? {
        guard let vector, vector.count == dimension else { return nil }
        let norm = vector.reduce(Double.zero) { $0 + Double($1) * Double($1) }.squareRoot()
        guard norm.isFinite, norm > 0 else { return nil }
        return vector.map { Float(Double($0) / norm) }
    }
}
