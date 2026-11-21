import Observation

@MainActor
@Observable
final class AutomationSettingsViewModel {
    private let store: any AutomationPreferencesStoring
    var onChange: (() -> Void)?
    private var storedPreferences: AutomationPreferences
    var preferences: AutomationPreferences {
        get { storedPreferences }
        set {
            guard newValue != storedPreferences else { return }
            store.save(newValue)
            let updated = store.read()
            guard updated != storedPreferences else { return }
            storedPreferences = updated
            onChange?()
        }
    }

    func reload() { storedPreferences = store.read() }

    init(store: any AutomationPreferencesStoring) {
        self.store = store
        storedPreferences = store.read()
    }
}
