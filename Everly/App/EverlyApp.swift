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
    @State private var viewModel: AppShellViewModel?
    @State private var startupError: String?
    @State private var adultGate = AdultGateViewModel(store: Self.adultConfirmationStore())
    /// Cloud session owned at the root so the login gate and the app shell
    /// observe the same lifecycle (login, restore, logout, token loss).
    @StateObject private var accountSession = AccountSessionStore()
    @State private var didAttemptSessionRestore = false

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
        isAuthenticatedForEntry && isAdultConfirmed
    }

    var body: some View {
        Group {
            if !canEnterApp {
                if !isAuthenticatedForEntry {
                    if !didAttemptSessionRestore || accountSession.isRestoring {
                        launchLoading
                    } else {
                        CloudLoginView(store: accountSession, onFinished: { })
                    }
                } else {
                    AdultGateView(viewModel: adultGate)
                }
            } else if let viewModel {
                AppShellView(viewModel: viewModel)
            } else if startupError != nil {
                startupFailure
            } else {
                launchLoading
            }
        }
        .tint(EverlyTheme.blue)
        .task {
            // Restore the stored session before the login gate decides what
            // to show, so a valid refresh token never flashes the login page.
            await accountSession.restoreIfNeeded()
            didAttemptSessionRestore = true
            adultGate.load()
        }
        .task(id: canEnterApp) {
            if canEnterApp { startApplicationIfNeeded() }
        }
    }

    private var launchLoading: some View {
        EverlyProgressView()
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
