import Core
import DesignSystem
import Foundation

/// The Guides rules, out of the views so they can be tested.
enum GuideLogic {
    /// "1–2 h", "1.5 h", or "45 min".
    static func timeLabel(_ guide: Guide) -> String {
        let lo = guide.timeMinMinutes, hi = guide.timeMaxMinutes
        guard lo >= 60 || hi >= 60 else {
            return lo == hi ? String(localized: "\(lo) min", bundle: .module)
                : String(localized: "\(lo)–\(hi) min", bundle: .module)
        }
        func hours(_ m: Int) -> String { Format.number(Double(m) / 60, fractionDigits: m % 60 == 0 ? 0 : 1) }
        return lo == hi ? String(localized: "\(hours(lo)) h", bundle: .module)
            : String(localized: "\(hours(lo))–\(hours(hi)) h", bundle: .module)
    }

    /// KNW-8: most helpful first, task A to Z to break ties.
    static func byVotes(_ a: Guide, _ b: Guide) -> Bool {
        a.votesCount != b.votesCount ? a.votesCount > b.votesCount : a.task < b.task
    }

    /// A guide covers a car when the make matches and, for a model-scoped guide, the model does.
    static func covers(_ guide: Guide, _ car: Car) -> Bool {
        guide.make.caseInsensitiveCompare(car.make) == .orderedSame
            && (guide.model.map { car.model.localizedCaseInsensitiveContains($0) } ?? true)
    }

    /// KNW-2: guides that cover any of `cars`, once each, most helpful first.
    static func forCars(_ cars: [Car], guides: [Guide]) -> [Guide] {
        var seen = Set<GuideID>()
        return guides.filter { g in cars.contains { covers(g, $0) } && seen.insert(g.id).inserted }.sorted(by: byVotes)
    }

    /// KNW-11: a part's estimated cost, "est. $40–$60" or "est. $25".
    static func costLabel(_ part: GuidePart) -> String {
        let lo = Format.money(cents: part.estCostCentsLow), hi = Format.money(cents: part.estCostCentsHigh)
        return lo == hi ? String(localized: "est. \(lo)", bundle: .module) : String(localized: "est. \(lo)–\(hi)", bundle: .module)
    }
}
