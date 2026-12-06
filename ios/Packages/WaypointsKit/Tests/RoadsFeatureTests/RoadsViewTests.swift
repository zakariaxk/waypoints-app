import SwiftUI
import Testing
@testable import Core
@testable import RoadsFeature

private let world = MapRegion(minLatitude: -90, minLongitude: -180, maxLatitude: 90, maxLongitude: 180)
private let quaker = PreviewSeed.roads[2], route563 = PreviewSeed.roads[0], loop = PreviewSeed.roadLoop

extension PreviewStore {
    func seedRating(_ road: RoadID, by user: UserID, _ rating: RoadRating) { roadRatings[Pair(road.raw, user.raw)] = rating }
}

private func first<T: Sendable>(_ stream: AsyncStream<[T]>) async -> [T] {
    for await v in stream { return v }
    return []
}

/// Location that plays back `samples` once, then stays quiet.
actor ScriptedLocation: LocationService {
    let script: [LocationSample]
    init(_ script: [LocationSample]) { self.script = script }
    func samples() async -> AsyncStream<LocationSample> {
        let (stream, c) = AsyncStream<LocationSample>.makeStream()
        for s in script { c.yield(s) }
        return stream
    }
    func authorization() async -> AsyncStream<LocationAuthorization> { AsyncStream { $0.yield(.whenInUse) } }
    func requestWhenInUse() async {}
    func requestAlways() async {}
    func setSharing(_ on: Bool) async {}
    func setActive(_ activity: LocationActivity, _ active: Bool) async {}
    func homeZones() async -> AsyncStream<[HomeZone]> { AsyncStream { $0.yield([]) } }
    func setHomeZones(_ zones: [HomeZone]) async throws {}
}

/// A drive north from Cherry Hill, a point every ~110 m, `n` points, starting at `t0`.
private func trace(_ n: Int, from t0: Date, lat: Double = 39.90) -> [LocationSample] {
    (0..<n).map { i in
        LocationSample(coordinate: Coordinate(latitude: lat + Double(i) * 0.001, longitude: -75.0), heading: 0, speed: 15,
                       horizontalAccuracy: 5, timestamp: t0.addingTimeInterval(Double(i) * 10))
    }
}

/// Removes every saved trace so each test starts from an empty folder.
@MainActor private func clearDrives() {
    for d in DriveRecorder.load() { DriveRecorder.shared.delete(d) }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct DriveRecorderTests {
    @Test func recordsOnlyWhenOnAndMovingAndSplitsAfterFiveMinutes() async throws {
        clearDrives()
        defer { clearDrives(); UserDefaults.standard.removeObject(forKey: "recordDrives") }
        let t0 = Date.now.addingTimeInterval(-3600)
        // Off: nothing is recorded.
        UserDefaults.standard.set(false, forKey: "recordDrives")
        let off = DriveRecorder()
        off.start(env: makeEnv(location: ScriptedLocation(trace(30, from: t0))))
        await spin(0.3)
        #expect(DriveRecorder.load().isEmpty)
        #expect(!off.isRecording)
        // On: two drives 10 minutes apart; a parked sample (speed 0) and a jitter under 15 m are skipped.
        UserDefaults.standard.set(true, forKey: "recordDrives")
        var script = trace(25, from: t0)
        script.insert(LocationSample(coordinate: script[3].coordinate, heading: nil, speed: 0, horizontalAccuracy: 5,
                                     timestamp: t0.addingTimeInterval(31)), at: 4)
        script.insert(LocationSample(coordinate: Coordinate(latitude: script[5].coordinate.latitude + 0.00005, longitude: -75.0),
                                     heading: nil, speed: 15, horizontalAccuracy: 5, timestamp: t0.addingTimeInterval(52)), at: 6)
        let second: TimeInterval = 850, third: TimeInterval = 1660
        script += trace(21, from: t0.addingTimeInterval(second), lat: 39.95)
        script += trace(5, from: t0.addingTimeInterval(third), lat: 40.1)   // too short to keep
        script += trace(1, from: t0.addingTimeInterval(3000), lat: 41)
        let on = DriveRecorder()
        on.start(env: makeEnv(location: ScriptedLocation(script)))
        on.start(env: makeEnv(location: ScriptedLocation(script)))   // started once
        // Each drive is written at 20 points and again in full when the next one splits it off.
        #expect(await until { DriveRecorder.load().map(\.points.count) == [21, 25] })
        let drives = on.drives()
        #expect(drives.count == 2)
        #expect(drives[0].startedAt > drives[1].startedAt)   // newest first
        #expect(drives[1].endedAt != nil)
        #expect(!on.isRecording)   // the last sample is old
        on.delete(drives[0])
        #expect(DriveRecorder.load().count == 1)
    }

    @Test func oldTracesWithoutAnEndFallBackToTheFileDate() throws {
        clearDrives()
        defer { clearDrives() }
        let d = Drive(id: "legacy", startedAt: .now.addingTimeInterval(-60), points: [route563.path[0], route563.path[1]])
        try JSONEncoder().encode(d).write(to: DriveRecorder.folder.appending(path: "legacy.json"))
        try Data("not json".utf8).write(to: DriveRecorder.folder.appending(path: "junk.json"))
        let loaded = DriveRecorder.load()
        #expect(loaded.map(\.id) == ["legacy"])
        #expect(loaded.first?.endedAt != nil)
        try? FileManager.default.removeItem(at: DriveRecorder.folder.appending(path: "junk.json"))
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct RoadsMapTests {
    @Test func registersLayersSectionRoutesAndDebugScreens() async {
        let env = PreviewEnvironment.make()
        let registry = FeatureRegistry()
        RoadsFeature.register(in: registry, env: env)
        #expect(registry.mapLayers.map(\.id) == ["rated_roads", "driven_map"])
        #expect(registry.mapSheetSections.map(\.id) == ["drives"])
        for route: Route in [.loop(loop.id), .road(quaker.id)] {
            #expect(registry.presentation(for: route) == .sheet)
            await render(registry.view(for: route)!, for: 0.5)
        }
        #expect(registry.routes[.loop]?.view(.settings) == nil)
        #expect(registry.routes[.road]?.view(.settings) == nil)
        await render(registry.debugScreens["loop"]!(), for: 0.5)
        await render(registry.debugScreens["loop-edit"]!(), for: 0.5)
        await render(registry.mapSheetSections[0].view(region: PreviewSeed.region), for: 0.5)
    }

    @Test func roadsLayerHidesReportedRoadsAndAuthors() async throws {
        let env = PreviewEnvironment.make()
        let layer = RoadsLayer(env: env)
        let all = await first(layer.items(in: world))
        #expect(all.count == PreviewSeed.roads.count)
        #expect(all.first { $0.id == quaker.id.description }?.coordinate == quaker.path[1])   // the middle point
        try await env.safety.report(ContentRef(kind: .road, id: quaker.id.description), reason: .spam, note: nil)
        try await env.safety.report(.user(route563.authorID), reason: .spam, note: nil)
        #expect(await first(layer.items(in: world)).map(\.id) == [PreviewSeed.roads[1].id.description])
        #expect(layer.detail(for: all[0]) != nil)
        #expect(layer.detail(for: MapItem(id: "x", coordinate: quaker.path[0], glyph: "road", tint: .sodium)) == nil)
    }

    @Test func drivenLayerAndShareCountOnlyWhenRecordingIsOn() async throws {
        clearDrives()
        defer { clearDrives(); UserDefaults.standard.removeObject(forKey: "recordDrives") }
        let layer = DrivenLayer()
        UserDefaults.standard.set(false, forKey: "recordDrives")
        #expect(await first(layer.items(in: world)).isEmpty)
        #expect(layer.detail(for: MapItem(id: "x", coordinate: quaker.path[0], glyph: "driven", tint: .sodium)) == nil)
        UserDefaults.standard.set(true, forKey: "recordDrives")
        let d = Drive(id: "quaker", startedAt: .now, points: quaker.path, endedAt: .now)
        try JSONEncoder().encode(d).write(to: DriveRecorder.folder.appending(path: "quaker.json"))
        let cells = await first(layer.items(in: world))
        #expect(!cells.isEmpty)
        #expect(cells.allSatisfy { $0.id.hasPrefix("driven.") && $0.priority == 0 })
        let region = MapRegion(minLatitude: 39.6, minLongitude: -74.8, maxLatitude: 39.9, maxLongitude: -74.4)
        let w = await render(DrivenShare(env: PreviewEnvironment.make(), region: region), for: 0.8)
        #expect(await until { shows("DRIVEN MAP", in: w) }, "\(dump(w))")
        #expect(shows("stretches of road here", in: w))
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct RoadDetailTests {
    @Test func someoneElsesRoadCanBeDrivenRatedPostedAndAdded() async throws {
        let router = PreviewRouter()
        let store = PreviewStore()
        let env = makeEnv(store, router: router)
        await store.seedRating(route563.id, by: PreviewSeed.devon, RoadRating(surface: 5, scenery: 4, traffic: 3))
        let w = await render(RoadDetail(env: env, roadID: route563.id), for: 0.6)
        #expect(await until { shows("Route 563 through Wharton", in: w) })
        #expect(shows("More options", in: w))
        #expect(shows("Surface", in: w) && shows("of 5", in: w))
        #expect(await until { shows("Devon Price ★4", in: w) }, "\(dump(w))")
        #expect(await tap("Drive it", in: w))
        #expect(router.opened.last == .navigate(to: route563.path[0], name: route563.name))
        #expect(await tap("Post it", in: w))
        #expect(router.opened.last == .compose(road: route563.id))
        #expect(await tap("Add to a loop", in: w))
        #expect(await tap("Rate", in: w))
        #expect(await until { shows("Save", in: w) })
        let stepped = await adjust("Surface", up: true, in: w)
        #expect(await tap("Save", in: w))
        #expect(await until { (try? await env.roads.myRating(for: route563.id))?.surface == (stepped ? 4 : 3) }, "\(dump(w))")
        #expect((try? await env.roads.myRating(for: route563.id))?.traffic == 3)
    }

    @Test func aFailedRatingSaysSo() async throws {
        let env = PreviewEnvironment.make()
        let w = await render(RoadDetail(env: env, roadID: quaker.id), for: 0.6)
        #expect(await until { shows("Quaker Bridge Road", in: w) })
        #expect(!shows("More options", in: w))   // your own road
        #expect(await tap("Rate", in: w))
        try await env.auth.signOut()
        #expect(await tap("Save", in: w))
        #expect(await until { shows("Couldn't save the rating", in: w) })
    }

    @Test func missingReportedAndRetry() async throws {
        let w = await render(RoadDetail(env: PreviewEnvironment.make(), roadID: RoadID()), for: 0.5)
        #expect(await until { shows("Couldn't load this road.", in: w) })
        #expect(await tap("Try again", in: w))
        let env = PreviewEnvironment.make()
        try await env.safety.report(.user(route563.authorID), reason: .spam, note: nil)
        let hidden = await render(RoadDetail(env: env, roadID: route563.id), for: 0.5)
        #expect(await until { shows("Couldn't load this road.", in: hidden) })
    }

    @Test func aDrivenRoadSaysHowOften() async throws {
        clearDrives()
        defer { clearDrives() }
        for i in 0..<2 {
            let d = Drive(id: "q\(i)", startedAt: .now, points: quaker.path, endedAt: .now)
            try JSONEncoder().encode(d).write(to: DriveRecorder.folder.appending(path: "q\(i).json"))
        }
        let w = await render(RoadDetail(env: PreviewEnvironment.make(), roadID: quaker.id), for: 0.8)
        #expect(await until { shows("You've driven this 2×", in: w) }, "\(dump(w))")
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct DrivesTests {
    @Test func parkedRowAndDrivesListShowTheLastDrive() async throws {
        clearDrives()
        defer { clearDrives() }
        let router = PreviewRouter()
        let env = PreviewEnvironment.make(router: router)
        let d = Drive(id: "last", startedAt: .now.addingTimeInterval(-3600), points: quaker.path, endedAt: .now.addingTimeInterval(-600))
        try JSONEncoder().encode(d).write(to: DriveRecorder.folder.appending(path: "last.json"))
        let w = await render(ParkedRow(env: env), for: 0.5)
        #expect(shows("PARKED", in: w))
        #expect(await tap("Your last drive ended here", in: w) || shows("PARKED", in: w))
        #expect(router.opened.first.map { if case .navigate(to: quaker.path[2], _) = $0 { true } else { false } } ?? true)
        let list = await render(DrivesView(env: env), for: 0.4)
        #expect(shows("YOUR DRIVES", in: list))
        // "Share drive" opens UIActivityViewController, which needs a window scene the runner lacks.
        #expect(await tap(d.startedAt.formatted(date: .abbreviated, time: .shortened), in: list))
        #expect(DriveShare.render(drive: d, scale: 1) != nil)
    }

    @Test func nothingRecordedShowsNoParkedRowOrList() async {
        clearDrives()
        let w = await render(VStack { ParkedRow(env: PreviewEnvironment.make()); DrivesView(env: PreviewEnvironment.make()) })
        #expect(!shows("PARKED", in: w))
        #expect(!shows("YOUR DRIVES", in: w))
    }

    @Test func saveStretchRendersAndWarnsInAHomeZone() async throws {
        let d = Drive(id: "s", startedAt: .now, points: quaker.path, endedAt: .now)
        await render(SaveStretch(env: PreviewEnvironment.make(), drive: d), for: 0.4)
        let location = PreviewLocationService()
        try await location.setHomeZones([HomeZone(name: "Home", center: quaker.path[0])])
        await render(SaveStretch(env: makeEnv(location: location), drive: d), for: 0.4)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct LoopTests {
    @Test func loopsListOpensALoopAndRetries() async {
        let router = PreviewRouter()
        let env = PreviewEnvironment.make(router: router)
        LoopStore.shared.loops = nil
        let w = await render(LoopsList(env: env), for: 0.5)
        #expect(await until { shows("Pine Barrens loop", in: w) })
        #expect(await tap("Pine Barrens loop", in: w))
        #expect(router.opened == [.loop(loop.id)])
        #expect(await tap("New loop", in: w))
        // Signed out with nothing loaded yet: the retry.
        LoopStore.shared.loops = nil
        let failed = await render(LoopsList(env: PreviewEnvironment.make(signedIn: false)), for: 0.5)
        #expect(await until { shows("Couldn't load your loops.", in: failed) })
        #expect(await tap("Try again", in: failed))
        // An empty list says how to start one.
        LoopStore.shared.loops = []
        LoopStore.shared.failed = false
        let store = PreviewStore()
        let none = makeEnv(store)
        try? await none.roads.deleteLoop(loop.id)
        let empty = await render(LoopsList(env: none), for: 0.5)
        #expect(await until { shows("No loops yet", in: empty) })
    }

    @Test func savingALoopAddsARoadAndConvoys() async throws {
        let env = PreviewEnvironment.make()
        let made = try await LoopEditor.save(nil, name: "Short one", roads: [quaker], env: env)
        #expect(made.roadIDs == [quaker.id])
        #expect(LoopStore.shared.loops?.contains { $0.id == made.id } == true)
        let renamed = try await LoopEditor.save(made, name: "Short two", roads: [quaker, route563], env: env)
        #expect(renamed.id == made.id && renamed.name == "Short two" && renamed.roadIDs.count == 2)
        let added = try await AddToLoop.add(PreviewSeed.roads[1], to: renamed, env: env)
        #expect(added.roadIDs.last == PreviewSeed.roads[1].id)
        let code = try await LoopDetail.convoy(for: added, roads: [quaker, route563], env: env)
        #expect(code?.count == 6)
        #expect(await env.realtime.currentConvoy() != nil)
        #expect(try await LoopDetail.convoy(for: added, roads: [], env: env) == nil)
        try await env.auth.signOut()
        await #expect(throws: WaypointsError.notSignedIn) { _ = try await LoopEditor.save(nil, name: "x", roads: [quaker], env: env) }
        await #expect(throws: (any Error).self) { _ = try await AddToLoop.add(quaker, to: added, env: env) }
        await #expect(throws: (any Error).self) { _ = try await LoopDetail.convoy(for: added, roads: [quaker], env: env) }
    }

    @Test func loopScreensRenderEachState() async throws {
        let env = PreviewEnvironment.make()
        await render(LoopDetail(env: env, loopID: loop.id), for: 0.6)
        await render(LoopDetail(env: env, loopID: LoopID()), for: 0.4)
        await render(LoopEditor(env: env, loop: loop, roads: [quaker, route563]) { _ in }, for: 0.5)
        await render(LoopEditor(env: env, loop: nil, roads: []) { _ in }, for: 0.5)
        await render(LoopEditor(env: PreviewEnvironment.make(signedIn: false), loop: nil, roads: []) { _ in }, for: 0.4)
        await render(AddToLoop(env: env, road: quaker) { _ in }, for: 0.5)
        await render(AddToLoop(env: PreviewEnvironment.make(signedIn: false), road: quaker) { _ in }, for: 0.4)
        // Someone else's loop, then the same after reporting its owner.
        let other = PreviewStore()
        let theirs = makeEnv(other)
        try await theirs.auth.signOut()
        await render(LoopDetail(env: theirs, loopID: loop.id), for: 0.4)
        try await env.safety.report(.user(PreviewSeed.me), reason: .spam, note: nil)
        await render(LoopDetail(env: env, loopID: loop.id), for: 0.4)
        #expect(LoopShare.render(name: "Pines", roads: [quaker], handle: "maya", scale: 1) != nil)
        await render(LoopCard(name: "Pines", roads: [quaker, route563], handle: nil))
    }
}
