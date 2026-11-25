import EverlyKit
import SwiftUI

struct PeachCompanionProgress: Decodable, Sendable {
    let balance: Int64
    let affection: Int64
    let unlockedDates: [Int]

    enum CodingKeys: String, CodingKey {
        case balance, affection
        case unlockedDates = "unlocked_dates"
    }
}

struct PeachGiftView: View {
    @ObservedObject var store: AccountSessionStore
    let recipientID: String
    let onSend: (PeachGift) async throws -> Void
    @Environment(\.everlyClosePage) private var close
    @State private var selected: PeachGift?
    @State private var isSending = false
    @State private var error: String?

    var body: some View {
        SettingsPage(title: "送礼物", onBack: { if !isSending { close() } }) {
            Label { Text(store.peachCoinBalance.formatted()) } icon: { AccountArtwork.peachCoin.icon(size: 34) }
            if let error { Text(error).foregroundStyle(EverlyTheme.destructive) }
            ForEach(PeachGift.catalog) { gift in
                EverlyButton(role: .quiet) {
                    selected = gift
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(AppLocalization.string(gift.name)).font(.headline)
                        Text(AppLocalization.string(gift.note)).font(.footnote)
                        Text(AppLocalization.format("%lld 枚桃心币", gift.price)).font(.caption)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(isSending || !store.isAuthenticated || (gift.price > store.peachCoinBalance && !store.hasPendingPeachGift(recipientID, item: gift.id)))
            }
        }
        .everlyPageBackDisabled(isSending)
        .task { await store.refreshAccountData() }
        .everlyDialog("确认送礼", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }), presenting: selected) { gift in
            EverlyDialogAction("确认送出") {
                isSending = true
                Task {
                    defer { isSending = false }
                    do { try await onSend(gift); close() }
                    catch { self.error = store.friendlyMessage(for: error) }
                }
            }
            EverlyDialogAction("取消", role: .cancel) {}
        } message: { gift in
            Text(AppLocalization.format("%lld 枚桃心币", gift.price))
        }
    }
}

struct PeachDatesView: View {
    @ObservedObject var store: AccountSessionStore
    let companionID: String
    @Environment(\.everlyClosePage) private var close
    @State private var progress: PeachCompanionProgress?
    @State private var playing: PeachDate?
    @State private var pending: PeachDate?
    @State private var choice: Int?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        SettingsPage(title: "约会剧情", onBack: {
            guard !busy else { return }
            if playing != nil { playing = nil; choice = nil } else { close() }
        }) {
            if let error { Text(error).foregroundStyle(EverlyTheme.destructive) }
            if let playing {
                Text(AppLocalization.string(playing.title)).font(.title2.bold())
                Text(AppLocalization.string(playing.opening))
                if let choice {
                    Text(AppLocalization.string(playing.endings[choice])).padding().everlySurface()
                    EverlyButton { self.choice = nil } label: { Text("重新游玩") }
                } else {
                    ForEach(playing.choices.indices, id: \.self) { index in
                        EverlyButton { choice = index } label: { Text(AppLocalization.string(playing.choices[index])) }
                    }
                }
            } else {
                if let progress { Text(AppLocalization.format("好感度 %lld", progress.affection)) }
                ForEach(PeachDate.catalog) { scene in
                    let unlocked = progress?.unlockedDates.contains(scene.id) == true
                    VStack(alignment: .leading, spacing: 8) {
                        Text(AppLocalization.string(scene.title)).font(.headline)
                        if !unlocked {
                            let gifts = PeachGift.catalog.filter { scene.giftIDs.contains($0.id) }.map { AppLocalization.string($0.name) }.joined(separator: ", ")
                            Text(AppLocalization.format("指定礼物：%@ · 好感度 %lld", gifts, Int64(scene.affection))).font(.footnote)
                        }
                        EverlyButton(role: .prominent) {
                            if unlocked { playing = scene; choice = nil } else { pending = scene }
                        } label: {
                            Text(unlocked ? AppLocalization.string("开始约会") : AppLocalization.format("%lld 枚桃心币解锁", scene.price))
                        }
                        .disabled(busy || progress == nil || (!unlocked && store.peachCoinBalance < scene.price))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding().everlySurface()
                }
            }
        }
        .everlyPageBackDisabled(busy)
        .task { await load() }
        .everlyDialog("确认解锁", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { scene in
            EverlyDialogAction("确认解锁") {
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        progress = try await store.peachCompanion(companionID, action: "date", item: scene.id, key: UUID())
                        playing = scene
                        choice = nil
                    } catch { self.error = store.friendlyMessage(for: error) }
                }
            }
            EverlyDialogAction("取消", role: .cancel) {}
        } message: { scene in
            Text(AppLocalization.format("%lld 枚桃心币", scene.price))
        }
    }

    private func load() async {
        do { progress = try await store.peachCompanion(companionID) }
        catch { self.error = store.friendlyMessage(for: error) }
    }
}
