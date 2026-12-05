import Foundation
import SwiftUI
import Synchronization
import Testing
@testable import Core

@Suite struct PreviewSeedIntegrityTests {
    @Test func peopleAndCarsAreConsistent() {
        let users = Set(Seed.profiles.map(\.userID))
        #expect(users.count == Seed.profiles.count)
        #expect(Set(Seed.profiles.map(\.uid)).count == Seed.profiles.count)
        #expect(Seed.profiles.allSatisfy { Profile.isValidHandle($0.handle) && (1...30).contains($0.displayName.count) && $0.bio.count <= 160 })
        #expect(Seed.profiles.allSatisfy { p in Seed.cars.contains { $0.id == p.primaryCarID && $0.ownerID == p.userID } })
        #expect(Seed.profiles.allSatisfy { MapGlyph.freeVehicles.contains(MapGlyph($0.markerIcon)) })
        #expect(Seed.cars.allSatisfy { users.contains($0.ownerID) && Seed.bodies[$0.id] != nil })
        #expect(Seed.cars.allSatisfy { car in car.catalogVariantID.map { id in Seed.catalogVariants.contains { $0.id == id } } ?? true })
        #expect(Seed.cars.allSatisfy { $0.colorHex.map { $0.count == 7 && $0.hasPrefix("#") && UInt32($0.dropFirst(), radix: 16) != nil } ?? true })
        // Mod ids are PerformanceModel's (`tools/mods`), never dotted placeholders.
        #expect(Seed.cars.flatMap(\.mods).allSatisfy { !$0.contains(".") && $0 == $0.lowercased() })
        #expect(Seed.buildEntries.compactMap(\.modID).allSatisfy { !$0.contains(".") })
    }

    @Test func referencesResolve() {
        let users = Set(Seed.profiles.map(\.userID)), cars = Dictionary(uniqueKeysWithValues: Seed.cars.map { ($0.id, $0) })
        #expect(Seed.rsvps.allSatisfy { r in users.contains(r.userID) && (r.carID.map { cars[$0]?.ownerID == r.userID } ?? true) })
        #expect(Seed.listings.allSatisfy { l in l.carID.map { cars[$0]?.ownerID == l.sellerID } ?? true })
        #expect(Seed.posts.allSatisfy { p in p.carID.map { cars[$0]?.ownerID == p.authorID } ?? true })
        #expect(Seed.members.allSatisfy { m in Seed.roles.contains { $0.id == m.roleID && $0.teamID == m.teamID } })
        #expect(Seed.teams.allSatisfy { t in Seed.members.contains { $0.teamID == t.id && $0.userID == t.ownerID } })
        #expect(Seed.teams.allSatisfy { $0.tag.allSatisfy(\.isUppercase) && (2...5).contains($0.tag.count) })
        #expect(Seed.roadLoop.roadIDs.allSatisfy { id in Seed.roads.contains { $0.id == id } })
        #expect(Seed.meetComments.allSatisfy { c in Seed.meets.contains { $0.id == c.meetID } })
        #expect(Seed.reactions.allSatisfy { r in Seed.messages.contains { $0.id == r.0 } })
        #expect(Seed.meets.allSatisfy { $0.endsAt > $0.startsAt && $0.title.count <= 50 && $0.details.count <= 500 })
        #expect(Seed.listings.allSatisfy { $0.title.count <= 70 && $0.description.count <= 1500 })
        #expect(Seed.catalogVariants.allSatisfy { v in Seed.catalogModels.contains { $0.id == v.modelID } })
        #expect(Set(Seed.catalogVariants.map(\.id)).count == Seed.catalogVariants.count)
    }
}

@Suite struct BroadcastTests {
    @Test func fansOutToEverySubscriber() async {
        var b = Broadcast<Int>()
        var one = b.subscribe(initial: 0).makeAsyncIterator()
        var two = b.subscribe().makeAsyncIterator()
        b.send(1)
        #expect(await one.next() == 0)
        #expect(await one.next() == 1)
        #expect(await two.next() == 1)
    }

    @Test func dropsTerminatedSubscribers() async {
        var b = Broadcast<Int>()
        do { _ = b.subscribe() }   // the stream is released at once
        b.send(1)
        var live = b.subscribe().makeAsyncIterator()
        b.send(2)
        #expect(await live.next() == 2)
    }
}

@Suite struct PreviewActivityTests {
    @Test func recentNewestFirstAndMarkAllRead() async throws {
        let a = PreviewActivity()
        let items = try await a.recent(limit: 10)
        #expect(items.count == PreviewActivity.seed.count)
        #expect(items.map(\.createdAt) == items.map(\.createdAt).sorted(by: >))
        #expect(try await a.recent(limit: 2).count == 2)
        var unread = await a.unreadCount().makeAsyncIterator()
        #expect(await unread.next() == 2)
        _ = try await a.recent(limit: 1)   // a fetch republishes the count
        #expect(await unread.next() == 2)
        try await a.markAllRead()
        #expect(await unread.next() == 0)
        #expect(try await a.recent(limit: 10).allSatisfy { !$0.isUnread })
        #expect(PreviewActivity.seed.allSatisfy { $0.subjectURL.flatMap { Route(url: $0, host: nil) } != nil })
    }
}

@Suite struct PreviewRealtimeTests {
    @Test func entitiesNeverLeakSpeedOrNamesForNearby() async throws {
        let rt = PreviewRealtimeService()
        await rt.setViewport(MapRegion(minLatitude: -90, minLongitude: -180, maxLatitude: 90, maxLongitude: 180))
        var events = await rt.events().makeAsyncIterator()
        guard case .entities(let first)? = await events.next() else { Issue.record("no entities"); return }
        #expect(first.count == 7 && first.allSatisfy { $0.info != nil })
        for e in first {
            if e.info?.relation == .nearby { #expect(e.info?.displayName == "" && e.info?.carLabel == "") }
            if e.tier == .approximate {
                #expect(e.heading == nil)
                #expect(abs((e.coordinate.latitude / 0.005).rounded() * 0.005 - e.coordinate.latitude) < 1e-9)
            }
        }
        guard case .entities(let second)? = await events.next() else { Issue.record("no second batch"); return }
        #expect(second.allSatisfy { $0.info == nil })   // info only on first appearance
    }

    @Test func viewportFiltersAndConvoyState() async {
        let rt = PreviewRealtimeService()
        await rt.setViewport(MapRegion(minLatitude: 0, minLongitude: 0, maxLatitude: 1, maxLongitude: 1))
        #expect(await rt.snapshot(first: true).isEmpty)
        var convoys = await rt.activeConvoy().makeAsyncIterator()
        #expect(await convoys.next()! == nil)
        await rt.joinConvoy(ConvoyID(raw: "c1"))
        await rt.joinConvoy(ConvoyID(raw: "c1"))   // no second frame
        #expect(await convoys.next()!?.id == ConvoyID(raw: "c1"))
        #expect(await rt.currentConvoy()?.leaderUID == 2)
        await rt.leaveConvoy()
        #expect(await convoys.next()! == nil)
        #expect(await rt.currentConvoy() == nil)
        var state = await rt.connectionState().makeAsyncIterator()
        guard case .live? = await state.next() else { Issue.record("not live"); return }
        var suspended = await rt.suspensions().makeAsyncIterator()
        #expect(await suspended.next() == nil)
    }

    @Test func locationAuthorizationAndHomeZones() async throws {
        let loc = PreviewLocationService(authorization: .notDetermined)
        var auth = await loc.authorization().makeAsyncIterator()
        #expect(await auth.next() == .notDetermined)
        await loc.requestWhenInUse()
        #expect(await auth.next() == .whenInUse)
        await loc.requestAlways()
        #expect(await auth.next() == .always)
        await loc.requestWhenInUse()   // never downgrades from Always
        var zones = await loc.homeZones().makeAsyncIterator()
        #expect(await zones.next() == [])
        let four = (1...4).map { HomeZone(name: "Z\($0)", center: here) }
        await #expect(throws: WaypointsError.invalid("home_zones")) { try await loc.setHomeZones(four) }
        try await loc.setHomeZones(Array(four.prefix(3)))
        #expect(await zones.next()?.count == 3)
        var samples = await loc.samples().makeAsyncIterator()
        let sample = await samples.next()
        #expect(sample?.isStationary == true && sample?.speed == 0)
    }

    @Test func catalog() async throws {
        let c = PreviewVehicleCatalogService()
        #expect(try await c.search("mustang 2019", limit: 10).map(\.id) == [1001, 1013])
        #expect(try await c.search("GT 2019 ford", limit: 10).first?.id == 1001)
        #expect(try await c.search("   ", limit: 10).isEmpty)
        #expect(try await c.search("civic", limit: 1).count == 1)
        #expect(try await c.popularMakes().first?.name == "Ford")
        #expect(try await c.makes().count == Seed.catalogMakes.count)
        #expect(try await c.models(of: 6).map(\.name) == ["Civic"])
        let years = try await c.years(of: 111)
        #expect(years.first == 2009 && years.last == 2003 && years.count == 7)
        #expect(try await c.years(of: 9999).isEmpty)
        #expect(try await c.variants(of: 104, year: 2017).map(\.trim) == ["Type R"])
        #expect(try await c.variant(1011)?.model == "350Z")
        #expect(try await c.variant(1) == nil)
        await #expect(throws: WaypointsError.invalid("vin")) { try await c.decodeVIN("short") }
        #expect(try await c.decodeVIN("1FA6P8CF0K5100001").variantID == 1001)
    }
}

@Suite struct PreviewMediaTests {
    @Test func uploadStoresAndServesBytes() async throws {
        let s = await makeStore()
        let data = Data([0xFF, 0xD8, 0xFF, 0x01, 0x02])
        final class Last: Sendable { let value = Mutex(0.0) }
        let last = Last()
        let media = try await s.upload(data, contentType: "image/jpeg", to: .posts) { p in last.value.withLock { $0 = p } }
        #expect(media.path.hasPrefix("\(Seed.me)/") && media.path.hasSuffix(".jpeg") && media.bucket == .posts)
        #expect(last.value.withLock { $0 } == 1)
        let url = s.publicURL(bucket: .posts, path: media.path)
        #expect(try Data(contentsOf: url) == data)
        #expect(try await s.signedURL(bucket: .posts, path: media.path) == url)
        try await s.delete(media)
        #expect(!FileManager.default.fileExists(atPath: PreviewMedia.fileURL(bucket: .posts, path: media.path).path))
        await #expect(throws: WaypointsError.forbidden) { try await s.delete(StoredMedia(bucket: .posts, path: "\(Seed.devon)/x.jpg")) }
        await #expect(throws: WaypointsError.forbidden) {
            try await s.upload(data, contentType: "image/jpeg", to: .catalog) { _ in }
        }
    }

    @Test func everyBodyAndPartDraws() {
        let parts: [PreviewMedia.PartArt?] = [nil, .wheel, .exhaust, .turbo, .seat, .steeringWheel, .coilover, .block, .ecu, .wing]
        for (i, part) in parts.enumerated() {
            let data = PreviewMedia.jpeg(seed: UInt64(i) * 7919, portrait: i % 2 == 0, paint: 0xB11226, shape: i % 4, part: part)
            #expect(data.starts(with: [0xFF, 0xD8]))
        }
        #expect(PreviewMedia.jpeg(seed: 1, portrait: false, paint: 0, shape: 0, part: nil)
            == PreviewMedia.jpeg(seed: 1, portrait: false, paint: 0, shape: 0, part: nil))
        let glyphs = ListingCategory.allCases.map { PreviewMedia.partGlyph($0, seed: 0) }
        #expect(glyphs.contains(.wheel) && glyphs.contains(.wing) && PreviewMedia.partGlyph(nil, seed: 0) == .block)
        #expect(PreviewMedia.partGlyph(.interior, seed: 0) != PreviewMedia.partGlyph(.interior, seed: 16))
        #expect(PreviewMedia.bodyShape(of: nil, seed: 0x30) == 3)
    }

    @Test func seedImagesAreDrawnDeterministically() throws {
        let path = Seed.carPhotos[0].path
        let url = PreviewMedia.url(bucket: .cars, path: path)
        let bytes = try Data(contentsOf: url)
        #expect(bytes.starts(with: [0xFF, 0xD8]))   // a JPEG
        #expect(PreviewMedia.url(bucket: .cars, path: path) == url)
        #expect(PreviewMedia.hash("a") == PreviewMedia.hash("a") && PreviewMedia.hash("a") != PreviewMedia.hash("b"))
        #expect(PreviewMedia.fileURL(bucket: .cars, path: "x") != PreviewMedia.fileURL(bucket: .posts, path: "x"))
        #expect(PreviewMedia.seedCar(for: path)?.id == Seed.cars[0].id)
        #expect(PreviewMedia.seedListing(for: Seed.listings[0].photos[0].path)?.id == Seed.listings[0].id)
        #expect(PreviewMedia.bodyShape(of: Seed.cars.first { $0.id == S.miata }, seed: 0) == 0)
        #expect(PreviewMedia.bodyShape(of: Seed.cars.first { $0.id == S.e46 }, seed: 0) == 1)
        for listing in Seed.listings {
            #expect((try? Data(contentsOf: PreviewMedia.url(bucket: .listings, path: listing.photos[0].path)))?.isEmpty == false)
        }
        for post in Seed.posts {
            #expect((try? Data(contentsOf: PreviewMedia.url(bucket: .posts, path: post.posterPath)))?.isEmpty == false)
        }
    }
}

@MainActor
@Suite struct EnvironmentAndRegistryTests {
    @Test func previewEnvironmentIsIndependentPerCall() async throws {
        let a = PreviewEnvironment.make(), b = PreviewEnvironment.make(signedIn: false)
        #expect(await a.auth.currentSession()?.userID == Seed.me)
        #expect(await b.auth.currentSession() == nil)
        _ = try await a.garage.createCar(NewCar(year: 2020, make: "Ford", model: "Bronco"))
        let other = PreviewEnvironment.make()
        #expect(try await other.garage.cars(of: Seed.me).count == 2)
        let router = PreviewRouter()
        let env = PreviewEnvironment.make(router: router)
        env.router.open(.settings)
        #expect(router.opened == [.settings])
    }

    struct Layer: MapLayerProvider {
        let id = "test"
        func items(in region: MapRegion) -> AsyncStream<[MapItem]> { AsyncStream { $0.finish() } }
        @MainActor func detail(for item: MapItem) -> AnyView? { nil }
    }
    struct Mode: FeedMode { let id: String; let title = "M"; let order: Int; @MainActor func view() -> AnyView { AnyView(EmptyView()) } }
    struct Action: MapAction {
        let id: String; let title = "A"; let symbol = "plus"; let order: Int
        @MainActor func perform(at coordinate: Coordinate, router: any Router) { router.open(.createReport(coordinate)) }
    }
    struct Section: MapSheetSection { let id: String; let order: Int; @MainActor func view(region: MapRegion) -> AnyView { AnyView(EmptyView()) } }

    @Test func registryOrdersAndLooksUp() async {
        let r = FeatureRegistry()
        r.registerTab(.garage) { AnyView(EmptyView()) }
        r.registerTab(.map, badge: { 3 }) { AnyView(EmptyView()) }
        #expect(r.availableTabs == [.map, .garage])
        #expect(r.tabs[.map]?.badge?() == 3)
        r.registerRoute(.meet, presentation: .sheet) { _ in AnyView(EmptyView()) }
        #expect(r.canOpen(.meet(MeetID())) && !r.canOpen(.settings))
        #expect(r.presentation(for: .meet(MeetID())) == .sheet && r.presentation(for: .settings) == nil)
        #expect(r.view(for: .meet(MeetID())) != nil && r.view(for: .settings) == nil)
        r.registerFeedMode(Mode(id: "b", order: 2)); r.registerFeedMode(Mode(id: "a", order: 1))
        #expect(r.feedModes.map(\.id) == ["a", "b"])
        r.registerMapAction(Action(id: "y", order: 5)); r.registerMapAction(Action(id: "x", order: 0))
        #expect(r.mapActions.map(\.id) == ["x", "y"])
        r.registerMapSheetSection(Section(id: "s2", order: 9)); r.registerMapSheetSection(Section(id: "s1", order: 1))
        #expect(r.mapSheetSections.map(\.id) == ["s1", "s2"])
        r.registerMapLayer(Layer())
        var paths = r.mapLayers[0].paths(in: Seed.region).makeAsyncIterator()
        #expect(await paths.next() == nil)   // the default draws nothing
        r.registerDebugScreen("Feed/Empty") { AnyView(EmptyView()) }
        #expect(r.debugScreens["feed/empty"] != nil)
        #expect(r.onboarding == nil)
        r.registerOnboarding { AnyView(EmptyView()) }
        #expect(r.onboarding != nil)
        let router = PreviewRouter()
        r.mapActions[0].perform(at: here, router: router)
        #expect(router.opened == [.createReport(here)])
    }
}
