import Core
import Foundation
import Testing
@testable import MeetsFeature

private let here = Coordinate(latitude: 39.94, longitude: -75.02)

private func meet(kind: MeetKind = .meet, host: UserID = UserID(), startsIn: TimeInterval = 3600, hours: TimeInterval = 2,
                  destination: ConvoyDestination? = nil, cancelled: Bool = false, recurrence: MeetRecurrence? = nil,
                  place: String = "Wawa lot", start: Date? = nil) -> Meet {
    let s = start ?? Date.now.addingTimeInterval(startsIn)
    return Meet(hostID: host, title: "Thursday night", kind: kind, coordinate: here, placeName: place, startsAt: s,
                endsAt: s.addingTimeInterval(hours * 3600), cancelledAt: cancelled ? .now : nil, recurrence: recurrence,
                destination: destination)
}

private func friend(_ name: String) -> Friend {
    Friend(profile: Profile(userID: UserID(), uid: 1, handle: "h", displayName: name), primaryCar: nil, since: .now)
}

@Suite struct MeetPolylineTests {
    @Test func encodesGooglesReferenceVector() {
        let path = [Coordinate(latitude: 38.5, longitude: -120.2), Coordinate(latitude: 40.7, longitude: -120.95),
                    Coordinate(latitude: 43.252, longitude: -126.453)]
        #expect(Polyline.encode(path) == "_p~iF~ps|U_ulLnnqC_mqNvxq`@")
        #expect(Polyline.encode([]) == "")
        // A repeated point is a zero delta: "??".
        #expect(Polyline.encode([path[0], path[0]]) == "_p~iF~ps|U??")
    }
}

@Suite struct MeetRulesTests {
    private let me = UserID()
    private let cruiseEnd = ConvoyDestination(coordinate: here, name: "Pines")

    @Test func rollOutNeedsHostCruiseAndARoute() {
        let now = Date.now
        let m = meet(kind: .cruise, host: me, destination: cruiseEnd, start: now.addingTimeInterval(600))
        #expect(MeetFormat.canRollOut(m, me: me, hasRoad: false, now: now))
        #expect(!MeetFormat.canRollOut(m, me: UserID(), hasRoad: false, now: now))
        #expect(!MeetFormat.canRollOut(m, me: nil, hasRoad: false, now: now))
        var noRoute = m
        noRoute.destination = nil
        #expect(!MeetFormat.canRollOut(noRoute, me: me, hasRoad: false, now: now))
        #expect(MeetFormat.canRollOut(noRoute, me: me, hasRoad: true, now: now))
        var hangout = m
        hangout.kind = .hangout
        #expect(!MeetFormat.canRollOut(hangout, me: me, hasRoad: true, now: now))
        var cancelled = m
        cancelled.cancelledAt = now
        #expect(!MeetFormat.canRollOut(cancelled, me: me, hasRoad: true, now: now))
    }

    @Test func rollOutWindowIsFifteenMinutesBeforeUntilTheEnd() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let m = meet(kind: .cruise, host: me, hours: 2, destination: cruiseEnd, start: start)
        #expect(!MeetFormat.canRollOut(m, me: me, hasRoad: false, now: start.addingTimeInterval(-15 * 60 - 1)))
        #expect(MeetFormat.canRollOut(m, me: me, hasRoad: false, now: start.addingTimeInterval(-15 * 60)))
        #expect(MeetFormat.canRollOut(m, me: me, hasRoad: false, now: start.addingTimeInterval(7199)))
        #expect(!MeetFormat.canRollOut(m, me: me, hasRoad: false, now: start.addingTimeInterval(7200)))
    }

    @Test func waitlistIsGoingExcludedAndOrderedByWhenTheyJoined() {
        let id = MeetID(), t = Date.now
        let a = MeetRSVP(meetID: id, userID: UserID(), status: .waitlist, waitlistedAt: t.addingTimeInterval(20))
        let b = MeetRSVP(meetID: id, userID: UserID(), status: .waitlist, waitlistedAt: t)
        let c = MeetRSVP(meetID: id, userID: UserID(), status: .going)
        let d = MeetRSVP(meetID: id, userID: UserID(), status: .maybe)
        #expect(MeetFormat.waitlist([a, c, b, d]).map(\.userID) == [b.userID, a.userID])
        #expect(MeetFormat.waitlist([c, d]).isEmpty)
    }

    @Test func peoplesChoiceRunsAtMeetsAndShowsOnly() {
        #expect(MeetKind.allCases.filter { MeetFormat.hasChoice(meet(kind: $0)) } == [.meet, .show])
    }
}

@Suite struct MeetFormatTests {
    @Test func friendsGoingCountReadsNaturally() {
        #expect(MeetFormat.friendsGoing(1) == "1 friend going")
        #expect(MeetFormat.friendsGoing(3) == "3 friends going")
    }

    @Test func friendsGoingNamesUpToThree() {
        let f = ["Omar", "Priya", "Sam", "Jae", "Devon"].map(friend)
        #expect(MeetFormat.friendsGoing(Array(f.prefix(1))) == "Omar is going")
        #expect(MeetFormat.friendsGoing(Array(f.prefix(2))) == "Omar and Priya are going")
        #expect(MeetFormat.friendsGoing(Array(f.prefix(3))) == "Omar, Priya and Sam are going")
        #expect(MeetFormat.friendsGoing(Array(f.prefix(4))) == "Omar, Priya, Sam and 1 more going")
        #expect(MeetFormat.friendsGoing(f) == "Omar, Priya, Sam and 2 more going")
    }

    @Test func placeAddsDistanceOnlyWhenKnown() {
        let m = meet()
        #expect(MeetFormat.place(m, from: nil) == "Wawa lot")
        let near = MeetFormat.place(m, from: here)
        #expect(near.hasPrefix("Wawa lot · "))
        #expect(MeetFormat.place(meet(place: ""), from: here) == MeetFormat.distance(0))
    }

    @Test func ordinalsAreLocaleWords() {
        #expect(MeetFormat.ordinal(1) == "1st")
        #expect(MeetFormat.ordinal(2) == "2nd")
        #expect(MeetFormat.ordinal(11) == "11th")
        #expect(MeetFormat.ordinal(23) == "23rd")
    }

    @Test func repeatsNamesTheWeekdayAndWeekOfTheMonth() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        // Saturday 7 Nov 2026 is the first Saturday; the 28th is the fourth.
        let first = try #require(cal.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 20)))
        let fourth = try #require(cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 20)))
        let fifth = try #require(cal.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 20)))
        #expect(MeetFormat.repeats(meet(start: first)) == nil)
        #expect(MeetFormat.repeats(meet(recurrence: .weekly, start: first)) == "Every Saturday")
        #expect(MeetFormat.repeats(meet(recurrence: .biweekly, start: first)) == "Every other Saturday")
        #expect(MeetFormat.repeats(meet(recurrence: .monthly, start: first)) == "First Saturday of the month")
        #expect(MeetFormat.repeats(meet(recurrence: .monthly, start: fourth)) == "Fourth Saturday of the month")
        #expect(MeetFormat.repeats(meet(recurrence: .monthly, start: fifth)) == "Last Saturday of the month")
    }

    @Test func whenSaysTonightAfterFivePM() throws {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let evening = try #require(cal.date(byAdding: .hour, value: 20, to: today))
        let morning = try #require(cal.date(byAdding: .hour, value: 9, to: today))
        let tomorrow = try #require(cal.date(byAdding: .hour, value: 33, to: today))
        #expect(MeetFormat.when(meet(start: evening)).hasPrefix("Tonight "))
        #expect(MeetFormat.when(meet(start: morning)).hasPrefix("Today "))
        #expect(MeetFormat.when(meet(start: tomorrow)).hasPrefix("Tomorrow "))
    }
}

@Suite struct MeetReminderTests {
    @Test func answerIsUnsetUntilGivenAndKeptPerMeet() {
        let a = MeetID(), b = MeetID()
        #expect(MeetReminder.answer(for: a) == nil)
        MeetReminder.setAnswer(false, for: a)
        #expect(MeetReminder.answer(for: a) == false)
        #expect(MeetReminder.answer(for: b) == nil)
        MeetReminder.setAnswer(true, for: a)
        #expect(MeetReminder.answer(for: a) == true)
    }
}

@Suite struct VenueFormatTests {
    @Test func venueLineUsesWordsNotRawValues() {
        let n = VenueNote(authorID: UserID(), coordinate: here, entrance: .steep, lotSize: .small, lit: false)
        #expect(MeetFormat.venue(n) == "Steep entrance · Small lot · Not lit")
        let m = VenueNote(authorID: UserID(), coordinate: here, entrance: .flat, lotSize: .large, lit: true)
        #expect(MeetFormat.venue(m) == "Flat entrance · Large lot · Lit at night")
    }
}
