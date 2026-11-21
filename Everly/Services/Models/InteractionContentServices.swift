import Foundation

struct BoundedChatCompletion: ChatCompletionStreaming {
    let client: any ChatCompletionStreaming

    func streamCompletion(
        configuration: ModelServiceConfiguration, messages: [ChatCompletionMessage]
    ) -> AsyncThrowingStream<String, Error> {
        do {
            if let latest = messages.last, latest.role == .user {
                try InteractionContentPolicy.checkRequest(latest.content)
            }
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        let instructions = ChatCompletionMessage(role: .system, content: InteractionContentPolicy.modelInstruction)
        var bounded = messages
        if let first = messages.first, first.role == .system {
            bounded[0] = ChatCompletionMessage(role: .system, content: instructions.content + "\n\n" + first.content)
        } else {
            bounded.insert(instructions, at: 0)
        }
        return client.streamCompletion(configuration: configuration, messages: bounded)
    }
}

struct BoundedImageGenerator: ImageGenerating {
    let client: any ImageGenerating

    func generateImage(configuration: ModelServiceConfiguration, prompt: String) async throws -> GeneratedImagePayload {
        // All image prompts represent requests to generate content, even
        // when the generator was reached without a natural-language verb.
        try InteractionContentPolicy.checkRequest("generate " + prompt)
        return try await client.generateImage(configuration: configuration, prompt: prompt)
    }
}
