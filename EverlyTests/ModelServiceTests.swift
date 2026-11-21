import Foundation
import XCTest
@testable import Everly

final class OpenAICompatibleAPIClientTests: XCTestCase {
    func testModelDiscoveryUsesModelsEndpointWithoutBodyOrKeyWhenKeyIsEmpty() async throws {
        let transport = CapturingHTTPTransport(response: .init(
            data: Data(#"{"data":[{"id":"zeta","owned_by":"provider"},{"id":"alpha"},{"id":"alpha"}]}"#.utf8),
            statusCode: 200
        ))
        let client = OpenAICompatibleAPIClient(transport: transport)

        let models = try await client.discoverModels(
            baseURL: "https://models.example/v1/",
            apiKey: ""
        )

        XCTAssertEqual(models.map(\.id), ["alpha", "zeta"])
        let capturedRequest = await transport.lastRequest()
        let request = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(request.url?.absoluteString, "https://models.example/v1/models")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.url?.query)
    }

    func testModelDiscoveryAddsAuthorizationOnlyForNonemptyKey() async throws {
        let transport = CapturingHTTPTransport(response: .init(
            data: Data(#"{"data":[]}"#.utf8),
            statusCode: 200
        ))
        let client = OpenAICompatibleAPIClient(transport: transport)

        _ = try await client.discoverModels(
            baseURL: "https://models.example/v1",
            apiKey: " unit-test-key "
        )

        let capturedRequest = await transport.lastRequest()
        let request = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer unit-test-key")
    }

    func testLocalHTTPIsAllowedAndPublicHTTPIsRejected() async throws {
        let transport = CapturingHTTPTransport(response: .init(
            data: Data(#"{"data":[]}"#.utf8),
            statusCode: 200
        ))
        let client = OpenAICompatibleAPIClient(transport: transport)

        _ = try await client.discoverModels(
            baseURL: "http://192.168.1.20:11434/v1",
            apiKey: ""
        )
        let capturedLocalRequest = await transport.lastRequest()
        let localRequest = try XCTUnwrap(capturedLocalRequest)
        XCTAssertEqual(localRequest.url?.absoluteString, "http://192.168.1.20:11434/v1/models")

        do {
            _ = try await client.discoverModels(
                baseURL: "http://models.example/v1",
                apiKey: ""
            )
            XCTFail("Expected public HTTP to be rejected")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .insecurePublicHTTP)
        }
    }

    func testHTTPAndParsingFailuresMapToSafeErrors() async throws {
        let unauthorizedTransport = CapturingHTTPTransport(response: .init(
            data: Data(#"{"error":{"message":"unit-test-key"}}"#.utf8),
            statusCode: 401
        ))
        let unauthorizedClient = OpenAICompatibleAPIClient(transport: unauthorizedTransport)

        do {
            _ = try await unauthorizedClient.discoverModels(
                baseURL: "https://models.example/v1",
                apiKey: "unit-test-key"
            )
            XCTFail("Expected authentication failure")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .authenticationFailed)
            XCTAssertFalse(error.localizedDescription.contains("unit-test-key"))
        }

        let invalidJSONTransport = CapturingHTTPTransport(response: .init(
            data: Data("not-json".utf8),
            statusCode: 200
        ))
        let invalidJSONClient = OpenAICompatibleAPIClient(transport: invalidJSONTransport)
        do {
            _ = try await invalidJSONClient.discoverModels(
                baseURL: "https://models.example/v1",
                apiKey: ""
            )
            XCTFail("Expected decoding failure")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .decodingFailed)
        }

        let unavailableModelTransport = CapturingHTTPTransport(response: .init(
            data: Data(#"{"error":{"code":"model_not_found","message":"unit-test-key"}}"#.utf8),
            statusCode: 400
        ))
        let unavailableModelClient = OpenAICompatibleAPIClient(transport: unavailableModelTransport)
        do {
            _ = try await unavailableModelClient.discoverModels(
                baseURL: "https://models.example/v1",
                apiKey: "unit-test-key"
            )
            XCTFail("Expected unavailable model failure")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .modelUnavailable)
            XCTAssertFalse(error.localizedDescription.contains("unit-test-key"))
        }
    }

    /// P15: real public network exception verification. The default run skips;
    /// opt in with EVERLY_TEST_PUBLIC_EXCEPTIONS=1 to send real requests from
    /// the simulator: a real provider must reject an invalid key as an
    /// authentication failure without echoing the key, and a real DNS failure
    /// must map to the safe network-unavailable category.
    func testRealPublicEndpointExceptionsClassifyWithoutLeakingSecrets() async throws {
        guard ProcessInfo.processInfo.environment["EVERLY_TEST_PUBLIC_EXCEPTIONS"] == "1" else {
            throw XCTSkip("Opt in to real public endpoint exception verification from the simulator.")
        }
        let client = OpenAICompatibleAPIClient()
        let invalidKey = "sk-everly-public-exception-verification"

        do {
            _ = try await client.discoverModels(
                baseURL: "https://api.openai.com/v1",
                apiKey: invalidKey
            )
            XCTFail("Expected the real public endpoint to reject the invalid key")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .authenticationFailed)
            XCTAssertFalse(error.localizedDescription.contains(invalidKey))
        }

        do {
            _ = try await client.discoverModels(
                baseURL: "https://everly-public-exception-verification.invalid/v1",
                apiKey: ""
            )
            XCTFail("Expected a real DNS failure for the reserved .invalid host")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .networkUnavailable)
        }
    }

    func testTimeoutMapsWithoutExposingConnectionValues() async throws {
        let transport = CapturingHTTPTransport(errorCode: .timedOut)
        let client = OpenAICompatibleAPIClient(transport: transport)

        do {
            _ = try await client.discoverModels(
                baseURL: "https://models.example/v1",
                apiKey: "unit-test-key"
            )
            XCTFail("Expected timeout")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .timedOut)
            XCTAssertFalse(error.localizedDescription.contains("unit-test-key"))
        }
    }
}

final class BoundedResponseAccumulatorTests: XCTestCase {
    func testAcceptsResponseAtLimitAndRejectsNextByte() throws {
        var accumulator = BoundedResponseAccumulator(maximumBytes: 3)

        try accumulator.validateExpectedLength("3")
        try accumulator.append(1)
        try accumulator.append(2)
        try accumulator.append(3)

        XCTAssertEqual(accumulator.data, Data([1, 2, 3]))
        XCTAssertThrowsError(try accumulator.append(4)) { error in
            XCTAssertEqual(error as? ModelServiceError, .invalidResponse)
        }
    }

    func testRejectsOversizedOrNegativeDeclaredLength() {
        let accumulator = BoundedResponseAccumulator(maximumBytes: 3)

        XCTAssertThrowsError(try accumulator.validateExpectedLength("4")) { error in
            XCTAssertEqual(error as? ModelServiceError, .invalidResponse)
        }
        XCTAssertThrowsError(try accumulator.validateExpectedLength("-1")) { error in
            XCTAssertEqual(error as? ModelServiceError, .invalidResponse)
        }
        XCTAssertNoThrow(try accumulator.validateExpectedLength(nil))
        XCTAssertNoThrow(try accumulator.validateExpectedLength("unknown"))
    }
}

final class NetworkEndpointPolicyTests: XCTestCase {
    func testLocalNetworkHostParsingAcceptsOnlyActualPrivateAddresses() {
        let localHosts = [
            "localhost",
            "ollama",
            "model-server.local",
            "10.0.0.7",
            "127.0.0.1",
            "169.254.4.2",
            "172.16.0.1",
            "172.31.255.254",
            "192.168.1.3",
            "::1",
            "fc00::1",
            "fd12:3456::1",
            "fe80::1%en0",
            "::ffff:192.168.1.4"
        ]
        localHosts.forEach {
            XCTAssertTrue(NetworkEndpointPolicy.isLocalNetworkHost($0), $0)
        }

        let publicOrMalformedHosts = [
            "models.example",
            "fcevil.example",
            "fd-not-an-address.example",
            "fe80:invalid",
            "8.8.8.8",
            "172.32.0.1",
            "192.0.2.1",
            "2001:4860:4860::8888",
            "01.2.3.4"
        ]
        publicOrMalformedHosts.forEach {
            XCTAssertFalse(NetworkEndpointPolicy.isLocalNetworkHost($0), $0)
        }
    }

    func testRemoteURLPolicyRejectsCredentialsAndPublicPlaintextHTTP() throws {
        XCTAssertTrue(NetworkEndpointPolicy.isAllowedRemoteURL(
            try XCTUnwrap(URL(string: "https://images.example/result.png"))
        ))
        XCTAssertTrue(NetworkEndpointPolicy.isAllowedRemoteURL(
            try XCTUnwrap(URL(string: "http://192.168.1.20:11434/v1"))
        ))
        XCTAssertFalse(NetworkEndpointPolicy.isAllowedRemoteURL(
            try XCTUnwrap(URL(string: "http://images.example/result.png"))
        ))
        XCTAssertFalse(NetworkEndpointPolicy.isAllowedRemoteURL(
            try XCTUnwrap(URL(string: "https://user:secret@images.example/result.png"))
        ))
        XCTAssertFalse(NetworkEndpointPolicy.isAllowedRemoteURL(
            try XCTUnwrap(URL(string: "file:///tmp/result.png"))
        ))
    }

    func testModelRedirectScopeRejectsCrossOriginAndPreservesSameOriginAuthorization() throws {
        let delegate = SecureURLSessionDelegate(scope: .sameOrigin)
        let session = URLSession(configuration: .ephemeral)
        var originalRequest = URLRequest(
            url: try XCTUnwrap(URL(string: "https://models.example/v1/models"))
        )
        originalRequest.setValue("Bearer test-secret", forHTTPHeaderField: "Authorization")
        let task = session.dataTask(with: originalRequest)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: try XCTUnwrap(originalRequest.url),
            statusCode: 302,
            httpVersion: nil,
            headerFields: nil
        ))

        var crossOriginRequest: URLRequest?
        delegate.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(
                url: try XCTUnwrap(URL(string: "https://other.example/models"))
            )
        ) { crossOriginRequest = $0 }
        XCTAssertNil(crossOriginRequest)

        var sameOriginRequest: URLRequest?
        delegate.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(
                url: try XCTUnwrap(URL(string: "https://models.example/v2/models"))
            )
        ) { sameOriginRequest = $0 }
        XCTAssertEqual(
            sameOriginRequest?.value(forHTTPHeaderField: "Authorization"),
            "Bearer test-secret"
        )
        task.cancel()
        session.invalidateAndCancel()
    }

    func testDownloadRedirectScopeAllowsValidatedHTTPSAndRejectsPublicHTTP() throws {
        let delegate = SecureURLSessionDelegate(scope: .anyValidatedOrigin)
        let session = URLSession(configuration: .ephemeral)
        let originalURL = try XCTUnwrap(URL(string: "https://provider.example/result"))
        let task = session.dataTask(with: originalURL)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: originalURL,
            statusCode: 302,
            httpVersion: nil,
            headerFields: nil
        ))

        var secureRequest: URLRequest?
        delegate.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(
                url: try XCTUnwrap(URL(string: "https://cdn.example/result.png"))
            )
        ) { secureRequest = $0 }
        XCTAssertNotNil(secureRequest)

        var insecureRequest: URLRequest?
        delegate.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(
                url: try XCTUnwrap(URL(string: "http://cdn.example/result.png"))
            )
        ) { insecureRequest = $0 }
        XCTAssertNil(insecureRequest)
        task.cancel()
        session.invalidateAndCancel()
    }
}

@MainActor
final class ModelServicesSettingsViewModelTests: XCTestCase {
    func testDiscoverySaveResolutionAndIndependentDelete() async throws {
        let fixture = try makeFixture(discovery: StubModelDiscovery(result: .models([
            DiscoveredModel(id: "model-b", owner: nil),
            DiscoveredModel(id: "model-a", owner: nil)
        ])))
        defer { fixture.cleanup() }
        let viewModel = ModelServicesSettingsViewModel(
            repository: fixture.dependencies.modelConfigurationRepository,
            modelDiscovery: fixture.dependencies.modelDiscovery
        )
        viewModel.load()
        var chatDraft = viewModel.draft(for: .chat)
        chatDraft.baseURL = "https://models.example/v1"
        chatDraft.apiKey = "unit-test-key"
        chatDraft.modelName = "manual-chat"
        chatDraft.isEnabled = true

        await viewModel.discoverModels(using: chatDraft)
        try viewModel.save(chatDraft)

        XCTAssertEqual(viewModel.connectionState, .loaded)
        XCTAssertEqual(viewModel.availableModels.map(\.id), ["model-b", "model-a"])
        let resolvedChat = try viewModel.resolvedConfiguration(
            for: .chat,
            characterChatModelOverride: "character-model"
        )
        XCTAssertEqual(resolvedChat.modelName, "character-model")

        var imageDraft = viewModel.draft(for: .imageGeneration)
        imageDraft.baseURL = "https://images.example/v1"
        imageDraft.modelName = "image-model"
        imageDraft.isEnabled = true
        try viewModel.save(imageDraft)
        try viewModel.deleteConfiguration(for: .chat)

        let stored = try fixture.dependencies.modelConfigurationRepository.fetchConfigurations()
        XCTAssertEqual(stored.map(\.capability), [.imageGeneration])
        XCTAssertEqual(stored.first?.apiKey, "")
    }

    func testVisionDefaultsToChatAndCanBeExplicitlyDisabled() throws {
        let chat = configuration(capability: .chat, modelName: "chat-model", isEnabled: true)
        let defaultResolver = ModelConfigurationResolver(configurations: [chat])

        let vision = try defaultResolver.configuration(for: .vision)

        XCTAssertEqual(vision.capability, .vision)
        XCTAssertEqual(vision.modelName, "chat-model")
        XCTAssertEqual(vision.baseURL, chat.baseURL)

        var disabledVision = configuration(capability: .vision, modelName: "", isEnabled: false)
        disabledVision.followsChatConfiguration = true
        let disabledResolver = ModelConfigurationResolver(configurations: [chat, disabledVision])
        XCTAssertThrowsError(try disabledResolver.configuration(for: .vision)) { error in
            XCTAssertEqual(error as? ModelServiceError, .capabilityNotConfigured)
        }
    }

    func testDiscoveryFailureStillAllowsManualModelFallback() async throws {
        let fixture = try makeFixture(
            discovery: StubModelDiscovery(result: .failure(.authenticationFailed))
        )
        defer { fixture.cleanup() }
        let viewModel = ModelServicesSettingsViewModel(
            repository: fixture.dependencies.modelConfigurationRepository,
            modelDiscovery: fixture.dependencies.modelDiscovery
        )
        viewModel.load()
        var draft = viewModel.draft(for: .speechRecognition)
        draft.baseURL = "https://models.example/v1"
        draft.apiKey = "unit-test-key"
        draft.modelName = "manual-stt"
        draft.isEnabled = true

        await viewModel.discoverModels(using: draft)
        try viewModel.save(draft)

        guard case .failed(let message) = viewModel.connectionState else {
            XCTFail("Expected a failed discovery state")
            return
        }
        XCTAssertFalse(message.contains("unit-test-key"))
        XCTAssertEqual(try viewModel.resolvedConfiguration(for: .speechRecognition).modelName, "manual-stt")
    }

    func testEmptyDiscoveryHasExplicitState() async throws {
        let fixture = try makeFixture(discovery: StubModelDiscovery(result: .models([])))
        defer { fixture.cleanup() }
        let viewModel = ModelServicesSettingsViewModel(
            repository: fixture.dependencies.modelConfigurationRepository,
            modelDiscovery: fixture.dependencies.modelDiscovery
        )
        var draft = viewModel.draft(for: .speechSynthesis)
        draft.baseURL = "https://models.example/v1"

        await viewModel.discoverModels(using: draft)

        XCTAssertEqual(viewModel.connectionState, .empty)
        XCTAssertEqual(viewModel.availableModels, [])
    }

    private func makeFixture(discovery: StubModelDiscovery) throws -> ModelServiceFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        return ModelServiceFixture(
            dependencies: try AppDependencies.inMemory(
                applicationSupportURL: rootURL,
                modelDiscovery: discovery
            ),
            rootURL: rootURL
        )
    }

    private func configuration(
        capability: ModelCapability,
        modelName: String,
        isEnabled: Bool
    ) -> ModelServiceConfiguration {
        ModelServiceConfiguration(
            capability: capability,
            baseURL: "https://models.example/v1",
            apiKey: "",
            modelName: modelName,
            isEnabled: isEnabled,
            followsChatConfiguration: false,
            updatedAt: .now
        )
    }
}

private actor CapturingHTTPTransport: HTTPTransporting {
    private let response: HTTPTransportResponse?
    private let errorCode: URLError.Code?
    private var requests: [URLRequest] = []

    init(response: HTTPTransportResponse) {
        self.response = response
        errorCode = nil
    }

    init(errorCode: URLError.Code) {
        response = nil
        self.errorCode = errorCode
    }

    func send(_ request: URLRequest) async throws -> HTTPTransportResponse {
        requests.append(request)
        if let errorCode { throw URLError(errorCode) }
        guard let response else { throw ModelServiceError.invalidResponse }
        return response
    }

    func lastRequest() -> URLRequest? {
        requests.last
    }
}

private struct StubModelDiscovery: ModelDiscovering {
    enum Result: Sendable {
        case models([DiscoveredModel])
        case failure(ModelServiceError)
    }

    let result: Result

    func discoverModels(baseURL: String, apiKey: String) async throws -> [DiscoveredModel] {
        switch result {
        case .models(let models): models
        case .failure(let error): throw error
        }
    }
}

private struct ModelServiceFixture {
    let dependencies: AppDependencies
    let rootURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
