import Foundation
import Observation

@MainActor
@Observable
final class AdultGateViewModel {
    enum Issue: Equatable {
        case declarationNeeded, ageRequirement, storage

        var localizedTitle: String {
            let key: String
            switch self {
            case .declarationNeeded: key = "请勾选成年声明。"
            case .ageRequirement: key = "未达到 18 岁，无法进入久伴。"
            case .storage: key = "无法读取或保存本机成年确认，请重试。"
            }
            return AppLocalization.string(key)
        }
    }

    private let store: any AdultConfirmationStoring
    private let now: () -> Date
    private let timeZone: () -> TimeZone
    private(set) var isConfirmed = false
    private(set) var issue: Issue?
    var birthDate: Date
    var declarationAccepted = false

    init(
        store: any AdultConfirmationStoring,
        now: @escaping () -> Date = { .now },
        timeZone: @escaping () -> TimeZone = { .current }
    ) {
        self.store = store
        self.now = now
        self.timeZone = timeZone
        birthDate = now()
    }

    var latestBirthDate: Date { now() }

    func load() {
        do {
            let confirmation = try store.read()
            isConfirmed = confirmation?.isValid(on: now()) == true
            issue = nil
        } catch {
            isConfirmed = false
            issue = .storage
        }
    }

    func confirm() {
        guard declarationAccepted else { issue = .declarationNeeded; return }
        let date = now()
        guard AdultEligibility.meetsMinimumAge(birthDate: birthDate, on: date, timeZone: timeZone()) else {
            issue = .ageRequirement
            return
        }
        do {
            try store.save(AdultConfirmation(confirmedAt: date))
            birthDate = date
            declarationAccepted = false
            issue = nil
            isConfirmed = true
        } catch {
            issue = .storage
        }
    }
}
