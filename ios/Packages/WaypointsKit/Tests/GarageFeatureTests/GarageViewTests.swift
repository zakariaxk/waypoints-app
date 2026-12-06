import SwiftUI
import Testing
@testable import Core
@testable import GarageFeature

/// The plug-ins the car screen links to, so its "Mod simulator", "Run the strip", and other rows show.
@MainActor
private func fullRegistry(_ env: AppEnvironment) -> FeatureRegistry {
    let registry = FeatureRegistry()
    GarageFeature.register(in: registry, env: env)
    for kind in [Route.Kind.modSim, .race, .shop, .drive, .guides, .listing, .activity] {
        registry.registerRoute(kind) { _ in AnyView(EmptyView()) }
    }
    registry.registerFeedMode(Mode())
    return registry
}

private struct Mode: FeedMode {
    var id: String { "showdown" }
    var title: String { "Showdown" }
    var order: Int { 10 }
    @MainActor func view() -> AnyView { AnyView(EmptyView()) }
}

@MainActor
@Suite(.serialized) struct GarageViewTests {
    let maya = PreviewSeed.cars[0], civic = PreviewSeed.cars[11]

    @Test func everyRegisteredScreenRenders() async {
        let env = PreviewEnvironment.make()
        let registry = FeatureRegistry()
        GarageFeature.register(in: registry, env: env)
        #expect(registry.availableTabs == [.garage])
        #expect(registry.presentation(for: .vehiclePicker(forCar: nil)) == .sheet)
        for kind in [Route.Kind.profile, .car, .vehiclePicker] { #expect(registry.routes[kind]?.view(.settings) == nil) }
        let routes: [Route] = PreviewSeed.profiles.prefix(4).map { .profile($0.userID) }
            + PreviewSeed.cars.map { .car($0.id) } + [.vehiclePicker(forCar: nil), .vehiclePicker(forCar: maya.id)]
        #expect(await renderRegistered(registry, routes: routes, seconds: 0.4) == 2 + routes.count)
    }

    @Test func ownCarWithEveryLinkAndATimeline() async throws {
        let env = PreviewEnvironment.make()
        let ctx = GarageContext(env: env, registry: fullRegistry(env))
        // A planned entry, a due service, a costed entry, and a listing for the car.
        try await env.garage.addBuildEntry(BuildEntry(carID: maya.id, happenedOn: .now, title: "Headers", isPlanned: true))
        try await env.garage.addBuildEntry(BuildEntry(carID: maya.id, happenedOn: .now.addingTimeInterval(-86_400 * 200), title: "Oil",
                                                      isService: true, odometer: 12_000, odometerUnit: .mi,
                                                      remindOn: .now.addingTimeInterval(-86_400)))
        try await env.garage.addBuildEntry(BuildEntry(carID: maya.id, happenedOn: .now.addingTimeInterval(-86_400 * 10), title: "Brakes",
                                                      isService: true, remindOn: .now.addingTimeInterval(86_400 * 30)))
        _ = try await env.showdown.enter(civic.id, class: .street)
        await render(NavigationStack { CarScreen(ctx: ctx, carID: maya.id) }, for: 0.6)
        await render(NavigationStack { CarScreen(ctx: ctx, carID: civic.id) }, for: 0.6)

        let model = CarModel(ctx: ctx, carID: maya.id)
        await model.load()
        #expect(model.own && !model.failed)
        #expect(model.entries.first?.isPlanned == true)
        #expect(!model.costs.isEmpty)
        #expect(model.estimate != nil)
        #expect(Timeline.due(model.entries).map(\.title) == ["Oil"])
    }

    @Test func someoneElsesCarAndTheGoneStates() async throws {
        let env = PreviewEnvironment.make()
        let ctx = GarageContext(env: env, registry: fullRegistry(env))
        let theirs = PreviewSeed.cars[3]
        await render(NavigationStack { CarScreen(ctx: ctx, carID: theirs.id) }, for: 0.5)
        let model = CarModel(ctx: ctx, carID: theirs.id)
        await model.load()
        #expect(!model.own && model.costs.isEmpty && model.owner?.userID == theirs.ownerID)
        // Reported: gone for the reporter.
        try await env.safety.report(ContentRef(kind: .car, id: theirs.id.description), reason: .spam, note: nil)
        await model.load()
        #expect(model.failed && model.car == nil)
        await render(NavigationStack { CarScreen(ctx: ctx, carID: theirs.id) }, for: 0.3)
        let missing = CarModel(ctx: ctx, carID: CarID())
        await missing.load()
        #expect(missing.failed)
    }

    @Test func profilesOwnOtherReportedAndSignedOut() async throws {
        let env = PreviewEnvironment.make()
        let ctx = GarageContext(env: env, registry: fullRegistry(env))
        await render(NavigationStack { GarageHome(ctx: ctx) }, for: 0.6)
        await render(NavigationStack { ProfileScreen(ctx: ctx, userID: PreviewSeed.jae) }, for: 0.5)
        await render(NavigationStack { ProfileScreen(ctx: ctx, userID: PreviewSeed.chris) }, for: 0.5)

        let own = ProfileModel(ctx: ctx, userID: PreviewSeed.me)
        await own.load()
        #expect(own.profile != nil && own.cars.count == 2 && own.friendCount > 0)
        let other = ProfileModel(ctx: ctx, userID: PreviewSeed.jae)
        await other.load()
        #expect(other.friendship != nil)
        try await env.safety.report(.user(PreviewSeed.jae), reason: .spam, note: nil)
        await other.load()
        #expect(other.failed && other.profile == nil && !other.offline)
        await render(NavigationStack { ProfileScreen(ctx: ctx, userID: PreviewSeed.jae) }, for: 0.3)
        let out = GarageContext(env: PreviewEnvironment.make(signedIn: false), registry: FeatureRegistry())
        await render(NavigationStack { GarageHome(ctx: out) }, for: 0.2)
    }

    @Test func aReportedSpotLeavesTheProfile() async throws {
        let env = PreviewEnvironment.make()
        let ctx = GarageContext(env: env, registry: FeatureRegistry())
        let spotter = try #require(PreviewSeed.spots.first?.spotterID)
        let model = ProfileModel(ctx: ctx, userID: spotter)
        await model.load()
        let spot = try #require(model.spots.first)
        await render(NavigationStack { SpottedView(ctx: ctx, spots: model.spots, profile: model.profile) }, for: 0.2)
        try await env.safety.report(ContentRef(kind: .spot, id: spot.id.description), reason: .spam, note: nil)
        await model.load()
        #expect(!model.spots.contains { $0.id == spot.id })
    }

    @Test func liveCarChangesReachTheProfile() async throws {
        let env = PreviewEnvironment.make()
        let ctx = GarageContext(env: env, registry: FeatureRegistry())
        let model = ProfileModel(ctx: ctx, userID: PreviewSeed.me)
        let task = Task { await model.watchCars() }
        var car = maya
        car.nickname = "Blue"
        _ = try await env.garage.updateCar(car)
        #expect(await until { model.cars.contains { $0.nickname == "Blue" } })
        task.cancel()
    }

    @Test func sheetsRender() async throws {
        let env = PreviewEnvironment.make()
        let ctx = GarageContext(env: env, registry: FeatureRegistry())
        let variant = try await env.catalog.variant(maya.catalogVariantID!)
        await render(EditProfile(ctx: ctx) {}, for: 0.3)
        await render(FriendsScreen(ctx: ctx), for: 0.4)
        await render(TimelineEntrySheet(ctx: ctx, car: maya, variant: variant) {}, for: 0.2)
        await render(SpecSheet(ctx: ctx, car: maya, variant: variant) { _ in }, for: 0.2)
        await render(SpecSheet(ctx: ctx, car: maya, variant: nil) { _ in }, for: 0.1)
        let civicVariant = try await env.catalog.variant(civic.catalogVariantID!)
        await render(NavigationStack { GearingScreen(car: civic, variant: civicVariant) }, for: 0.2)
        await render(NavigationStack { GearingScreen(car: maya, variant: nil) }, for: 0.1)
        await render(PickerSheet(ctx: ctx, editing: nil), for: 0.3)
        await render(CarCard(ctx: ctx, car: civic, photo: nil), for: 0.2)
        await render(EarnedIconStrip(names: ["pony", "coupe"], paint: .sodium), for: 0.05)
    }

    @Test func shareCardsRender() async {
        let photo = PreviewMedia.url(bucket: .cars, path: PreviewSeed.carPhotos[0].path)
        #expect(await BuildShare.render(car: maya, photoURL: photo, estimate: nil, handle: "maya", silhouette: "pony", scale: 1) != nil)
        #expect(await CarShare.render(car: maya, photoURL: nil, handle: nil, silhouette: "pony", scale: 1) != nil)
        #expect(await SpotShare.render(make: "Ford", model: "Mustang", count: 3, photoURL: nil, handle: "maya", silhouette: "pony", scale: 1) != nil)
        #expect(await GarageShare.render(cars: [maya, civic], photoURLs: [maya.id: photo], name: "Maya", count: 2, handle: "maya",
                                         silhouette: "pony", scale: 1) != nil)
        #expect(await GarageShare.render(cars: [maya], photoURLs: [:], name: "", count: 1, handle: nil, silhouette: "pony", scale: 1) != nil)
    }

    @Test func titlesAreLocalized() {
        #expect(ShowdownClass.allCases.map(\.title) == ["Street", "Built", "Show", "Classic"])
        #expect(Clearance.allCases.map(\.title) == ["Stock", "Lowered", "Slammed"])
        #expect(maya.title == maya.shortLabel)
        #expect(civic.title == "Weekday car")
    }
}
