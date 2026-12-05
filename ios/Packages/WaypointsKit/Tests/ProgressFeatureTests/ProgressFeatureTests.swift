import Core
import DesignSystem
import Testing
@testable import ProgressFeature

@Suite struct UnlockTests {
    @Test func firstRunMarksEverythingSeen() {
        let r = ProgressFeature.announce(earned: ["first_meet", "reports_1"], seenRaw: "")
        #expect(r.key == nil)
        #expect(r.seenRaw == "-,first_meet,reports_1")
        // Even with nothing earned the sentinel is stored, so the next earn is announced.
        #expect(ProgressFeature.announce(earned: [], seenRaw: "").seenRaw == "-")
        #expect(ProgressFeature.announce(earned: ["roads_5"], seenRaw: "-").key == "roads_5")
    }

    @Test func announcesFirstUnseenKnownKey() {
        let r = ProgressFeature.announce(earned: ["first_meet", "made_up", "host_3"], seenRaw: "-,first_meet")
        #expect(r.key == "host_3")   // an unknown key never blocks a real unlock
        #expect(r.seenRaw == "-,first_meet")
        #expect(ProgressFeature.announce(earned: ["first_meet"], seenRaw: "-,first_meet").key == nil)
    }

    @Test func dismissingAppendsTheKey() {
        #expect(ProgressFeature.seen("-,a", adding: "b") == "-,a,b")
        #expect(ProgressFeature.seen("", adding: "b") == "b")
        let raw = ProgressFeature.seen("-", adding: "host_3")
        #expect(ProgressFeature.announce(earned: ["host_3"], seenRaw: raw).key == nil)
    }

    @Test func unlockTableMatchesTheIconSet() {
        // Core cannot see DesignSystem, so the drift check against the drawn icons lives here.
        #expect(Set(Unlock.all.filter { !$0.trail }.map(\.name)) == Set(MapIconSet.earnedVehicles))
        #expect(Set(Unlock.all.filter(\.trail).map(\.name)) == Set(MapIconSet.trails.filter { $0 != "none" }))
    }
}
