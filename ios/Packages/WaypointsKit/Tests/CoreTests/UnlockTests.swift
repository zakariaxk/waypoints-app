import Testing
@testable import Core

@Suite struct UnlockTableTests {
    @Test func oneUnlockPerKeyAndName() {
        #expect(Unlock.all.count == 27)
        #expect(Unlock.byKey.count == Unlock.all.count)
        #expect(Unlock.byName.count == Unlock.all.count)
        #expect(Unlock.all.filter(\.trail).map(\.name) == ["dash", "double", "chevrons", "dots", "checker", "tread", "comet"])
        #expect(Unlock.all.filter { !$0.trail }.count == 20)
    }

    @Test func planNinePointEightKeys() {
        #expect(Unlock.byKey["first_meet"] == Unlock(key: "first_meet", name: "lowrider", trail: false))
        #expect(Unlock.byName["rally"]?.key == "reports_10")
        #expect(Unlock.byName["time_attack"]?.key == "strip_10s")
        #expect(Unlock.byName["flatbed"]?.key == "convoy_lead")
        #expect(Unlock.byKey["posts_5"] == Unlock(key: "posts_5", name: "comet", trail: true))
        #expect(Unlock.byKey["made_up"] == nil)
    }

    @Test func neverForSpeedOnTheRoad() {
        // Plan 9.8: participation, never speed or distance. Only the virtual strip touches times.
        #expect(Unlock.all.allSatisfy { !$0.key.contains("speed") && !$0.key.contains("mph") && !$0.key.contains("km") })
    }
}
