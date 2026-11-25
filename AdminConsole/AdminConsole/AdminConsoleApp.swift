import EverlyKit
import SwiftUI

// MARK: - App model

/// Single source of truth for credentials + derived API clients. Every module
/// reaches its clients through this object.
@MainActor
final class AppModel: ObservableObject {
    @Published var credentials: Credentials?
    @Published var banner: OpError?

    private let store = CredentialStore.shared

    init() {
        credentials = store.credentials
    }

    var isConfigured: Bool { credentials?.isValid == true }

    var service: ServiceRoleClient? {
        guard let credentials, let url = credentials.normalizedProjectURL, credentials.isValid
        else { return nil }
        return ServiceRoleClient(baseURL: url, serviceKey: credentials.serviceRoleKey)
    }

    var management: ManagementClient? {
        guard let credentials, credentials.isValid else { return nil }
        return ManagementClient(
            token: credentials.managementToken.trimmingCharacters(in: .whitespaces),
            projectRef: credentials.projectRef.trimmingCharacters(in: .whitespaces))
    }

    func save(_ credentials: Credentials) throws {
        try store.save(credentials)
        self.credentials = credentials
    }

    func signOut() {
        store.clear()
        credentials = nil
    }

    /// Show a non-blocking error banner. Task cancellation is benign (SwiftUI
    /// cancels loads when views disappear) and must not alarm the operator.
    func report(_ error: Error, context: String) {
        if error is CancellationError { return }
        if let urlError = error as? URLError, urlError.code == .cancelled { return }
        if let opError = error as? OpError {
            banner = opError
        } else {
            banner = OpError(context, error.localizedDescription)
        }
    }
}

// MARK: - App entry

@main
struct AdminConsoleApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Everly Ops Console") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 1100, minHeight: 700)
                .background { AdminCanvas() }
                .toolbarBackground(.hidden, for: .windowToolbar)
        }
        .windowStyle(.automatic)
    }
}

// MARK: - Root / sidebar

enum SidebarSection: String, CaseIterable, Identifiable {
    case dashboard = "统计看板"
    case users = "用户管理"
    case tables = "数据浏览"
    case credits = "积分与订阅"
    case announcements = "邮件与公告"
    case sql = "SQL 控制台"
    case functions = "Edge Functions"
    case storage = "存储"
    case authConfig = "Auth 配置"
    case settings = "设置"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .dashboard: return "chart.bar.doc.horizontal"
        case .users: return "person.2"
        case .tables: return "tablecells"
        case .credits: return "creditcard"
        case .announcements: return "megaphone"
        case .sql: return "chevron.left.forwardslash.chevron.right"
        case .functions: return "function"
        case .storage: return "externaldrive"
        case .authConfig: return "gearshape.2"
        case .settings: return "slider.horizontal.3"
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selection: SidebarSection = .dashboard

    var body: some View {
        Group {
            if model.isConfigured {
                NavigationSplitView {
                    sidebar
                } detail: {
                    VStack(spacing: 0) {
                        if selection != .announcements {
                            AdminPageHeading(selection.rawValue, symbol: selection.symbol)
                                .padding(.horizontal, 20)
                                .padding(.top, 16)
                                .padding(.bottom, 8)
                        }
                        detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .background { AdminCanvas() }
                }
            } else {
                OnboardingView().background { AdminCanvas() }
            }
        }
        .tint(EverlyKitTheme.thread)
        .alert(
            model.banner?.title ?? "错误",
            isPresented: Binding(
                get: { model.banner != nil },
                set: { if !$0 { model.banner = nil } })
        ) {
            Button("好") {}
        } message: {
            Text(model.banner?.detail ?? "")
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Section("运营") {
                ForEach(SidebarSection.allCases.filter { $0 != .settings }) { section in
                    Label(section.rawValue, systemImage: section.symbol)
                        .tag(section)
                }
            }
            Section("账户") {
                Label(SidebarSection.settings.rawValue, systemImage: SidebarSection.settings.symbol)
                    .tag(SidebarSection.settings)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background { EverlyKitTheme.surface.ignoresSafeArea() }
        .frame(minWidth: 200)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 10) {
                EverlySilkHeart().frame(width: 25, height: 15)
                Text("Everly").font(.system(size: 24, weight: .semibold, design: .serif))
                Spacer()
            }
            .foregroundStyle(EverlyKitTheme.thread)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("项目 \(model.credentials?.projectRef ?? "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("退出登录（清除凭证）") {
                    model.signOut()
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .dashboard:
            DashboardView()
        case .users:
            UsersView()
        case .tables:
            TableBrowserView()
        case .credits:
            CreditsView()
        case .announcements:
            AnnouncementsAdminView()
        case .sql:
            SQLConsoleView()
        case .functions:
            FunctionsView()
        case .storage:
            StorageView()
        case .authConfig:
            AuthConfigView()
        case .settings:
            SettingsView()
        }
    }
}
