import Core
import Foundation
import Testing
import WireProtocol
@testable import RealtimeClient

@Suite struct WireMappingTests {
    @Test func e7RoundsAndClamps() {
        #expect(WireMapping.e7(51.5074) == 515_074_000)
        #expect(WireMapping.e7(-0.1278) == -1_278_000)
        #expect(WireMapping.e7(0.00000006) == 1)
        #expect(WireMapping.e7(-0.00000006) == -1)
        #expect(WireMapping.e7(1e6) == .max)
        #expect(WireMapping.e7(-1e6) == .min)
        #expect(WireMapping.degrees(515_074_000) == 51.5074)
    }

    @Test func hello() {
        let frame = WireMapping.hello(token: "t", appVersion: "2.1")
        #expect(frame.hello.accessToken == "t")
        #expect(frame.hello.protocol == WireProtocol.protocolVersion)
        #expect(frame.hello.appVersion == "2.1")
    }

    func location(heading: Double?, speed: Double = 10, accuracy: Double = 4.6) -> Waypoints_V1_LocationUpdate {
        let sample = LocationSample(coordinate: Coordinate(latitude: 1, longitude: 2), heading: heading, speed: speed,
                                    horizontalAccuracy: accuracy, timestamp: Date(timeIntervalSince1970: 1.5))
        return WireMapping.location(sample, seq: 9).location
    }

    @Test func locationFields() {
        let u = location(heading: 90.4, speed: 12.346, accuracy: 4.6)
        #expect(u.seq == 9)
        #expect(u.latE7 == 10_000_000 && u.lngE7 == 20_000_000)
        #expect(u.headingDeg == 90)
        #expect(u.speedCms == 1235)
        #expect(u.accuracyM == 5)
        #expect(u.clientMs == 1500)
    }

    @Test func headingWrapsIntoZeroTo359() {
        #expect(location(heading: nil).headingDeg == 360)
        #expect(location(heading: .nan).headingDeg == 360)
        #expect(location(heading: .infinity).headingDeg == 360)
        #expect(location(heading: 359.6).headingDeg == 0)
        #expect(location(heading: 360).headingDeg == 0)
        #expect(location(heading: 725).headingDeg == 5)
        #expect(location(heading: -10).headingDeg == 350)
    }

    @Test func negativeSpeedAndAccuracyClampToZero() {
        let u = location(heading: nil, speed: -1, accuracy: -1)
        #expect(u.speedCms == 0)
        #expect(u.accuracyM == 0)
    }

    @Test func viewport() {
        let v = WireMapping.viewport(MapRegion(minLatitude: -1, minLongitude: -2, maxLatitude: 3, maxLongitude: 4)).viewport
        #expect(v.minLatE7 == -10_000_000 && v.minLngE7 == -20_000_000)
        #expect(v.maxLatE7 == 30_000_000 && v.maxLngE7 == 40_000_000)
    }

    @Test func homeZonesCarryEveryZone() {
        let zones = [HomeZone(name: "a", center: Coordinate(latitude: 1, longitude: 2)),
                     HomeZone(name: "b", center: Coordinate(latitude: -3, longitude: 4), radiusMeters: 150)]
        let frame = WireMapping.homeZones(zones).homeZones
        #expect(frame.zones.count == 2)
        #expect(frame.zones[0].latE7 == 10_000_000 && frame.zones[0].lngE7 == 20_000_000 && frame.zones[0].radiusM == 300)
        #expect(frame.zones[1].radiusM == 150)
        // Clearing zones still sends a frame, so the gateway forgets them.
        #expect(WireMapping.homeZones([]).body == .homeZones(Waypoints_V1_SetHomeZones()))
    }

    @Test func convoyFrames() {
        #expect(WireMapping.join(ConvoyID(raw: "c9")).joinConvoy.convoyID == "c9")
        #expect(WireMapping.leave().body == .leaveConvoy(Waypoints_V1_LeaveConvoy()))
        #expect(WireMapping.refresh(token: "n").refreshToken.accessToken == "n")
        #expect(WireMapping.ping(now: Date(timeIntervalSince1970: 2)).ping.clientMs == 2000)
    }

    @Test func preciseEntity() {
        let e = WireMapping.entity(.with {
            $0.uid = 5; $0.latE7 = 10_000_000; $0.lngE7 = -20_000_000; $0.headingDeg = 45; $0.tier = .precise
            $0.ageDs = 25; $0.originMs = 77
        })
        #expect(e.uid == 5)
        #expect(e.coordinate == Coordinate(latitude: 1, longitude: -2))
        #expect(e.heading == 45)
        #expect(e.tier == .precise)
        #expect(e.age == 2.5)
        #expect(e.originMs == 77)
        #expect(e.info == nil)
    }

    @Test func approximateEntityHasNoHeading() {
        let e = WireMapping.entity(.with { $0.headingDeg = 45; $0.tier = .approx })
        #expect(e.tier == .approximate)
        #expect(e.heading == nil)
        #expect(e.originMs == nil)
        // An unknown tier is shown as approximate, never precise.
        #expect(WireMapping.entity(.with { $0.tier = .unspecified }).tier == .approximate)
        #expect(WireMapping.entity(.with { $0.headingDeg = 360; $0.tier = .precise }).heading == nil)
    }

    @Test func nearbyInfoNeverCarriesIdentity() {
        func info(_ r: Waypoints_V1_Relation) -> EntityInfo {
            WireMapping.info(.with {
                $0.relation = r; $0.markerIcon = "m"; $0.markerTrail = ""; $0.paintRgb = 7; $0.displayName = "N"; $0.carLabel = "C"
            })
        }
        #expect(info(.friend) == EntityInfo(relation: .friend, markerIcon: "m", paintRGB: 7, displayName: "N", carLabel: "C"))
        #expect(info(.teammate).relation == .teammate)
        #expect(info(.convoy).relation == .convoy)
        for r in [Waypoints_V1_Relation.nearby, .unspecified, .UNRECOGNIZED(9)] {
            let i = info(r)
            #expect(i.relation == .nearby)
            #expect(i.displayName.isEmpty && i.carLabel.isEmpty)
        }
        #expect(WireMapping.info(.with { $0.markerTrail = "flame" }).markerTrail == "flame")
    }

    @Test func convoyState() {
        let full = WireMapping.convoy(.with {
            $0.convoyID = "c"; $0.leaderUid = 1; $0.memberUids = [1, 2]
            $0.destination = .with { $0.latE7 = 10_000_000; $0.name = "D" }
            $0.routePolyline = Data([1, 2])
            $0.regroup = .with { $0.lngE7 = 10_000_000; $0.setMs = 3000 }
            $0.ended = true
        })
        #expect(full.id == ConvoyID(raw: "c"))
        #expect(full.memberUIDs == [1, 2])
        #expect(full.destination == ConvoyDestination(coordinate: Coordinate(latitude: 1, longitude: 0), name: "D"))
        #expect(full.routePolyline == Data([1, 2]))
        #expect(full.regroup == ConvoyRegroup(coordinate: Coordinate(latitude: 0, longitude: 1), setAt: Date(timeIntervalSince1970: 3)))
        #expect(full.ended)

        let bare = WireMapping.convoy(.with { $0.convoyID = "c" })
        #expect(bare.destination == nil && bare.regroup == nil && !bare.ended)
    }

    @Test func mapEvents() {
        let e = WireMapping.mapEvent(.with {
            $0.kind = .report; $0.id = "r"; $0.op = .upsert; $0.latE7 = 1; $0.subtype = "police"; $0.title = "police"
        })
        #expect(e == MapEvent(kind: .report, id: "r", op: .upsert, coordinate: Coordinate(latitude: 1e-7, longitude: 0),
                              subtype: "police", title: "police"))
        #expect(WireMapping.mapEvent(.with { $0.kind = .meet; $0.op = .remove })?.kind == .meet)
        #expect(WireMapping.mapEvent(.with { $0.kind = .help; $0.op = .remove })?.op == .remove)
        #expect(WireMapping.mapEvent(.with { $0.kind = .unspecified; $0.op = .upsert }) == nil)
        #expect(WireMapping.mapEvent(.with { $0.kind = .UNRECOGNIZED(7); $0.op = .upsert }) == nil)
        #expect(WireMapping.mapEvent(.with { $0.kind = .report; $0.op = .unspecified }) == nil)
        #expect(WireMapping.mapEvent(.with { $0.kind = .report; $0.op = .UNRECOGNIZED(4) }) == nil)
    }

    @Test func aggregate() {
        let a = WireMapping.aggregate(.with { $0.h3 = 0x85283473fffffff; $0.count = 12 })
        #expect(a.h3 == 0x85283473fffffff && a.count == 12)
    }
}

@Suite struct ConnectionLogicTests {
    @Test func backoffCeilingDoublesToThirtySeconds() {
        let expected: [TimeInterval] = [0, 0.5, 1, 2, 4, 8, 16, 30, 30]
        #expect((0...8).map(ReconnectSchedule.ceiling) == expected)
        #expect(ReconnectSchedule.ceiling(attempt: 10_000) == 30)
    }

    @Test func scheduleResetsOnlyAfterThirtySecondsLive() {
        var s = ReconnectSchedule()
        #expect(s.attempt == 0)
        #expect(s.dropped(liveFor: nil) == 1)     // never reached Welcome
        #expect(s.dropped(liveFor: 5) == 2)
        #expect(s.dropped(liveFor: 29.9) == 3)
        #expect(s.dropped(liveFor: 30) == 1)      // stable: start over
        #expect(s.dropped(liveFor: nil) == 2)
    }

    @Test func closeReasons() {
        #expect(ConnectionEnd(closeReason: Data("suspended".utf8)) == .suspended)
        #expect(ConnectionEnd(closeReason: Data("unsupported protocol".utf8)) == .fatal)
        for reason in ["slow consumer", "token expired", "unauthorized", "too many bad frames", "shutting down", ""] {
            #expect(ConnectionEnd(closeReason: Data(reason.utf8)) == .retry)
        }
        #expect(ConnectionEnd(closeReason: nil) == .retry)
    }

    @Test func errorFrames() {
        func action(_ code: Waypoints_V1_Error.Code, _ message: String) -> ErrorAction {
            ErrorAction(.with { $0.code = code; $0.message = message })
        }
        #expect(action(.protocolVersion, "unsupported protocol") == .end(.fatal))
        #expect(action(.unauthorized, "suspended") == .end(.suspended))
        #expect(action(.unauthorized, "not a convoy member") == .dropConvoy)
        #expect(action(.unauthorized, "unauthorized") == .ignore)
        #expect(action(.unauthorized, "token expired") == .ignore)
        #expect(action(.slowConsumer, "slow consumer") == .ignore)
        #expect(action(.rateLimited, "suspended") == .ignore)
        #expect(action(.UNRECOGNIZED(99), "") == .ignore)
    }

    @Test func zoneThrottle() {
        let t0 = Date(timeIntervalSince1970: 100)
        var t = ZoneThrottle()
        #expect(t.delay(now: t0) == 0)
        t.lastSent = t0
        #expect(t.delay(now: t0) == 5)
        #expect(t.delay(now: t0.addingTimeInterval(2)) == 3)
        #expect(t.delay(now: t0.addingTimeInterval(5)) == 0)
        #expect(t.delay(now: t0.addingTimeInterval(60)) == 0)
    }

    @Test func socketURL() {
        #expect(LiveRealtimeService.socketURL(gateway: URL(string: "https://gw.example.com")!).absoluteString == "wss://gw.example.com/v1/rt")
        #expect(LiveRealtimeService.socketURL(gateway: URL(string: "http://localhost:8080/ignored")!).absoluteString == "ws://localhost:8080/v1/rt")
    }
}

@Suite struct VisibleEntitiesTests {
    func batch(updates: [UInt64] = [], gone: [UInt64] = [], aggregates: Int = 0) -> Waypoints_V1_Batch {
        .with { b in
            b.updates = updates.map { uid in .with { $0.uid = uid; $0.tier = .precise } }
            b.gone = gone
            b.aggregates = (0..<aggregates).map { i in .with { $0.h3 = UInt64(i); $0.count = 1 } }
        }
    }

    func gone(_ events: [ServerEvent]) -> Set<UInt64> {
        var out = Set<UInt64>()
        for case .gone(let uids) in events { out.formUnion(uids) }
        return out
    }

    func updated(_ events: [ServerEvent]) -> [UInt64] {
        var out: [UInt64] = []
        for case .entities(let list) in events { out += list.map(\.uid) }
        return out
    }

    @Test func updatesThenGone() {
        var v = VisibleEntities()
        let first = v.apply(batch(updates: [1, 2, 3]))
        #expect(updated(first) == [1, 2, 3])
        #expect(gone(first).isEmpty)
        #expect(v.visible == [1, 2, 3])
        let second = v.apply(batch(updates: [1], gone: [2]))
        #expect(gone(second) == [2])
        #expect(v.visible == [1, 3])
    }

    @Test func emptyBatchEmitsNothing() {
        var v = VisibleEntities()
        #expect(v.apply(batch()).isEmpty)
    }

    @Test func aggregatesEmitted() {
        var v = VisibleEntities()
        let events = v.apply(batch(aggregates: 2))
        #expect(events.count == 1)
        if case .aggregates(let a) = events.first { #expect(a.count == 2) } else { Issue.record("no aggregates") }
    }

    @Test func reconnectReportsWhatTheSnapshotOmits() {
        var v = VisibleEntities()
        _ = v.apply(batch(updates: [1, 2, 3]))
        v.disconnected()
        #expect(v.visible.isEmpty)
        let snapshot = v.apply(batch(updates: [2], gone: [3]))
        #expect(updated(snapshot) == [2])
        #expect(gone(snapshot) == [1, 3])
        // Each uid is reported gone once.
        var count = 0
        for case .gone(let uids) in snapshot { count += uids.count }
        #expect(count == 2)
        #expect(v.visible == [2])
        // Stale is consumed by the first batch only.
        #expect(gone(v.apply(batch(updates: [5]))).isEmpty)
    }

    /// MAP-5: the gateway sends an empty first Batch when nothing is visible; it clears the map.
    @Test func emptySnapshotAfterReconnectDropsEverything() {
        var v = VisibleEntities()
        _ = v.apply(batch(updates: [1, 2]))
        v.disconnected()
        #expect(gone(v.apply(batch())) == [1, 2])
        #expect(v.visible.isEmpty)
    }

    @Test func staleAccumulatesAcrossFailedReconnects() {
        var v = VisibleEntities()
        _ = v.apply(batch(updates: [1]))
        v.disconnected()
        v.disconnected()                // second attempt never got a batch
        _ = v.apply(batch(updates: [4]))
        v.disconnected()
        #expect(Set(v.dropStale()) == [4])
        #expect(v.dropStale().isEmpty)
    }

    @Test func signOutDropsStale() {
        var v = VisibleEntities()
        _ = v.apply(batch(updates: [1, 2]))
        v.disconnected()
        #expect(Set(v.dropStale()) == [1, 2])
        #expect(v.apply(batch()).isEmpty)
    }
}
