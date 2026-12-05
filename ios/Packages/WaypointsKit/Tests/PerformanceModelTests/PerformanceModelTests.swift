import Core
import Foundation
import Testing
@testable import PerformanceModel

private func near(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { abs(a - b) <= tol }
private let na = VehicleSpec(hpCrank: 400, torqueLbFt: 400, weightLb: 3600, redline: 7000, cylinders: 8, layout: .v)
private let turbo = VehicleSpec(hpCrank: 300, torqueLbFt: 300, weightLb: 3300, aspiration: .turbo, redline: 6500)
private func mod(_ id: String) -> Mod { ModCatalog.mod(id)! }

@Suite struct TorqueCurveTests {
    @Test func naturallyAspiratedLowEndShape() {
        // x clamps to 0.1: 0.72 + 0.28 sin(0.1 / 0.6 · π/2).
        #expect(near(torque(at: 700, spec: na), 400 * 0.7924693326287058))
        #expect(torque(at: 0, spec: na) == torque(at: 700, spec: na))
        #expect(torque(at: 0, spec: na).isFinite)
    }

    @Test func turboAndSuperchargerLowEndShape() {
        #expect(near(torque(at: 650, spec: turbo), 300 * (0.55 + 1.5 * 0.1)))
        var sc = na; sc.aspiration = .supercharged
        #expect(near(torque(at: 700, spec: sc), 400 * 0.9))
    }

    @Test func plateauIsTorqueLimitedBelowPowerPeak() {
        // At 4200 rpm the power cap is 400 · 5252 / 4200 = 500 lb-ft, above peak torque.
        #expect(near(torque(at: 4200, spec: na), 400))
    }

    @Test func followsRatedPowerAndFadesAtRedline() {
        // Flat power between the torque peak and 92% of redline.
        #expect(near(torque(at: 6000, spec: na) * 6000 / 5252, 400))
        // 12% down at redline naturally aspirated, 4% turbocharged.
        #expect(near(torque(at: 7000, spec: na) * 7000 / 5252, 400 * 0.88))
        #expect(near(torque(at: 6500, spec: turbo) * 6500 / 5252, 300 * 0.96))
    }

    @Test(arguments: ReferenceCars.all.map(\.spec))
    func curveNeverExceedsRatedPowerAndReachesIt(_ spec: VehicleSpec) {
        let c = curve(for: spec, step: 50)
        #expect(c.first?.rpm == 1000)
        #expect(c.last!.rpm <= spec.redline)
        #expect(c.allSatisfy { $0.hp <= spec.hpCrank + 1e-6 && $0.torque <= spec.torqueLbFt + 1e-6 && $0.hp > 0 })
        #expect(c.map(\.hp).max()! >= spec.hpCrank * 0.97)
        #expect(c.allSatisfy { near($0.hp, $0.torque * $0.rpm / 5252) })
    }
}

@Suite struct ModifiedTests {
    @Test func noModsIsTheStockSpec() {
        #expect(modified(na, mods: [], high: false) == na)
        #expect(modified(na, mods: [], high: true) == na)
    }

    @Test func singleBreathingModAtBothEnds() {
        let intake = mod("intake_cai_na")   // 0–2% NA
        #expect(near(modified(na, mods: [intake], high: false).hpCrank, 400))
        #expect(near(modified(na, mods: [intake], high: true).hpCrank, 408))
    }

    @Test func breathingSaturates() {
        // Cat-back 3% and intake 2%: 8% · (1 − (1 − 3/8)(1 − 2/8)) = 4.25%, not 5%.
        let s = modified(na, mods: [mod("catback"), mod("intake_cai_na")], high: true)
        #expect(near(s.hpCrank, 400 * 1.0425))
        // Every breathing part together still stays under the 8% ceiling.
        let all = ModCatalog.all.filter { ($0.category == .intake || $0.category == .exhaust) && !$0.requiresTune }
        #expect(modified(na, mods: all, high: true).hpCrank < 400 * 1.08)
    }

    @Test func requiresTuneGivesAQuarterWithoutATune() {
        let headers = mod("headers_lt")      // 4–7%, needs a tune
        #expect(near(modified(na, mods: [headers], high: true).hpCrank, 400 * 1.0175))
        let tuned = modified(na, mods: [headers, mod("tune_s1_na")], high: true)
        #expect(near(tuned.hpCrank, 400 * 1.07 * 1.05))
    }

    @Test func turboTuneMultiplies() {
        #expect(near(modified(turbo, mods: [mod("tune_s1_turbo")], high: false).hpCrank, 345))
        #expect(near(modified(turbo, mods: [mod("tune_s1_turbo")], high: true).hpCrank, 390))
        let e85 = modified(turbo, mods: [mod("tune_s1_turbo"), mod("e85_turbo")], high: true)
        #expect(near(e85.hpCrank, 300 * 1.3 * 1.2))
    }

    @Test func modsForAnotherAspirationAreIgnored() {
        #expect(modified(turbo, mods: [mod("headers_lt"), mod("tune_s1_na"), mod("sc_roots")], high: true) == turbo)
        #expect(modified(na, mods: [mod("tune_s1_turbo"), mod("downpipe")], high: true) == na)
    }

    @Test func platformKitReplacesBreathingAndTune() {
        let kit = mod("s650_whipple_fp")
        for high in [false, true] {
            let s = modified(na, mods: [kit, mod("catback"), mod("tune_s1_na")], high: high)
            #expect(s.hpCrank == 810 && s.torqueLbFt == 615)
            #expect(s.aspiration == .supercharged)
        }
    }

    @Test func genericSuperchargerBoostsAndWeighs() {
        let sc = mod("sc_centrifugal")       // 35–55%, needs a tune, +40 lb
        let lo = modified(na, mods: [sc], high: false)
        #expect(near(lo.hpCrank, 400 * (1 + 0.35 / 4)))
        #expect(lo.aspiration == .supercharged)
        #expect(lo.weightLb == 3640)
        #expect(near(modified(na, mods: [sc, mod("tune_s1_na")], high: true).hpCrank, 400 * 1.55 * 1.05))
    }

    @Test func weightModsSumAndFloorAtHalf() {
        let s = modified(na, mods: [mod("wheels_light"), mod("seats_bucket")], high: false)
        #expect(s.weightLb == 3530)
        var light = na; light.weightLb = 100
        let all = ModCatalog.all.filter { $0.category == .weight }
        #expect(modified(light, mods: all, high: true).weightLb == 50)
    }

    @Test(arguments: ModCatalog.all)
    func everyModKeepsLowAtOrBelowHigh(_ m: Mod) {
        for base in [na, turbo] {
            let lo = modified(base, mods: [m], high: false), hi = modified(base, mods: [m], high: true)
            #expect(lo.hpCrank <= hi.hpCrank && lo.torqueLbFt <= hi.torqueLbFt)
            #expect(lo.hpCrank >= base.hpCrank && lo.hpCrank.isFinite)
        }
    }
}

@Suite struct GearingTests {
    let stock = TireSize(widthMM: 245, aspect: 40, rimIn: 18)!
    let wide = TireSize(widthMM: 275, aspect: 40, rimIn: 18)!

    @Test func diameter() {
        // 18 in rim (457.2 mm) plus two 98 mm sidewalls.
        #expect(near(stock.diameterM, 0.6532))
        #expect(near(wide.diameterM, 0.6772))
    }

    @Test func speedAndRpmAreInverse() {
        #expect(near(Gearing.speed(rpm: 6000, gear: 1, finalDrive: 3.73, tire: stock), 55.01577268967434))
        #expect(near(Gearing.rpm(speed: 30, gear: 2, finalDrive: 3.73, tire: stock), 6543.57800317811))
        for rpm in stride(from: 1000.0, through: 8000, by: 700) {
            let v = Gearing.speed(rpm: rpm, gear: 1.32, finalDrive: 3.55, tire: wide)
            #expect(near(Gearing.rpm(speed: v, gear: 1.32, finalDrive: 3.55, tire: wide), rpm, 1e-9))
        }
    }

    @Test func speedometerRatio() {
        #expect(near(Gearing.speedometerRatio(stockTire: stock, newTire: stock, stockFinalDrive: 3.73, newFinalDrive: 3.73), 1))
        #expect(near(Gearing.speedometerRatio(stockTire: stock, newTire: wide, stockFinalDrive: 3.73, newFinalDrive: 3.73),
                     1.0367421922841396))
        // Taller tire and shorter gears: the car now travels slower than the needle says.
        #expect(near(Gearing.speedometerRatio(stockTire: stock, newTire: wide, stockFinalDrive: 3.73, newFinalDrive: 4.10),
                     0.9431825310292294))
    }

    @Test func tireBounds() {
        #expect(TireSize(widthMM: 105, aspect: 20, rimIn: 10) != nil)
        #expect(TireSize(widthMM: 455, aspect: 95, rimIn: 30) != nil)
        #expect(TireSize(widthMM: 104, aspect: 40, rimIn: 18) == nil)
        #expect(TireSize(widthMM: 456, aspect: 40, rimIn: 18) == nil)
        #expect(TireSize(widthMM: 245, aspect: 19, rimIn: 18) == nil)
        #expect(TireSize(widthMM: 245, aspect: 96, rimIn: 18) == nil)
        #expect(TireSize(widthMM: 245, aspect: 40, rimIn: 9) == nil)
        #expect(TireSize(widthMM: 245, aspect: 40, rimIn: 31) == nil)
    }
}

@Suite struct VehicleSpecTests {
    private let owner = UserID(raw: UUID())

    @Test func typicalFinalDriveRunsFirstGearOutAt17Or19MetresPerSecond() {
        let s = VehicleSpec(hpCrank: 300, torqueLbFt: 300, weightLb: 3000, redline: 6000)
        #expect(!s.realGears)
        #expect(s.gearRatios == [3.66, 2.43, 1.69, 1.32, 1.0, 0.65])
        #expect(near(s.finalDrive, 3.332451223672876))
        for asp in [Aspiration.natural, .turbo, .twinCharged, .supercharged] {
            let t = VehicleSpec(hpCrank: 300, torqueLbFt: 300, weightLb: 3000, aspiration: asp, redline: 7200)
            let top = 7200 / 60 * 2 * Double.pi * t.tireRadiusM / (t.gearRatios[0] * t.finalDrive)
            #expect(near(top, asp == .turbo || asp == .twinCharged ? 19 : 17))
        }
    }

    @Test func realGearsKeepTheirRatios() {
        let s = VehicleSpec(hpCrank: 300, torqueLbFt: 300, weightLb: 3000, gearRatios: [3.0, 2.0, 1.0])
        #expect(s.realGears && s.gearRatios == [3.0, 2.0, 1.0] && s.finalDrive == 3.55)
        let e = VehicleSpec(hpCrank: 300, torqueLbFt: 300, weightLb: 3000, gearRatios: [])
        #expect(!e.realGears && e.gearRatios.count == 6)
    }

    @Test func automaticRatiosByGearCount() {
        func ratios(_ n: Int?) -> Int { VehicleSpec(hpCrank: 1, torqueLbFt: 1, weightLb: 1, automatic: true, gearCount: n).gearRatios.count }
        #expect(ratios(nil) == 6 && ratios(5) == 6 && ratios(6) == 6)
        #expect(ratios(7) == 8 && ratios(8) == 8 && ratios(9) == 8)
        #expect(ratios(10) == 10 && ratios(12) == 10)
    }

    @Test func clampsDegenerateInputs() {
        let s = VehicleSpec(hpCrank: 100, torqueLbFt: 100, weightLb: 0, tireRadiusM: 0)
        #expect(s.weightLb == 1 && s.tireRadiusM == 0.1 && s.finalDrive.isFinite)
    }

    @Test func gearCountParsing() {
        #expect(VehicleSpec.gearCount(in: "10-speed automatic") == 10)
        #expect(VehicleSpec.gearCount(in: "6-speed manual") == 6)
        #expect(VehicleSpec.gearCount(in: "3-speed") == 3)
        #expect(VehicleSpec.gearCount(in: "2-speed") == nil)
        #expect(VehicleSpec.gearCount(in: "13-speed") == nil)
        #expect(VehicleSpec.gearCount(in: "automatic") == nil)
        #expect(VehicleSpec.gearCount(in: "") == nil)
    }

    private func variant(make: String = "Ford", model: String = "Mustang", cyl: Int? = 8, engine: String? = "5.0 L V8",
                         asp: Aspiration? = .natural, trans: String? = "6-speed manual", hp: Int? = 450, tq: Int? = 410,
                         weight: Int? = 3800, redline: Int? = nil, gears: [Double]? = nil) -> CatalogVariant {
        CatalogVariant(id: 1, modelID: 1, make: make, model: model, year: 2020, engine: engine, cylinders: cyl,
                       aspiration: asp, transmission: trans, hp: hp, torqueLbFt: tq, weightLb: weight, redline: redline,
                       gears: gears)
    }

    private func car(_ make: String = "Ford", _ model: String = "Mustang", o: SpecOverrides = .init()) -> Car {
        Car(ownerID: owner, year: 2020, make: make, model: model, specOverrides: o)
    }

    @Test func nilWithoutPower() {
        #expect(VehicleSpec.from(variant: nil, car: car()) == nil)
        #expect(VehicleSpec.from(variant: variant(hp: nil), car: car()) == nil)
        #expect(VehicleSpec.from(variant: nil, car: car(o: .init(hp: 300))) != nil)
    }

    @Test func fillsAndClamps() {
        let s = VehicleSpec.from(variant: nil, car: car(o: .init(hp: 200)))!
        #expect(s.weightLb == 3400 && s.torqueLbFt == 180 && s.redline == 7000 && s.cylinders == 4)
        let big = VehicleSpec.from(variant: nil, car: car(o: .init(hp: 99_999, weightLb: 10, redline: 100)))!
        #expect(big.hpCrank == 5000 && big.weightLb == 300 && big.redline == 2000)
        let zero = VehicleSpec.from(variant: nil, car: car(o: .init(hp: 0, torqueLbFt: 0)))!
        #expect(zero.hpCrank == 1 && zero.torqueLbFt == 1)
        #expect(VehicleSpec.from(variant: variant(), car: car())!.redline == 6500)
    }

    @Test func overridesWinOverTheCatalog() {
        let s = VehicleSpec.from(variant: variant(), car: car(o: .init(hp: 500, torqueLbFt: 450, weightLb: 3500,
                                                                     drivetrain: .awd, redline: 7500, gears: [3, 2, 1])))!
        #expect(s.hpCrank == 500 && s.torqueLbFt == 450 && s.weightLb == 3500 && s.drivetrain == .awd && s.redline == 7500)
        #expect(s.realGears && s.gearRatios == [3, 2, 1])
    }

    @Test func invalidGearsFallBackToTypical() {
        let s = VehicleSpec.from(variant: variant(gears: [0, -1, .nan, .infinity]), car: car())!
        #expect(!s.realGears && s.gearRatios.count == 6)
    }

    @Test func layoutAndCrankPlane() {
        func spec(_ v: CatalogVariant, _ c: Car) -> VehicleSpec { VehicleSpec.from(variant: v, car: c)! }
        let mustang = spec(variant(), car())
        #expect(mustang.layout == .v && mustang.crankPlane == .cross)
        #expect(spec(variant(), car("Ford", "Mustang Shelby GT350")).crankPlane == .flat)
        #expect(spec(variant(make: "Ferrari", model: "F8"), car("Ferrari", "F8")).crankPlane == .flat)
        #expect(spec(variant(cyl: 4, engine: "2.4 L H4"), car("Subaru", "WRX")).layout == .flat)
        #expect(spec(variant(cyl: 6, engine: "3.0 L flat-6"), car("Porsche", "911")).layout == .flat)
        #expect(spec(variant(cyl: 8, engine: "4.0 L V8"), car("Porsche", "Cayenne")).layout == .v)
        #expect(spec(variant(cyl: 6, engine: "3.0 L I6"), car("BMW", "M3")).layout == .inline)
        #expect(spec(variant(cyl: 6, engine: "3.0 L inline-6"), car("Toyota", "Supra")).layout == .inline)
        #expect(spec(variant(cyl: 6, engine: "3.5 L V6"), car("Ford", "F-150")).layout == .v)
        #expect(spec(variant(cyl: 4, engine: "2.0 L I4"), car("Honda", "Civic")).layout == .inline)
        #expect(spec(variant(cyl: 2, engine: "1.3 L Rotary"), car("Mazda", "RX-8")).layout == .rotary)
        #expect(spec(variant(cyl: 4, engine: "2.0 L I4"), car("Honda", "Civic")).crankPlane == .flat)
    }

    @Test func transmissionKind() {
        func auto(_ t: String?) -> VehicleSpec { VehicleSpec.from(variant: variant(trans: t), car: car())! }
        #expect(auto("10-speed automatic").automatic && auto("10-speed automatic").gearRatios.count == 10)
        #expect(auto("CVT").automatic && auto("7-speed DCT").automatic && auto("7-speed DCT").gearRatios.count == 8)
        #expect(!auto("6-speed manual").automatic && !auto(nil).automatic)
    }
}

@Suite struct RunTests {
    @Test func simulateRunIsDeterministic() {
        let a = simulateRun(spec: na, mods: [mod("catback")], inputs: RunInputs())
        let b = simulateRun(spec: na, mods: [mod("catback")], inputs: RunInputs())
        #expect(a == b)
    }

    @Test func simulateRunUsesTheLowEndOfMods() {
        let lo = modified(turbo, mods: [mod("tune_s1_turbo")], high: false)
        #expect(simulateRun(spec: turbo, mods: [mod("tune_s1_turbo")], inputs: RunInputs())
                == simulateRun(spec: lo, mods: [], inputs: RunInputs()))
    }

    @Test func replayOfAnInputLogIsIdentical() {
        // A player's ticks at 240 Hz: varying throttle, shifts at arbitrary ticks.
        var seed: UInt64 = 42
        let log: [(Double, Bool)] = (0..<6000).map { _ in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (Double(seed >> 40 & 0xFF) / 255, seed >> 20 & 0x7F == 0)
        }
        func play() -> [Double] {
            var s = RunState(spec: na, launchRpm: 4000)
            var trace: [Double] = []
            for (throttle, shift) in log where !s.finished {
                s.step(throttle: throttle, shift: shift, dt: 1.0 / 240)
                trace += [s.time, s.distance, s.speed, s.rpm, Double(s.gear)]
            }
            return trace
        }
        let a = play(), b = play()
        #expect(!a.isEmpty && a == b)
    }

    @Test func milestonesAreOrdered() {
        let r = simulateRun(spec: na, mods: [], inputs: RunInputs(launchRpm: 4000))
        #expect(r.sixtyFt > 0 && r.sixtyFt < r.eighthET && r.eighthET < r.quarterET)
        #expect(r.eighthMph < r.quarterMph && r.zeroToSixty > 0 && r.zeroToSixty < r.quarterET)
        #expect(r.quarterET < 15 && r.quarterMph > 100)
    }

    @Test func zeroThrottleNeverMovesAndEndsAtTheTimeLimit() {
        var s = RunState(spec: na, launchRpm: 3000)
        while !s.finished { s.step(throttle: 0, shift: false, dt: 0.004) }
        #expect(s.speed == 0 && s.distance == 0 && s.time > 60)
        let r = s.result(reactionMs: 0)
        #expect(r.quarterET > 60 && r.quarterMph == 0 && r.zeroToSixty > 60 && r.sixtyFt == 0)
    }

    @Test func rpmAndGearStayInBounds() {
        var s = RunState(spec: turbo, launchRpm: 9000)
        while !s.finished {
            s.step(throttle: 1, shift: true, dt: 0.004)
            #expect(s.rpm <= turbo.redline * 1.02 && s.gear < turbo.gearRatios.count)
        }
        #expect(s.gear == turbo.gearRatios.count - 1)
    }

    @Test func manualShiftCutsDriveAutomaticFillsIt() {
        func accelDuringShift(_ automatic: Bool) -> Double {
            var spec = na; spec.automatic = automatic
            var s = RunState(spec: spec, launchRpm: 4000)
            while s.speed < 15 { s.step(throttle: 1, shift: false, dt: 0.004) }
            s.step(throttle: 1, shift: true, dt: 0.004)
            let v = s.speed
            s.step(throttle: 1, shift: false, dt: 0.004)
            return s.speed - v
        }
        #expect(accelDuringShift(false) < 0)
        #expect(accelDuringShift(true) > 0)
    }

    @Test func launchIsTractionLimited() {
        func firstAccel(_ d: Drivetrain) -> Double {
            var s = RunState(spec: VehicleSpec(hpCrank: 2000, torqueLbFt: 2000, weightLb: 3000, drivetrain: d), launchRpm: 5000)
            s.step(throttle: 1, shift: false, dt: 0.001)
            return s.speed / 0.001
        }
        // μ(l_f/L) / (1 − μh/L) · g with 52% on the front; FWD with 60%; AWD μg.
        #expect(firstAccel(.rwd) <= 6.640615384615385 && firstAccel(.rwd) > 6.4)
        #expect(firstAccel(.fwd) <= 5.307049180327869 && firstAccel(.fwd) > 5.1)
        #expect(firstAccel(.awd) <= 1.1 * 9.81 && firstAccel(.awd) > 10.5)
    }

    @Test func gameStepMatchesEstimateStep() {
        let a = simulateRun(spec: na, mods: [], inputs: RunInputs(), dt: 0.004)
        let b = simulateRun(spec: na, mods: [], inputs: RunInputs(), dt: 1.0 / 240)
        #expect(abs(a.quarterET - b.quarterET) / a.quarterET < 0.01)
        #expect(abs(a.quarterMph - b.quarterMph) / a.quarterMph < 0.01)
    }

    @Test func morePowerIsFaster() {
        let stock = simulateRun(spec: turbo, mods: [], inputs: RunInputs())
        let tuned = simulateRun(spec: turbo, mods: [mod("tune_s1_turbo")], inputs: RunInputs())
        #expect(tuned.quarterET < stock.quarterET && tuned.quarterMph > stock.quarterMph)
    }
}

@Suite struct EstimateTests {
    @Test(arguments: ReferenceCars.all)
    func rangesCoverBothEndsForEveryMod(_ car: ReferenceCar) {
        let base = car.spec
        for m in ModCatalog.available(for: base, platform: nil) {
            let e = estimate(base: base, mods: [m])
            let lo = modified(base, mods: [m], high: false), hi = modified(base, mods: [m], high: true)
            #expect(e.hp == lo.hpCrank...hi.hpCrank && e.torque == lo.torqueLbFt...hi.torqueLbFt)
            let rLo = run(lo), rHi = run(hi)
            #expect(e.quarterET.contains(rLo.quarterET) && e.quarterET.contains(rHi.quarterET), "\(m.id)")
            #expect(e.quarterTrap.contains(rLo.quarterMph) && e.quarterTrap.contains(rHi.quarterMph), "\(m.id)")
            #expect(e.zeroToSixty.contains(rLo.zeroToSixty) && e.zeroToSixty.lowerBound >= 0, "\(m.id)")
            let peak = e.curve.map(\.hp).max()!
            #expect(peak <= e.hp.upperBound + 1e-6, "\(m.id)")
        }
    }

    @Test func haleWideningCoversTheFormula() {
        // A heavy, low-power truck: the simulation and Hale disagree; the range spans both.
        let s = VehicleSpec(hpCrank: 120, torqueLbFt: 300, weightLb: 6000, redline: 4000, cylinders: 8, layout: .v)
        let e = estimate(base: s, mods: [])
        let hale = 5.825 * pow(s.weightLb / s.hpCrank, 1.0 / 3), haleMph = 234 * pow(s.hpCrank / s.weightLb, 1.0 / 3)
        let r = run(s)
        if abs(hale - r.quarterET) / hale > 0.12 { #expect(e.quarterET.contains(hale)) }
        if abs(haleMph - r.quarterMph) / haleMph > 0.12 { #expect(e.quarterTrap.contains(haleMph)) }
    }

    @Test func typicalGearsWidenTheRange() {
        let real = VehicleSpec(hpCrank: 400, torqueLbFt: 400, weightLb: 3600, gearRatios: [3.66, 2.43, 1.69, 1.32, 1.0, 0.65],
                               finalDrive: na.finalDrive)
        let typical = na
        let a = estimate(base: real, mods: []), b = estimate(base: typical, mods: [])
        func width(_ r: ClosedRange<Double>) -> Double { r.upperBound - r.lowerBound }
        #expect(width(b.zeroToSixty) > width(a.zeroToSixty))
        #expect(width(b.quarterET) / b.quarterET.lowerBound > width(a.quarterET) / a.quarterET.lowerBound)
    }
}

@Suite struct ModCatalogTests {
    @Test func catalogSize() {
        #expect(ModCatalog.all.count >= 40)
        let platforms = Set(ModCatalog.all.flatMap(\.platforms))
        #expect(platforms.count >= 6)
    }

    @Test func idsAreUniqueAndReferencesResolve() {
        let ids = ModCatalog.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        for m in ModCatalog.all {
            for r in m.requires + m.conflicts {
                #expect(ModCatalog.mod(r) != nil, "\(m.id) → \(r)")
                #expect(r != m.id)
            }
            #expect(Set(m.requires).isDisjoint(with: m.conflicts), "\(m.id)")
        }
        #expect(ModCatalog.mod("nope") == nil)
    }

    @Test(arguments: ModCatalog.all)
    func validRangesAndSources(_ m: Mod) {
        #expect(m.hpGainPct.lowerBound >= 0 && m.hpGainPct.upperBound <= 100, "\(m.id)")
        #expect(m.tqGainPct.lowerBound >= 0 && m.tqGainPct.upperBound <= 100, "\(m.id)")
        let url = URL(string: m.sourceURL)
        #expect(url?.scheme == "https" && url?.host() != nil, "\(m.id)")
        #expect(!m.name.isEmpty)
        if m.category == .weight { #expect(m.weightDeltaLb < 0, "\(m.id)") } else { #expect(m.weightDeltaLb >= 0, "\(m.id)") }
        if m.aspirations?.isEmpty == true { Issue.record("\(m.id) applies to nothing") }
    }

    @Test(arguments: ModCatalog.all)
    func requirementsApplyWhereTheModDoes(_ m: Mod) {
        for r in m.requires.compactMap(ModCatalog.mod) {
            let mine = m.aspirations ?? [.natural, .turbo, .supercharged, .twinCharged]
            #expect(r.aspirations.map { mine.isSubset(of: $0) } ?? true, "\(m.id) requires \(r.id)")
        }
    }

    @Test func kitsAreMakerRatedNaturallyAspiratedAndPlatformBound() {
        let kits = ModCatalog.all.filter { $0.absolute != nil }
        #expect(!kits.isEmpty)
        for k in kits {
            #expect(k.category == .forcedInduction && k.confidence == .b && k.brand != nil, "\(k.id)")
            #expect(k.platforms.count == 1 && k.aspirations == [.natural], "\(k.id)")
            #expect(k.absolute!.hp > 400 && k.absolute!.tq > 400, "\(k.id)")
        }
        #expect(ModCatalog.all.filter { !$0.platforms.isEmpty }.allSatisfy { $0.absolute != nil })
    }

    @Test func availableFiltersAspirationAndPlatform() {
        let s650 = ModCatalog.available(for: na, platform: "s650_gt")
        #expect(s650.contains { $0.id == "s650_whipple_fp" })
        #expect(!s650.contains { $0.id == "s197_whipple_s1" || $0.id == "tune_s1_turbo" })
        let generic = ModCatalog.available(for: na, platform: nil)
        #expect(generic.allSatisfy(\.platforms.isEmpty) && generic.contains { $0.id == "headers_lt" })
        let boosted = ModCatalog.available(for: turbo, platform: "s650_gt")
        #expect(boosted.allSatisfy { $0.aspirations?.contains(.turbo) ?? true })
        #expect(!boosted.contains { $0.absolute != nil })
    }

    @Test func rangeText() {
        #expect(mod("catback").rangeText(base: 400) == "+0 to +12 hp")
        #expect(mod("fuel_pump").rangeText(base: 400) == "+0 hp")
        #expect(mod("s650_whipple_fp").rangeText(base: 480) == "810 hp")
        #expect(mod("wheels_light").rangeText(base: 400).contains(Locale.current.measurementSystem == .us ? "30" : "14"))
    }
}

@Suite struct PlatformTests {
    private let owner = UserID(raw: UUID())

    private func platform(_ make: String, _ model: String, _ year: Int, trim: String? = nil, litres: Double? = nil,
                          engine: String? = nil, asp: Aspiration? = nil) -> String? {
        let car = Car(ownerID: owner, year: year, make: make, model: model, trim: trim)
        let v = litres != nil || engine != nil || asp != nil
            ? CatalogVariant(id: 1, modelID: 1, make: make, model: model, year: year, engine: engine, displacementL: litres, aspiration: asp)
            : nil
        return ModCatalog.platform(for: car, variant: v)
    }

    @Test func mustangGenerations() {
        #expect(platform("Ford", "Mustang", 2010, trim: "GT") == nil)
        #expect(platform("Ford", "Mustang", 2011, trim: "GT") == "s197_gt")
        #expect(platform("Ford", "Mustang", 2014, trim: "GT Premium") == "s197_gt")
        #expect(platform("Ford", "Mustang", 2015, trim: "GT") == "s550_gt_15")
        #expect(platform("Ford", "Mustang", 2017, trim: "GT") == "s550_gt_15")
        #expect(platform("Ford", "Mustang", 2018, trim: "GT") == "s550_gt_18")
        #expect(platform("Ford", "Mustang", 2023, trim: "GT") == "s550_gt_18")
        #expect(platform("Ford", "Mustang", 2024, trim: "Dark Horse") == "s650_gt")
        #expect(platform("Ford", "Mustang", 2024, litres: 5.0) == "s650_gt")
    }

    @Test func mustangsTheKitsDoNotFit() {
        #expect(platform("Ford", "Mustang", 2020, trim: "Shelby GT350") == nil)
        #expect(platform("Ford", "Mustang", 2020, trim: "GT500") == nil)
        #expect(platform("Ford", "Mustang", 2021, trim: "Mach 1") == nil)
        #expect(platform("Ford", "Mustang", 2019, trim: "Bullitt") == nil)
        #expect(platform("Ford", "Mustang", 2020, trim: "EcoBoost") == nil)
        #expect(platform("Ford", "Mustang", 2020, trim: "GT", asp: .turbo) == nil)
        #expect(platform("Ford", "Mustang", 2020, litres: 2.3) == nil)
    }

    @Test func otherPlatforms() {
        #expect(platform("Ford", "F-150", 2021, litres: 5.0) == "f150_50")
        #expect(platform("Ford", "F-150", 2022, engine: "5.0 L V8") == "f150_50")
        #expect(platform("Ford", "F-150", 2020, litres: 5.0) == nil)
        #expect(platform("Ford", "F-150", 2022, litres: 3.5, asp: .turbo) == nil)
        #expect(platform("Chevrolet", "Camaro", 2017, trim: "SS") == "camaro_lt1")
        #expect(platform("Chevrolet", "Camaro", 2024, trim: "LT1") == "camaro_lt1")
        #expect(platform("Chevrolet", "Camaro", 2015, trim: "SS") == nil)
        #expect(platform("Chevrolet", "Camaro", 2019, trim: "ZL1") == nil)
        #expect(platform("Chevrolet", "Camaro", 2019, trim: "2LT", litres: 2.0) == nil)
        #expect(platform("Dodge", "Challenger", 2019, trim: "R/T Scat Pack") == "hemi_64")
        #expect(platform("Dodge", "Charger", 2012, trim: "SRT8") == "hemi_64")
        #expect(platform("Dodge", "Challenger", 2020, trim: "392") == "hemi_64")
        #expect(platform("Dodge", "Challenger", 2020, trim: "R/T", litres: 5.7) == nil)
        #expect(platform("Dodge", "Challenger", 2020, trim: "SRT Hellcat 392") == nil)
        #expect(platform("Dodge", "Challenger", 2024, trim: "Scat Pack") == nil)
        #expect(platform("Toyota", "Supra", 2022, trim: "3.0") == nil)
    }

    @Test func everyKitPlatformIsReachable() {
        let reached: Set<String> = [
            platform("Ford", "Mustang", 2012, trim: "GT"), platform("Ford", "Mustang", 2016, trim: "GT"),
            platform("Ford", "Mustang", 2020, trim: "GT"), platform("Ford", "Mustang", 2024, trim: "GT"),
            platform("Ford", "F-150", 2022, litres: 5.0), platform("Chevrolet", "Camaro", 2018, trim: "SS"),
            platform("Dodge", "Challenger", 2018, trim: "Scat Pack"),
        ].reduce(into: []) { if let p = $1 { $0.insert(p) } }
        #expect(Set(ModCatalog.all.flatMap(\.platforms)).isSubset(of: reached))
    }
}
