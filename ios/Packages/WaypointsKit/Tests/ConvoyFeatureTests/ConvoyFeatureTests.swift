import Core
import Foundation
import Testing
@testable import ConvoyFeature

@Suite struct PolylineDecodeTests {
    @Test func decodesGooglesReferenceVector() {
        let c = decodePolyline(Data("_p~iF~ps|U_ulLnnqC_mqNvxq`@".utf8))
        #expect(c.count == 3)
        #expect(c[0] == Coordinate(latitude: 38.5, longitude: -120.2))
        #expect(c[1] == Coordinate(latitude: 40.7, longitude: -120.95))
        #expect(c[2] == Coordinate(latitude: 43.252, longitude: -126.453))
    }

    @Test func emptyAndTruncatedInputYieldOnlyWholePoints() {
        #expect(decodePolyline(Data()).isEmpty)
        // The first point's latitude alone: no longitude, so no point.
        #expect(decodePolyline(Data("_p~iF".utf8)).isEmpty)
        // One whole point and half of the next.
        #expect(decodePolyline(Data("_p~iF~ps|U_ulL".utf8)) == [Coordinate(latitude: 38.5, longitude: -120.2)])
        // A chunk that never terminates (every byte has the continuation bit).
        #expect(decodePolyline(Data("~~~~".utf8)).isEmpty)
    }
}

@MainActor
@Suite struct ConvoyStoreTests {
    private func store() -> ConvoyStore { ConvoyStore(env: PreviewEnvironment.make()) }
    private let leader = Coordinate(latitude: 39.9, longitude: -75.0)

    @Test func membersNameYouAndFallBackToDriver() {
        let s = store()
        s.myUID = 1
        s.me = leader
        s.state = ConvoyState(id: ConvoyID(raw: "c"), leaderUID: 1, memberUIDs: [1, 2, 3])
        s.positions[2] = (leader, .now, "Omar")
        s.positions[3] = (leader, .now, "")
        let m = s.members
        #expect(m.map(\.name) == ["You", "Omar", "Driver"])
        #expect(m[0].coordinate == leader)
        #expect(m[2].coordinate == leader)
    }

    @Test func noStateMeansNoMembersAndNotLeader() {
        let s = store()
        s.myUID = 1
        #expect(s.members.isEmpty)
        #expect(!s.isLeader)
        #expect(s.leaderPosition == nil)
    }

    @Test func gapIsTimeAtTwentyMetersASecondAndNilForTheLeader() throws {
        let s = store()
        s.myUID = 1
        s.me = leader
        s.state = ConvoyState(id: ConvoyID(raw: "c"), leaderUID: 1, memberUIDs: [1, 2, 3])
        let behind = Coordinate(latitude: 39.9 + 0.009, longitude: -75.0)   // ~1 km north
        s.positions[2] = (behind, .now, "Omar")
        let members = s.members
        #expect(s.gap(members[0]) == nil)
        let g = try #require(s.gap(members[1]))
        #expect(abs(g - leader.distance(to: behind) / 20) < 0.001)
        #expect((45...55).contains(g))
        // No fix yet: no gap.
        #expect(s.gap(members[2]) == nil)
    }

    @Test func regroupIsOfferedOnlyToTheLeaderAfterAMinuteSplit() {
        let s = store()
        s.myUID = 1
        s.state = ConvoyState(id: ConvoyID(raw: "c"), leaderUID: 1, memberUIDs: [1, 2])
        #expect(!s.shouldOfferRegroup)
        s.splitSince = .now.addingTimeInterval(-30)
        #expect(!s.shouldOfferRegroup)
        s.splitSince = .now.addingTimeInterval(-61)
        #expect(s.shouldOfferRegroup)
        s.state?.regroup = ConvoyRegroup(coordinate: leader, setAt: .now)
        #expect(!s.shouldOfferRegroup)
        s.state?.regroup = nil
        s.myUID = 2
        #expect(!s.shouldOfferRegroup)
    }

    @Test func joinUppercasesTheCodeAndLeaveClearsEverything() async throws {
        let s = store()
        try await s.join(code: "r70run")
        #expect(s.code == "R70RUN")
        #expect(s.state?.memberUIDs.count == 3)
        s.positions[2] = (leader, .now, "Omar")
        await s.leave()
        #expect(s.state == nil)
        #expect(s.code == nil)
        #expect(s.positions.isEmpty)
    }

    @Test func createMakesYouTheLeaderOfAOneDriverConvoy() async throws {
        let s = store()
        try await s.create(name: "Pines run", destination: nil)
        #expect(s.isLeader)
        #expect(s.state?.memberUIDs == [s.myUID].compactMap { $0 })
        #expect(s.code?.count == 6)
        #expect(s.name == "Pines run")
    }

    @Test func endingKeepsWhatRollAgainNeedsAndDoesNotFlagEndedForYou() async throws {
        let s = store()
        try await s.create(name: "Pines run", destination: nil)
        let members = s.state?.memberUIDs
        await s.end()
        #expect(s.state == nil)
        #expect(!s.ended)
        #expect(s.lastRolled?.name == "Pines run")
        #expect(s.lastRolled?.memberUIDs == members)
        #expect(s.error == nil)
    }

    @Test func rollAgainStartsANewConvoyAndOpensIt() async throws {
        let router = PreviewRouter()
        let s = ConvoyStore(env: PreviewEnvironment.make(router: router))
        try await s.create(name: "Pines run", destination: nil)
        let first = s.state?.id
        await s.end()
        await s.rollAgain()
        #expect(s.lastRolled == nil)
        #expect(s.state != nil && s.state?.id != first)
        #expect(s.name == "Pines run")
        #expect(router.opened.contains(.joinConvoy(code: s.code ?? "")))
    }

    @Test func signedOutJoinFailsAndLeavesNoState() async {
        let s = ConvoyStore(env: PreviewEnvironment.make(signedIn: false))
        await #expect(throws: (any Error).self) { try await s.join(code: "R70RUN") }
        #expect(s.state == nil)
    }
}
