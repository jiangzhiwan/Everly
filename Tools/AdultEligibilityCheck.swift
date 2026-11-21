import Foundation

@main
@MainActor
struct AdultEligibilityCheck {
    private enum Failure: Error { case unexpected(String) }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            if FileManager.default.fileExists(atPath: root.path) {
                do { try FileManager.default.removeItem(at: root) }
                catch { FileHandle.standardError.write(Data("Could not remove the test directory.\n".utf8)) }
            }
        }
        guard let local = TimeZone(identifier: "Asia/Shanghai"),
              let utc = TimeZone(secondsFromGMT: 0) else { throw Failure.unexpected("Missing timezone") }
        let today = try date(2026, 11, 19, zone: local)
        let eighteen = try date(2008, 11, 19, zone: local)
        let underage = try date(2008, 11, 20, zone: local)
        let leapBirth = try date(2008, 2, 29, zone: local)
        try expect(!AdultEligibility.meetsMinimumAge(
            birthDate: leapBirth, on: date(2026, 2, 28, zone: local), timeZone: local
        ), "Leap day threshold allowed a minor")
        try expect(try AdultEligibility.meetsMinimumAge(
            birthDate: leapBirth, on: date(2026, 3, 1, zone: local), timeZone: local
        ), "Leap day threshold rejected an adult")
        let newLocalDay = try date(2026, 11, 19, hour: 17, zone: utc)
        try expect(AdultEligibility.meetsMinimumAge(birthDate: underage, on: newLocalDay, timeZone: local),
                   "Eligibility missed the local calendar day")
        try expect(!AdultEligibility.meetsMinimumAge(birthDate: today, on: underage, timeZone: local),
                   "Future date passed eligibility")

        let location = EverlyStorageLocation(applicationSupportURL: root)
        let store = LocalAdultConfirmationStore(location: { location })
        let gate = AdultGateViewModel(store: store, now: { today }, timeZone: { local })
        gate.load()
        try expect(!gate.isConfirmed && gate.issue == nil, "Fresh store did not require confirmation")
        gate.birthDate = eighteen
        gate.confirm()
        try expect(!gate.isConfirmed && gate.issue == .declarationNeeded, "Declaration could be bypassed")
        gate.declarationAccepted = true
        gate.birthDate = underage
        gate.confirm()
        try expect(!gate.isConfirmed && gate.issue == .ageRequirement, "Minor could confirm")
        try expect(try store.read() == nil, "Rejected attempts were persisted")
        gate.birthDate = eighteen
        gate.confirm()
        try expect(gate.isConfirmed && gate.birthDate == today && !gate.declarationAccepted,
                   "Valid confirmation did not admit the adult or clear the form")

        let file = location.directory.appendingPathComponent("AdultConfirmation.json")
        let payload = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        try expect((payload as? [String: Any]).map { Set($0.keys) } == ["version", "confirmedAt"],
                   "Confirmation retained identifying information")
        let reopened = AdultGateViewModel(store: store, now: { today }, timeZone: { local })
        reopened.load()
        try expect(reopened.isConfirmed, "Valid confirmation did not survive a restart")
        try Data("invalid".utf8).write(to: file, options: .atomic)
        reopened.load()
        try expect(!reopened.isConfirmed && reopened.issue == .storage, "Corrupt data opened the gate")
        let unavailable = AdultGateViewModel(store: UnavailableStore(), now: { today }, timeZone: { local })
        unavailable.birthDate = eighteen
        unavailable.declarationAccepted = true
        unavailable.confirm()
        try expect(!unavailable.isConfirmed && unavailable.issue == .storage, "Write failure opened the gate")
        print("Adult eligibility: day and leap year boundaries, declaration, durable confirmation, privacy, and fail-closed storage passed.")
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12, zone: TimeZone) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)) else {
            throw Failure.unexpected("Invalid fixture date")
        }
        return date
    }

    private static func expect(_ value: Bool, _ reason: String) throws {
        guard value else { throw Failure.unexpected(reason) }
    }

    private struct UnavailableStore: AdultConfirmationStoring {
        func read() throws -> AdultConfirmation? { nil }
        func save(_ confirmation: AdultConfirmation) throws { throw Failure.unexpected("Unwritable store") }
    }
}
