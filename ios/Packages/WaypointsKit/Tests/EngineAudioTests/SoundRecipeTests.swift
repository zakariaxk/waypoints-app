import PerformanceModel
import Testing
@testable import EngineAudio

private let na = VehicleSpec(hpCrank: 460, torqueLbFt: 420, weightLb: 3705, redline: 7500, cylinders: 8, layout: .v, crankPlane: .cross)
private let turbo = VehicleSpec(hpCrank: 300, torqueLbFt: 300, weightLb: 3300, aspiration: .turbo, redline: 6500)
private func mod(_ id: String) -> Mod { ModCatalog.mod(id)! }

@Suite struct SoundRecipeTests {
    @Test func stockFollowsTheEngine() {
        let p = SoundProfile.from(na, mods: [])
        #expect(p.redline == 7500 && !p.whistle && !p.whine && p.resonator && p.gainDb == 0)
        #expect(SoundProfile.from(turbo, mods: []).whistle)
        var sc = na; sc.aspiration = .supercharged
        #expect(SoundProfile.from(sc, mods: []).whine)
        #expect(p.layout == .crossPlaneV8)
        var v6 = na; v6.cylinders = 6
        #expect(SoundProfile.from(v6, mods: []).layout == .v6)   // T-G5: a V6 was played as an inline-6
        v6.layout = .inline
        #expect(SoundProfile.from(v6, mods: []).layout == .inline6)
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
