import PerformanceModel
import SwiftUI
import Testing
@testable import Core
@testable import ModSimFeature

@MainActor
@Suite(.serialized) struct ModSimModelTests {
    let mustang = PreviewSeed.cars[0]

    func loaded(_ env: AppEnvironment = PreviewEnvironment.make(), car: CarID? = nil, comparing: Bool = false) async -> ModSimModel {
        let model = ModSimModel(env: env, carID: car ?? mustang.id, comparing: comparing)
        await model.load()
        model.setSound(false)
        return model
    }

    @Test func loadsTheCarItsSpecAndSavedBuilds() async {
        let model = await loaded()
        #expect(model.loaded && !model.failed && model.own)
        #expect(model.stock != nil && model.variant != nil)
        #expect(model.mods == Set(mustang.mods) && model.saved == model.mods)
        #expect(model.builds.count == 2 && !model.buildsFailed)
        #expect(model.compare.isEmpty && model.compared.isEmpty)
        #expect(model.modEstimate!.hp.lowerBound >= model.stockEstimate!.hp.lowerBound)
        #expect(model.selected.map(\.id) == ModCatalog.all.map(\.id).filter(model.mods.contains))
    }

    @Test func aMissingCarFails() async {
        let model = await loaded(car: CarID())
        #expect(model.failed && model.loaded && model.stock == nil && model.available.isEmpty)
    }

    @Test func comparingOverlaysTheFirstTwoBuildsAndOneAgainstTheSelection() async throws {
        let model = await loaded(comparing: true)
        #expect(model.compare == model.builds.prefix(2).map(\.id))
        #expect(model.compared.map(\.name) == model.builds.prefix(2).map(\.name))
        model.toggleCompare(model.builds[0])
        #expect(model.compared.map(\.name) == ["Current selection", model.builds[1].name])
        model.toggleCompare(model.builds[0])
        #expect(model.compare == [model.builds[1].id, model.builds[0].id])
        // A third pick drops the oldest.
        await model.saveBuild(named: "Third", renaming: nil)
        model.toggleCompare(model.builds[2])
        #expect(model.compare == [model.builds[0].id, model.builds[2].id])
    }

    @Test func buildsSaveRenameCapDeleteAndUndo() async throws {
        let env = PreviewEnvironment.make()
        let model = await loaded(env)
        await model.saveBuild(named: "Drag", renaming: nil)
        #expect(model.builds.map(\.name) == ["Street", "Track day", "Drag"])
        #expect(model.builds.last?.mods == model.mods.sorted())
        // At the limit a new name does nothing.
        await model.saveBuild(named: "Fourth", renaming: nil)
        #expect(model.builds.count == SavedBuild.limit)
        await model.saveBuild(named: "Drag strip", renaming: model.builds[2])
        #expect(model.builds[2].name == "Drag strip")
        #expect(try await env.garage.savedBuilds(for: mustang.id).map(\.name) == ["Street", "Track day", "Drag strip"])
        model.compare = [model.builds[2].id]
        await model.deleteBuild(model.builds[2])
        #expect(model.builds.count == 2 && model.compare.isEmpty)
        let undo = try #require(model.toast?.undo)
        undo()
        #expect(await until { model.builds.count == 3 })
    }

    @Test func loadingABuildKeepsOnlyAvailableMods() async {
        let model = await loaded()
        let track = model.builds[1]
        model.loadBuild(SavedBuild(name: track.name, mods: track.mods + ["not_a_mod"]))
        #expect(model.mods == Set(track.mods).intersection(model.available.map(\.id)))
        #expect(!model.mods.contains("not_a_mod"))
        #expect(model.toast != nil)
    }

    @Test func togglingPromptsForWhatAModNeedsAndAddsIt() async throws {
        let model = await loaded()
        model.mods = []
        let needy = try #require(model.available.first { !ModCatalog.missing(for: $0, in: [], available: model.available).isEmpty })
        model.toggle(needy)
        #expect(model.mods.contains(needy.id))
        #expect(model.prompt?.id == needy.id)
        model.addMissing(for: needy)
        #expect(model.missing(for: needy).isEmpty)
        model.toggle(needy)
        #expect(!model.mods.contains(needy.id))
    }

    @Test func saveWritesTheModsAndOptionallyTheTimeline() async throws {
        let env = PreviewEnvironment.make()
        let model = await loaded(env)
        let extra = try #require(model.available.first { !model.mods.contains($0.id) && model.missing(for: $0).isEmpty
            && ModCatalog.toggling($0, in: model.mods).isSuperset(of: model.mods) })
        model.toggle(extra)
        let before = try await env.garage.buildEntries(of: mustang.id).count
        await model.save(addToTimeline: true)
        #expect(model.saved == model.mods)
        #expect(try await env.garage.car(mustang.id).mods.contains(extra.id))
        let entries = try await env.garage.buildEntries(of: mustang.id)
        #expect(entries.count == before + 1 && entries.contains { $0.modID == extra.id })
        await model.save(addToTimeline: false)
        #expect(try await env.garage.buildEntries(of: mustang.id).count == before + 1)
    }

    @Test func someoneElsesCarCannotBeSaved() async {
        let model = await loaded(car: PreviewSeed.cars[3].id)
        #expect(!model.own)
        await model.save(addToTimeline: false)
        #expect(model.toast != nil)
        await model.saveBuild(named: "Mine", renaming: nil)
        #expect(model.builds.count == 0)
    }

    @Test func aCarWithoutSpecsTakesTypedOnes() async throws {
        let env = PreviewEnvironment.make()
        let bare = try await env.garage.createCar(NewCar(year: 1988, make: "Saab", model: "900"))
        let model = await loaded(env, car: bare.id)
        #expect(model.stock == nil && model.modEstimate == nil && model.available.isEmpty)
        await model.useSpecs(hp: 160, weight: 2800, torque: 190, redline: 6000)
        #expect(model.stock != nil)
        #expect(model.car?.specOverrides.hp == 160)
        await render(NavigationStack { ModSimView(env: env, carID: bare.id) }, for: 0.3)
    }

    @Test func soundScrubAndRev() async {
        let model = await loaded()
        model.scrub(4000)   // sound off: nothing starts
        #expect(model.scrubRpm == 4000 && !model.synth.isRunning)
        model.rev(true)
        await spin(0.1)
        #expect(model.revRpm > 900)
        model.rev(false)
        #expect(await until { model.revRpm <= 900 })
        model.scrub(nil)
        #expect(model.scrubRpm == nil)
    }
}

@MainActor
@Suite(.serialized) struct ModSimViewTests {
    @Test func everyRegisteredScreenRenders() async {
        let registry = FeatureRegistry()
        ModSimFeature.register(in: registry, env: PreviewEnvironment.make())
        #expect(registry.presentation(for: .modSim(CarID())) == .push(tab: .garage))
        #expect(registry.routes[.modSim]?.view(.settings) == nil)
        let routes: [Route] = [.modSim(PreviewSeed.cars[0].id), .modSim(PreviewSeed.cars[11].id), .modSim(PreviewSeed.cars[3].id), .modSim(CarID())]
        #expect(await renderRegistered(registry, routes: routes, seconds: 0.5) == 1 + routes.count)
    }

    @Test func cardsAndReferenceCarsRender() async throws {
        let car = PreviewSeed.cars[11]
        let model = ModSimModel(env: PreviewEnvironment.make(), carID: car.id)
        await model.load()
        let est = try #require(model.stockEstimate)
        await render(SimCard(car: car, mods: [], estimate: est, handle: nil, silhouette: "hatch"), for: 0.05)
        await render(SimCard(car: PreviewSeed.cars[0], mods: ModCatalog.all.prefix(2).map { $0 }, estimate: est, handle: "maya", silhouette: "pony"), for: 0.05)
        await render(NavigationStack { ReferenceCarsView() }, for: 0.2)
    }
}
