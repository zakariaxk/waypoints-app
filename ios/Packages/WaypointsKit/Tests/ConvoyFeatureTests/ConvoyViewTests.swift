import SwiftUI
import Testing
@testable import Core
@testable import ConvoyFeature

private let here = PreviewSeed.at(39.9405, -75.0094)

private func info(_ name: String, _ relation: Relation = .convoy) -> EntityInfo {
    EntityInfo(relation: relation, markerIcon: "coupe", paintRGB: 0, displayName: name, carLabel: "")
}

/// A store that is listening (started) on a pushable feed, signed in as uid 1.
@MainActor
private func started(router: PreviewRouter = PreviewRouter(), store: PreviewStore = PreviewStore()) async -> (ConvoyStore, PushRealtime) {
    let realtime = PushRealtime()
    let s = ConvoyStore(env: makeEnv(store, realtime: realtime, router: router))
    s.start()
    s.start()   // a second start is a no-op
    _ = await until { s.myUID != nil && s.me != nil }
    _ = await until { await realtime.listeners > 0 }
    return (s, realtime)
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct ConvoyStoreLiveTests {
    @Test func framesFromTheGatewayUpdateAndEndTheConvoy() async throws {
        let (s, realtime) = await started()
        #expect(s.myUID == 1)
        #expect(s.me == here)
        let id = ConvoyID(raw: "live")
        // Someone else's convoy ending is not ours.
        await realtime.push(.convoy(ConvoyState(id: ConvoyID(raw: "other"), leaderUID: 2, memberUIDs: [2], ended: true)))
        await spin(0.1)
        #expect(s.state == nil && !s.ended)
        let regroup = ConvoyRegroup(coordinate: here, setAt: .now)
        await realtime.push(.convoy(ConvoyState(id: id, leaderUID: 2, memberUIDs: [1, 2, 3], regroup: regroup)))
        #expect(await until { s.state?.id == id })
        #expect(!s.isLeader)
        #expect(await until(5) { s.regroupPlace != nil })
        // Positions: convoy members by relation or membership; strangers are ignored.
        await realtime.push(.entities([
            EntityUpdate(uid: 2, coordinate: here, heading: nil, tier: .precise, age: 0, info: info("Devon")),
            EntityUpdate(uid: 3, coordinate: PreviewSeed.at(39.95, -75.0094), heading: nil, tier: .precise, age: 0, info: nil),
            EntityUpdate(uid: 99, coordinate: here, heading: nil, tier: .precise, age: 0, info: info("Stranger", .nearby)),
        ]))
        #expect(await until { s.positions[3] != nil })
        #expect(s.positions[2]?.2 == "Devon")
        #expect(s.positions[99] == nil)
        #expect(s.members.map(\.name) == ["You", "Devon", "Driver"])
        #expect(s.leaderPosition == here)
        #expect(s.gap(s.members[2]).map { $0 > 50 } == true)
        // The leader ends it for everyone else: "Convoy ended."
        await realtime.push(.convoy(ConvoyState(id: id, leaderUID: 2, memberUIDs: [1, 2, 3], ended: true)))
        #expect(await until { s.state == nil })
        #expect(s.ended)
        #expect(s.positions.isEmpty && s.code == nil)
    }

    @Test func theLeaderIsOfferedARegroupOnceTheGroupSplits() async throws {
        let (s, realtime) = await started()
        try await s.create(name: "Split", destination: nil)
        #expect(s.isLeader)
        s.state?.memberUIDs = [1, 2]
        // 10 km behind is more than three minutes at 20 m/s.
        await realtime.push(.entities([EntityUpdate(uid: 2, coordinate: PreviewSeed.at(40.03, -75.0094), heading: nil,
                                                    tier: .precise, age: 0, info: info("Devon"))]))
        #expect(await until { s.splitSince != nil })
        #expect(!s.shouldOfferRegroup)   // not for a minute yet
        s.splitSince = .now.addingTimeInterval(-61)
        #expect(s.shouldOfferRegroup)
        // Back together: the split clears.
        await realtime.push(.entities([EntityUpdate(uid: 2, coordinate: here, heading: nil, tier: .precise, age: 0, info: nil)]))
        #expect(await until { s.splitSince == nil })
    }

    @Test func aConvoyJoinedElsewhereIsPickedUp() async throws {
        let (s, _) = await started()
        // A cruise's Roll out joins through Core; the store adopts it with you as the only member.
        await s.env.realtime.joinConvoy(ConvoyID(raw: "elsewhere"))
        #expect(await until { s.state?.id == ConvoyID(raw: "elsewhere") })
        #expect(s.state?.memberUIDs == [2, 3])
        await s.adopt(code: "abc123")
        #expect(s.code == "ABC123")
        await s.leave()
        #expect(s.state == nil)
    }

    @Test func adoptWithoutAConvoyDoesNothing() async {
        let s = ConvoyStore(env: PreviewEnvironment.make())
        await s.adopt(code: "abc123")
        #expect(s.code == nil && s.state == nil)
    }

    @Test func leaderActionsReachTheGateway() async throws {
        let router = PreviewRouter()
        let (s, _) = await started(router: router)
        try await s.create(name: "Pines", destination: nil)
        let dest = ConvoyDestination(coordinate: here, name: "Wawa")
        try await s.setDestination(dest)
        #expect(s.state?.destination == dest)
        try await s.dropRegroup(at: here)
        #expect(s.state?.regroup?.coordinate == here)
        await s.rolling()
        #expect(s.state?.regroup == nil && s.error == nil)
        await s.regroup()
        #expect(s.error == nil && s.splitSince == nil)
        s.talk()
        #expect(router.opened == [.convoyVoice(s.state!.id)])
    }

    @Test func failuresSaySoAndKeepTheConvoy() async throws {
        let store = PreviewStore()
        let (s, _) = await started(store: store)
        try await s.create(name: "Pines", destination: nil)
        try await s.env.auth.signOut()
        await s.rolling()
        #expect(s.error?.hasPrefix("Couldn't clear the regroup point") == true)
        await s.regroup()
        #expect(s.error?.hasPrefix("Couldn't set the regroup point") == true)
        await s.end()
        #expect(s.error?.hasPrefix("Couldn't end the convoy") == true)
        #expect(s.state != nil && s.lastRolled == nil)
        await #expect(throws: WaypointsError.notSignedIn) { try await s.dropRegroup(at: here) }
        await #expect(throws: WaypointsError.notSignedIn) { try await s.setDestination(ConvoyDestination(coordinate: here, name: "x")) }
    }

    @Test func withoutAConvoyTheActionsDoNothing() async throws {
        let router = PreviewRouter()
        let s = ConvoyStore(env: PreviewEnvironment.make(router: router))
        try await s.setDestination(ConvoyDestination(coordinate: here, name: "x"))
        try await s.dropRegroup(at: here)
        await s.rolling()
        await s.regroup()
        await s.end()
        await s.rollAgain()
        s.talk()
        #expect(router.opened.isEmpty && s.error == nil && s.state == nil)
    }

    @Test func reportingAMemberOpensTheReportSheetButNeverForYou() async throws {
        let router = PreviewRouter()
        let s = ConvoyStore(env: PreviewEnvironment.make(router: router))
        s.myUID = 1
        await s.report(Member(uid: 1, name: "You"))
        await s.report(Member(uid: 424242, name: "Nobody"))
        await s.report(Member(uid: 2, name: "Devon"))
        #expect(router.opened == [.reportContent(.user(PreviewSeed.devon))])
    }

    @Test func rollAgainFailsSignedOut() async throws {
        let s = ConvoyStore(env: PreviewEnvironment.make())
        try await s.create(name: "", destination: nil)
        await s.end()
        #expect(s.lastRolled != nil)
        try await s.env.auth.signOut()
        await s.rollAgain()
        #expect(s.error?.hasPrefix("Couldn't start the convoy") == true)
    }

    @Test func rollAgainNamesAnUnnamedConvoyForYou() async throws {
        let s = ConvoyStore(env: PreviewEnvironment.make())
        try await s.create(name: "", destination: nil)
        s.state?.memberUIDs = [1, 2, 3]
        await s.end()
        await s.rollAgain()
        #expect(s.name == "Maya Ortiz's convoy")
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct ConvoyMapTests {
    @Test func layerShowsDestinationRegroupAndLeaderThenTheRouteLine() async throws {
        let s = ConvoyStore(env: PreviewEnvironment.make())
        let layer = ConvoyLayer(store: s)
        // Nothing to draw yields nothing: the stream only speaks when the items change.
        s.myUID = 1
        s.me = here
        let dest = ConvoyDestination(coordinate: here, name: "Wawa")
        s.state = ConvoyState(id: ConvoyID(raw: "c"), leaderUID: 1, memberUIDs: [1], destination: dest,
                              routePolyline: Data(PreviewSeed.convoyPolyline.utf8), regroup: ConvoyRegroup(coordinate: here, setAt: .now))
        var items = layer.items(in: PreviewSeed.region).makeAsyncIterator()
        let next = await items.next() ?? []
        #expect(next.map(\.id) == ["dest", "regroup", "leader"])
        #expect(next.first?.title == "Wawa")
        var paths = layer.paths(in: PreviewSeed.region).makeAsyncIterator()
        let route = await paths.next() ?? []
        #expect(route.first?.coordinates.count ?? 0 > 1)
        let router = PreviewRouter()
        let routed = ConvoyStore(env: PreviewEnvironment.make(router: router))
        let detail = try #require(ConvoyLayer(store: routed).detail(for: next[0]))
        let w = await render(detail)
        #expect(shows("Wawa", in: w))
        #expect(await tap("Directions", in: w))
        #expect(router.opened == [.navigate(to: here, name: "Wawa")])
    }

    @Test func startConvoyOpensTheSheetAndRegisters() async {
        let router = PreviewRouter()
        StartConvoyAction().perform(at: here, router: router)
        #expect(router.opened == [.joinConvoy(code: "")])
        let registry = FeatureRegistry()
        ConvoyFeature.register(in: registry, env: PreviewEnvironment.make())
        #expect(registry.mapActions.map(\.id) == ["convoy"])
        #expect(registry.mapLayers.map(\.id) == ["convoy"])
        #expect(registry.mapSheetSections.map(\.id) == ["convoy"])
        #expect(registry.presentation(for: .joinConvoy(code: "")) == .sheet)
        #expect(registry.routes[.joinConvoy]?.view(.settings) == nil)
        for route: Route in [.joinConvoy(code: ""), .joinConvoy(code: "R70RUN")] { await render(registry.view(for: route)!) }
        await render(registry.debugScreens["convoy-regroup"]!())
        let live = await render(registry.debugScreens["convoy-live"]!(), for: 0.6)
        _ = live
        await render(registry.mapSheetSections[0].view(region: PreviewSeed.region))
    }

    @Test func loopEndWalksTheRoadsInOrder() {
        let a = PreviewSeed.at(39.0, -75.0), b = PreviewSeed.at(39.1, -75.0), c = PreviewSeed.at(39.2, -75.0)
        func road(_ p: [Coordinate]) -> Road { Road(authorID: PreviewSeed.me, name: "r", path: p, lengthMeters: 1) }
        #expect(ConvoySheet.end(of: []) == nil)
        #expect(ConvoySheet.end(of: [road([])]) == nil)
        #expect(ConvoySheet.end(of: [road([a, b])]) == b)
        // The second road is drawn backwards (c → b): its near end meets b, so the loop ends at c.
        #expect(ConvoySheet.end(of: [road([a, b]), road([c, b])]) == c)
        #expect(ConvoySheet.end(of: [road([a, b]), road([b, c])]) == c)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct ConvoyScreenTests {
    @Test func sectionForAMemberLeavesAndTalks() async throws {
        let router = PreviewRouter()
        let s = ConvoyStore(env: PreviewEnvironment.make(router: router))
        try await s.join(code: "r70run")
        s.myUID = 1
        s.positions[2] = (here, .now.addingTimeInterval(-120), "Devon")
        s.positions[3] = (PreviewSeed.at(39.95, -75.0094), .now, "Jae")
        let w = await render(ConvoySectionView(store: s))
        #expect(shows("3 drivers", in: w))
        #expect(shows("Heading to", in: w))
        #expect(shows("Lost signal", in: w))
        #expect(shows("seconds behind", in: w), "\(dump(w))")
        #expect(await until(5) { shows("Regroup at", in: w) })
        #expect(await tap("Directions", in: w))
        #expect(await tap("Talk", in: w))
        #expect(router.opened.contains(.convoyVoice(s.state!.id)))
        #expect(await tap("Leave", in: w))
        #expect(await until { s.state == nil })
    }

    @Test func sectionForTheLeaderOffersRegroupAndDestination() async throws {
        let s = ConvoyStore(env: PreviewEnvironment.make())
        s.me = here
        try await s.create(name: "Pines", destination: nil)
        s.state?.memberUIDs = [s.myUID ?? 1, 2]
        s.splitSince = .now.addingTimeInterval(-90)
        s.error = "Something went wrong"
        let w = await render(ConvoySectionView(store: s))
        #expect(shows("Pines", in: w))
        #expect(shows("Something went wrong", in: w))
        #expect(shows("The group has split", in: w))
        #expect(shows("Set a destination", in: w))
        #expect(shows("End convoy", in: w))
        #expect(await tap("Set regroup point", in: w, settle: 1))
        await tap("End convoy", in: w)
        await tap("Drop a regroup point", in: w)
        await tap("Set a destination", in: w)
        s.state?.regroup = ConvoyRegroup(coordinate: here, setAt: .now)
        s.state?.destination = ConvoyDestination(coordinate: here, name: "Wawa")
        await spin(0.2)
        #expect(shows("Heading to Wawa", in: w))
        await tap("Change", in: w)
        #expect(await tap("Rolling", in: w))
        #expect(await until { s.state?.regroup == nil })
    }

    @Test func endedToastOffersRollAgainThenFades() async throws {
        let router = PreviewRouter()
        let s = ConvoyStore(env: PreviewEnvironment.make(router: router))
        try await s.create(name: "Pines", destination: nil)
        await s.end()
        let w = await render(ConvoySectionView(store: s))
        #expect(shows("Convoy ended.", in: w))
        #expect(await tap("Roll again", in: w))
        #expect(await until { s.state != nil })
        await s.end()
        s.lastRolled = nil
        s.ended = true
        let faded = await render(ConvoySectionView(store: s))
        #expect(shows("Convoy ended.", in: faded))
        #expect(!shows("Roll again", in: faded))
        #expect(await until(4) { !s.ended })
    }

    @Test func sheetStartsAConvoyThenShowsTheInvite() async throws {
        let s = ConvoyStore(env: PreviewEnvironment.make())
        let w = await render(ConvoySheet(store: s, code: ""), for: 0.5)
        #expect(shows("Start a convoy", in: w))
        #expect(shows("Everyone in the convoy sees your exact location", in: w))
        #expect(await tap("Start convoy", in: w, settle: 0.6))
        #expect(await until { s.state != nil })
        #expect(s.name == "Maya Ortiz's convoy")
        #expect(await until { shows("Share invite", in: w) }, "\(dump(w))")
        #expect(shows(s.code ?? "?", in: w))
        #expect(await tap("Done", in: w))
    }

    @Test func sheetJoinsByCode() async throws {
        let s = ConvoyStore(env: PreviewEnvironment.make())
        let w = await render(ConvoySheet(store: s, code: ""), for: 0.4)
        #expect(await tap("Join with code", in: w))
        #expect(shows("Join convoy", in: w))
        #expect(await type("r70run", into: "6 characters", in: w), "\(dump(w))")
        #expect(await tap("Join convoy", in: w, settle: 0.6))
        #expect(await until { s.state != nil })
        #expect(s.code == "R70RUN")
    }

    @Test func aFailedJoinSaysSo() async {
        let s = ConvoyStore(env: PreviewEnvironment.make(signedIn: false))
        let w = await render(ConvoySheet(store: s, code: "R70RUN"), for: 0.4)
        #expect(await tap("Join convoy", in: w))
        #expect(await until { shows("Couldn't reach the convoy", in: w) })
        let start = await render(ConvoySheet(store: s, code: ""), for: 0.4)
        #expect(await tap("Start convoy", in: start))
        #expect(await until { shows("Couldn't reach the convoy", in: start) })
    }

    @Test func regroupHereDropsThePinOrExplains() async throws {
        let s = ConvoyStore(env: PreviewEnvironment.make())
        let w = await render(RegroupSheet(store: s))
        #expect(await tap("Regroup here", in: w))
        #expect(await until { shows("Couldn't find your location", in: w) })
        try await s.create(name: "Pines", destination: nil)
        s.me = here
        let ok = await render(RegroupSheet(store: s))
        #expect(await tap("Regroup here", in: ok))
        #expect(await until { s.state?.regroup?.coordinate == here })
        try await s.env.auth.signOut()
        let failed = await render(RegroupSheet(store: s))
        #expect(await tap("Regroup here", in: failed))
        #expect(await until { shows("Couldn't set the regroup point", in: failed) })
    }

    @Test func destinationSheetNeedsAPlace() async {
        let s = ConvoyStore(env: PreviewEnvironment.make())
        let w = await render(DestinationSheet(store: s))
        #expect(shows("Destination", in: w))
        #expect(await tap("Set destination", in: w))
        #expect(!shows("No place found", in: w))
    }
}
