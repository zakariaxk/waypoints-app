import Core
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VehicleCatalog

/// The fixture catalog with a scripted VIN decoder (the real one calls vPIC).
struct ScriptedVINCatalog: VehicleCatalogService {
    let base: SQLiteCatalog
    let decode: @Sendable (String) async throws -> VINDecode

    func search(_ query: String, limit: Int) async throws -> [CatalogVariant] { try await base.search(query, limit: limit) }
    func popularMakes() async throws -> [CatalogMake] { try await base.popularMakes() }
    func makes() async throws -> [CatalogMake] { try await base.makes() }
    func models(of make: Int64) async throws -> [CatalogModel] { try await base.models(of: make) }
    func years(of model: Int64) async throws -> [Int] { try await base.years(of: model) }
    func variants(of model: Int64, year: Int) async throws -> [CatalogVariant] { try await base.variants(of: model, year: year) }
    func variant(_ id: Int64) async throws -> CatalogVariant? { try await base.variant(id) }
    func decodeVIN(_ vin: String) async throws -> VINDecode { try await decode(vin) }
}

/// Records what the picker hands back.
@MainActor final class Picks {
    var all: [PickedVehicle] = []
    var last: PickedVehicle? { all.last }
}

@MainActor
private func picker(_ mode: PickerMode = .full, garage: (any GarageRepository)? = nil,
                    vin: @escaping @Sendable (String) async throws -> VINDecode = { _ in VINDecode() }) async throws
    -> (VehiclePickerModel, Picks) {
    let picks = Picks()
    let catalog = ScriptedVINCatalog(base: SQLiteCatalog(url: try fixture()), decode: vin)
    let model = VehiclePickerModel(catalog: catalog, garage: garage, mode: mode) { picks.all.append($0) }
    await model.load()
    return (model, picks)
}

/// Runs the main run loop; sync so async tests may call it.
@MainActor func pump(_ seconds: Double) { RunLoop.main.run(until: .now.addingTimeInterval(seconds)) }

@MainActor
private func render(_ model: VehiclePickerModel, seconds: Double = 0.3) async -> UIWindow {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
    let host = UIHostingController(rootView: NavigationStack { VehiclePicker(model: model) }.environment(\.colorScheme, .dark))
    window.rootViewController = host
    window.isHidden = false
    host.view.layoutIfNeeded()
    let end = Date.now.addingTimeInterval(seconds)
    while Date.now < end {
        pump(0.02)
        await Task.yield()
    }
    host.view.layoutIfNeeded()
    return window
}

@MainActor @Suite struct VehiclePickerModelTests {
    let ford = CatalogMake(id: 1, name: "Ford")
    let mustang = CatalogModel(id: 10, makeID: 1, name: "Mustang", yearFrom: 2018, yearTo: 2024)

    @Test func fullFlowMakeModelYearTrimColor() async throws {
        let (m, picks) = try await picker()
        #expect(m.popular.map(\.name) == ["Ford", "Chevrolet"])
        #expect(m.allMakes.count == 4)
        #expect(m.step == .make)
        await m.pickMake(ford)
        #expect(m.step == .model && m.models.map(\.name) == ["Mustang", "F-150"])
        await m.pickModel(mustang)
        #expect(m.step == .year && m.years == [2024, 2019] && m.yearOptions == [2024, 2019])
        await m.pickYear(2019)
        #expect(m.step == .trim)
        #expect(m.variants.map(\.id) == [101, 100, 103])
        m.variant = m.variants[1]
        #expect(m.step == .color && m.trimName == "GT")
        m.pickFamily(.blue)
        #expect(m.paint == Color(paintHex: PaintFamily.blue.hex))
        m.paintName = "Velocity Blue"
        m.finish()
        #expect(picks.last == .car(NewCar(catalogVariantID: 100, year: 2019, make: "Ford", model: "Mustang", trim: "GT",
                                           colorFamily: "blue", colorHex: "#2B6CD1", paintName: "Velocity Blue")))
    }

    @Test func singleVariantYearPicksTheTrim() async throws {
        let (m, _) = try await picker()
        await m.pickMake(ford)
        await m.pickModel(mustang)
        await m.pickYear(2024)
        #expect(m.variant?.id == 102 && m.step == .color)
    }

    @Test func noVariantsGoesToManualTrimAndCustomColour() async throws {
        let (m, picks) = try await picker()
        await m.pickMake(ford)
        // A model with no variants offers its whole year span.
        await m.pickModel(CatalogModel(id: 99, makeID: 1, name: "Ghost", yearFrom: 2000, yearTo: 2002))
        #expect(m.years == [2002, 2001, 2000])
        await m.pickYear(2001)
        #expect(m.manualTrim == VehiclePickerModel.ManualTrim() && m.step == .color && m.trimName == nil)
        m.useCustom = true
        m.customColor = Color(.sRGB, red: 1, green: 0, blue: 0)
        #expect(m.paint == m.customColor)
        m.finish()
        #expect(picks.last == .car(NewCar(year: 2001, make: "Ford", model: "Ghost", colorHex: "#FF0000")))
    }

    @Test func reversedYearSpanOffersNothing() async throws {
        let (m, _) = try await picker()
        await m.pickMake(ford)
        await m.pickModel(CatalogModel(id: 98, makeID: 1, name: "Odd", yearFrom: 2005, yearTo: 2000))
        #expect(m.years.isEmpty)
    }

    @Test func typedTrimAtTheTrimStep() async throws {
        let (m, picks) = try await picker()
        await m.pickMake(ford)
        await m.pickModel(mustang)
        await m.pickYear(2019)
        m.showManual = true
        m.draftTrim.trim = "Mach 1"
        m.manualTrim = m.draftTrim
        #expect(m.trimName == "Mach 1")
        m.pickFamily(.red)
        m.finish()
        #expect(picks.last == .car(NewCar(year: 2019, make: "Ford", model: "Mustang", trim: "Mach 1", colorFamily: "red",
                                           colorHex: "#B11226")))
    }

    @Test func clearRewindsEveryLaterAnswer() async throws {
        let (m, _) = try await picker()
        await m.pickMake(ford)
        await m.pickModel(mustang)
        await m.pickYear(2024)
        m.pickFamily(.black)
        m.showManual = true
        m.unlistedAt = .model
        m.clear(from: .year)
        #expect(m.make == ford && m.model == mustang && m.year == nil && m.variant == nil && m.family == nil)
        #expect(!m.showManual && m.unlistedAt == nil && m.step == .year)
        m.clear(from: .make)
        #expect(m.make == nil && m.model == nil && m.step == .make)
        m.pickFamily(.gold)
        m.clear(from: .color)
        #expect(m.family == nil)
    }

    @Test func pickYearWithoutAModelDoesNothing() async throws {
        let (m, picks) = try await picker()
        await m.pickYear(2019)
        m.pickAnyYear()
        m.finish()
        #expect(picks.all.isEmpty && m.year == nil && m.tick == 0)
    }

    @Test func modelOnlyModeReturnsAtTheYear() async throws {
        let (m, picks) = try await picker(.modelOnly)
        await m.pickMake(ford)
        await m.pickModel(mustang)
        #expect(m.step == .year)
        await m.pickYear(2019)
        #expect(picks.last == .model(make: "Ford", model: "Mustang", modelID: 10, year: 2019))
        m.pickAnyYear()
        #expect(picks.last == .model(make: "Ford", model: "Mustang", modelID: 10, year: nil))
    }

    @Test func rangeModeAsksFromThenTo() async throws {
        let (m, picks) = try await picker(.range)
        await m.pickMake(ford)
        await m.pickModel(mustang)
        await m.pickYear(2019)
        #expect(m.step == .yearTo && m.yearOptions == [2024, 2019])
        m.years = [2024, 2019, 2018]
        #expect(m.yearOptions == [2024, 2019])  // never below "From"
        await m.pickYear(2024)
        #expect(m.yearTo == 2024)
        #expect(picks.last == .fitment(Fitment(make: "Ford", model: "Mustang", yearFrom: 2019, yearTo: 2024)))
    }

    @Test func unlistedCarAtTheMakeStep() async throws {
        let (m, _) = try await picker()
        m.openUnlisted(at: .make)
        #expect(m.unlistedAt == .make && !m.draftReady(at: .make))
        m.draftCar = .init(make: " Datsun ", model: "240Z", year: "1972", trim: " HLS ")
        #expect(m.draftReady(at: .make))
        m.useUnlisted(at: .make)
        #expect(m.make == CatalogMake(id: -1, name: "Datsun") && m.model?.name == "240Z" && m.year == 1972)
        #expect(m.manualTrim?.trim == "HLS" && m.step == .color && m.unlistedAt == nil && m.models.isEmpty)
    }

    @Test func unlistedNeedsAPlausibleYearInFullMode() async throws {
        let (m, _) = try await picker()
        await m.pickMake(ford)
        m.openUnlisted(at: .model)
        m.draftCar.model = "Probe"
        for bad in ["", "19", "1885", "3000", "abc"] {
            m.draftCar.year = bad
            #expect(!m.draftReady(at: .model), "year \(bad)")
        }
        m.useUnlisted(at: .model)  // not ready: nothing changes
        #expect(m.model == nil)
        m.draftCar.year = "1993"
        m.useUnlisted(at: .model)
        #expect(m.make == ford && m.model?.makeID == 1 && m.year == 1993 && m.manualTrim?.trim == "")
    }

    @Test func unlistedInModelOnlyAndRangeModes() async throws {
        let (spots, spotPicks) = try await picker(.modelOnly)
        spots.openUnlisted(at: .make)
        spots.draftCar = .init(make: "Lancia", model: "Delta", year: "")
        #expect(spots.draftReady(at: .make))
        spots.useUnlisted(at: .make)
        #expect(spotPicks.last == .model(make: "Lancia", model: "Delta", modelID: 0, year: nil))
        spots.draftCar.year = "19"  // half typed is refused
        #expect(!spots.draftReady(at: .make))

        let (fits, fitPicks) = try await picker(.range)
        fits.openUnlisted(at: .make)
        fits.draftCar = .init(make: "Lancia", model: "Delta", year: "1990")
        fits.useUnlisted(at: .make)
        #expect(fitPicks.last == .fitment(Fitment(make: "Lancia", model: "Delta", yearFrom: 1990, yearTo: 1990)))
    }

    @Test func searchDebouncesAndJumps() async throws {
        let (m, _) = try await picker()
        await m.runSearch(debounce: .zero)
        #expect(m.results.isEmpty)
        m.query = "2019 mustang gt"
        await m.runSearch(debounce: .zero)
        #expect(m.results.map(\.id) == [100])
        await m.jump(to: m.results[0])
        #expect(m.query.isEmpty && m.make == ford && m.year == 2019 && m.variant?.id == 100 && m.step == .color)
        #expect(m.models.map(\.name) == ["Mustang", "F-150"] && m.years == [2024, 2019] && m.variants.count == 3)
        m.query = "zzz"
        await m.runSearch(debounce: .zero)
        #expect(m.results.isEmpty)
    }

    @Test func jumpInOtherModes() async throws {
        let (spots, picks) = try await picker(.modelOnly)
        let gt = try #require(try await SQLiteCatalog(url: try fixture()).variant(100))
        await spots.jump(to: gt)
        #expect(picks.last == .model(make: "Ford", model: "Mustang", modelID: 10, year: 2019))
        let (fits, _) = try await picker(.range)
        await fits.jump(to: gt)
        #expect(fits.step == .yearTo && fits.variant == nil && fits.variants == [gt])
        // A make missing from the list keeps the result's name with no id.
        fits.allMakes = []
        await fits.jump(to: gt)
        #expect(fits.make == CatalogMake(id: -1, name: "Ford") && fits.models.isEmpty)
    }

    @Test func vinPicksTheDecodedTrim() async throws {
        let (m, _) = try await picker { _ in VINDecode(year: 2019, make: "Ford", model: "Mustang", trim: "bullitt", variantID: 100) }
        m.showVIN = true
        m.vin = "1FA6P8CF5L5100001"
        await m.lookUpVIN()
        #expect(m.variant?.id == 103 && m.variants.count == 3 && !m.showVIN && m.vinError == nil && !m.vinLoading)
    }

    @Test func vinWithAnUnknownTrimAsksForIt() async throws {
        let (m, _) = try await picker { _ in VINDecode(year: 2019, make: "Ford", model: "Mustang", trim: "Shelby", variantID: 100) }
        await m.lookUpVIN()
        #expect(m.variant == nil && m.step == .trim)
    }

    @Test func vinWithOnlyAMakeStartsAtTheModel() async throws {
        let (m, _) = try await picker { _ in VINDecode(make: "FORD") }
        m.showVIN = true
        await m.lookUpVIN()
        #expect(m.make == ford && m.step == .model && m.models.count == 2 && !m.showVIN)
    }

    @Test(arguments: [
        (VINDecode(make: "Yugo"), "That VIN isn't in the catalog. Pick the car by hand."),
        (VINDecode(variantID: 12345), "That VIN isn't in the catalog. Pick the car by hand."),
    ])
    func vinNotInTheCatalog(_ decode: VINDecode, _ message: String) async throws {
        let (m, _) = try await picker { _ in decode }
        m.showVIN = true
        await m.lookUpVIN()
        #expect(m.vinError == message && m.showVIN)
    }

    @Test func vinErrors() async throws {
        let (offline, _) = try await picker { _ in throw WaypointsError.offline }
        await offline.lookUpVIN()
        #expect(offline.vinError == "VIN lookup needs a connection.")
        let (bad, _) = try await picker { _ in throw WaypointsError.invalid("vin") }
        await bad.lookUpVIN()
        #expect(bad.vinError == "That VIN didn't decode. Check the 17 characters.")
    }

    @Test func paintSuggestionsComeFromTheGarage() async throws {
        let store = PreviewStore()
        let (m, _) = try await picker(garage: store)
        await m.loadPaintSuggestions()
        #expect(m.paintSuggestions.isEmpty)  // no make yet
        await m.pickMake(ford)
        await m.loadPaintSuggestions()
        #expect(m.paintSuggestions == (try await store.paintNames(forMake: "Ford")))
        let (bare, _) = try await picker()
        await bare.pickMake(ford)
        await bare.loadPaintSuggestions()
        #expect(bare.paintSuggestions.isEmpty)
        #expect(bare.paint == .dust)
    }
}

/// Every step and state renders.
@MainActor @Suite struct VehiclePickerRenderTests {
    @Test func publicInitRendersAndLoads() async throws {
        let picker = VehiclePicker(catalog: SQLiteCatalog(url: try fixture()), garage: PreviewStore(), mode: .full) { _ in }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = UIHostingController(rootView: NavigationStack { picker })
        window.isHidden = false
        window.rootViewController?.view.layoutIfNeeded()
        pump(0.3)
        #expect(window.rootViewController?.view.bounds.width == 393)
    }

    @Test func everyStepRenders() async throws {
        let (m, _) = try await picker()
        _ = await render(m)  // make step, popular + all
        m.openUnlisted(at: .make)
        _ = await render(m)
        await m.pickMake(CatalogMake(id: 1, name: "Ford"))
        m.models.append(CatalogModel(id: 50, makeID: 1, name: "Model T", yearFrom: 1908, yearTo: 1927))
        _ = await render(m)  // model step with an "Older models" section
        m.openUnlisted(at: .model)
        _ = await render(m)
        await m.pickModel(CatalogModel(id: 10, makeID: 1, name: "Mustang", yearFrom: 2018, yearTo: 2024))
        _ = await render(m)  // year
        await m.pickYear(2019)
        _ = await render(m)  // trim
        m.showManual = true
        _ = await render(m)
        m.variant = m.variants.first
        m.paintSuggestions = ["Grabber Blue", "Race Red"]
        m.paintName = "Race Red"
        m.pickFamily(.teal)
        let window = await render(m)  // colour, with suggestions and the breadcrumb
        #expect(window.rootViewController != nil)
        m.query = "mustang"
        await m.runSearch(debounce: .zero)
        _ = await render(m)  // search results
        m.query = "zzz"
        m.results = []
        _ = await render(m)  // nothing found
        m.query = ""
        m.showVIN = true
        m.vinError = "That VIN didn't decode. Check the 17 characters."
        _ = await render(m, seconds: 0.6)  // VIN sheet
    }

    @Test func otherModesRender() async throws {
        let (spots, _) = try await picker(.modelOnly)
        await spots.pickMake(CatalogMake(id: 1, name: "Ford"))
        await spots.pickModel(CatalogModel(id: 10, makeID: 1, name: "Mustang", yearFrom: 2018, yearTo: 2024))
        _ = await render(spots)  // year with "Any year"
        let (fits, _) = try await picker(.range)
        await fits.pickMake(CatalogMake(id: 1, name: "Ford"))
        await fits.pickModel(CatalogModel(id: 10, makeID: 1, name: "Mustang", yearFrom: 2018, yearTo: 2024))
        _ = await render(fits)  // From
        await fits.pickYear(2019)
        _ = await render(fits)  // To
        fits.yearTo = 2024
        _ = await render(fits)  // breadcrumb "to 2024"
        #expect(fits.step == .yearTo)
    }
}
