import Foundation
import NaturalLanguage

/// Works only with a snapshot authorized by the repository on the calling actor.
actor DocumentExcerptSelector {
    private enum Limits {
        static let queryCharacters = 1_024
        static let queryTerms = 64
        static let languageSampleCharacters = 3_000
    }

    struct Result: Sendable {
        let chunks: [DocumentTextChunk]
        let updatedIndex: Data?
    }

    private let embedding: any DocumentEmbeddingProviding

    init(embedding: any DocumentEmbeddingProviding = NaturalLanguageDocumentEmbedding()) {
        self.embedding = embedding
    }

    /// Advances one bounded batch. A nil question only prepares the persisted checkpoint.
    func indexAndSelect(
        snapshot: DocumentIndexSnapshot,
        question: String?,
        limit: Int
    ) throws -> Result {
        try Task.checkCancellation()
        let chunks = snapshot.extraction.chunks
        let question = question.map { String($0.prefix(Limits.queryCharacters)) }
        guard chunks.count <= DocumentExtractionLimits.maximumChunks,
              !chunks.isEmpty,
              let model = embedding.model(for: languageSample(chunks)),
              (1...DocumentSemanticIndex.maximumDimension).contains(model.signature.dimension) else {
            let selected = try question.map { try select(chunks: chunks, question: $0, limit: limit) } ?? []
            return Result(chunks: selected, updatedIndex: nil)
        }

        var index = DocumentSemanticIndex.restore(snapshot.indexPayload, signature: model.signature, chunks: chunks)
        let updatedIndex = try index.advance(chunks: chunks, model: model)
        guard let question, limit > 0 else { return Result(chunks: [], updatedIndex: updatedIndex) }
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, chunks.count > limit else {
            return Result(chunks: Array(chunks.prefix(limit)), updatedIndex: updatedIndex)
        }

        let lexical = try lexicalRanks(chunks: chunks, question: question)
        let semantic = try index.rankedOrdinals(question: question, model: model)
        guard !semantic.isEmpty else {
            return Result(chunks: lexical.prefix(limit).map { chunks[$0.index] }, updatedIndex: updatedIndex)
        }

        // Reserve at most two early positions for exact terms. Both channels
        // share the same prompt budget and cannot emit any ordinal twice.
        let byOrdinal = Dictionary(chunks.map { ($0.ordinal, $0) }, uniquingKeysWith: { first, _ in first })
        let lexicalHits = lexical.filter { $0.score > 0 }.prefix(min(2, max(0, limit - 1)))
        let ordered = lexicalHits.map { chunks[$0.index].ordinal } + semantic + lexical.map { chunks[$0.index].ordinal }
        var seen: Set<Int> = []
        var selected: [DocumentTextChunk] = []
        for ordinal in ordered where seen.insert(ordinal).inserted {
            guard let chunk = byOrdinal[ordinal] else { continue }
            selected.append(chunk)
            if selected.count == limit { break }
        }
        return Result(chunks: selected, updatedIndex: updatedIndex)
    }

    func select(
        chunks: [DocumentTextChunk],
        question: String,
        limit: Int
    ) throws -> [DocumentTextChunk] {
        try Task.checkCancellation()
        guard limit > 0 else { return [] }
        guard chunks.count > limit else { return Array(chunks) }
        return try lexicalRanks(chunks: chunks, question: question).prefix(limit).map { chunks[$0.index] }
    }

    private func lexicalRanks(chunks: [DocumentTextChunk], question: String) throws -> [(index: Int, score: Double)] {
        let queryTerms = words(in: String(question.prefix(Limits.queryCharacters)), limit: Limits.queryTerms)
        guard !queryTerms.isEmpty else { return chunks.indices.map { ($0, 0) } }

        var frequencies: [String: Int] = [:]
        var matches: [Set<String>] = []
        matches.reserveCapacity(chunks.count)
        for chunk in chunks {
            try Task.checkCancellation()
            let terms = words(in: chunk.text).intersection(queryTerms)
            matches.append(terms)
            for term in terms {
                frequencies[term, default: 0] += 1
            }
        }

        // Count a term once per chunk and favor rarer terms so repeated common
        // words do not displace a specific match in later pages.
        let scores = matches.map { terms in
            terms.sorted().reduce(0.0) { score, term in
                score + 1.0 / Double(frequencies[term, default: 1])
            }
        }
        return chunks.indices.map { (index: $0, score: scores[$0]) }.sorted {
            $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score
        }
    }

    private func languageSample(_ chunks: [DocumentTextChunk]) -> String {
        var sample = ""
        for chunk in chunks {
            let available = Limits.languageSampleCharacters - sample.count
            guard available > 1 else { break }
            sample += String(chunk.text.prefix(available - 1)) + "\n"
        }
        return sample
    }

    private func words(in text: String, limit: Int? = nil) -> Set<String> {
        let normalized = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = normalized
        var terms: Set<String> = []
        // System word boundaries can split station codes and similar references
        // differently in Chinese text than in an isolated search query.
        for reference in normalized.utf8.split(whereSeparator: { byte in
            !(48...57).contains(byte) && !(97...122).contains(byte)
        }) where reference.contains(where: { (48...57).contains($0) })
            && reference.contains(where: { (97...122).contains($0) }) {
            terms.insert(String(decoding: reference, as: UTF8.self))
            if let limit, terms.count >= limit { return terms }
        }
        tokenizer.enumerateTokens(in: normalized.startIndex..<normalized.endIndex) { range, _ in
            terms.insert(String(normalized[range]))
            return limit.map { terms.count < $0 } ?? true
        }
        return terms
    }
}
