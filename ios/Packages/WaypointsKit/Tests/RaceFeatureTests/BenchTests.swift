import PerformanceModel
import SwiftUI
import Testing
@testable import Core
@testable import RaceFeature

@MainActor
@Suite(.serialized) struct BenchTests {
    @Test func aCatalogCarWithPowerFiguresIsPickedWithItsMods() async throws {
        let model = BenchModel(env: PreviewEnvironment.make())
        #expect(model.bench == nil)
        await model.choose(NewCar(catalogVariantID: 1003, year: 2020, make: "Toyota", model: "GR Supra", trim: "3.0"))
        #expect(!model.noSpec)
        let car = try #require(model.car)
        #expect(car.make == "Toyota" && car.catalogVariantID == 1003)
        #expect(!model.available.isEmpty)
        let spec = try #require(model.spec)
        #expect(model.bench == BenchCar(label: car.fullLabel, spec: spec, mods: []))
        #expect(model.bench?.title == "\(car.fullLabel) · stock")

        // A mod that needs others brings them along; switching it off leaves them on.
        let needy = try #require(model.available.first { !ModCatalog.missing(for: $0, in: [], available: model.available).isEmpty })
        let needs = ModCatalog.missing(for: needy, in: [], available: model.available)
        model.toggle(needy)
        #expect(model.chosen.contains(needy.id))
        for n in needs { #expect(model.chosen.contains(n.id)) }
        // Mods come out in catalog order whatever order they were picked in.
        let picked = try #require(model.bench?.mods)
        #expect(picked == model.available.map(\.id).filter(model.chosen.contains))
        #expect(model.bench?.title == "\(car.fullLabel) · \(picked.count) mods")
        model.toggle(needy)
        #expect(!model.chosen.contains(needy.id))

        model.pickAnother()
        #expect(model.car == nil && model.spec == nil && model.chosen.isEmpty && model.bench == nil)
    }

    @Test func aCarWithoutAPowerFigureAsksForAnother() async {
        let model = BenchModel(env: PreviewEnvironment.make())
        await model.choose(NewCar(year: 1990, make: "Yugo", model: "GV"))
        #expect(model.noSpec && model.car == nil)
        await model.choose(NewCar(catalogVariantID: 999_999, year: 1990, make: "Yugo", model: "GV"))
        #expect(model.noSpec)
        await model.choose(NewCar(catalogVariantID: 1001, year: 2019, make: "Ford", model: "Mustang", trim: "GT"))
        #expect(!model.noSpec && model.car != nil)
    }

    @Test func benchScreensRender() async throws {
        let env = PreviewEnvironment.make()
        let empty = BenchModel(env: env)
        empty.noSpec = true
        let w0 = await render(BenchPicker(model: empty) { _ in }, for: 0.3)
        #expect(shows("The catalog has no power figure for that car", in: w0))

        let model = BenchModel(env: env)
        await model.choose(NewCar(catalogVariantID: 1003, year: 2020, make: "Toyota", model: "GR Supra", trim: "3.0"))
        if let first = model.available.first { model.toggle(first) }
        #expect(model.car != nil)
        await render(BenchPicker(model: model) { _ in }, for: 0.3)
        await render(BenchPicker(env: env) { _ in }, for: 0.2)
    }
}
