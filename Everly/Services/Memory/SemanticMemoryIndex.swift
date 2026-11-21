import Foundation
import NaturalLanguage

/// On-device text embedding for semantic memory recall. Uses system
/// NaturalLanguage embeddings only — no provider dependency, no network, no
/// user configuration required.
protocol MemoryEmbedding: Sendable {
    /// Returns nil when this text cannot be embedded on this device. Callers
    /// must degrade honestly instead of presenting keyword matching as
    /// semantic ranking.
    func vector(for text: String) -> [Float]?
}

/// System NaturalLanguage embedding with graceful degradation. Shares the
/// proven selection logic with the visible-content search index: sentence
/// embedding when available, otherwise averaged word vectors, with
/// traditional Chinese served through simplified-Chinese word vectors so both
/// scripts recall comparably. Returns nil when nothing is available for the
/// detected language.
struct NaturalLanguageMemoryEmbedding: MemoryEmbedding {
    private let provider = NaturalLanguageDocumentEmbedding(prefersChineseWordEmbeddings: true)

    func vector(for text: String) -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return provider.model(for: trimmed)?.vector(for: trimmed)
    }
}

/// Ranks memories against the conversation topic by cosine similarity of
/// on-device embedding vectors.
struct SemanticMemorySelector {
    let embedding: any MemoryEmbedding

    /// Returns nil when no memory could be embedded, so the caller falls back
    /// to the lexical selector instead of faking semantic coverage.
    func select(
        memories: [EverlyMemory],
        topicText: String,
        limit: Int,
        characterLimit: Int
    ) -> [EverlyMemory]? {
        guard limit > 0, !memories.isEmpty else { return memories.isEmpty ? [] : nil }
        guard let topicVector = embedding.vector(for: topicText) else { return nil }

        let scored = memories.map { memory -> (memory: EverlyMemory, score: Float) in
            let text = memory.title + " " + memory.detail
            guard let vector = embedding.vector(for: text) else {
                return (memory, -Float.infinity)
            }
            return (memory, Self.cosine(topicVector, vector))
        }
        guard scored.contains(where: { $0.score.isFinite }) else { return nil }

        let sorted = scored.sorted { left, right in
            if left.score != right.score { return left.score > right.score }
            return left.memory.updatedAt > right.memory.updatedAt
        }
        // Unembeddable memories keep a deterministic tail position; they are
        // still available, just never claimed as semantically ranked.
        let ranked = sorted.filter { $0.score.isFinite }.prefix(limit)
        let tail = sorted.filter { !$0.score.isFinite }.prefix(limit)

        var selected: [EverlyMemory] = []
        var count = 0
        func admits(_ memory: EverlyMemory) -> Bool {
            let nextCount = count + memory.title.count + memory.detail.count
            if !selected.isEmpty, nextCount > characterLimit { return false }
            selected.append(memory)
            count = nextCount
            return true
        }
        for candidate in ranked where selected.count < limit {
            _ = admits(candidate.memory)
        }
        // Unembeddable memories keep a deterministic tail position; they are
        // still available, just never claimed as semantically ranked.
        for candidate in tail where selected.count < limit {
            _ = admits(candidate.memory)
        }
        return selected
    }

    static func cosine(_ left: [Float], _ right: [Float]) -> Float {
        guard left.count == right.count, !left.isEmpty else { return 0 }
        var dot: Float = 0
        var leftNorm: Float = 0
        var rightNorm: Float = 0
        for index in 0..<left.count {
            dot += left[index] * right[index]
            leftNorm += left[index] * left[index]
            rightNorm += right[index] * right[index]
        }
        guard leftNorm > 0, rightNorm > 0 else { return 0 }
        return dot / (leftNorm.squareRoot() * rightNorm.squareRoot())
    }
}
