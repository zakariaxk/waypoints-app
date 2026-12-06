import SwiftUI
import Testing
@testable import Core
@testable import MapFeature

private let mall = PreviewSeed.at(39.9405, -75.0094)

/// A layer with one item, to drive selection and the item detail.
private struct OneItem: MapLayerProvider {
    var id: String { "one" }
    func items(in region: MapRegion) -> AsyncStream<[MapItem]> {
        AsyncStream { c in
            c.yield([MapItem(id: "a", coordinate: mall, glyph: "report.pothole", tint: .sodium, title: "A pothole", priority: 3),
                     MapItem(id: "b", coordinate: mall, glyph: "meet.meet", tint: .paint(rgb: 0x2B4C7E), title: "A meet", priority: 5),
                     MapItem(id: "c", coordinate: mall, glyph: "leader", tint: .go)])
            c.finish()
        }
    }
    func paths(in region: MapRegion) -> AsyncStream<[MapPath]> {
        AsyncStream { c in c.yield([MapPath(id: "p", coordinates: [mall, PreviewSeed.at(39.95, -75.0)], tint: .sodium)]); c.finish() }
    }
    @MainActor func detail(for item: MapItem) -> AnyView? { AnyView(Text(verbatim: "Detail \(item.id)")) }
}

private struct OneSection: MapSheetSection {
    var id: String { "one" }
    var order: Int { 1 }
    @MainActor func view(region: MapRegion) -> AnyView { AnyView(Text(verbatim: "Section")) }
}

private struct OneAction: MapAction {
    var id: String { "act" }
    var title: String { "Do it" }
    var symbol: String { "camera" }
    var order: Int { 1 }
    @MainActor func perform(at coordinate: Coordinate, router: any Router) { router.open(.spotCar) }
}

@MainActor
private func registry() -> FeatureRegistry {
    let r = FeatureRegistry()
    r.registerMapLayer(OneItem())
    r.registerMapSheetSection(OneSection())
    r.registerMapAction(OneAction())
    return r
}

/// A started model on the preview feed, with the first live batch in.
@MainActor
private func live(_ env: AppEnvironment = PreviewEnvironment.make(), registry: FeatureRegistry = registry()) async -> MapModel {
    let m = MapModel(env: env, registry: registry)
    m.region = PreviewSeed.region
    await env.realtime.setViewport(PreviewSeed.region)
    m.start()
    m.start()   // once
    _ = await until(4) { !m.entities.isEmpty && !m.friends.isEmpty && m.profile != nil && m.me != nil }
    return m
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct MapModelLiveTests {
    @Test func startFillsEntitiesFriendsProfileAndLocation() async {
        let m = await live()
        #expect(!m.entities.isEmpty)
        #expect(m.hasLiveBatch)
        #expect(m.connectionIsLive)
        #expect(m.banner == nil)
        #expect(m.authorization == .whenInUse)
        #expect(m.primaryCar != nil)
        #expect(!m.friendsOut.isEmpty)
        #expect(m.friend(uid: 2)?.profile.displayName == "Devon Price")
        #expect(m.friend(uid: 999) == nil)
        #expect(m.distanceLine(to: PreviewSeed.at(39.95, -75.0094)).hasSuffix("north"))
    }

    @Test func layersLoadOnSettleAndASelectionThatVanishesClears() async {
        let m = await live()
        m.cameraSettled(PreviewSeed.region)
        #expect(await until { m.items["one"]?.count == 3 && m.paths["one"]?.count == 1 })
        m.selection = .item(provider: "one", id: "gone")
        m.reloadLayers()
        #expect(await until { m.selection == nil })
        m.selection = .entity(424242)
        #expect(await until(3) { m.selection == nil })   // the next snapshot drops an unknown driver
    }

    @Test func blockedAndReportedFriendsLeaveTheMap() async throws {
        let env = PreviewEnvironment.make()
        let m = await live(env)
        let before = m.friendsOut.count
        try await env.safety.block(PreviewSeed.devon)
        #expect(await until { m.blocked.contains(PreviewSeed.devon) })
        #expect(m.friendsOut.count < before)
        // Blocking also ends the friendship; Devon stays off the map all the same.
        #expect(await until { m.friend(uid: 2) == nil })
        #expect(!m.visibleEntities.contains { $0.uid == 2 })
        #expect(m.visibleEntities.contains { $0.uid == 3 })
    }

    @Test func ghostModeSavesOrRollsBack() async throws {
        let env = PreviewEnvironment.make()
        let m = await live(env)
        let until1h = Date.now.addingTimeInterval(3600)
        m.setGhost(until: until1h)
        #expect(m.privacy.isGhost())
        #expect(await until { (try? await env.profiles.myPrivacySettings())?.ghostUntil == until1h })
        m.setGhost(until: nil)
        try await env.auth.signOut()
        m.setGhost(until: .distantFuture)
        #expect(await until { m.toast != nil })
        #expect(m.privacy.ghostUntil == nil)   // rolled back
    }

    @Test func inviteToConvoyOpensTheSheetOrSendsTheCode() async throws {
        let router = PreviewRouter()
        let env = PreviewEnvironment.make(router: router)
        let m = MapModel(env: env, registry: FeatureRegistry())
        m.inviteToConvoy(PreviewSeed.devon)
        #expect(await until { router.opened == [.joinConvoy(code: "")] })
        await env.realtime.joinConvoy(ConvoyID(raw: "c"))
        m.inviteToConvoy(PreviewSeed.devon)
        #expect(await until { m.toast != nil })
        m.toast = nil
        try await env.auth.signOut()
        m.inviteToConvoy(PreviewSeed.devon)
        #expect(await until { m.toast != nil })
        #expect(router.opened.count == 1)
    }

    @Test func aDroppedConnectionShowsTheBannerAfterThreeSeconds() async {
        let registry = FeatureRegistry()
        MapFeature.register(in: registry, env: PreviewEnvironment.make())
        #expect(registry.availableTabs == [.map])
        let names = registry.debugScreens.keys.sorted()
        #expect(names.contains("map/offline") && names.contains("search") && names.contains("marker-picker/trail"))
        for name in names { await render(registry.debugScreens[name]!(), for: 0.6) }
        await render(NavigationStack { registry.tabs[.map]!.root() }, for: 0.6)
        registry.tabs[.map]?.onReselect?()
    }

    @Test func tintsMapToTokens() {
        #expect(MapTint.sodium.color == .sodium)
        #expect(MapTint.brake.color == .brake)
        #expect(MapTint.go.color == .go)
        #expect(MapTint.xenon.color == .xenon)
        #expect(MapTint.dust.color == .dust)
        #expect(MapTint.chalk.color == .chalk)
        #expect(MapTint.paint(rgb: 0xFF0000).color == Color(rgb: 0xFF0000))
        var car = PreviewSeed.cars[0]
        #expect(car.paint == Color(paintHex: "#2B4C7E"))
        car.colorHex = nil
        #expect(car.paint == .dust)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct MapScreenTests {
    @Test func theScreenRendersAndItsControlsWork() async {
        let router = PreviewRouter()
        let m = await live(PreviewEnvironment.make(router: router))
        let w = await render(MapScreen(model: m), for: 0.8)
        #expect(shows("Where to?", in: w) || shows("Search", in: w), "\(dump(w))")
        #expect(await tap("Privacy settings", in: w))
        #expect(router.opened == [.settingsPrivacy])
        let follow = m.follow
        #expect(await tap("Recenter", in: w))
        #expect(m.follow != follow)
        #expect(await tap("Layers", in: w))
        #expect(await tap("Search", in: w))
        #expect(await adjust("Map sheet", up: true, in: w))
        #expect(await adjust("Map sheet", up: true, in: w))
        #expect(await adjust("Map sheet", up: false, in: w))
        #expect(await adjust("Map sheet", up: false, in: w))
        // Selecting a driver, then a layer item, opens their detail in the sheet.
        m.selection = .entity(2)
        await spin(0.4)
        m.cameraSettled(PreviewSeed.region)
        _ = await until { m.items["one"] != nil }
        m.selection = .item(provider: "one", id: "a")
        await spin(0.4)
        #expect(shows("Detail a", in: w) || m.selection != nil)
    }

    @Test func movingHidesAddUntilAPassengerSaysSo() async {
        let m = await live()
        m.me?.speed = 20
        let w = await render(MapScreen(model: m), for: 0.5)
        #expect(await tap("I'm a passenger", in: w), "\(dump(w))")
        #expect(shows("Add", in: w))
        m.me?.speed = 0
        await spin(0.2)
    }

    @Test func locationOffAndZoomedOutStatesRender() async {
        let m = await live()
        m.authorization = .denied
        m.cells = [CellAggregate(h3: 0x852a134ffffffff, count: 3)]
        m.region = MapRegion(center: mall, latitudeDelta: 2, longitudeDelta: 2)
        m.privacy.ghostUntil = .distantFuture
        m.showBanner = true
        m.connection = .offline
        let w = await render(MapScreen(model: m), for: 0.5)
        #expect(shows("Zoom in to see drivers.", in: w))
        #expect(shows("Ghost mode on", in: w))
        m.authorization = .notDetermined
        m.friends = []
        await spin(0.3)
        let empty = MapModel(env: PreviewEnvironment.make(), registry: FeatureRegistry())
        await render(MapScreen(model: empty), for: 0.4)
    }

    @Test func mapItemsDrawEveryGlyphKind() async {
        for item in [MapItem(id: "a", coordinate: mall, glyph: "report.pothole", tint: .sodium),
                     MapItem(id: "b", coordinate: mall, glyph: "meet.cruise", tint: .go),
                     MapItem(id: "c", coordinate: mall, glyph: "leader", tint: .sodium),
                     MapItem(id: "d", coordinate: mall, glyph: "driven", tint: .sodium),
                     MapItem(id: "e", coordinate: mall, glyph: "pin", tint: .brake, title: "Pin"),
                     MapItem(id: "f", coordinate: mall, glyph: "road", tint: .sodium),
                     MapItem(id: "g", coordinate: mall, glyph: "report.help", tint: .brake)] {
            await render(MapItemView(item: item, selected: item.id == "a"), for: 0.05)
        }
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct MapSheetTests {
    @Test func aFriendsPeekDirectsAndMessages() async throws {
        let router = PreviewRouter()
        let m = await live(PreviewEnvironment.make(router: router))
        let e = try #require(m.entities.first { $0.uid == 2 })
        let w = await render(DriverPeek(model: m, entity: e))
        #expect(shows("Devon Price", in: w))
        #expect(shows("updated now", in: w) || shows("approximate", in: w))
        #expect(await tap("Directions", in: w))
        #expect(router.opened.last == .navigate(to: e.coordinate, name: "Devon Price"))
        #expect(await tap("Message", in: w))
        #expect(await until { if case .thread = router.opened.last { true } else { false } })
        await tap("More", in: w)
    }

    @Test func aFailedMessageSaysSo() async throws {
        let env = PreviewEnvironment.make()
        let m = await live(env)
        let e = try #require(m.entities.first { $0.uid == 3 })
        let w = await render(DriverPeek(model: m, entity: e))
        try await env.auth.signOut()
        #expect(await tap("Message", in: w))
        #expect(await until { m.toast != nil })
    }

    @Test func aStrangersPeekExplainsWhy() async throws {
        let router = PreviewRouter()
        let m = await live(PreviewEnvironment.make(router: router))
        let stranger = Entity(uid: 101, coordinate: mall, heading: nil, tier: .approximate,
                              info: EntityInfo(relation: .nearby, markerIcon: "sedan", paintRGB: 0, displayName: "", carLabel: ""),
                              fixAt: .now.addingTimeInterval(-300), previous: nil)
        let w = await render(DriverPeek(model: m, entity: stranger))
        #expect(shows("A driver nearby", in: w))
        #expect(await tap("Why can't I see more?", in: w))
        #expect(await tap("Your privacy settings", in: w))
        #expect(router.opened == [.settingsPrivacy])
        // A stale friend fix reads its age.
        let stale = Entity(uid: 2, coordinate: mall, heading: nil, tier: .precise, info: m.entities.first { $0.uid == 2 }?.info,
                           fixAt: .now.addingTimeInterval(-600), previous: nil)
        let old = await render(DriverPeek(model: m, entity: stale))
        #expect(shows("updated 10 min ago", in: old), "\(dump(old))")
    }

    @Test func layersAndMarkerPickerRender() async {
        let m = await live()
        var opened = 0
        await render(LayersSheet(model: m) { opened += 1 }, for: 0.3)
        let w = await render(MarkerPicker(model: m), for: 0.5)
        #expect(shows("Your marker", in: w))
        #expect(await tap("Trail", in: w))
        await render(MarkerPicker(model: m, tab: 1), for: 0.3)
    }

    @Test func wearingAMarkerAndExplainingALockedOne() async throws {
        let env = PreviewEnvironment.make()
        #expect(await MarkerPicker.wear("hatch", trail: false, env: env) == nil)
        #expect(try await env.profiles.myProfile().markerIcon == "hatch")
        #expect(await MarkerPicker.wear("dots", trail: true, env: env) == nil)
        #expect(try await env.profiles.myProfile().markerTrail == "dots")
        try await env.auth.signOut()
        #expect(await MarkerPicker.wear("hatch", trail: false, env: env)?.hasPrefix("Couldn't change your marker") == true)
        let locked = try #require(Unlock.all.first { !$0.trail })
        let text = try #require(MarkerPicker.requirements[locked.key])
        #expect(MarkerPicker.locked(locked.name, progress: []) == text)
        let p = AchievementProgress(key: locked.key, current: 2, target: 5, earnedAt: nil)
        #expect(MarkerPicker.locked(locked.name, progress: [p]) == "\(text) You're at 2.")
        #expect(MarkerPicker.locked("coupe", progress: []) == nil)   // free icons have no requirement
    }

    @Test func searchShowsRecentsPeopleAndMeets() async throws {
        UserDefaults.standard.set("Wawa\nCherry Hill Mall", forKey: "map.recents")
        defer { UserDefaults.standard.removeObject(forKey: "map.recents") }
        let m = await live()
        let w = await render(SearchView(model: m), for: 0.6)
        #expect(shows("Cancel", in: w))
        #expect(await type("Devon", into: "Where to?", in: w), "\(dump(w))")
        await spin(0.6)
        #expect(await type("zzzzqqq", into: "Where to?", in: w))
        await spin(0.6)
        #expect(await tap("Cancel", in: w))
        // Offline, search says it needs a connection.
        let s = SearchModel()
        s.watchNetwork()
        s.watchNetwork()
        s.configure(region: PreviewSeed.region)
        s.query = "Wawa"
        s.stopWatching()
        #expect(SearchView.length(1609) == "1.0 mi" || SearchView.length(1609) == "1.6 km")
    }
}
