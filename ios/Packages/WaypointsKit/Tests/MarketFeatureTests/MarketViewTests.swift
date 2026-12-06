import SwiftUI
import Testing
@testable import Core
@testable import MarketFeature

extension PreviewStore {
    func put(_ l: Listing) { listings[l.id] = l }
}

@MainActor
@Suite(.serialized) struct MarketViewTests {
    let seed = PreviewSeed.listings

    @Test func everyRegisteredScreenRenders() async {
        let env = PreviewEnvironment.make()
        let registry = FeatureRegistry()
        MarketFeature.register(in: registry, env: env)
        #expect(registry.availableTabs == [.market])
        #expect(registry.presentation(for: .listing(seed[0].id)) == .push(tab: .market))
        #expect(registry.routes[.listing]?.view(.settings) == nil)
        let n = await renderRegistered(registry, routes: seed.map { .listing($0.id) }, seconds: 0.5)
        #expect(n == 1 + 5 + seed.count)
    }

    @Test func browseRendersEachKindSignedInAndOut() async {
        for env in [PreviewEnvironment.make(), PreviewEnvironment.make(signedIn: false)] {
            for kind in [ListingKind.part, .car, .wanted] {
                await render(NavigationStack { Browse(env: env, kind: kind) }, for: 0.6)
            }
        }
    }

    @Test func listingScreenCoversOwnSoldExpiredAndReported() async throws {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        let mine = seed[0]
        // Own and live: Mark as sold / Edit.
        await render(NavigationStack { ListingScreen(env: env, id: mine.id) }, for: 0.4)
        // Own and expired: Relist.
        var expired = mine
        expired.updatedAt = .now.addingTimeInterval(-Listing.expiresAfter - 60)
        await store.put(expired)
        await render(NavigationStack { ListingScreen(env: env, id: mine.id) }, for: 0.4)
        // Someone else's, sold and saved.
        var sold = seed[1]
        sold.status = .sold
        await store.put(sold)
        await render(NavigationStack { ListingScreen(env: env, id: sold.id) }, for: 0.4)
        try await env.market.save(seed[3].id)
        await render(NavigationStack { ListingScreen(env: env, id: seed[3].id) }, for: 0.4)
        // A sold wanted ad reads "Found".
        var found = seed[5]
        found.status = .sold
        await store.put(found)
        await render(NavigationStack { ListingScreen(env: env, id: found.id) }, for: 0.4)
        // Reported: it is gone for the reporter.
        try await env.safety.report(ContentRef(kind: .listing, id: seed[4].id.description), reason: .spam, note: nil)
        await render(NavigationStack { ListingScreen(env: env, id: seed[4].id) }, for: 0.4)
        // Missing.
        await render(NavigationStack { ListingScreen(env: env, id: ListingID()) }, for: 0.4)
    }

    @Test func yoursRendersBothTabsAndTheEmptyState() async throws {
        let env = PreviewEnvironment.make()
        try await env.market.save(seed[1].id)
        await render(NavigationStack { Yours(env: env) }, for: 0.4)
        await render(NavigationStack { Yours(env: PreviewEnvironment.make(signedIn: false)) }, for: 0.4)
    }

    @Test func composerRendersNewAndEditing() async {
        let env = PreviewEnvironment.make()
        for kind in [ListingKind.part, .car, .wanted] { await render(ListSomething(env: env, initialKind: kind), for: 0.3) }
        for l in [seed[0], seed[2], seed[5]] { await render(ListSomething(env: env, editing: l), for: 0.3) }
        var selection: ListingCategory? = .brakes
        await render(CategoryPicker(selection: Binding(get: { selection }, set: { selection = $0 }), noneTitle: "Any"), for: 0.05)
        #expect(ListingCategory.allCases.count == 15)
    }
}

@Suite struct KeptCarTests {
    @Test func onlyACarListingKeepsItsCar() {
        let car = PreviewSeed.listings[2]          // a car listing tied to Lena's Miata
        let other = CarID()
        #expect(car.keptCar(as: .car, picked: nil) == car.carID)
        #expect(car.keptCar(as: .car, picked: other) == other)
        #expect(car.keptCar(as: .part, picked: nil) == nil)
        #expect(car.keptCar(as: .wanted, picked: other) == nil)
    }
}
