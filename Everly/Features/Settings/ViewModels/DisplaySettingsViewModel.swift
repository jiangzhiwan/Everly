import Observation

@MainActor
@Observable
final class DisplaySettingsViewModel {
    private let store: any DisplayPreferencesStoring
    private(set) var preferences: DisplayPreferences

    init(store: any DisplayPreferencesStoring) {
        self.store = store
        preferences = store.read()
    }

    func reload() { preferences = store.read() }

    func set<Value>(_ keyPath: WritableKeyPath<DisplayPreferences, Value>, to value: Value) {
        var updated = preferences
        updated[keyPath: keyPath] = value
        guard updated != preferences else { return }
        store.save(updated)
        preferences = store.read()
    }
}
