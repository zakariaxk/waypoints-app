import Core
import Foundation
import PerformanceModel
import Testing
@testable import GarageFeature

private let car = CarID()
private let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
private func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
    utc.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
}
private func entry(_ title: String, on date: Date, planned: Bool = false, service: Bool = false, remind: Date? = nil) -> BuildEntry {
    BuildEntry(carID: car, happenedOn: date, title: title, isService: service, remindOn: remind, isPlanned: planned)
}

@Suite struct TimelineTests {
    @Test func plannedFirstThenNewestFirst() {
        let old = entry("Intake", on: day(2023, 1, 1)), new = entry("Tune", on: day(2025, 1, 1))
        let planA = entry("Coilovers", on: day(2024, 6, 1), planned: true), planB = entry("Wheels", on: day(2022, 1, 1), planned: true)
        #expect(Timeline.ordered([old, planB, new, planA]).map(\.title) == ["Coilovers", "Wheels", "Tune", "Intake"])
        #expect(Timeline.ordered([]).isEmpty)
    }

    @Test func dueIsServiceWithReminderBeforeToday() {
        let now = day(2025, 3, 10, hour: 15)
        let yesterday = entry("Oil", on: day(2025, 1, 1), service: true, remind: day(2025, 3, 9))
        let today = entry("Brakes", on: day(2025, 1, 1), service: true, remind: day(2025, 3, 10, hour: 0))
        let future = entry("Coolant", on: day(2025, 1, 1), service: true, remind: day(2025, 4, 1))
        let noReminder = entry("Plugs", on: day(2025, 1, 1), service: true)
        let notService = entry("Wrap", on: day(2025, 1, 1), remind: day(2025, 1, 2))
        #expect(Timeline.due([yesterday, today, future, noReminder, notService], now: now, calendar: utc).map(\.title) == ["Oil"])
    }
}

@Suite struct BuildCostTests {
    @Test func totalsByYearAndPlannedApart() {
        let a = entry("Intake", on: day(2023, 5, 1)), b = entry("Exhaust", on: day(2023, 8, 1))
        let c = entry("Tune", on: day(2025, 1, 1)), plan = entry("Turbo", on: day(2025, 2, 1), planned: true)
        let free = entry("Wash", on: day(2025, 2, 1))
        let cost = BuildCost(entries: [a, b, c, plan, free], costs: [a.id: 30_000, b.id: 120_000, c.id: 65_000, plan.id: 400_000],
                             calendar: utc)
        #expect(cost.total == 215_000)
        #expect(cost.planned == 400_000)
        #expect(cost.years == [.init(year: 2025, cents: 65_000), .init(year: 2023, cents: 150_000)])
    }

    @Test func onlyPlannedCostsLeaveNoYears() {
        let plan = entry("Turbo", on: day(2025, 2, 1), planned: true)
        let cost = BuildCost(entries: [plan], costs: [plan.id: 100], calendar: utc)
        #expect(cost.years.isEmpty && cost.total == 0 && cost.planned == 100)
        #expect(BuildCost(entries: [], costs: [:]).years.isEmpty)
    }
}

@Suite struct ModLinkTests {
    @Test func addsAtTheEnd() {
        #expect(ModLink.adding("intake_cai_na", to: ["catback"]) == ["catback", "intake_cai_na"])
    }

    @Test func alreadyOnOrUnknownChangesNothing() {
        #expect(ModLink.adding("catback", to: ["catback", "x_pipe"]) == ["catback", "x_pipe"])
        #expect(ModLink.adding("not_a_mod", to: ["catback"]) == ["catback"])
    }

    @Test func replacesWhatItConflictsWithBothWays() {
        // The muffler delete lists the cat-back as a conflict.
        #expect(ModLink.adding("muffler_delete", to: ["catback", "intake_cai_na"]) == ["intake_cai_na", "muffler_delete"])
        // The cat-back lists nothing, but the straight pipe lists it.
        #expect(ModLink.adding("catback", to: ["straight_pipe", "x_pipe"]) == ["x_pipe", "catback"])
    }

    @Test func oneForcedInductionSystem() {
        #expect(ModLink.adding("sc_roots", to: ["turbo_kit_na", "catback"]) == ["catback", "sc_roots"])
    }

    @Test func keepsIdsTheCatalogNoLongerHas() {
        #expect(ModLink.adding("catback", to: ["retired_mod"]) == ["retired_mod", "catback"])
    }
}

@Suite struct SpecInputTests {
    private let variant = CatalogVariant(id: 1, modelID: 1, make: "Ford", model: "Mustang", year: 2019, trim: "GT",
                                         hp: 460, torqueLbFt: 420, weightLb: 3705, redline: 7500)
    private func mustang(_ o: SpecOverrides = .init()) -> Car {
        Car(ownerID: UserID(), catalogVariantID: 1, year: 2019, make: "Ford", model: "Mustang", trim: "GT", specOverrides: o)
    }

    @Test func showsOverridesOverCatalog() {
        let input = SpecInput(car: mustang(SpecOverrides(hp: 520)), variant: variant, metric: false)
        #expect(input.hp == "520" && input.torque == "420" && input.weight == "3705" && input.redline == "7500")
        #expect(SpecInput(car: mustang(), variant: nil, metric: false).hp.isEmpty)
    }

    @Test func untouchedStoresNoOverrides() {
        for metric in [false, true] {
            let input = SpecInput(car: mustang(), variant: variant, metric: metric)
            #expect(input.overrides(for: mustang(), variant: variant).isEmpty, "metric \(metric)")
        }
    }

    @Test func untouchedMetricWeightKeepsItsPounds() {
        // 3,705 lb shows as 1,681 kg, which converts back to 3,706 lb: must not become an edit.
        var v = variant
        v.weightLb = 3600
        let car = mustang(SpecOverrides(weightLb: 3705))
        let input = SpecInput(car: car, variant: v, metric: true)
        #expect(input.weight == "1681")
        #expect(input.overrides(for: car, variant: v).weightLb == 3705)
    }

    @Test func editedMetricWeightConvertsToPounds() {
        var input = SpecInput(car: mustang(), variant: variant, metric: true)
        input.weight = "1600"
        #expect(input.overrides(for: mustang(), variant: variant).weightLb == 3527)
    }

    @Test func blankOrCatalogValueClearsTheOverride() {
        let car = mustang(SpecOverrides(hp: 520, torqueLbFt: 480, redline: 7800))
        var input = SpecInput(car: car, variant: variant, metric: false)
        input.hp = ""
        input.torque = "420"
        let o = input.overrides(for: car, variant: variant)
        #expect(o.hp == nil && o.torqueLbFt == nil && o.redline == 7800)
    }

    @Test func otherOverridesSurvive() {
        let car = mustang(SpecOverrides(drivetrain: .awd, gears: [3.2, 2.1]))
        let o = SpecInput(car: car, variant: variant, metric: false).overrides(for: car, variant: variant)
        #expect(o.drivetrain == .awd && o.gears == [3.2, 2.1])
    }

    @Test(arguments: [("", true), ("450", true), ("0", false), ("-5", false), ("4.5", false), ("abc", false)])
    func validation(_ hp: String, _ valid: Bool) {
        var input = SpecInput(car: mustang(), variant: variant, metric: false)
        input.hp = hp
        #expect(input.isValid == valid)
    }
}

@Suite struct GearingInputTests {
    private func stock() -> GearingInput {
        var g = GearingInput()
        g.width = "245"; g.aspect = "40"; g.rim = "18"; g.finalDrive = "3.73"
        return g
    }

    @Test func nothingChangedHasNoRatio() {
        #expect(stock().speedometerRatio == nil)
        #expect(GearingInput().speedometerRatio == nil)
    }

    @Test func tallerTireReadsLow() throws {
        var g = stock()
        g.newWidth = "275"; g.newAspect = "40"; g.newRim = "18"
        let ratio = try #require(g.speedometerRatio)
        let expected = try #require(TireSize(widthMM: 275, aspect: 40, rimIn: 18)).diameterM
            / #require(TireSize(widthMM: 245, aspect: 40, rimIn: 18)).diameterM
        #expect(abs(ratio - expected) < 1e-12 && ratio > 1)
    }

    @Test func shorterFinalDriveReadsHigh() throws {
        var g = stock()
        g.newFinalDrive = "4,10"
        #expect(abs(try #require(g.speedometerRatio) - 3.73 / 4.10) < 1e-12)
    }

    @Test func changeWithoutItsStockValueHasNoRatio() {
        var g = GearingInput()
        g.newFinalDrive = "4.10"
        g.newWidth = "275"; g.newAspect = "40"; g.newRim = "18"
        #expect(g.speedometerRatio == nil)
    }

    @Test func parsing() {
        #expect(GearingInput.number("3,73", in: 1.5...8) == 3.73)
        #expect(GearingInput.number("9", in: 1.5...8) == nil)
        #expect(GearingInput.number("", in: 1.5...8) == nil)
        #expect(GearingInput.tire("245", "40", "18,5") != nil)
        #expect(GearingInput.tire("45", "40", "18") == nil)
        #expect(GearingInput.tire("245", "x", "18") == nil)
    }
}

@Suite struct ProfileLinkTests {
    private let id = UserID()

    @Test func readsBothLinkForms() {
        #expect(ProfileLink.userID(from: "waypoints://profile/\(id)") == id)
        if let host = Route.linkHost {
            #expect(ProfileLink.userID(from: "https://\(host)/profile/\(id)") == id)
        }
        #expect(ProfileLink.userID(from: "  waypoints://profile/\(id)\n") == id)
        #expect(ProfileLink.url(for: id).flatMap { ProfileLink.userID(from: $0.absoluteString) } == id)
    }

    /// Only the configured link host is trusted.
    @Test func rejectsOtherHosts() {
        #expect(ProfileLink.userID(from: "https://example.invalid/profile/\(id)") == nil)
    }

    @Test(arguments: ["", "hello", "waypoints://car/00000000-0000-0000-0000-000000000000", "https://waypoints.app/profile/nope",
                      "https://waypoints.app/profile"])
    func rejectsEverythingElse(_ s: String) {
        #expect(ProfileLink.userID(from: s) == nil)
    }
}

@Suite struct EarnedIconsTests {
    @Test func oldestFirstVehiclesWithoutDuplicatesOrUnknownKeys() {
        let me = UserID()
        let list = [Achievement(userID: me, key: "strip_12s", earnedAt: day(2025, 3, 1)),
                    Achievement(userID: me, key: "first_meet", earnedAt: day(2024, 1, 1)),
                    Achievement(userID: me, key: "unknown", earnedAt: day(2023, 1, 1)),
                    Achievement(userID: me, key: "reports_1", earnedAt: day(2023, 6, 1)),   // a trail, not shown
                    Achievement(userID: me, key: "strip_12s", earnedAt: day(2025, 4, 1))]
        #expect(EarnedIcons.names(list) == ["lowrider", "drift"])
        #expect(EarnedIcons.names([]).isEmpty)
    }
}

@Suite struct GarageUnitsTests {
    @Test(arguments: [("349.99", 34_999), ("0", 0), ("12", 1_200), (" 5.5 ", 550)])
    func cents(_ text: String, _ expected: Int) {
        #expect(GarageUnits.cents(text) == expected)
    }

    @Test(arguments: ["", "-1", "abc", "20000001"])
    func rejectsCents(_ text: String) {
        #expect(GarageUnits.cents(text) == nil)
    }

    @Test func odometerKeepsTheDashUnit() {
        #expect(GarageUnits.odometer(45_210, .km).hasSuffix(" km"))
    }
}
