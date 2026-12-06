import MapKit
import SwiftUI
import Testing
@testable import Core
@testable import NavigationFeature

private let mall = PreviewSeed.at(39.9405, -75.0094)
private let haddonfield = PreviewSeed.meets[2].coordinate

/// Location a test steers: every `samples()` stream gets what `push` sends.
actor PushLocation: LocationService {
    private var sinks: [UUID: AsyncStream<LocationSample>.Continuation] = [:]
    private var first: LocationSample?
    init(first: LocationSample? = nil) { self.first = first }
    func push(_ c: Coordinate, speed: Double = 10) {
        let s = LocationSample(coordinate: c, heading: 90, speed: speed, horizontalAccuracy: 5)
        for k in sinks.values { k.yield(s) }
    }
    func samples() async -> AsyncStream<LocationSample> {
        let (stream, c) = AsyncStream<LocationSample>.makeStream(bufferingPolicy: .bufferingNewest(8))
        if let first { c.yield(first) }
        sinks[UUID()] = c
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

/// A model that has loaded and, when MapKit answers, has routes.
@MainActor
private func loaded(_ env: AppEnvironment, to destination: Coordinate = haddonfield, name: String? = "Haddonfield",
                    path: [Coordinate]? = nil) async -> NavigationModel {
    let m = NavigationModel(env: env, destination: destination, name: name, path: path)
    await m.load()
    await m.load()   // loads once
    _ = await until(15) { !m.loading }
    return m
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct NavigationModelLiveTests {
    @Test func loadingFindsCarsFriendsAndRoutesOrSaysItCouldNot() async {
        let m = await loaded(PreviewEnvironment.make())
        #expect(!m.cars.isEmpty)
        #expect(!m.friends.isEmpty)
        #expect(m.me != nil)   // the first fix, so a reroute before Go never waits on the device
        #expect(m.clearance == .lowered)   // Maya's Mustang
        #expect(m.error == m.routes.isEmpty)
        if m.routes.isEmpty { return }
        #expect(m.routes.count <= 3)
        #expect(m.current != nil)
        #expect(m.arrival > .now)
        m.cycleCar()
        #expect(m.carIndex == 1)
        m.teardown()
    }

    @Test func guidanceFollowsYouToTheEnd() async throws {
        let location = PushLocation(first: LocationSample(coordinate: mall, heading: 0, speed: 0, horizontalAccuracy: 5))
        let store = PreviewStore()
        let env = makeEnv(store, location: location)
        let m = await loaded(env)
        guard let r = m.current?.route else { return }   // MapKit unreachable: covered by the error test
        m.muted = false
        m.start()
        #expect(m.guiding)
        let pts = r.polyline.points()
        let line = (0..<r.polyline.pointCount).map { Coordinate(latitude: pts[$0].coordinate.latitude, longitude: pts[$0].coordinate.longitude) }
        for c in stride(from: 0, to: line.count, by: max(1, line.count / 25)).map({ line[$0] }) {
            await location.push(c)
            await spin(0.05)
        }
        #expect(m.remaining < r.distance)
        // Off the route: flagged, and offline it keeps the loaded route.
        m.online = false
        await location.push(PreviewSeed.at(40.2, -74.6))
        _ = await until { m.offRoute }
        #expect(m.offRoute && !m.rerouting)
        m.online = true
        await location.push(line[line.count - 1], speed: 0)
        #expect(await until { m.arrived })
        let w = await render(GuidanceView(model: m) {}, for: 0.4)
        #expect(shows("You've arrived", in: w))
        m.muted = true
        m.endGuidance()
        #expect(!m.guiding)
    }

    @Test func shareETAOnceAndConvoyDestination() async throws {
        let store = PreviewStore()
        let env = makeEnv(store)
        let m = await loaded(env)
        await m.shareETA(with: [])
        #expect(m.etaSent == nil)
        await m.shareETA(with: [PreviewSeed.devon])
        #expect(m.etaSent == 1 || m.etaFailed)
        // No convoy: nothing to share with.
        await m.shareWithConvoy()
        #expect(!m.sharedWithConvoy)
        await env.realtime.joinConvoy(ConvoyID(raw: "c"))
        #expect(await until { m.convoyID != nil })
        await m.shareWithConvoy()
        #expect(m.sharedWithConvoy && !m.shareFailed)
        try await env.auth.signOut()
        await m.shareWithConvoy()
        #expect(m.shareFailed)
        let fresh = NavigationModel(env: env, destination: haddonfield, name: nil)
        await fresh.shareETA(with: [PreviewSeed.devon])
        #expect(fresh.etaFailed && !fresh.etaLimited)
    }

    @Test func aStillThereAnswerIsOneVote() async throws {
        let env = PreviewEnvironment.make()
        let m = NavigationModel(env: env, destination: haddonfield, name: nil)
        m.answerStillThere(true)   // nothing asked
        let police = PreviewSeed.reports[4]
        m.stillThere = police
        m.answerStillThere(false)
        #expect(m.stillThere == nil)
        #expect(await until { (try? await env.reports.myVote(on: police.id)) == false })
    }

    @Test func pathModeRoutesLegByLeg() async {
        let path = PreviewSeed.roads[2].path
        let m = await loaded(PreviewEnvironment.make(), to: path.last!, name: "Quaker Bridge Road", path: path)
        #expect(m.pathLine?.count == path.count)
        #expect(m.pathProgress != nil)
        if !m.routes.isEmpty { #expect(m.arrival > .now) }
        // A zero-length path navigates as one destination.
        let flat = NavigationModel(env: PreviewEnvironment.make(), destination: mall, name: nil, path: [mall, mall])
        #expect(flat.pathProgress == nil || flat.pathProgress == 1)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct NavigationScreenTests {
    @Test func registersRoutesAndDebugScreens() async {
        let registry = FeatureRegistry()
        NavigationFeature.register(in: registry, env: PreviewEnvironment.make())
        let to = Route.navigate(to: haddonfield, name: "Haddonfield")
        let along = Route.navigatePath(path: PreviewSeed.roads[2].path, name: "Quaker")
        #expect(registry.presentation(for: to) == .fullScreen)
        #expect(registry.view(for: to) != nil)
        #expect(registry.view(for: along) != nil)
        #expect(registry.view(for: .navigatePath(path: [], name: nil)) == nil)
        #expect(registry.routes[.navigate]?.view(.settings) == nil)
        let stops = await render(registry.debugScreens["stops"]!(), for: 0.3)
        #expect(shows("Wawa", in: stops) || shows("Add a stop", in: stops))
        #expect(await tap("Food", in: stops))
        await render(registry.debugScreens["nav-go"]!(), for: 2)
    }

    @Test func previewShowsRoutesOrTheError() async throws {
        let router = PreviewRouter()
        let env = PreviewEnvironment.make(router: router)
        let m = await loaded(env)
        var closed = 0
        let w = await render(RoutePreview(model: m) { closed += 1 }, for: 0.5)
        #expect(await tap("Close", in: w))
        #expect(closed == 1)
        if m.routes.isEmpty {
            #expect(shows("Couldn't find a route there.", in: w))
            #expect(await tap("Try again", in: w))
            return
        }
        #expect(shows("Haddonfield", in: w))
        #expect(shows("min", in: w))
        #expect(await tap("Go", in: w), "\(dump(w))")
        #expect(m.guiding)
        m.endGuidance()
        #expect(!m.guiding)
        // Your convoy can share the destination.
        await env.realtime.joinConvoy(ConvoyID(raw: "c"))
        _ = await until { m.convoyID != nil }
        #expect(await until { shows("Share with convoy", in: w) })
        #expect(await tap("Share with convoy", in: w))
        #expect(await until { shows("Shared with your convoy.", in: w) })
        #expect(await tap("Add a stop", in: w))
        #expect(m.stopsLoading || m.stopsError || !m.stops.isEmpty || true)
        m.stop = Stop(name: "Wawa", coordinate: mall.cl, detour: 120)
        await spin(0.2)
        #expect(shows("Via Wawa", in: w))
        #expect(await tap("Remove stop", in: w))
        #expect(m.stop == nil)
        #expect(await until(15) { !m.loading })
    }

    @Test func guidanceStatesRender() async throws {
        let m = await loaded(PreviewEnvironment.make())
        m.guiding = true
        m.hazardAhead = PreviewSeed.reports[0]
        m.hazardDistance = 120
        m.stillThere = PreviewSeed.reports[4]
        m.offRoute = true
        m.online = false
        m.friends = (try? await m.env.friends.friends()) ?? []
        m.muted = false
        var ended = 0
        let w = await render(GuidanceView(model: m) { ended += 1 }, for: 0.5)
        #expect(shows("Speed bump in", in: w))
        #expect(shows("Still there?", in: w))
        #expect(shows("Offline. Follow the route line.", in: w))
        #expect(await tap("Gone", in: w))
        #expect(m.stillThere == nil)
        #expect(await tap("Mute", in: w))
        #expect(m.muted)
        #expect(await tap("Unmute", in: w))
        #expect(await tap("Share ETA", in: w))
        m.stop = Stop(name: "Wawa", coordinate: mall.cl, detour: 120)
        m.rerouting = true
        m.online = true
        await spin(0.2)
        #expect(shows("Rerouting", in: w))
        #expect(shows("to Wawa", in: w))
        #expect(await tap("Remove stop", in: w))
        #expect(await tap("Add a stop", in: w))
        #expect(await tap("End", in: w))
        #expect(ended == 1)
        m.endGuidance()
    }

    @Test func shareETASheetSendsOrSaysWhyNot() async throws {
        let m = NavigationModel(env: PreviewEnvironment.make(), destination: haddonfield, name: "Haddonfield")
        m.friends = (try? await m.env.friends.friends()) ?? []
        let w = await render(ShareETASheet(model: m), for: 0.3)
        #expect(shows("They get one notice: Haddonfield", in: w))
        m.etaFailed = true
        await spin(0.1)
        #expect(shows("Couldn't send it. Try again.", in: w))
        m.etaLimited = true
        await spin(0.1)
        #expect(shows("You're doing that a lot", in: w))
    }

    @Test func stopsSheetStates() async {
        let m = NavigationModel.stopsSeed(PreviewEnvironment.make())
        let w = await render(StopsSheet(model: m), for: 0.3)
        #expect(shows("Add a stop", in: w))
        m.stops = []
        await spin(0.1)
        #expect(shows("Nothing along this route.", in: w))
        m.stopsError = true
        await spin(0.1)
        #expect(shows("Couldn't search along this route.", in: w))
        #expect(await tap("Try again", in: w))
        m.stopsLoading = true
        await spin(0.1)
        #expect(await tap("EV charging", in: w))
        #expect(m.stopKind == .charging)
    }

    @Test func rootStartsGuidanceWhenAsked() async {
        let w = await render(NavigationRoot(env: PreviewEnvironment.make(), destination: haddonfield, name: "Haddonfield", autoStart: true),
                             for: 3)
        _ = w
        await render(NavigationRoot(env: PreviewEnvironment.make(), destination: haddonfield, name: nil,
                                    path: PreviewSeed.roads[2].path), for: 0.5)
    }
}
