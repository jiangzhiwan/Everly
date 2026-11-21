import Foundation

struct ProviderTokenUsage: Equatable, Sendable {
    let input: Int
    let output: Int

    init?(input: Int, output: Int) {
        let maximumPerRequest = 100_000_000
        guard (0...maximumPerRequest).contains(input), (0...maximumPerRequest).contains(output) else { return nil }
        self.input = input
        self.output = output
    }
}

protocol UsageReportingChatCompletion: ChatCompletionStreaming {
    func streamCompletion(
        configuration: ModelServiceConfiguration, messages: [ChatCompletionMessage],
        onUsage: @escaping @Sendable (ProviderTokenUsage) async -> Void
    ) -> AsyncThrowingStream<String, Error>
}

@MainActor
final class ModelUsageTracker {
    struct Ticket: Sendable {
        let revision: UUID
        let kind: ResourceUsageRecord.Kind
        let date: Date
    }

    private let repository: any ResourceUsageRepository
    private let logger = SafeLogger(category: "ModelUsage")
    private var revision = UUID()

    init(repository: any ResourceUsageRepository) {
        self.repository = repository
    }

    func start(_ kind: ResourceUsageRecord.Kind) -> Ticket {
        let ticket = Ticket(revision: revision, kind: kind, date: .now)
        if !Task.isCancelled { record(ticket, requests: 1) }
        return ticket
    }

    func finish(_ ticket: Ticket, tokens: ProviderTokenUsage? = nil, media: Int = 0) {
        guard ticket.revision == revision, !Task.isCancelled else { return }
        record(ticket, requests: 0, tokens: tokens, media: media)
    }

    func invalidatePendingResults() { revision = UUID() }

    static func dayKey(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().dateSeparator(.dash))
    }

    private func record(_ ticket: Ticket, requests: Int, tokens: ProviderTokenUsage? = nil, media: Int = 0) {
        guard requests > 0 || media > 0 || (tokens?.input ?? 0) > 0 || (tokens?.output ?? 0) > 0 else { return }
        let day = Self.dayKey(ticket.date)
        do {
            try repository.record(.init(
                id: "\(day):model:\(ticket.kind.rawValue)", characterID: nil, kind: ticket.kind,
                requestCount: requests, inputTokenCount: Int64(tokens?.input ?? 0), outputTokenCount: Int64(tokens?.output ?? 0),
                mediaCount: media, dayKey: day, createdAt: ticket.date, updatedAt: .now
            ))
        } catch {
            logger.error("Unable to save the model usage count.")
        }
    }
}

struct MeteredChatCompletion: ChatCompletionStreaming {
    let client: any ChatCompletionStreaming
    let tracker: ModelUsageTracker

    func streamCompletion(
        configuration: ModelServiceConfiguration, messages: [ChatCompletionMessage]
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try Task.checkCancellation()
                    let ticket = await tracker.start(.chatRequest)
                    let stream: AsyncThrowingStream<String, Error>
                    if let reporting = client as? any UsageReportingChatCompletion {
                        stream = reporting.streamCompletion(configuration: configuration, messages: messages) { usage in
                            await tracker.finish(ticket, tokens: usage)
                        }
                    } else {
                        stream = client.streamCompletion(configuration: configuration, messages: messages)
                    }
                    for try await delta in stream {
                        try Task.checkCancellation()
                        continuation.yield(delta)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

struct MeteredImageGenerator: ImageGenerating {
    let client: any ImageGenerating
    let tracker: ModelUsageTracker

    func generateImage(configuration: ModelServiceConfiguration, prompt: String) async throws -> GeneratedImagePayload {
        try Task.checkCancellation()
        let ticket = await tracker.start(.imageGeneration)
        let image = try await client.generateImage(configuration: configuration, prompt: prompt)
        await tracker.finish(ticket, media: 1)
        return image
    }
}

struct MeteredSpeechTranscriber: SpeechTranscribing {
    let client: any SpeechTranscribing
    let tracker: ModelUsageTracker

    func transcribe(configuration: ModelServiceConfiguration, audio: RecordedVoice) async throws -> SpeechTranscription {
        try Task.checkCancellation()
        let ticket = await tracker.start(.speechRecognition)
        let transcription = try await client.transcribe(configuration: configuration, audio: audio)
        await tracker.finish(ticket, media: 1)
        return transcription
    }
}

struct MeteredSpeechSynthesizer: SpeechSynthesizing {
    let client: any SpeechSynthesizing
    let tracker: ModelUsageTracker

    func synthesize(configuration: ModelServiceConfiguration, text: String, voice: String) async throws -> SynthesizedSpeech {
        try Task.checkCancellation()
        let ticket = await tracker.start(.speechSynthesis)
        let audio = try await client.synthesize(configuration: configuration, text: text, voice: voice)
        await tracker.finish(ticket, media: 1)
        return audio
    }
}
