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

    private var canEnterApp: Bool {
        #if DEBUG
        if usesUITestFixture && !ProcessInfo.processInfo.arguments.contains("-ui-require-adult-gate") {
            return true
        }
        #endif
        return adultGate.isConfirmed
    }

    var body: some View {
        Group {
            if !canEnterApp {
                AdultGateView(viewModel: adultGate)
            } else if let viewModel {
                AppShellView(viewModel: viewModel)
            } else if startupError != nil {
                startupFailure
            } else {
                EverlyProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .everlyPageBackground()
            }
        }
        .tint(EverlyTheme.blue)
        .task(id: canEnterApp) {
            if canEnterApp { startApplicationIfNeeded() }
            else if !usesUITestFixture || ProcessInfo.processInfo.environment["EVERLY_UI_GATE_FIXTURE"] != nil {
                adultGate.load()
            }
        }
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
            let dependencies = try usesUITestFixture ? AppDependencies.uiTesting() : AppDependencies.live()
            viewModel = AppShellViewModel(dependencies: dependencies)
        } catch {
            startupError = EverlyError.storageUnavailable.localizedDescription
        }
    }
}
