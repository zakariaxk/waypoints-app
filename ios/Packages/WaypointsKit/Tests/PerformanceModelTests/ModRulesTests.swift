import Testing
@testable import PerformanceModel

private let na = VehicleSpec(hpCrank: 460, torqueLbFt: 420, weightLb: 3705, redline: 7500, cylinders: 8, layout: .v, crankPlane: .cross)
private let turbo = VehicleSpec(hpCrank: 300, torqueLbFt: 300, weightLb: 3300, aspiration: .turbo, redline: 6500)
private let naMods = ModCatalog.available(for: na, platform: nil)
private let turboMods = ModCatalog.available(for: turbo, platform: nil)
private func mod(_ id: String) -> Mod { ModCatalog.mod(id)! }

@Suite struct ModTogglingTests {
    @Test func offRemovesOnlyThatMod() {
        #expect(ModCatalog.toggling(mod("catback"), in: ["catback", "x_pipe"]) == ["x_pipe"])
    }

    @Test func onDropsWhatItConflictsWith() {
        #expect(ModCatalog.toggling(mod("muffler_delete"), in: ["catback", "x_pipe"]) == ["muffler_delete", "x_pipe"])
    }

    @Test func onDropsWhatConflictsWithIt() {
        // The cat-back lists no conflicts; the straight pipe lists the cat-back.
        #expect(ModCatalog.toggling(mod("catback"), in: ["straight_pipe"]) == ["catback"])
    }

    @Test func oneForcedInductionSystemAtATime() {
        #expect(ModCatalog.toggling(mod("sc_roots"), in: ["turbo_kit_na", "catback"]) == ["sc_roots", "catback"])
    }

    @Test func unknownIdsAreKeptUnlessListedAsConflicts() {
        #expect(ModCatalog.toggling(mod("catback"), in: ["retired_mod"]) == ["retired_mod", "catback"])
        #expect(ModCatalog.switchingOn(mod("muffler_delete"), in: ["catback", "retired_mod"]) == ["muffler_delete", "retired_mod"])
    }

    @Test func switchingOnWhatIsAlreadyOnChangesNothing() {
        #expect(ModCatalog.switchingOn(mod("turbo_kit_na"), in: ["turbo_kit_na", "catback"]) == ["turbo_kit_na", "catback"])
    }

    @Test func stageTwoReplacesStageOne() {
        #expect(ModCatalog.toggling(mod("tune_s2_turbo"), in: ["tune_s1_turbo"]) == ["tune_s2_turbo"])
    }

    @Test func tunedMeansAnyTune() {
        #expect(!ModCatalog.tuned(["catback"]))
        #expect(ModCatalog.tuned(["catback", "tune_custom_na"]))
        #expect(!ModCatalog.tuned(["retired_mod"]))
    }
}

@Suite struct ModMissingTests {
    @Test func needsATuneOffersStageOne() {
        #expect(ModCatalog.missing(for: mod("headers_lt"), in: ["headers_lt"], available: naMods).map(\.id) == ["tune_s1_na"])
    }

    @Test func anyTuneSatisfiesNeedsATune() {
        #expect(ModCatalog.missing(for: mod("headers_lt"), in: ["headers_lt", "tune_custom_na"], available: naMods).isEmpty)
    }

    @Test func requiredTuneIsOfferedOnce() {
        // E85 requires the Stage 1 tune by id; it must not appear twice.
        #expect(ModCatalog.missing(for: mod("e85_na"), in: ["e85_na"], available: naMods).map(\.id) == ["tune_s1_na"])
        #expect(ModCatalog.missing(for: mod("e85_na"), in: ["e85_na", "tune_custom_na"], available: naMods).isEmpty)
    }

    @Test func stageTwoNeedsItsBoltOns() {
        let missing = ModCatalog.missing(for: mod("tune_s2_turbo"), in: ["tune_s2_turbo"], available: turboMods)
        #expect(missing.map(\.id) == ["downpipe", "intake_cai_turbo"])
        #expect(ModCatalog.missing(for: mod("tune_s2_turbo"), in: ["tune_s2_turbo", "downpipe", "intake_cai_turbo"],
                                 available: turboMods).isEmpty)
    }

    @Test func nothingOnOfferMeansNothingToAdd() {
        // No tune is available: there is nothing the prompt could add, so there is no prompt.
        #expect(ModCatalog.missing(for: mod("headers_lt"), in: ["headers_lt"], available: [mod("headers_lt")]).isEmpty)
        #expect(ModCatalog.missing(for: mod("catback"), in: ["catback"], available: naMods).isEmpty)
    }
}
