import SwiftUI

struct CharacterAppearanceSheet: View {
    let characterID: String
    let store: CharacterAppearanceStore
    @ObservedObject var account: AccountSessionStore
    let onOpenPlans: () -> Void

    @Environment(\.everlyClosePage) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                section(.chatWallpaper) {
                    Picker(SubscriptionFeature.chatWallpaper.title, selection: selection(\.wallpaper)) {
                        ForEach(CharacterAppearance.Wallpaper.allCases, id: \.self) { style in
                            Label(style.title, systemImage: style.symbol).tag(style)
                        }
                    }
                    .accessibilityIdentifier("character.appearance.wallpaper")
                }
                section(.profileDecoration) {
                    Picker(SubscriptionFeature.profileDecoration.title, selection: selection(\.profileDecoration)) {
                        ForEach(CharacterAppearance.ProfileDecoration.allCases, id: \.self) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .accessibilityIdentifier("character.appearance.profileDecoration")
                }
            }
            .scrollContentBackground(.hidden)
            .everlyPageBackground()
            .navigationTitle("角色装扮")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: dismiss.callAsFunction) {
                        Label("返回", systemImage: "chevron.left")
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("character.appearance.back")
                }
            }
        }
    }

    private func section<Content: View>(
        _ feature: SubscriptionFeature, @ViewBuilder content: () -> Content
    ) -> some View {
        Section {
            if feature.isAvailable(to: account.effectiveTier) {
                content()
            } else {
                Button(action: onOpenPlans) {
                    Label(feature.localizedDescription, systemImage: "lock")
                }
            }
        }
    }

    private func selection<Value>(_ keyPath: WritableKeyPath<CharacterAppearance, Value>) -> Binding<Value> {
        Binding {
            store.appearance(for: characterID)[keyPath: keyPath]
        } set: { value in
            store.update(keyPath, to: value, for: characterID, tier: account.effectiveTier)
        }
    }
}
