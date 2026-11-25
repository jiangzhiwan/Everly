import XCTest
@testable import Everly

/// Transport stub recording every request and replaying canned responses.
private final class StubAuthTransport: SupabaseTransporting, @unchecked Sendable {
    struct Call {
        let method: String
        let url: URL
        let body: Data?
    }

    private let lock = NSLock()
    private var responses: [SupabaseTransportResponse]
    private(set) var calls: [Call] = []

    init(responses: [SupabaseTransportResponse]) {
        self.responses = responses
    }

    func send(_ request: URLRequest) async throws -> SupabaseTransportResponse {
        lock.lock()
        defer { lock.unlock() }
        calls.append(Call(method: request.httpMethod ?? "", url: request.url ?? URL(string: "about:blank")!, body: request.httpBody))
        if responses.isEmpty {
            return SupabaseTransportResponse(data: Data(), statusCode: 500)
        }
        return responses.removeFirst()
    }
}

private func jsonData(_ object: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

final class SupabaseAuthServiceTests: XCTestCase {
    private func makeService(_ transport: SupabaseTransporting) -> SupabaseAuthService {
        SupabaseAuthService(transport: transport)
    }

    func testPeachCoinCheckoutPreservesEventKeyOnRetry() async throws {
        let receipt = SupabaseTransportResponse(data: jsonData(["balance": 30]), statusCode: 200)
        let transport = StubAuthTransport(responses: [receipt, receipt])
        let service = SupabaseAccountService(transport: transport)
        for _ in 0..<2 {
            let balance = try await service.buyPeachCoinPack(productCode: "peach-coins-30", eventKey: "same-operation", accessToken: "fixture")
            XCTAssertEqual(balance, 30)
        }
        XCTAssertEqual(transport.calls.count, 2)
        for call in transport.calls {
            let body = try XCTUnwrap(call.body)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
            XCTAssertEqual(payload["action"], "peach_coin_checkout")
            XCTAssertEqual(payload["event_key"], "same-operation")
        }
    }

    // MARK: - Error payload decoding

    func testGoTrueErrorShapeMapsByErrorCode() async {
        // GoTrue returns {"code": 429, "error_code": ..., "msg": ...} — the
        // legacy decoder read only `message`, so every auth failure fell
        // through to serverError ("服务暂时不可用").
        let transport = StubAuthTransport(responses: [
            SupabaseTransportResponse(
                data: jsonData(["code": 429, "error_code": "over_email_send_rate_limit", "msg": "For security purposes, you can only request this after 55 seconds."]),
                statusCode: 429
            )
        ])
        do {
            _ = try await makeService(transport).login(email: "a@example.com", password: "secret123")
            XCTFail("Expected a rateLimited error")
        } catch let error as SupabaseError {
            XCTAssertEqual(error, .rateLimited)
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testInvalidCredentialsMapsFromGoTrueErrorCode() async {
        let transport = StubAuthTransport(responses: [
            SupabaseTransportResponse(
                data: jsonData(["code": 400, "error_code": "invalid_credentials", "msg": "Invalid login credentials"]),
                statusCode: 400
            )
        ])
        do {
            _ = try await makeService(transport).login(email: "a@example.com", password: "wrong")
            XCTFail("Expected an invalidCredentials error")
        } catch let error as SupabaseError {
            XCTAssertEqual(error, .invalidCredentials)
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testExpiredOTPMapsToVerificationCodeInvalid() async {
        let transport = StubAuthTransport(responses: [
            SupabaseTransportResponse(
                data: jsonData(["code": 403, "error_code": "otp_expired", "msg": "Token has expired or is invalid"]),
                statusCode: 403
            )
        ])
        do {
            _ = try await makeService(transport).loginWithOTP(email: "a@example.com", code: "123456")
            XCTFail("Expected a verificationCodeInvalid error")
        } catch let error as SupabaseError {
            XCTAssertEqual(error, .verificationCodeInvalid)
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testPasswordIdentifierAcceptsEmailOrSevenDigitUID() {
        XCTAssertEqual(PasswordLoginIdentifier(" 1000000 "), .uid("1000000"))
        XCTAssertEqual(PasswordLoginIdentifier("9999999"), .uid("9999999"))
        XCTAssertEqual(PasswordLoginIdentifier(" A@Example.com "), .email("a@example.com"))
        for invalid in ["0999999", "100000", "10000000", "１００００００", "a@@example.com", "a b@example.com"] {
            XCTAssertNil(PasswordLoginIdentifier(invalid), invalid)
        }
    }

    func testUIDPasswordLoginUsesEdgeFunction() async throws {
        let transport = StubAuthTransport(responses: [
            SupabaseTransportResponse(data: jsonData([
                "access_token": "at", "refresh_token": "rt",
                "user": ["id": "00000000-0000-0000-0000-000000000001"]
            ]), statusCode: 200)
        ])
        let session = try await makeService(transport).login(uid: "1000000", password: "fixture-password")
        XCTAssertEqual(session.accessToken, "at")
        let call = try XCTUnwrap(transport.calls.first)
        XCTAssertEqual(call.method, "POST")
        XCTAssertEqual(call.url.path, "/functions/v1/uid-login")
        let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(call.body))
        XCTAssertEqual(body, ["uid": "1000000", "password": "fixture-password"])
    }

    func testUIDPasswordLoginMapsInvalidCredentialsAndRateLimit() async {
        for (status, code, expected) in [
            (400, "invalid_credentials", SupabaseError.invalidCredentials),
            (429, "over_request_rate_limit", SupabaseError.rateLimited)
        ] {
            let transport = StubAuthTransport(responses: [
                SupabaseTransportResponse(data: jsonData(["error_code": code]), statusCode: status)
            ])
            do {
                _ = try await makeService(transport).login(uid: "1000000", password: "wrong")
                XCTFail("Expected rejected login")
            } catch {
                XCTAssertEqual(error as? SupabaseError, expected)
            }
        }
    }

    func testSignOutOnlyRevokesCurrentSession() async throws {
        let transport = StubAuthTransport(responses: [
            SupabaseTransportResponse(data: Data(), statusCode: 204)
        ])
        await makeService(transport).logout(accessToken: "at")
        let call = try XCTUnwrap(transport.calls.first)
        XCTAssertEqual(call.url.path, "/auth/v1/logout")
        XCTAssertEqual(call.url.query, "scope=local")
    }

    // MARK: - OTP login endpoint

    func testLoginWithOTPUsesVerifyEndpointNotTokenGrant() async throws {
        // The old implementation POSTed token?grant_type=otp, which GoTrue
        // rejects as unsupported_grant_type; the 6-digit code must go to
        // /auth/v1/verify with type=email.
        let session = jsonData([
            "access_token": "at", "refresh_token": "rt",
            "user": ["id": "00000000-0000-0000-0000-000000000001", "email": "a@example.com"]
        ])
        let transport = StubAuthTransport(responses: [
            SupabaseTransportResponse(data: session, statusCode: 200)
        ])
        let result = try await makeService(transport).loginWithOTP(email: "A@Example.com", code: "123456")
        XCTAssertEqual(transport.calls.count, 1)
        let call = try XCTUnwrap(transport.calls.first)
        XCTAssertEqual(call.method, "POST")
        XCTAssertTrue(call.url.path.hasSuffix("/auth/v1/verify"), "expected /verify, got \(call.url.path)")
        XCTAssertNil(URLComponents(url: call.url, resolvingAgainstBaseURL: false)?.queryItems)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(call.body)) as? [String: String])
        XCTAssertEqual(body["type"], "email")
        XCTAssertEqual(body["email"], "a@example.com", "email must be normalized")
        XCTAssertEqual(body["token"], "123456")
        XCTAssertEqual(result.user.email, "a@example.com")
    }

    // MARK: - Signup response decoding

    func testRegisterDecodesPendingConfirmationUserShape() async throws {
        // With Confirm email on, signup returns the bare user object at the
        // top level — no nested `user`, no tokens.
        let pendingUser = jsonData([
            "id": "00000000-0000-0000-0000-000000000002",
            "email": "new@example.com",
            "aud": "authenticated",
            "email_confirmed": false,
            "confirmation_sent_at": "2026-11-21T16:50:43.835716572Z"
        ])
        let transport = StubAuthTransport(responses: [
            SupabaseTransportResponse(data: pendingUser, statusCode: 200)
        ])
        let response = try await makeService(transport).register(email: "new@example.com", password: "secret123")
        XCTAssertNil(response.session, "pending confirmation must not produce a session")
        XCTAssertEqual(response.user?.email, "new@example.com")
        XCTAssertEqual(response.user?.id, UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    }

    func testRegisterDecodesAutoConfirmSessionShape() async throws {
        // With auto-confirm, signup returns a session envelope.
        let session = jsonData([
            "access_token": "at", "refresh_token": "rt", "expires_in": 3600,
            "user": ["id": "00000000-0000-0000-0000-000000000003", "email": "auto@example.com"]
        ])
        let transport = StubAuthTransport(responses: [
            SupabaseTransportResponse(data: session, statusCode: 200)
        ])
        let response = try await makeService(transport).register(email: "auto@example.com", password: "secret123")
        let unwrapped = try XCTUnwrap(response.session)
        XCTAssertEqual(unwrapped.accessToken, "at")
        XCTAssertEqual(unwrapped.refreshToken, "rt")
        XCTAssertEqual(unwrapped.user.email, "auto@example.com")
        XCTAssertEqual(unwrapped.expiresIn, 3600)
    }

    // MARK: - Reset flow

    func testResetPasswordVerifiesThenUpdatesPassword() async throws {
        let session = jsonData([
            "access_token": "at", "refresh_token": "rt",
            "user": ["id": "00000000-0000-0000-0000-000000000004", "email": "r@example.com"]
        ])
        let transport = StubAuthTransport(responses: [
            SupabaseTransportResponse(data: session, statusCode: 200),
            SupabaseTransportResponse(data: jsonData(["msg": "ok"]), statusCode: 200)
        ])
        let result = try await makeService(transport).resetPassword(email: "r@example.com", code: "654321", password: "newsecret")
        XCTAssertEqual(transport.calls.count, 2)
        XCTAssertTrue(transport.calls[0].url.path.hasSuffix("/auth/v1/verify"))
        let verification = try XCTUnwrap(JSONSerialization.jsonObject(
            with: XCTUnwrap(transport.calls[0].body)
        ) as? [String: String])
        XCTAssertEqual(verification["type"], "recovery")
        XCTAssertEqual(transport.calls[1].method, "PUT")
        XCTAssertTrue(transport.calls[1].url.path.hasSuffix("/auth/v1/user"))
        XCTAssertEqual(result.accessToken, "at")
    }
}
