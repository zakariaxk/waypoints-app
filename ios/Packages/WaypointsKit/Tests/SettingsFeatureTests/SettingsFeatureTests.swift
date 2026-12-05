import Core
import Foundation
import Testing
@testable import SettingsFeature

@Suite struct GhostTests {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
    }

    @Test func beforeSixIsThisMorning() {
        #expect(PrivacyCopy.nextMorning(after: at(10, 2), calendar: cal) == at(10, 6))
    }

    @Test func afterSixIsTomorrow() {
        #expect(PrivacyCopy.nextMorning(after: at(10, 6, 1), calendar: cal) == at(11, 6))
        #expect(PrivacyCopy.nextMorning(after: at(10, 23), calendar: cal) == at(11, 6))
    }

    @Test func exactlySixIsTomorrow() {
        #expect(PrivacyCopy.nextMorning(after: at(10, 6), calendar: cal) == at(11, 6))
    }

    @Test func indefinite() {
        let now = at(10, 12)
        #expect(PrivacyCopy.isIndefinite(.distantFuture, now: now))
        // A distantFuture that came back from the database a few seconds off still reads as indefinite.
        #expect(PrivacyCopy.isIndefinite(Date.distantFuture.addingTimeInterval(-5), now: now))
        #expect(!PrivacyCopy.isIndefinite(at(11, 6), now: now))
    }

    @Test func lineOnlyWhileGhost() {
        let now = at(10, 12)
        #expect(PrivacyCopy.ghostLine(PrivacySettings(), now: now) == nil)
        #expect(PrivacyCopy.ghostLine(PrivacySettings(ghostUntil: at(10, 11)), now: now) == nil)
        #expect(PrivacyCopy.ghostLine(PrivacySettings(ghostUntil: at(11, 6)), now: now) != nil)
        #expect(PrivacyCopy.ghostLine(PrivacySettings(ghostUntil: .distantFuture), now: now) != nil)
    }
}

@Suite struct ReportThingTests {
    @Test func everyKindHasItsOwnNoun() {
        let names = ContentKind.allCases.map(reportThing)
        #expect(names.allSatisfy { !$0.isEmpty })
        #expect(Set(names).count == ContentKind.allCases.count)
        #expect(reportThing(.user) == "person")
        #expect(reportThing(.report) == "map report")
    }
}

@Suite struct UnitsTests {
    @Test func radiusFollowsTheLocale() {
        let s = SettingsUnits.radius(km: 25)
        #expect(SettingsUnits.metric ? s.contains("25") && s.contains("km") : s.contains("16") && s.contains("mi"))
    }

    @Test func zoneRadius() {
        let s = SettingsUnits.short(meters: 300)
        // 300 m is 984 ft, rounded to the nearest 10.
        #expect(SettingsUnits.metric ? s.contains("300") && s.contains("m") : s.contains("980") && s.contains("ft"))
    }
}
