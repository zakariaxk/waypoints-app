import Core
import CoreLocation
import Foundation
import Testing
@testable import NavigationFeature

private let imperial = Locale.current.measurementSystem != .metric

@MainActor
@Suite struct RouteScoringTests {
    @Test func bestIsFewestHazardsWithinTwentyPercent() {
        // Route 2 has no hazards but is 25% slower: out. Route 1 wins on hazards.
        #expect(NavigationModel.bestIndex(times: [600, 700, 750], hazards: [3, 1, 0]) == 1)
        // Exactly 20% slower still counts.
        #expect(NavigationModel.bestIndex(times: [600, 720], hazards: [2, 0]) == 1)
        // Ties keep MapKit's order.
        #expect(NavigationModel.bestIndex(times: [600, 610], hazards: [1, 1]) == 0)
        #expect(NavigationModel.bestIndex(times: [], hazards: []) == 0)
        // A clear route 50% slower than the fastest is not a candidate.
        #expect(NavigationModel.bestIndex(times: [900, 600], hazards: [0, 4]) == 1)
    }

    @Test func clearanceLineCountsPerKindInStableOrder() {
        let me = UserID(), c = Coordinate(latitude: 39.9, longitude: -75)
        let hazards = [Report(authorID: me, kind: .steepEntrance, coordinate: c),
                       Report(authorID: me, kind: .speedBump, coordinate: c),
                       Report(authorID: me, kind: .speedBump, coordinate: c)]
        #expect(NavigationModel.clearanceLine(hazards) == "2 speed bumps, 1 steep entrance")
        #expect(NavigationModel.clearanceLine(hazards.reversed()) == "2 speed bumps, 1 steep entrance")
        #expect(NavigationModel.clearanceLine([]) == "")
    }

    @Test func minutesRoundAndNeverGoNegative() {
        #expect(NavigationModel.minutes(0) == 0)
        #expect(NavigationModel.minutes(29) == 0)
        #expect(NavigationModel.minutes(31) == 1)
        #expect(NavigationModel.minutes(14 * 60 + 40) == 15)
        #expect(NavigationModel.minutes(-120) == 0)
    }
}

@MainActor
@Suite struct GuidanceTextTests {
    @Test func screenDistancesRoundToRoadSteps() {
        if imperial {
            #expect(NavigationModel.distance(76.2) == "250 ft")         // 250 ft
            #expect(NavigationModel.distance(80) == "250 ft")           // 262 ft rounds to 50s
            #expect(NavigationModel.distance(1609.344) == "1 mi")
            #expect(NavigationModel.distance(2414) == "1.5 mi")
        } else {
            #expect(NavigationModel.distance(254) == "250 m")
            #expect(NavigationModel.distance(1500) == "1.5 km")
        }
    }

    @Test func voiceSaysFractionsOfAMile() {
        guard imperial else { return }
        #expect(NavigationModel.distance(402, spoken: true) == "a quarter of a mile")
        #expect(NavigationModel.distance(805, spoken: true) == "half a mile")
        #expect(NavigationModel.distance(1207, spoken: true) == "three quarters of a mile")
        #expect(NavigationModel.distance(1550, spoken: true) == "a mile")
        #expect(NavigationModel.distance(76.2, spoken: true) == "250 feet")
    }

    @Test func hazardStripLine() {
        let line = NavigationModel.hazardLine(.speedBump, imperial ? 76.2 : 254)
        #expect(line == (imperial ? "Speed bump in 250 ft" : "Speed bump in 250 m"))
        #expect(NavigationModel.hazardLine(.steepEntrance, 76.2).hasPrefix("Steep entrance in "))
    }

    @Test func kindNamesCoverClearanceKinds() {
        #expect(NavigationModel.kindName(.speedBump) == "Speed bump")
        #expect(NavigationModel.kindName(.pothole) == "Pothole")
        #expect(NavigationModel.kindName(.fuelE85) == "Hazard")
    }
}

@MainActor
@Suite struct NavigationModelTests {
    private let env = PreviewEnvironment.make()

    @Test func destinationNameFallsBack() {
        let c = Coordinate(latitude: 39.94, longitude: -75.02)
        #expect(NavigationModel(env: env, destination: c, name: nil).destinationName == "Destination")
        #expect(NavigationModel(env: env, destination: c, name: "").destinationName == "Destination")
        #expect(NavigationModel(env: env, destination: c, name: "Cherry Hill Mall").destinationName == "Cherry Hill Mall")
    }

    @Test func singleDestinationHasNoPathProgress() {
        let m = NavigationModel(env: env, destination: Coordinate(latitude: 39.94, longitude: -75.02), name: nil)
        #expect(m.pathProgress == nil)
        m.remaining = 500
        #expect(m.tripRemaining == 500)
    }

    @Test func pathModeCountsTheWholePath() {
        // A straight 5 km path north: legs every 400 m, so the trip left is path minus the
        // current leg's end plus what remains of it.
        let path = (0...50).map { Coordinate(latitude: 39.9 + Double($0) * 0.0009, longitude: -75.0) }
        let m = NavigationModel(env: env, destination: path.last!, name: "Loop", path: path)
        let total = zip(path, path.dropFirst()).map { $0.distance(to: $1) }.reduce(0, +)
        m.remaining = 0
        // At the start the first leg target is the path start, so nearly all of the path is left.
        #expect(abs(m.tripRemaining - total) < 1)
        #expect(m.pathProgress == 0)
    }

    @Test func carCyclesThroughTheGarage() {
        let m = NavigationModel(env: env, destination: Coordinate(latitude: 39.94, longitude: -75.02), name: nil)
        #expect(m.car == nil)
        #expect(m.clearance == .stock)
        m.cycleCar()
        #expect(m.carIndex == 0)
    }

    @Test func closestDedupesAndSortsByDistanceOffTheRoute() {
        let near = Coordinate(latitude: 39.9, longitude: -75.0)
        func c(_ name: String, _ dLat: Double) -> NavigationModel.Candidate {
            .init(name: name, at: CLLocationCoordinate2D(latitude: 39.9 + dLat, longitude: -75.0), near: near)
        }
        let found = [c("Sunoco", 0.01), c("Wawa", 0.002), c("Wawa", 0.002), c("", 0.0001), c("Exxon", 0.005), c("Shell", 0.02)]
        #expect(NavigationModel.closest(found, limit: 3).map(\.name) == ["Wawa", "Exxon", "Sunoco"])
        #expect(NavigationModel.closest([], limit: 4).isEmpty)
    }

    @Test func findStopsWithoutARouteDoesNothing() {
        let m = NavigationModel(env: env, destination: Coordinate(latitude: 39.94, longitude: -75.02), name: nil)
        m.findStops(.charging)
        #expect(m.stopKind == .charging)
        #expect(!m.stopsLoading && !m.stopsError && m.stops.isEmpty)
    }

    @Test func speedReadoutIsYourOwnInRoadUnits() {
        let m = NavigationModel(env: env, destination: Coordinate(latitude: 39.94, longitude: -75.02), name: nil)
        m.speed = 26.8224   // 60 mph, 96.6 km/h
        #expect(m.speedReadout.value == (imperial ? "60" : "97"))
    }

    @Test func stopKindsSearchTheRightCategories() {
        #expect(StopKind.fuel.categories == [.gasStation])
        #expect(StopKind.charging.categories == [.evCharger])
        #expect(StopKind.food.categories.contains(.restaurant))
    }
}
