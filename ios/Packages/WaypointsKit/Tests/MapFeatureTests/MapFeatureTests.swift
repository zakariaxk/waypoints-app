import Core
import DesignSystem
import Foundation
import Testing
@testable import MapFeature

private func update(_ uid: RealtimeUID, _ lat: Double, _ lng: Double, tier: LocationTier = .precise, age: TimeInterval = 0,
                    relation: Relation? = .friend) -> EntityUpdate {
    EntityUpdate(uid: uid, coordinate: Coordinate(latitude: lat, longitude: lng), heading: nil, tier: tier, age: age,
                 info: relation.map { EntityInfo(relation: $0, markerIcon: "coupe", paintRGB: 0xFFFFFF, displayName: "", carLabel: "") })
}

private func entity(_ uid: RealtimeUID, _ lat: Double, _ lng: Double, tier: LocationTier = .precise, relation: Relation = .friend) -> Entity {
    Entity(uid: uid, coordinate: Coordinate(latitude: lat, longitude: lng), heading: nil, tier: tier,
           info: EntityInfo(relation: relation, markerIcon: "coupe", paintRGB: 0, displayName: "", carLabel: ""),
           fixAt: .now, previous: nil)
}

@Suite struct LiveEntityStoreTests {
    @Test func nothingToTakeWhenEmptyAndQuiet() async {
        let store = LiveEntityStore()
        #expect(await store.take() == nil)
    }

    @Test func batchIsFreshThenHeartbeatIsNot() async {
        let store = LiveEntityStore()
        let t0 = Date.now
        await store.apply(.entities([update(1, 39.9, -75.0)]))
        let first = await store.take(now: t0)
        #expect(first?.entities.count == 1)
        #expect(first?.fresh == true)
        // Quiet before the heartbeat: nothing.
        #expect(await store.take(now: t0.addingTimeInterval(0.5)) == nil)
        // Heartbeat a second later redraws staleness but is not a live batch (MAP-13).
        let beat = await store.take(now: t0.addingTimeInterval(1.1))
        #expect(beat?.entities.count == 1)
        #expect(beat?.fresh == false)
    }

    @Test func infoSticksAcrossUpdatesWithoutIt() async {
        let store = LiveEntityStore()
        await store.apply(.entities([update(7, 39.9, -75.0)]))
        await store.apply(.entities([update(7, 39.91, -75.0, relation: nil)]))
        let snap = await store.take()
        #expect(snap?.entities.first?.info?.relation == .friend)
        #expect(snap?.entities.first?.previous == Coordinate(latitude: 39.9, longitude: -75.0))
        #expect(snap?.entities.first?.moving == true)
    }

    @Test func goneRemovesAndCountsAsFresh() async {
        let store = LiveEntityStore()
        await store.apply(.entities([update(1, 39.9, -75.0), update(2, 39.9, -75.1)]))
        _ = await store.take()
        await store.apply(.gone([1]))
        let snap = await store.take()
        #expect(snap?.entities.map(\.uid) == [2])
        #expect(snap?.fresh == true)
    }

    @Test func staleOverThirtyMinutesIsDropped() async {
        let store = LiveEntityStore()
        await store.apply(.entities([update(1, 39.9, -75.0, age: 29 * 60), update(2, 39.9, -75.0, age: 31 * 60)]))
        let snap = await store.take()
        #expect(snap?.entities.map(\.uid) == [1])
        // Ageing past the cutoff later empties the map with a snapshot.
        let later = await store.take(now: .now.addingTimeInterval(2 * 60))
        #expect(later?.entities.isEmpty == true)
        #expect(later?.fresh == false)
    }

    @Test func emptyAggregateCellsAreDropped() async {
        let store = LiveEntityStore()
        await store.apply(.aggregates([CellAggregate(h3: 0x852a134ffffffff, count: 3)]))
        #expect(await store.take()?.cells.count == 1)
        await store.apply(.aggregates([CellAggregate(h3: 0x852a134ffffffff, count: 0)]))
        #expect(await store.take()?.cells.isEmpty == true)
    }
}

@Suite struct EntityGroupTests {
    @Test func centreIsTheMean() {
        let g = EntityGroup(id: 1, members: [entity(1, 40, -75), entity(2, 42, -77)])
        #expect(g.center == Coordinate(latitude: 41, longitude: -76))
    }

    @Test func peeksPreferPreciseThenApproximateThenNearby() {
        let g = EntityGroup(id: 1, members: [
            entity(1, 40, -75, tier: .approximate, relation: .nearby),
            entity(5, 40, -75, tier: .approximate, relation: .friend),
            entity(9, 40, -75, tier: .precise, relation: .friend),
            entity(3, 40, -75, tier: .precise, relation: .teammate),
        ])
        #expect(g.peeks.map(\.uid) == [3, 9])
        #expect(EntityGroup(id: 1, members: [entity(1, 40, -75, relation: .nearby), entity(2, 40, -75, tier: .approximate)])
            .peeks.map(\.uid) == [2, 1])
        #expect(EntityGroup(id: 4, members: [entity(4, 40, -75)]).peeks.count == 1)
    }
}

@MainActor
@Suite struct MapModelTests {
    private func model() -> MapModel {
        MapModel(env: PreviewEnvironment.make(), registry: FeatureRegistry())
    }

    @Test func directionScalesLongitudeByLatitude() {
        let a = Coordinate(latitude: 60, longitude: 0)
        // At 60° a degree of longitude is half as long: 0.01° lat ≈ 0.02° lng is due north east.
        #expect(MapModel.direction(from: a, to: Coordinate(latitude: 60.01, longitude: 0.02)) == "north east")
        #expect(MapModel.direction(from: a, to: Coordinate(latitude: 60.01, longitude: 0)) == "north")
        #expect(MapModel.direction(from: a, to: Coordinate(latitude: 60, longitude: 0.01)) == "east")
        #expect(MapModel.direction(from: a, to: Coordinate(latitude: 59.99, longitude: 0)) == "south")
        #expect(MapModel.direction(from: a, to: Coordinate(latitude: 60, longitude: -0.01)) == "west")
        #expect(MapModel.direction(from: a, to: Coordinate(latitude: 59.99, longitude: -0.02)) == "south west")
        #expect(MapModel.direction(from: a, to: Coordinate(latitude: 60.01, longitude: -0.02)) == "north west")
        #expect(MapModel.direction(from: a, to: Coordinate(latitude: 59.99, longitude: 0.02)) == "south east")
    }

    @Test func distanceLinesNeedYourFix() {
        let m = model()
        #expect(m.distanceLine(to: Coordinate(latitude: 40, longitude: -75)).isEmpty)
        #expect(m.distanceText(to: Coordinate(latitude: 40, longitude: -75)).isEmpty)
        m.me = LocationSample(coordinate: Coordinate(latitude: 40, longitude: -75), heading: nil, speed: 0,
                              horizontalAccuracy: 5, isStationary: true)
        let line = m.distanceLine(to: Coordinate(latitude: 40.02, longitude: -75))
        #expect(line.hasSuffix(" north"))
        #expect(line.contains("1.4") || line.contains("2.2"))   // mi or km by locale
    }

    @Test func layersDefaultOnExceptTraffic() {
        let m = model()
        m.layers = [:]
        #expect(m.isOn("friends") && m.isOn("nearby") && m.isOn("reports"))
        #expect(!m.isOn("traffic"))
        m.layers["nearby"] = false
        #expect(!m.isOn("nearby"))
        m.layers = [:]
    }

    @Test func nearbyLayerHidesStrangersOnly() {
        let m = model()
        m.layers = ["nearby": false]
        m.entities = [entity(1, 40, -75), entity(2, 40, -75, relation: .nearby)]
        #expect(m.visibleEntities.map(\.uid) == [1])
        m.layers = [:]
    }

    @Test func clusteringByScreenCellAndSelectionNeverClusters() {
        let m = model()
        m.layers = [:]
        m.region = MapRegion(center: Coordinate(latitude: 40, longitude: -75), latitudeDelta: 0.08, longitudeDelta: 0.08)
        // Cells are 0.01° on each axis: 1 and 2 share one, 3 is far.
        m.entities = [entity(1, 40.0011, -74.9989), entity(2, 40.0012, -74.9988), entity(3, 40.05, -75.05)]
        var groups = m.groups.sorted { $0.id < $1.id }
        #expect(groups.map(\.members.count) == [2, 1])
        #expect(groups.first?.id == 1)
        m.selection = .entity(2)
        groups = m.groups.sorted { $0.id < $1.id }
        #expect(groups.allSatisfy { $0.members.count == 1 })
        #expect(groups.count == 3)
    }

    @Test func cellsShowOnlyWhenZoomedOutPastSixtyFourCells() {
        let m = model()
        m.cells = [CellAggregate(h3: 0x852a134ffffffff, count: 3)]
        m.region = MapRegion(center: Coordinate(latitude: 40, longitude: -75), latitudeDelta: 0.1, longitudeDelta: 0.1)
        #expect(!m.showsCells)
        m.region = MapRegion(center: Coordinate(latitude: 40, longitude: -75), latitudeDelta: 0.5, longitudeDelta: 0.5)
        #expect(m.showsCells)
        m.cells = []
        #expect(!m.showsCells)
    }

    @Test func bannerWaitsForShowBannerAndNamesOffline() {
        let m = model()
        m.connection = .offline
        #expect(m.banner == nil)
        m.showBanner = true
        #expect(m.banner == .offline)
        m.connection = .reconnecting(attempt: 2)
        #expect(m.banner == .reconnecting)
        #expect(!m.connectionIsLive)
        m.connection = .live
        #expect(m.connectionIsLive)
    }

    @Test func recenterTogglesFollowAndHeading() {
        let m = model()
        m.follow = .none
        m.recenter()
        #expect(m.follow == .follow)
        m.recenter()
        #expect(m.follow == .heading)
        m.recenter()
        #expect(m.follow == .follow)
        #expect(m.recenterTick == 3)
    }

    @Test func tomorrowSixIsSixTheNextMorning() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        let now = cal.date(from: DateComponents(year: 2025, month: 3, day: 1, hour: 23, minute: 30))!
        let six = MapScreen.tomorrowSix(from: now, calendar: cal)
        #expect(cal.dateComponents([.day, .hour, .minute], from: six) == DateComponents(day: 2, hour: 6, minute: 0))
        let early = cal.date(from: DateComponents(year: 2025, month: 3, day: 1, hour: 1))!
        #expect(cal.component(.day, from: MapScreen.tomorrowSix(from: early, calendar: cal)) == 2)
    }
}

@MainActor
@Suite struct SearchModelTests {
    @Test func recentsMoveToFrontDedupeAndKeepFive() {
        #expect(SearchModel.recents("") == [])
        var raw = ""
        for t in ["a", "b", "c", "d", "e", "f"] { raw = SearchModel.recents(adding: t, to: raw) }
        #expect(SearchModel.recents(raw) == ["f", "e", "d", "c", "b"])
        raw = SearchModel.recents(adding: "d", to: raw)
        #expect(SearchModel.recents(raw) == ["d", "f", "e", "c", "b"])
    }

    private func meet(_ start: TimeInterval, _ end: TimeInterval, host: UserID = UserID(), cancelled: Bool = false, now: Date) -> Meet {
        Meet(hostID: host, title: "Cars and Coffee", kind: .meet, coordinate: Coordinate(latitude: 39.9, longitude: -75),
             placeName: "Cherry Hill Mall", startsAt: now.addingTimeInterval(start), endsAt: now.addingTimeInterval(end),
             cancelledAt: cancelled ? now : nil)
    }

    @Test func upcomingDropsEndedCancelledAndReportedAndSorts() {
        let now = Date.now
        let badHost = UserID()
        let later = meet(7200, 9000, now: now), soon = meet(600, 3600, now: now), happening = meet(-600, 600, now: now)
        let ended = meet(-7200, -60, now: now), cancelled = meet(600, 3600, cancelled: true, now: now)
        let byReported = meet(600, 3600, host: badHost, now: now), reportedMeet = meet(900, 3600, now: now)
        let hidden: Set<ContentRef> = [.user(badHost), ContentRef(kind: .meet, id: reportedMeet.id.description)]
        let list = SearchModel.upcoming([later, soon, ended, cancelled, byReported, reportedMeet, happening], hiding: hidden, now: now)
        #expect(list.map(\.id) == [happening.id, soon.id, later.id])
    }

    @Test func tonightIsBeforeMidnight() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        let now = cal.date(from: DateComponents(year: 2025, month: 6, day: 6, hour: 20))!
        let tonight = meet(3600, 7200, now: now), tomorrow = meet(5 * 3600, 6 * 3600, now: now)
        #expect(SearchModel.tonight([tonight, tomorrow], now: now, calendar: cal).map(\.id) == [tonight.id])
    }
}

@MainActor
@Suite struct MarkerPickerTests {
    @Test func everyEarnedIconAndTrailHasOneUnlock() {
        let earnable = Set(MapIconSet.earnedVehicles + MapIconSet.trails.filter { $0 != "none" })
        #expect(Set(MarkerPicker.unlocks.keys) == earnable)
        let keys = MarkerPicker.unlocks.values.map(\.key)
        #expect(Set(keys).count == keys.count)
        #expect(MarkerPicker.unlocks.values.allSatisfy { $0.text.hasSuffix(".") && !$0.text.contains("!") })
    }

    @Test func planNinePointEightKeys() {
        #expect(MarkerPicker.unlocks["lowrider"]?.key == "first_meet")
        #expect(MarkerPicker.unlocks["rally"]?.key == "reports_10")
        #expect(MarkerPicker.unlocks["time_attack"]?.key == "strip_10s")
        #expect(MarkerPicker.unlocks["flatbed"]?.key == "convoy_lead")
    }
}
