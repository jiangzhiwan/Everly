import EverlyKit
import SwiftUI

@main
struct EverlyApp: App {
    var body: some Scene {
        WindowGroup {
            AppRootView()
        }
    }
}

private struct AppRootView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewModel: AppShellViewModel?
    @State private var startupError: String?
    @State private var adultGate = AdultGateViewModel(store: Self.adultConfirmationStore())
    /// Cloud session owned at the root so the login gate and the app shell
    /// observe the same lifecycle (login, restore, logout, token loss).
    @StateObject private var accountSession = Self.makeAccountSession()
    @State private var didResolveLaunchGates = false

    private static func makeAccountSession() -> AccountSessionStore {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-testing"),
           ProcessInfo.processInfo.arguments.contains("-ui-require-login") {
            let transport = AuthUITestTransport()
            let fixture = ProcessInfo.processInfo.environment["EVERLY_UI_GATE_FIXTURE"] ?? UUID().uuidString
            return AccountSessionStore(
                authService: SupabaseAuthService(transport: transport),
                profileService: SupabaseProfileService(transport: transport),
                accountService: SupabaseAccountService(transport: transport),
                credentials: CloudCredentialStore(service: "com.everly.cloud.session.uitest." + fixture)
            )
        }
        #endif
        return AccountSessionStore()
    }

    private static func adultConfirmationStore() -> LocalAdultConfirmationStore {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-testing"),
           let value = ProcessInfo.processInfo.environment["EVERLY_UI_GATE_FIXTURE"],
           let id = UUID(uuidString: value) {
            return LocalAdultConfirmationStore {
                EverlyStorageLocation(
                    applicationSupportURL: FileManager.default.temporaryDirectory
                        .appendingPathComponent("Everly-AdultGate-" + id.uuidString, isDirectory: true)
                )
            }
        }
        #endif
        return LocalAdultConfirmationStore()
    }

    private var usesUITestFixture: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-ui-testing")
        #else
        return false
        #endif
    }

    /// The login gate sits in front of the adult gate. UI-test fixtures skip
    /// both unless explicitly requested with -ui-require-login.
    private var bypassesLoginGate: Bool {
        #if DEBUG
        if usesUITestFixture && !ProcessInfo.processInfo.arguments.contains("-ui-require-login") {
            return true
        }
        #endif
        return false
    }

    private var isAuthenticatedForEntry: Bool {
        bypassesLoginGate || accountSession.isAuthenticated
    }

    private var isAdultConfirmed: Bool {
        #if DEBUG
        if usesUITestFixture && !ProcessInfo.processInfo.arguments.contains("-ui-require-adult-gate") {
            return true
        }
        #endif
        return adultGate.isConfirmed
    }

    private var canEnterApp: Bool {
        didResolveLaunchGates && isAuthenticatedForEntry && isAdultConfirmed
    }

    private enum Screen: Equatable {
        case loading, login, adultGate, main, failure
    }

    private var screen: Screen {
        guard didResolveLaunchGates else { return .loading }
        guard isAuthenticatedForEntry else { return .login }
        guard isAdultConfirmed else { return .adultGate }
        if viewModel != nil { return .main }
        return startupError == nil ? .loading : .failure
    }

    var body: some View {
        ZStack {
            entryContent
                .id(screen)
                .transition(entryTransition)
        }
        .animation(reduceMotion ? nil : EverlyKitMotion.page, value: screen)
        .buttonStyle(EverlyKitPressStyle())
        .tint(EverlyKitTheme.thread)
        .task {
            adultGate.load()
            if !bypassesLoginGate { await accountSession.restoreIfNeeded() }
            didResolveLaunchGates = true
        }
        .onChange(of: isAuthenticatedForEntry) { _, signedIn in
            if !signedIn {
                viewModel?.prepareForSignOut()
                viewModel = nil
                startupError = nil
            }
        }
        .task(id: canEnterApp) {
            if canEnterApp { startApplicationIfNeeded() }
        }
    }

    private var entryTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        if screen == .main {
            return .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity)
        }
        return .opacity
    }

    @ViewBuilder
    private var entryContent: some View {
        switch screen {
        case .loading:
            launchLoading
        case .login:
            CloudLoginView(store: accountSession)
        case .adultGate:
            AdultGateView(viewModel: adultGate)
        case .main:
            if let viewModel {
                AppShellView(viewModel: viewModel)
            }
        case .failure:
            startupFailure
        }
    }

    private var launchLoading: some View {
        EverlyProgressView(size: .large)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .everlyPageBackground()
    }

    private var startupFailure: some View {
        VStack(spacing: 14) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(EverlyTheme.destructive)
            Text("本地存储无法打开")
                .font(.headline)
                .foregroundStyle(EverlyTheme.textPrimary)
            Text(startupError ?? AppLocalization.string("请稍后重试。"))
                .font(.subheadline)
                .foregroundStyle(EverlyTheme.textSecondary)
                .multilineTextAlignment(.center)
            EverlyButton(role: .prominent, action: {
                startupError = nil
                startApplicationIfNeeded()
            }) { Text("重试") }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .everlyPageBackground()
    }

    private func startApplicationIfNeeded() {
        guard canEnterApp, viewModel == nil, startupError == nil else { return }
        do {
            let dependencies = try usesUITestFixture
                ? AppDependencies.uiTesting(accountSession: accountSession)
                : AppDependencies.live(accountSession: accountSession)
            viewModel = AppShellViewModel(dependencies: dependencies)
        } catch {
            startupError = EverlyError.storageUnavailable.localizedDescription
        }
    }
}

#if DEBUG
/// Runs the real auth request encoder and response decoder without sending mail.
private actor AuthUITestTransport: SupabaseTransporting {
    private var subscriptionInterval = "monthly"

    func send(_ request: URLRequest) async throws -> SupabaseTransportResponse {
        let response: String
        switch request.url?.lastPathComponent {
        case "signup":
            response = #"{"id":"684CB7CE-81C7-4876-9B35-E713626351E9","email":"keyboard-regression@example.com"}"#
        case "token", "uid-login":
            if request.url?.query == "grant_type=refresh_token" {
                try await Task.sleep(for: .milliseconds(450))
            }
            response = #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","user":{"id":"684CB7CE-81C7-4876-9B35-E713626351E9","email":"keyboard-regression@example.com"}}"#
        case "get_my_uid":
            response = "1000000"
        case "get_my_account_state" where ProcessInfo.processInfo.arguments.contains("-ui-subscription-fixture"):
            response = subscriptionState
        case "subscription-simulator" where ProcessInfo.processInfo.arguments.contains("-ui-subscription-fixture"):
            guard let body = request.httpBody,
                  let checkout = try JSONSerialization.jsonObject(with: body) as? [String: String],
                  checkout["action"] == "checkout", checkout["product_code"] == "base",
                  let interval = checkout["billing_interval"], ["monthly", "annual"].contains(interval) else {
                return SupabaseTransportResponse(data: Data(), statusCode: 400)
            }
            subscriptionInterval = interval
            response = subscriptionState
        case "profiles":
            response = "[]"
        case "logout":
            response = "{}"
        default:
            return SupabaseTransportResponse(data: Data(), statusCode: 400)
        }
        return SupabaseTransportResponse(data: Data(response.utf8), statusCode: 200)
    }

    private var subscriptionState: String {
        """
        {"access":{"effective_tier":"base","source":"store"},
        "subscription":{"status":"active","plan":"base","billing_interval":"\(subscriptionInterval)","cancel_at_period_end":false},
        "credits":{"available":200,"reserved":0},
        "limits":{"max_characters":10,"max_conversations_per_character":3,"large_document_parsing":false,"daily_autonomous_interactions":30},
        "pricing":{},"usage_today":{}}
        """
    }
}
#endif
