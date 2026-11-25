import SwiftUI

struct SettingsDestinationView: View {
    let route: ProfileRoute
    let modelServicesViewModel: ModelServicesSettingsViewModel
    let profileViewModel: ProfileFeatureViewModel
    let displayViewModel: DisplaySettingsViewModel
    let automationViewModel: AutomationSettingsViewModel
    let lifeDataViewModel: LifeDataSettingsViewModel
    let localDataViewModel: LocalDataSettingsViewModel
    let localIssuesViewModel: LocalIssuesViewModel
    let backupExportViewModel: BackupExportViewModel
    let backupRestoreViewModel: BackupRestoreViewModel
    /// Cloud session shared by the profile settings and account routes.
    var accountSession: AccountSessionStore?
    let beforeRestore: () async -> Void
    let onRestored: () async -> Void
    let onClearLocalData: (Set<LocalDataCategory>, Bool) async -> Bool
    let onDeleteModelConfigurations: () async -> Bool
    let onProfileSaved: () -> Void
    let onBack: () -> Void

    init(
        route: ProfileRoute,
        modelServicesViewModel: ModelServicesSettingsViewModel,
        profileViewModel: ProfileFeatureViewModel,
        displayViewModel: DisplaySettingsViewModel,
        automationViewModel: AutomationSettingsViewModel,
        lifeDataViewModel: LifeDataSettingsViewModel,
        localDataViewModel: LocalDataSettingsViewModel,
        localIssuesViewModel: LocalIssuesViewModel,
        backupExportViewModel: BackupExportViewModel,
        backupRestoreViewModel: BackupRestoreViewModel,
        accountSession: AccountSessionStore? = nil,
        beforeRestore: @escaping () async -> Void,
        onRestored: @escaping () async -> Void,
        onClearLocalData: @escaping (Set<LocalDataCategory>, Bool) async -> Bool,
        onDeleteModelConfigurations: @escaping () async -> Bool,
        onProfileSaved: @escaping () -> Void,
        onBack: @escaping () -> Void
    ) {
        self.route = route
        self.modelServicesViewModel = modelServicesViewModel
        self.profileViewModel = profileViewModel
        self.displayViewModel = displayViewModel
        self.automationViewModel = automationViewModel
        self.lifeDataViewModel = lifeDataViewModel
        self.localDataViewModel = localDataViewModel
        self.localIssuesViewModel = localIssuesViewModel
        self.backupExportViewModel = backupExportViewModel
        self.backupRestoreViewModel = backupRestoreViewModel
        self.accountSession = accountSession
        self.beforeRestore = beforeRestore
        self.onRestored = onRestored
        self.onClearLocalData = onClearLocalData
        self.onDeleteModelConfigurations = onDeleteModelConfigurations
        self.onProfileSaved = onProfileSaved
        self.onBack = onBack
    }

    @ViewBuilder
    var body: some View {
        switch route {
        case .personalProfile:
            PersonalProfileSettingsView(
                viewModel: profileViewModel,
                account: accountSession,
                avatarFrame: accountSession?.visibleAppearance.avatarFrame ?? .standard,
                onSaved: onProfileSaved,
                onBack: onBack
            )
        case .cloudAccount, .subscriptionPlans, .creditStatement:
            if let accountSession {
                CloudAccountView(
                    store: accountSession,
                    onBack: onBack
                )
            } else {
                EverlyProgressView()
            }
        case .achievements, .announcements, .companionAlarms, .settingsIndex, .peachCoinStore:
            EmptyView()
        case .modelServices:
            ModelServicesSettingsView(viewModel: modelServicesViewModel, onBack: onBack)
        case .display:
            DisplaySettingsView(viewModel: displayViewModel, onBack: onBack)
        case .notifications:
            NotificationSettingsView(viewModel: automationViewModel, onBack: onBack)
        case .media:
            MediaSettingsView(viewModel: profileViewModel, onBack: onBack)
        case .permissions:
            PermissionSettingsView(viewModel: lifeDataViewModel, onBack: onBack)
        case .localData:
            LocalDataSettingsView(
                viewModel: localDataViewModel,
                backupExportViewModel: backupExportViewModel,
                backupRestoreViewModel: backupRestoreViewModel,
                beforeRestore: beforeRestore,
                onRestored: onRestored,
                onClear: onClearLocalData,
                onDeleteModelConfigurations: onDeleteModelConfigurations,
                onBack: onBack
            )
        case .about:
            AboutEverlyView(issues: localIssuesViewModel, onBack: onBack)
        }
    }
}
