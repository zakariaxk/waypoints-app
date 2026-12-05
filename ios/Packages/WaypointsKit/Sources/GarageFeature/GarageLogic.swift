import Core
import Foundation
import PerformanceModel

// The Garage's non-view rules, kept out of the views so they can be tested.

enum Timeline {
    /// GAR-19: planned entries sit ahead, then newest first.
    static func ordered(_ entries: [BuildEntry]) -> [BuildEntry] {
        entries.sorted { $0.isPlanned == $1.isPlanned ? $0.happenedOn > $1.happenedOn : $0.isPlanned }
    }

    /// GAR-21: service entries whose reminder day is before today.
    static func due(_ entries: [BuildEntry], now: Date = .now, calendar: Calendar = .current) -> [BuildEntry] {
        let today = calendar.startOfDay(for: now)
        return entries.filter { e in e.isService && e.remindOn.map { $0 < today } == true }
    }
}

/// GAR-18/19: the owner's build cost. Done entries count toward the total and their year;
/// planned entries only toward `planned`.
struct BuildCost: Equatable {
    struct Year: Equatable { let year: Int; let cents: Int }

    let total: Int
    let planned: Int
    /// Newest year first.
    let years: [Year]

    init(entries: [BuildEntry], costs: [BuildEntryID: Int], calendar: Calendar = .current) {
        var byYear: [Int: Int] = [:]
        var planned = 0
        for e in entries {
            guard let cents = costs[e.id] else { continue }
            if e.isPlanned { planned += cents } else { byYear[calendar.component(.year, from: e.happenedOn), default: 0] += cents }
        }
        self.planned = planned
        total = byYear.values.reduce(0, +)
        years = byYear.sorted { $0.key > $1.key }.map { Year(year: $0.key, cents: $0.value) }
    }
}

enum ModLink {
    /// G5: linking a mod puts it on the car (so the simulator reflects it), replacing what it
    /// conflicts with and any other forced-induction system.
    static func adding(_ id: String, to mods: [String]) -> [String] {
        guard let mod = ModCatalog.mod(id), !mods.contains(id) else { return mods }
        return mods.filter { other in
            guard let o = ModCatalog.mod(other) else { return true }
            return !(mod.conflicts.contains(other) || o.conflicts.contains(id)
                     || (mod.category == .forcedInduction && o.category == .forcedInduction))
        } + [id]
    }
}

/// GAR-13: the spec fields as typed. Weight is typed in the locale's unit and stored in pounds.
struct SpecInput: Equatable {
    var hp = ""
    var torque = ""
    var weight = ""
    var redline = ""
    let metric: Bool

    static let poundsPerKilogram = 2.20462

    init(car: Car, variant: CatalogVariant?, metric: Bool) {
        self.metric = metric
        let o = car.specOverrides
        hp = (o.hp ?? variant?.hp).map(String.init) ?? ""
        torque = (o.torqueLbFt ?? variant?.torqueLbFt).map(String.init) ?? ""
        weight = (o.weightLb ?? variant?.weightLb).map { Self.display(lb: $0, metric: metric) } ?? ""
        redline = (o.redline ?? variant?.redline).map(String.init) ?? ""
    }

    static func display(lb: Int, metric: Bool) -> String {
        metric ? String(Int((Double(lb) / poundsPerKilogram).rounded())) : String(lb)
    }

    /// Each field is blank or a whole number above zero.
    var isValid: Bool { [hp, torque, weight, redline].allSatisfy { $0.isEmpty || (Int($0) ?? 0) > 0 } }

    /// The overrides to store: a blank field or one equal to the catalog stores nothing. A weight
    /// left as shown keeps the pounds it came from, so a kilogram round trip never reads as an edit.
    func overrides(for car: Car, variant: CatalogVariant?) -> SpecOverrides {
        var o = car.specOverrides
        let shownLb = o.weightLb ?? variant?.weightLb
        let lb: Int? = if let shownLb, weight == Self.display(lb: shownLb, metric: metric) { shownLb }
            else { Int(weight).map { metric ? Int((Double($0) * Self.poundsPerKilogram).rounded()) : $0 } }
        func keep(_ value: Int?, _ catalog: Int?) -> Int? { value == catalog ? nil : value }
        o.hp = keep(Int(hp), variant?.hp)
        o.torqueLbFt = keep(Int(torque), variant?.torqueLbFt)
        o.weightLb = keep(lb, variant?.weightLb)
        o.redline = keep(Int(redline), variant?.redline)
        return o
    }
}
