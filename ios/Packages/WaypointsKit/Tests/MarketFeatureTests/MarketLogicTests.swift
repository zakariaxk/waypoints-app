import Foundation
import Testing
@testable import Core
@testable import MarketFeature

@Suite struct DollarsTests {
    @Test(arguments: [("0", 0), ("1", 100), ("250", 25_000), (" 42 ", 4_200), ("99999999", 9_999_999_900)])
    func wholeDollarsBecomeCents(text: String, cents: Int) {
        #expect(Dollars.cents(text) == cents)
    }

    @Test(arguments: ["", " ", "abc", "12.50", "-1", "100000000", "999999999999999999999", "1e5", "$5"])
    func anythingElseIsNil(text: String) {
        #expect(Dollars.cents(text) == nil)
    }
}

@Suite struct UnitsTests {
    @Test func distancesConvertByLocale() {
        #expect(Units.meters(5, metric: true) == 5_000)
        #expect(Units.meters(5, metric: false) == 8_047)
        #expect(Units.meters(100, metric: false) == 160_934)
        #expect(Units.choices == [5, 25, 50, 100])
    }
}

@Suite struct CoarseTests {
    @Test func roundsToATenthOfADegree() {
        let c = Coarse.round(Coordinate(latitude: 39.9387, longitude: -75.0230))
        #expect(c.latitude == 39.9 && c.longitude == -75.0)
        let up = Coarse.round(Coordinate(latitude: 39.96, longitude: -75.05))
        #expect(abs(up.latitude - 40.0) < 1e-9 && abs(up.longitude - -75.1) < 1e-9)
    }
}

@Suite struct BrowseFilterTests {
    let car = PreviewSeed.cars[0]

    @Test func partsFitTheChosenCarAndKeepTheirCategory() {
        let f = ListingFilter.browse(kind: .part, query: "  coilovers ", fitsCar: car, within: nil, here: nil, category: .suspension,
                                     minPrice: "100", maxPrice: "900", conditions: [.used])
        #expect(f.kind == .part)
        #expect(f.query == "coilovers")
        #expect(f.fits == Fitment(make: car.make, model: car.model, yearFrom: car.year, yearTo: car.year))
        #expect(f.category == .suspension)
        #expect(f.minPriceCents == 10_000 && f.maxPriceCents == 90_000)
        #expect(f.conditions == [.used])
        #expect(f.near == nil && f.radiusMeters == nil)
    }

    @Test func carsIgnoreFitmentAndCategory() {
        let f = ListingFilter.browse(kind: .car, query: "", fitsCar: car, within: nil, here: nil, category: .exhaust,
                                     minPrice: "", maxPrice: "", conditions: [])
        #expect(f.query == nil && f.fits == nil && f.category == nil)
        #expect(f.minPriceCents == nil && f.maxPriceCents == nil)
    }

    @Test func distanceNeedsBothAChipAndAPosition() {
        let here = Coordinate(latitude: 39.9, longitude: -75.0)
        let both = ListingFilter.browse(kind: .wanted, query: "", fitsCar: nil, within: 25, here: here, category: nil,
                                        minPrice: "", maxPrice: "", conditions: [], metric: true)
        #expect(both.near == here && both.radiusMeters == 25_000)
        let noChip = ListingFilter.browse(kind: .wanted, query: "", fitsCar: nil, within: nil, here: here, category: nil,
                                          minPrice: "", maxPrice: "", conditions: [])
        #expect(noChip.near == nil && noChip.radiusMeters == nil)
        let noPosition = ListingFilter.browse(kind: .wanted, query: "", fitsCar: nil, within: 25, here: nil, category: nil,
                                              minPrice: "", maxPrice: "", conditions: [])
        #expect(noPosition.near == nil && noPosition.radiusMeters == nil)
    }

    @Test func aHugePriceIsIgnoredNotACrash() {
        let f = ListingFilter.browse(kind: .part, query: "", fitsCar: nil, within: nil, here: nil, category: nil,
                                     minPrice: "99999999999999999999", maxPrice: "92233720368547758", conditions: [])
        #expect(f.minPriceCents == nil && f.maxPriceCents == nil)
    }
}

@Suite struct ListingCopyTests {
    func listing(kind: ListingKind = .part, status: ListingStatus = .active, seller: UserID = PreviewSeed.devon,
                 updated: Date? = .now) -> Listing {
        Listing(sellerID: seller, kind: kind, title: "Tein Flex Z coilovers", priceCents: 65_000, condition: .used,
                region: "Cherry Hill", status: status, updatedAt: updated)
    }

    @Test func fitmentLabel() {
        #expect(Fitment(make: "Honda", model: "Civic", yearFrom: 1996, yearTo: 2000).label == "Honda Civic 1996–2000")
        #expect(Fitment(make: "Honda", model: "Civic", yearFrom: 1999, yearTo: 1999).label == "Honda Civic 1999")
        #expect(Fitment(make: "Honda", model: nil, yearFrom: 1999).label == "Honda 1999")
        #expect(Fitment(make: "Honda", model: "", yearTo: 2000).label == "Honda –2000")
        #expect(Fitment(make: "Mazda").label == "Mazda")
    }

    @Test func openerAndOffer() {
        #expect(listing().opener == "Is this still available?")
        #expect(listing(kind: .wanted).opener == "I have one.")
        #expect(listing().offer == "Would you take $650 for Tein Flex Z coilovers?")
    }

    @Test func offersOnlyOnSomeoneElsesLivePartOrCar() {
        let me = PreviewSeed.me
        #expect(listing().offersOffer(to: me))
        #expect(listing(kind: .car).offersOffer(to: me))
        #expect(listing().offersOffer(to: nil))
        #expect(listing(seller: me).offersOffer(to: me) == false)
        #expect(listing(kind: .wanted).offersOffer(to: me) == false)
        #expect(listing(status: .sold).offersOffer(to: me) == false)
        #expect(listing(status: .pending).offersOffer(to: me) == false)
        let stale = Date.now.addingTimeInterval(-Listing.expiresAfter - 60)
        #expect(listing(updated: stale).offersOffer(to: me) == false)
    }

    @Test func statusWords() {
        #expect(listing().statusText == "Active")
        #expect(listing(status: .pending).statusText == "Pending")
        #expect(listing(status: .sold).statusText == "Sold")
        #expect(listing(kind: .wanted, status: .sold).statusText == "Found")
        #expect(listing(status: .removed).statusText == "Removed")
        #expect(listing(updated: .now.addingTimeInterval(-Listing.expiresAfter - 60)).statusText == "Expired")
        #expect(ListingCondition.allCases.map(\.text) == ["New", "Used", "For parts"])
    }

    @Test func newSinceMarksOnlyListingsAfterTheStamp() throws {
        let defaults = try #require(UserDefaults(suiteName: "market-tests-\(UUID())"))
        let l = listing()
        #expect(NewSince.isNew(l, since: nil) == false)
        #expect(NewSince.isNew(l, since: l.createdAt.addingTimeInterval(-1)))
        #expect(NewSince.isNew(l, since: l.createdAt) == false)
        #expect(NewSince.stamp(for: .part, in: defaults) == nil)
        NewSince.mark(l.createdAt, for: .part, in: defaults)
        #expect(NewSince.stamp(for: .part, in: defaults) == l.createdAt)
        #expect(NewSince.stamp(for: .car, in: defaults) == nil)
    }

    @Test func hidesListingAndSeller() {
        let l = listing()
        #expect(Set<ContentRef>().hides(l) == false)
        #expect(Set([ContentRef(kind: .listing, id: l.id.description)]).hides(l))
        #expect(Set([ContentRef.user(l.sellerID)]).hides(l))
        #expect(Set([ContentRef(kind: .post, id: l.id.description)]).hides(l) == false)
    }

    @Test func rateLimitGetsItsOwnLine() {
        #expect(message(for: WaypointsError.rateLimited, fallback: "x") == "You're doing that a lot. Try again in a few minutes.")
        #expect(message(for: WaypointsError.offline, fallback: "x") == "x")
        #expect(message(for: CancellationError(), fallback: "x") == "x")
    }
}
