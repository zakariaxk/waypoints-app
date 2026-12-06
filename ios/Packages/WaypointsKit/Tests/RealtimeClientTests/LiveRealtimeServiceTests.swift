import Core
import Foundation
import Testing
@testable import RealtimeClient

extension ConnectionState {
    var isLive: Bool { if case .live = self { true } else { false } }
    var isOffline: Bool { if case .offline = self { true } else { false } }
    var reconnectAttempt: Int? { if case .reconnecting(let a) = self { a } else { nil } }
}

extension ServerEvent {
    var entities: [EntityUpdate] { if case .entities(let e) = self { e } else { [] } }
    var gone: [RealtimeUID] { if case .gone(let g) = self { g } else { [] } }
    var mapEvent: MapEvent? { if case .mapEvent(let e) = self { e } else { nil } }
    var convoy: ConvoyState? { if case .convoy(let c) = self { c } else { nil } }
}

private func fakeSession(_ token: String = "not-a-jwt") -> AuthSession {
    AuthSession(userID: UserID(), email: nil, accessToken: token, expiresAt: .distantFuture, needsOnboarding: false)
}

private func service(_ auth: TestAuth, gateway: String = "http://127.0.0.1:9", location: (any LocationService)? = nil)
    -> LiveRealtimeService {
    LiveRealtimeService(config: AppConfig(supabaseURL: URL(string: "http://127.0.0.1:9")!, supabaseAnonKey: "k",
                                          gatewayURL: URL(string: gateway)!, appVersion: "test"),
                        auth: auth, location: location)
}

/// The socket lifecycle without a gateway: what the client does when it cannot connect.
@Suite struct OfflineRealtimeTests {
    @Test func signedOutStaysOfflineAndDropsLocation() async {
        let rt = service(TestAuth(nil))
        let states = await Collector.of(await rt.connectionState())
        #expect(await states.first { $0.isOffline } != nil)
        await rt.send(LocationSample(coordinate: Coordinate(latitude: 1, longitude: 1), heading: nil, speed: 0, horizontalAccuracy: 5))
        await rt.setViewport(MapRegion(minLatitude: 0, minLongitude: 0, maxLatitude: 1, maxLongitude: 1))
        await rt.setViewport(MapRegion(minLatitude: 0, minLongitude: 0, maxLatitude: 1, maxLongitude: 1))
        try? await Task.sleep(for: .milliseconds(300))
        #expect(await states.all.allSatisfy { $0.isOffline })
    }

    @Test func unreachableGatewayBacksOffThenSignOutStops() async {
        let auth = TestAuth(fakeSession())
        let rt = service(auth)
        let states = await Collector.of(await rt.connectionState())
        #expect(await states.first { if case .connecting = $0 { true } else { false } } != nil)
        #expect(await states.first { ($0.reconnectAttempt ?? 0) >= 2 } != nil)
        let mark = await states.count
        await auth.set(nil)
        #expect(await states.first(after: mark) { $0.isOffline } != nil)
    }

    @Test func tokenFailureRetries() async {
        let auth = TestAuth(fakeSession())
        await auth.setFailToken(true)
        let rt = service(auth)
        let states = await Collector.of(await rt.connectionState())
        #expect(await states.first { ($0.reconnectAttempt ?? 0) >= 1 } != nil)
    }

    @Test func convoyIsTrackedLocally() async {
        let rt = service(TestAuth(nil))
        let convoys = await Collector.of(await rt.activeConvoy())
        let id = ConvoyID(raw: "C1")
        await rt.joinConvoy(id)
        await rt.joinConvoy(id)          // the same id again does not reset or re-emit
        #expect(await rt.currentConvoy() == ConvoyState(id: id, leaderUID: 0, memberUIDs: []))
        await rt.leaveConvoy()
        await rt.leaveConvoy()           // not in one: nothing to do
        #expect(await rt.currentConvoy() == nil)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(await convoys.all == [nil, ConvoyState(id: id, leaderUID: 0, memberUIDs: []), nil])
    }

    @Test func signOutForgetsTheConvoy() async {
        let auth = TestAuth(fakeSession())
        let rt = service(auth)
        await rt.joinConvoy(ConvoyID(raw: "C2"))
        await auth.set(nil)
        let convoys = await Collector.of(await rt.activeConvoy())
        #expect(await convoys.first { $0 == nil } != nil)
        #expect(await rt.currentConvoy() == nil)
    }

    @Test func makeLiveStartsTheService() async {
        let rt = RealtimeClient.makeLive(config: AppConfig(supabaseURL: URL(string: "http://127.0.0.1:9")!, supabaseAnonKey: "k",
                                                           gatewayURL: URL(string: "http://127.0.0.1:9")!, appVersion: "t"),
                                         auth: TestAuth(nil), location: PreviewLocationService())
        #expect(rt is LiveRealtimeService)
        let states = await Collector.of(await rt.connectionState())
        #expect(await states.first { $0.isOffline } != nil)
        _ = await rt.suspensions()
        _ = await rt.events()
    }
}

/// `LiveRealtimeService` against the local gateway with real Supabase sessions for seed users
/// (`make test-ios-live`). Alexis and Omar are friends who share precise location with friends.
@Suite(.serialized, .enabled(if: LiveStack.available)) struct LiveRealtimeTests {
    static let alexis = "alexis.grant@waypoints.test"
    static let omar = "omar.haddad@waypoints.test"

    /// A spot of its own per test run, so other suites on the same gateway never overlap.
    let here = Coordinate(latitude: 39.6 + Double.random(in: 0..<0.3), longitude: -75.6 + Double.random(in: 0..<0.3))
    var box: MapRegion {
        MapRegion(minLatitude: here.latitude - 0.01, minLongitude: here.longitude - 0.01,
                  maxLatitude: here.latitude + 0.01, maxLongitude: here.longitude + 0.01)
    }

    func connect(_ email: String, location: (any LocationService)? = nil) async throws
        -> (LiveRealtimeService, TestAuth, Collector<ConnectionState>, AuthSession) {
        let session = try await LiveStack.signIn(email)
        let auth = TestAuth(session)
        let rt = LiveRealtimeService(config: LiveStack.config, auth: auth, location: location)
        let states = await Collector.of(await rt.connectionState())
        try #require(await states.first { $0.isLive } != nil, "\(email) never went live")
        return (rt, auth, states, session)
    }

    func sample(_ at: Coordinate) -> LocationSample {
        LocationSample(coordinate: at, heading: 90, speed: 12, horizontalAccuracy: 5)
    }

    /// Publishes a fix every half second until `done` reports true or 10 s pass.
    func publish(_ rt: LiveRealtimeService, at: Coordinate, until done: () async -> Bool) async -> Bool {
        for _ in 0..<20 {
            await rt.send(sample(at))
            if await done() { return true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return await done()
    }

    func ghost(_ session: AuthSession, until: Date?) async throws {
        let value: String? = until.map { $0.formatted(.iso8601) }
        let (status, _) = try await LiveStack.gateway("PUT", "v1/privacy", as: session, body: ["ghost_until": value])
        #expect(status == 200 || status == 204)
    }

    @Test func friendSeesPreciseUpdatesGhostHidesAndHomeZoneFuzzes() async throws {
        let zones = PreviewLocationService()
        let (a, _, _, aSession) = try await connect(Self.alexis, location: zones)
        try await ghost(aSession, until: nil)
        let (b, _, _, _) = try await connect(Self.omar)
        let seen = await Collector.of(await b.events())
        await b.setViewport(box)

        // A friend's fix arrives precise, with the friend relation and no speed.
        let friendly: @Sendable (ServerEvent) -> Bool = { $0.entities.contains { $0.tier == .precise && $0.info?.relation == .friend } }
        #expect(await publish(a, at: here) { await seen.first(within: 0, where: friendly) != nil })
        let entity = try #require(await seen.first(where: friendly)?.entities.first { $0.info?.relation == .friend })
        #expect(abs(entity.coordinate.latitude - here.latitude) < 0.0001)
        #expect(entity.info?.displayName == "Alexis Grant")

        // Ghost mode: the marker leaves the friend's map.
        try await ghost(aSession, until: .now.addingTimeInterval(600))
        let uid = entity.uid
        #expect(await publish(a, at: here) { await seen.first(within: 0) { $0.gone.contains(uid) } != nil })
        try await ghost(aSession, until: nil)

        // A home zone around the spot caps friends at approximate.
        try await zones.setHomeZones([HomeZone(name: "z", center: here, radiusMeters: 500)])
        try await zones.setHomeZones([HomeZone(name: "z", center: here, radiusMeters: 600)])
        #expect(await publish(a, at: here) {
            await seen.first(within: 0) { $0.entities.contains { $0.uid == uid && $0.tier == .approximate } } != nil
        })
        try await zones.setHomeZones([])
        await a.leaveConvoy()
    }

    @Test func tokenRefreshKeepsTheSocketAndABadTokenReconnects() async throws {
        let (rt, auth, states, session) = try await connect(Self.alexis)
        // A fresh token for the same user goes over the open socket as RefreshToken.
        let fresh = try await LiveStack.signIn(Self.alexis)
        await auth.set(fresh)
        try await Task.sleep(for: .seconds(1))
        #expect(await states.all.allSatisfy { $0.reconnectAttempt == nil })
        await auth.set(fresh)            // same token again: nothing sent
        // A token the gateway rejects closes the socket; the client reconnects with a good one.
        var bad = session
        bad.accessToken = "garbage"
        await auth.set(bad)
        #expect(await states.first { $0.reconnectAttempt != nil } != nil)
        let mark = await states.count
        await auth.set(fresh)
        #expect(await states.first(after: mark, within: 20) { $0.isLive } != nil)
        _ = rt
    }

    @Test func switchingAccountsReconnectsAndSignOutGoesOffline() async throws {
        let (rt, auth, states, _) = try await connect(Self.alexis)
        let omar = try await LiveStack.signIn(Self.omar)
        let mark = await states.count
        await auth.set(omar)
        #expect(await states.first(after: mark) { if case .connecting = $0 { true } else { false } } != nil)
        #expect(await states.first(after: mark) { $0.isLive } != nil)
        let live = await states.count
        await auth.set(nil)
        #expect(await states.first(after: live) { $0.isOffline } != nil)
        _ = rt
    }

    @Test func suspendedAccountIsToldAndStops() async throws {
        let session = try await LiveStack.signIn("deals.wheels@waypoints.test")
        // Through the protocol, as the shell holds it.
        let rt: any RealtimeService = LiveRealtimeService(config: LiveStack.config, auth: TestAuth(session))
        let suspensions = await Collector.of(await rt.suspensions())
        let states = await Collector.of(await rt.connectionState())
        let told = await suspensions.first { _ in true } != nil
        let seen = await states.all
        #expect(told, "states: \(seen)")
        try await Task.sleep(for: .milliseconds(200))
        #expect(await states.all.last?.isOffline == true)
        #expect(await states.all.allSatisfy { $0.reconnectAttempt == nil })
    }

    @Test func convoyStateFollowsTheGateway() async throws {
        let (rt, _, _, session) = try await connect(Self.alexis)
        let events = await Collector.of(await rt.events())

        // Refused: not a member of a convoy that does not exist.
        await rt.joinConvoy(ConvoyID(raw: "NOPE\(Int.random(in: 1000...9999))"))
        let convoys = await Collector.of(await rt.activeConvoy())
        #expect(await convoys.first { $0 == nil } != nil)
        try await Task.sleep(for: .milliseconds(500))
        #expect(await rt.currentConvoy() == nil)

        let (status, data) = try await LiveStack.gateway("POST", "v1/convoys", as: session, body: ["name": "Test \(UUID().uuidString.prefix(6))"])
        #expect(status == 200 || status == 201)
        let id = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["id"] as? String)
        await rt.joinConvoy(ConvoyID(raw: id))
        // The gateway pushes the new convoy to its leader before the join too; that frame is an
        // event only. The snapshot after the join is what `activeConvoy` follows.
        let joined = try #require(await convoys.first { $0?.id.raw == id && $0?.leaderUID != 0 } ?? nil)
        #expect(joined.memberUIDs == [joined.leaderUID])
        #expect(await rt.currentConvoy() == joined)
        #expect(await events.first { $0.convoy == joined } != nil)

        try await LiveStack.gateway("DELETE", "v1/convoys/\(id)", as: session)
        #expect(await events.first { $0.convoy?.id.raw == id && $0.convoy?.ended == true } != nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await rt.currentConvoy() == nil)
    }

    @Test func reportsInTheViewportArriveAsMapEvents() async throws {
        let (rt, _, _, session) = try await connect(Self.omar)
        let events = await Collector.of(await rt.events())
        await rt.setViewport(box)
        try await Task.sleep(for: .milliseconds(500))
        let (status, data) = try await LiveStack.gateway("POST", "v1/reports", as: session,
                                                         body: ["kind": "pothole", "lat": here.latitude, "lng": here.longitude])
        #expect(status == 200 || status == 201)
        let id = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["id"] as? String)
        let created = await events.first { $0.mapEvent?.id.lowercased() == id.lowercased() }?.mapEvent
        #expect(created?.kind == .report && created?.op == .upsert)
        try await LiveStack.gateway("DELETE", "v1/reports/\(id)", as: session)
        #expect(await events.first { $0.mapEvent?.id.lowercased() == id.lowercased() && $0.mapEvent?.op == .remove } != nil)
    }
}
