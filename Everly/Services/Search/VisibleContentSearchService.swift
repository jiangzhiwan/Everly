import CryptoKit
import Foundation

struct VisibleSearchResultPage: Sendable {
    enum KeywordFallback: Sendable {
        case none, partial, complete
    }

    let items: [VisibleContent]
    let next: VisibleSearchCursor
    let keywordFallback: KeywordFallback
}

@MainActor
final class VisibleContentSearchService {
    private let repository: any VisibleContentRepository
    private let ranker: VisibleContentRanker
    private static let batchesPerRequest = 3

    init(
        repository: any VisibleContentRepository,
        embedding: any DocumentEmbeddingProviding = NaturalLanguageDocumentEmbedding(prefersChineseWordEmbeddings: true)
    ) {
        self.repository = repository
        ranker = VisibleContentRanker(embedding: embedding)
    }

    func search(query: VisibleSearchQuery, after cursor: VisibleSearchCursor) async throws -> VisibleSearchResultPage {
        var next = cursor
        var fallback: VisibleSearchResultPage.KeywordFallback = .none
        for _ in 0..<Self.batchesPerRequest where next.hasMore {
            try Task.checkCancellation()
            let batch = try repository.candidates(query: query, after: next)
            next = batch.next
            let payloads = query.mode == .semantic && !query.text.isEmpty
                ? try repository.vectorPayloads(for: batch.content, field: query.field) : [:]
            let ranked = try await ranker.rank(batch.content, query: query, payloads: payloads)
            try Task.checkCancellation()
            if ranked.keywordFallback == .complete { fallback = .complete }
            // The ranker suspends while the user can delete or edit the source.
            let currentIDs = try repository.currentContents(ranked.items)
            try repository.saveVectors(ranked.updates, field: query.field)
            let current = ranked.items.filter { currentIDs.contains($0.id) }
            if !current.isEmpty {
                return VisibleSearchResultPage(items: current, next: next, keywordFallback: ranked.keywordFallback)
            }
        }
        return VisibleSearchResultPage(items: [], next: next, keywordFallback: fallback)
    }

    func content(id: VisibleContentID) throws -> VisibleContent? {
        try repository.content(id: id)
    }
}

private actor VisibleContentRanker {
    private let embedding: any DocumentEmbeddingProviding
    private static let maximumSourceCharacters = 2_048

    struct Ranking: Sendable {
        let items: [VisibleContent]
        let updates: [VisibleContentVectorUpdate]
        let keywordFallback: VisibleSearchResultPage.KeywordFallback
    }

    init(embedding: any DocumentEmbeddingProviding) {
        self.embedding = embedding
    }

    func rank(
        _ content: [VisibleContent], query: VisibleSearchQuery, payloads: [VisibleContentID: Data]
    ) throws -> Ranking {
        let candidates = content.filter {
            query.field == .all || !$0.text(in: query.field).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let keywordMatches = candidates
            .filter { query.text.isEmpty || $0.text(in: query.field).localizedStandardContains(query.text) }
            .sorted { $0.date > $1.date }
        if query.mode == .semantic, !query.text.isEmpty, !candidates.isEmpty,
           let model = embedding.model(for: query.text),
           let queryVector = model.vector(for: query.text),
           isValid(queryVector, dimension: model.signature.dimension) {
            var scored: [(item: VisibleContent, score: Float)] = []
            var updates: [VisibleContentVectorUpdate] = []
            let signature = model.signature
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let decoder = PropertyListDecoder()
            for item in candidates {
                try Task.checkCancellation()
                // A title or sender in another language can make the recognizer reject the body.
                let embeddingText = query.field == .all && !item.text.isEmpty ? item.text : item.text(in: query.field)
                let source = String(embeddingText.prefix(Self.maximumSourceCharacters))
                let digest = Data(SHA256.hash(data: Data(source.utf8)))
                let vector: [Float]
                if let payload = payloads[item.id],
                   // An obsolete or malformed derived payload is a cache miss.
                   let cached = try? decoder.decode(VectorPayload.self, from: payload),
                   cached.format == VectorPayload.currentFormat,
                   cached.sourceDigest == digest, cached.signature == signature,
                   let restored = cached.vector(), isValid(restored, dimension: signature.dimension) {
                    vector = restored
                } else {
                    guard model.acceptsQuery(source), let computed = model.vector(for: source),
                          isValid(computed, dimension: signature.dimension) else { continue }
                    vector = computed
                    let payload = VectorPayload(signature: signature, sourceDigest: digest, vector: computed)
                    updates.append(VisibleContentVectorUpdate(source: item, payload: try encoder.encode(payload)))
                }
                scored.append((item, SemanticMemorySelector.cosine(queryVector, vector)))
            }
            if !scored.isEmpty {
                let items = scored.filter { $0.score > 0 }.sorted {
                    $0.score == $1.score ? $0.item.date > $1.item.date : $0.score > $1.score
                }.map(\.item)
                // Preserve literal matches even when the model rejects their language or returns a low score.
                let semanticIDs = Set(items.map(\.id))
                let additionalMatches = keywordMatches.filter { !semanticIDs.contains($0.id) }
                return Ranking(
                    items: items + additionalMatches,
                    updates: updates,
                    keywordFallback: additionalMatches.isEmpty ? .none : .partial
                )
            }
        }
        try Task.checkCancellation()
        return Ranking(
            items: keywordMatches, updates: [],
            keywordFallback: query.mode == .semantic && !query.text.isEmpty && !candidates.isEmpty ? .complete : .none
        )
    }

    private func isValid(_ vector: [Float], dimension: Int) -> Bool {
        (1...DocumentSemanticIndex.maximumDimension).contains(dimension)
            && vector.count == dimension && vector.allSatisfy(\.isFinite) && vector.contains { $0 != 0 }
    }
}

private struct VectorPayload: Codable {
    static let currentFormat = 1

    let format: Int
    let signature: DocumentEmbeddingSignature
    let sourceDigest: Data
    let bytes: Data

    init(signature: DocumentEmbeddingSignature, sourceDigest: Data, vector: [Float]) {
        format = Self.currentFormat
        self.signature = signature
        self.sourceDigest = sourceDigest
        bytes = vector.map { $0.bitPattern.littleEndian }.withUnsafeBytes { Data($0) }
    }

    func vector() -> [Float]? {
        let stride = MemoryLayout<UInt32>.stride
        guard (1...DocumentSemanticIndex.maximumDimension).contains(signature.dimension),
              bytes.count == signature.dimension * stride else { return nil }
        return bytes.withUnsafeBytes { buffer in
            (0..<signature.dimension).map { index in
                let bits = buffer.loadUnaligned(fromByteOffset: index * stride, as: UInt32.self)
                return Float(bitPattern: UInt32(littleEndian: bits))
            }
        }
    }
}
