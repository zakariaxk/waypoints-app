import EngineAudio
import PerformanceModel
import Testing
@testable import ModSimFeature

private let na = VehicleSpec(hpCrank: 460, torqueLbFt: 420, weightLb: 3705, redline: 7500, cylinders: 8, layout: .v, crankPlane: .cross)
private let turbo = VehicleSpec(hpCrank: 300, torqueLbFt: 300, weightLb: 3300, aspiration: .turbo, redline: 6500)
private let naMods = ModCatalog.available(for: na, platform: nil)
private let turboMods = ModCatalog.available(for: turbo, platform: nil)
private func mod(_ id: String) -> Mod { ModCatalog.mod(id)! }

@Suite struct ModTogglingTests {
    @Test func offRemovesOnlyThatMod() {
        #expect(ModRules.toggling(mod("catback"), in: ["catback", "x_pipe"]) == ["x_pipe"])
    }

    @Test func onDropsWhatItConflictsWith() {
        #expect(ModRules.toggling(mod("muffler_delete"), in: ["catback", "x_pipe"]) == ["muffler_delete", "x_pipe"])
    }

    @Test func onDropsWhatConflictsWithIt() {
        // The cat-back lists no conflicts; the straight pipe lists the cat-back.
        #expect(ModRules.toggling(mod("catback"), in: ["straight_pipe"]) == ["catback"])
    }

    @Test func oneForcedInductionSystemAtATime() {
        #expect(ModRules.toggling(mod("sc_roots"), in: ["turbo_kit_na", "catback"]) == ["sc_roots", "catback"])
    }

    @Test func stageTwoReplacesStageOne() {
        #expect(ModRules.toggling(mod("tune_s2_turbo"), in: ["tune_s1_turbo"]) == ["tune_s2_turbo"])
    }

    @Test func tunedMeansAnyTune() {
        #expect(!ModRules.tuned(["catback"]))
        #expect(ModRules.tuned(["catback", "tune_custom_na"]))
        #expect(!ModRules.tuned(["retired_mod"]))
    }
}

@Suite struct ModMissingTests {
    @Test func needsATuneOffersStageOne() {
        #expect(ModRules.missing(for: mod("headers_lt"), in: ["headers_lt"], available: naMods).map(\.id) == ["tune_s1_na"])
    }

    @Test func anyTuneSatisfiesNeedsATune() {
        #expect(ModRules.missing(for: mod("headers_lt"), in: ["headers_lt", "tune_custom_na"], available: naMods).isEmpty)
    }

    @Test func requiredTuneIsOfferedOnce() {
        // E85 requires the Stage 1 tune by id; it must not appear twice.
        #expect(ModRules.missing(for: mod("e85_na"), in: ["e85_na"], available: naMods).map(\.id) == ["tune_s1_na"])
        #expect(ModRules.missing(for: mod("e85_na"), in: ["e85_na", "tune_custom_na"], available: naMods).isEmpty)
    }

    @Test func stageTwoNeedsItsBoltOns() {
        let missing = ModRules.missing(for: mod("tune_s2_turbo"), in: ["tune_s2_turbo"], available: turboMods)
        #expect(missing.map(\.id) == ["downpipe", "intake_cai_turbo"])
        #expect(ModRules.missing(for: mod("tune_s2_turbo"), in: ["tune_s2_turbo", "downpipe", "intake_cai_turbo"],
                                 available: turboMods).isEmpty)
    }

    @Test func nothingOnOfferMeansNothingToAdd() {
        // No tune is available: there is nothing the prompt could add, so there is no prompt.
        #expect(ModRules.missing(for: mod("headers_lt"), in: ["headers_lt"], available: [mod("headers_lt")]).isEmpty)
        #expect(ModRules.missing(for: mod("catback"), in: ["catback"], available: naMods).isEmpty)
    }
}

@Suite struct SoundRecipeTests {
    @Test func stockFollowsTheEngine() {
        let p = SoundProfile.from(na, mods: [])
        #expect(p.redline == 7500 && !p.whistle && !p.whine && p.resonator && p.gainDb == 0)
        #expect(SoundProfile.from(turbo, mods: []).whistle)
        var sc = na; sc.aspiration = .supercharged
        #expect(SoundProfile.from(sc, mods: []).whine)
    }

    @Test func modsStackAndGainIsCapped() {
        let p = SoundProfile.from(na, mods: [mod("straight_pipe"), mod("headers_lt"), mod("catback"), mod("tune_burble")])
        #expect(p.gainDb == 14)
        #expect(!p.resonator && p.crackle)
        #expect(abs(p.cutoffScale - 2.5 * 1.3) < 1e-9)
    }

    @Test func aSuperchargerDrownsTheWhistle() {
        let p = SoundProfile.from(turbo, mods: [mod("sc_centrifugal")])
        #expect(p.whine && !p.whistle)
    }
}
