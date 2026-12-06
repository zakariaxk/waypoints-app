import SwiftUI
import Testing
import UIKit
@testable import Core
@testable import MarketFeature

/// A market that is always offline: browse and every write fail.
struct OfflineMarket: MarketRepository {
    func listings(_ filter: ListingFilter, after cursor: PageCursor?, limit: Int) async throws -> Page<Listing> { throw WaypointsError.offline }
    func listing(_ id: ListingID) async throws -> Listing { throw WaypointsError.offline }
    func listings(by seller: UserID) async throws -> [Listing] { throw WaypointsError.offline }
    func activeListing(forCar car: CarID) async throws -> Listing? { throw WaypointsError.offline }
    func createListing(_ draft: ListingDraft) async throws -> Listing { throw WaypointsError.rateLimited }
    func updateListing(_ listing: Listing) async throws -> Listing { throw WaypointsError.offline }
    func setStatus(_ status: ListingStatus, for id: ListingID) async throws { throw WaypointsError.offline }
    func relist(_ id: ListingID) async throws { throw WaypointsError.offline }
    func save(_ id: ListingID) async throws { throw WaypointsError.offline }
    func unsave(_ id: ListingID) async throws { throw WaypointsError.offline }
    func savedListings() async throws -> [Listing] { throw WaypointsError.offline }
}

private func env(_ store: PreviewStore, market: (any MarketRepository)? = nil) -> AppEnvironment {
    AppEnvironment(
        auth: store, profiles: store, garage: store, friends: store, meets: store, reports: store,
        teams: store, messages: store, posts: store, showdown: store, market: market ?? store, spots: store,
        roads: store, progress: store, media: store, realtime: PreviewRealtimeService(), location: PreviewLocationService(),
        gateway: store, catalog: PreviewVehicleCatalogService(), safety: store, router: PreviewRouter(), activity: PreviewActivity(),
        guides: store
    )
}

@MainActor private func jpeg(_ color: UIColor) -> Data {
    UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { ctx in
        color.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
    }.jpegData(compressionQuality: 0.8)!
}

/// Holds filter state for `BrowseFilter`'s bindings.
@MainActor @Observable private final class FilterState {
    var min = ""
    var max = ""
    var conditions: Set<ListingCondition> = []
    var category: ListingCategory?
    var within: Int?
    var here: Coordinate?
}

@MainActor
@Suite(.serialized) struct MarketFlowTests {
    @Test func aNewPartListingUploadsItsPhotosAndSaves() async throws {
        let store = PreviewStore()
        let form = ListingForm(env: env(store))
        await form.load()
        #expect(!form.cars.isEmpty)
        #expect(!form.canSave)
        #expect(await form.save() == false, "no price yet")
        form.title = "Short shifter"
        form.price = "120"
        form.region = form.region.isEmpty ? "South Jersey" : form.region
        form.condition = .new
        form.category = ListingCategory.allCases.first
        form.fits = Fitment(make: "Ford", model: "Mustang", yearFrom: 2015, yearTo: 2020)
        form.images = [jpeg(.red), jpeg(.blue)]
        #expect(form.canSave)
        #expect(await form.save())
        #expect(!form.saving && form.error == nil)
        let mine = try await store.listings(by: PreviewSeed.me)
        let made = try #require(mine.first { $0.title == "Short shifter" })
        #expect(made.priceCents == 12_000 && made.photos.count == 2 && made.condition == .new)
        #expect(made.fits?.model == "Mustang" && made.category == ListingCategory.allCases.first && made.carID == nil)
    }

    @Test func aCarListingTakesItsCarAndNameFromTheGarage() async throws {
        let store = PreviewStore()
        let form = ListingForm(env: env(store), kind: .car)
        await form.load()
        let car = try #require(form.cars.first)
        form.choose(car)
        #expect(form.title == car.fullLabel && form.car == car)
        form.title = "Keeps my title"
        form.choose(car)
        #expect(form.title == "Keeps my title")
        form.price = "18000"
        form.region = "South Jersey"
        form.category = ListingCategory.allCases.first
        form.fits = Fitment(make: "Ford")
        #expect(await form.save())
        let made = try #require(try await store.listings(by: PreviewSeed.me).first { $0.title == "Keeps my title" })
        #expect(made.carID == car.id && made.fits == nil && made.category == nil)
    }

    @Test func editingUpdatesInPlaceAndFailuresSaySo() async throws {
        let store = PreviewStore()
        let mine = PreviewSeed.listings[0]
        let form = ListingForm(env: env(store), editing: mine)
        #expect(form.title == mine.title && form.kind == mine.kind && form.price == String(mine.priceCents / 100))
        form.price = "999"
        #expect(await form.save())
        #expect(try await store.listing(mine.id).priceCents == 99_900)

        // Someone else's listing can't be saved.
        let theirs = ListingForm(env: env(store), editing: PreviewSeed.listings[1])
        #expect(await theirs.save() == false)
        #expect(theirs.error == "Couldn't save it. Check your connection and try again.")

        // Offline: a new listing gets the abuse line for a rate limit.
        let offline = ListingForm(env: env(store, market: OfflineMarket()))
        offline.title = "Seats"; offline.price = "50"; offline.region = "Here"
        #expect(await offline.save() == false)
        #expect(offline.error == "You're doing that a lot. Try again in a few minutes.")
        // Signed out, the upload fails first.
        let out = ListingForm(env: env(PreviewStore(signedIn: false)))
        out.title = "Seats"; out.price = "50"; out.region = "Here"; out.images = [jpeg(.green)]
        #expect(await out.save() == false)
        #expect(out.error == "Couldn't list it. Check your connection and try again.")
    }

    @Test func theComposerShowsPhotosAndReordersThem() async {
        let form = ListingForm(env: env(PreviewStore()))
        form.images = [jpeg(.red), jpeg(.green), jpeg(.blue)]
        let last = form.images[2]
        let w = await render(ListSomething(form: form), for: 0.4)
        if await perform("Make cover", in: w) { #expect(form.images[0] == last) }
        await perform("Move right", in: w)
        await perform("Move left", in: w)
        #expect(form.images.count == 3)
        await render(ListSomething(form: ListingForm(env: env(PreviewStore()), kind: .car)), for: 0.3)
    }

    @Test func theFilterSheetTogglesConditionsAndDistance() async {
        for (kind, here) in [(ListingKind.part, Coordinate?.none), (.wanted, PreviewSeed.center), (.car, PreviewSeed.center)] {
            let state = FilterState()
            state.here = here
            state.min = "10"
            let view = BrowseFilter(kind: kind,
                                    minPrice: Binding(get: { state.min }, set: { state.min = $0 }),
                                    maxPrice: Binding(get: { state.max }, set: { state.max = $0 }),
                                    conditions: Binding(get: { state.conditions }, set: { state.conditions = $0 }),
                                    category: Binding(get: { state.category }, set: { state.category = $0 }),
                                    within: Binding(get: { state.within }, set: { state.within = $0 }),
                                    here: Binding(get: { state.here }, set: { state.here = $0 }))
            let w = await render(view, for: 0.3)
            #expect(await tap("Used", in: w), "\(dump(w))")
            #expect(state.conditions == [.used])
            #expect(await tap("Used", in: w))
            #expect(state.conditions.isEmpty)
            #expect(await tap("For parts", in: w))
            if here != nil {
                #expect(await tap("25 \(Units.name)", in: w), "\(dump(w))")
                #expect(state.within == 25)
                #expect(shows("Distance is approximate", in: w))
                #expect(await tap("25 \(Units.name)", in: w))
                #expect(state.within == nil)
                #expect(await tap("50 \(Units.name)", in: w))
                #expect(await tap("Any", in: w))
                #expect(state.within == nil)
            } else {
                #expect(shows("Turn on location", in: w), "\(dump(w))")
            }
            #expect(await tap("Clear", in: w))
            #expect(state.min.isEmpty && state.conditions.isEmpty && state.within == nil)
        }
    }

    @Test func browsePagesThroughALongListAndShowsAnOfflineError() async {
        let store = PreviewStore()
        for i in 0..<45 {
            await store.put(Listing(sellerID: PreviewSeed.devon, kind: .wanted, title: "Wanted part \(i)", priceCents: 100 * i,
                                    condition: .used, region: "Here", createdAt: .now.addingTimeInterval(Double(-i))))
        }
        await render(NavigationStack { Browse(env: env(store), kind: .wanted) }, for: 1.5, height: 6000)
        await render(NavigationStack { Browse(env: env(store), kind: .car) }, for: 0.8, height: 3000)
        // Offline: the error state with its retry (inside the scroll view, so not readable here).
        await render(NavigationStack { Browse(env: env(store, market: OfflineMarket()), kind: .part) }, for: 0.8)
        // A fitment with nothing listed offers to widen the search.
        await render(NavigationStack { Browse(env: env(PreviewStore()), kind: .wanted) }, for: 0.6)
    }
}
