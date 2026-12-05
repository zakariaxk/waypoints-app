import Core
import Foundation
import Testing
@testable import ReportsFeature

private let here = Coordinate(latitude: 39.94, longitude: -75.02)

@Suite struct ReportVisibilityTests {
    @Test func reportedReportsAndAuthorsAreHidden() {
        let alice = UserID(), bob = UserID()
        let a = Report(authorID: alice, kind: .pothole, coordinate: here)
        let b = Report(authorID: bob, kind: .police, coordinate: here)
        let c = Report(authorID: alice, kind: .closure, coordinate: here)
        #expect(ReportText.visible([a, b, c], hiding: []).count == 3)
        #expect(ReportText.visible([a, b, c], hiding: [.user(alice)]).map(\.id) == [b.id])
        #expect(ReportText.visible([a, b, c], hiding: [ContentRef(kind: .report, id: b.id.description)]).map(\.id) == [a.id, c.id])
        // A help ref with the same uuid string is not a report ref.
        #expect(ReportText.visible([a], hiding: [ContentRef(kind: .help, id: a.id.description)]).count == 1)
    }

    @Test func everyKindHasItsOwnName() {
        let names = ReportKind.allCases.map(ReportText.name)
        #expect(Set(names).count == ReportKind.allCases.count)
        #expect(ReportText.name(.redLightCamera) == "Red-light camera")
    }
}

@Suite struct HelpTests {
    @Test func reportedRequestsHideButYoursStays() {
        let stranger = UserID()
        let mine = HelpRequest(requesterID: nil, kind: .flatTire, coordinate: here, isMine: true)
        let theirs = HelpRequest(requesterID: stranger, kind: .jumpStart, coordinate: here, displayName: "Devon Price")
        let anonymous = HelpRequest(requesterID: nil, kind: .stuck, coordinate: here)
        #expect(HelpText.visible([mine, theirs, anonymous], hiding: []).count == 3)
        #expect(HelpText.visible([mine, theirs, anonymous], hiding: [.user(stranger)]).map(\.id) == [mine.id, anonymous.id])
        #expect(HelpText.visible([mine, theirs, anonymous], hiding: [.help(anonymous.id), .help(mine.id)]).map(\.id) == [mine.id, theirs.id])
    }

    @Test func yoursFirstThenNewest() {
        let old = HelpRequest(requesterID: UserID(), kind: .stuck, coordinate: here, createdAt: .now.addingTimeInterval(-600))
        let new = HelpRequest(requesterID: UserID(), kind: .stuck, coordinate: here, createdAt: .now)
        let mine = HelpRequest(requesterID: nil, kind: .other, coordinate: here, createdAt: .now.addingTimeInterval(-3600), isMine: true)
        #expect(HelpText.ordered([old, new, mine]).map(\.id) == [mine.id, new.id, old.id])
    }

    @Test func whoNamesTheRequesterOrStaysAnonymous() {
        #expect(HelpText.who(HelpRequest(requesterID: nil, kind: .stuck, coordinate: here, isMine: true)) == "You")
        #expect(HelpText.who(HelpRequest(requesterID: nil, kind: .stuck, coordinate: here)) == "A driver needs a hand")
        #expect(HelpText.who(HelpRequest(requesterID: UserID(), kind: .stuck, coordinate: here, displayName: "Jae Park")) == "Jae Park")
        #expect(Set(HelpKind.allCases.map(HelpText.name)).count == HelpKind.allCases.count)
    }
}
