import Testing
@testable import Everly

struct ProfileProgressTests {
    @Test func upgradeCarriesRemainingXPIntoNextLevel() {
        let start = ProfileProgress(xp: 0, achievements: [])
        #expect(start.level == 1)
        #expect(start.nextLevelXP == 100)
        let afterThreeDays = ProfileProgress(xp: 105, achievements: [])
        #expect(afterThreeDays.level == 2)
        #expect(afterThreeDays.levelXP == 5)
        #expect(afterThreeDays.nextLevelXP == 125)
        let exact = ProfileProgress(xp: 225, achievements: [])
        #expect(exact.level == 3)
        #expect(exact.levelXP == 0)
    }
}
