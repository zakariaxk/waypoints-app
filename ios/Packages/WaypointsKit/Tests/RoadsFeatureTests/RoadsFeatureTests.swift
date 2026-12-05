import Core
import Foundation
import SwiftUI
import Testing
@testable import RoadsFeature

private let a = Coordinate(latitude: 39.90, longitude: -75.00)
private let b = Coordinate(latitude: 39.91, longitude: -75.00)
private let c = Coordinate(latitude: 39.92, longitude: -75.00)
private let d = Coordinate(latitude: 39.93, longitude: -75.00)

private func road(_ path: [Coordinate], _ name: String = "R") -> Road {
    Road(authorID: UserID(), name: name, path: path, lengthMeters: 1000)
}

private func drive(_ points: [Coordinate]) -> Drive { Drive(id: UUID().uuidString, startedAt: .now, points: points) }

@Suite struct LoopPolylineTests {
    @Test func encodesGooglesReferenceVector() {
        let path = [Coordinate(latitude: 38.5, longitude: -120.2), Coordinate(latitude: 40.7, longitude: -120.95),
                    Coordinate(latitude: 43.252, longitude: -126.453)]
        #expect(Polyline.encode(path) == "_p~iF~ps|U_ulLnnqC_mqNvxq`@")
    }

    @Test func joinedReversesARoadOnlyWhenThatConnectsIt() {
        // Second road recorded backwards (c→b): it is flipped to b→c.
        #expect(Polyline.joined([road([a, b]), road([c, b])]) == [a, b, b, c])
        // Already connected: kept as recorded.
        #expect(Polyline.joined([road([a, b]), road([b, c])]) == [a, b, b, c])
        // The first road keeps its saved direction; the next flips only when its far end is closer.
        #expect(Polyline.joined([road([b, a]), road([b, c])]) == [b, a, b, c])
        #expect(Polyline.joined([road([b, a]), road([c, a])]) == [b, a, a, c])
        // Empty roads are skipped without breaking the chain.
        #expect(Polyline.joined([road([a, b]), road([]), road([d, c])]) == [a, b, c, d])
        #expect(Polyline.joined([]).isEmpty)
    }

    @Test func pathThinsToTheCapAndKeepsTheEnd() {
        let long = (0..<10_001).map { Coordinate(latitude: 39 + Double($0) * 1e-5, longitude: -75) }
        let p = Polyline.path(of: [road(long)])
        #expect(p.count <= Polyline.maxPoints + 1)
        #expect(p.first == long.first)
        #expect(p.last == long.last)
        // Under the cap: untouched.
        #expect(Polyline.path(of: [road([a, b, c])]) == [a, b, c])
    }
}

@Suite struct DrivenGridTests {
    @Test func cellsFillGapsBetweenFarPoints() {
        // ~3.3 km north: every 280 m cell on the way is counted, not just the two ends.
        let cells = DrivenGrid.cells(along: [a, Coordinate(latitude: 39.93, longitude: -75.00)])
        #expect(cells.count >= 12)
        #expect(cells.contains(DrivenGrid.cell(a)))
        #expect(DrivenGrid.cells(along: []).isEmpty)
        #expect(DrivenGrid.cells(along: [a]) == [DrivenGrid.cell(a)])
    }

    @Test func cellCenterRoundTrips() {
        let cell = DrivenGrid.cell(a)
        #expect(DrivenGrid.cell(DrivenGrid.center(cell)) == cell)
        // Negative coordinates round down, not toward zero.
        #expect(DrivenGrid.cell(Coordinate(latitude: -0.001, longitude: -0.001)) == DrivenGrid.Cell(i: -1, j: -1))
    }

    @Test func regionContainsByCellCenter() {
        let cell = DrivenGrid.cell(a)
        let p = DrivenGrid.center(cell)
        let inside = MapRegion(minLatitude: p.latitude - 0.001, minLongitude: p.longitude - 0.001,
                               maxLatitude: p.latitude + 0.001, maxLongitude: p.longitude + 0.001)
        let outside = MapRegion(minLatitude: p.latitude + 0.001, minLongitude: p.longitude,
                                maxLatitude: p.latitude + 0.002, maxLongitude: p.longitude + 0.001)
        #expect(DrivenGrid.contains(inside, cell))
        #expect(!DrivenGrid.contains(outside, cell))
    }

    @Test func aDriveCountsOnceWithTwoPointsNearThePath() {
        let path = [a, b]
        let near = Coordinate(latitude: 39.9001, longitude: -75.0)        // ~11 m from a
        let far = Coordinate(latitude: 40.5, longitude: -75.0)
        #expect(DrivenGrid.timesDriven(path, in: [drive([near, b])]) == 1)
        // One point near is not a drive along it.
        #expect(DrivenGrid.timesDriven(path, in: [drive([near, far])]) == 0)
        // Many points near still count the drive once.
        #expect(DrivenGrid.timesDriven(path, in: [drive([a, near, b, b])]) == 1)
        #expect(DrivenGrid.timesDriven(path, in: [drive([a, b]), drive([b, a]), drive([far, far])]) == 2)
        #expect(DrivenGrid.timesDriven([], in: [drive([a, b])]) == 0)
        #expect(DrivenGrid.timesDriven(path, in: []) == 0)
    }

    @Test func longPathsAreSampledButStillMatch() {
        let long = (0..<5000).map { Coordinate(latitude: 39 + Double($0) * 1e-5, longitude: -75) }
        #expect(DrivenGrid.timesDriven(long, in: [drive([long[0], long[4999]])]) == 1)
    }
}

@Suite struct RoadFormatTests {
    private func friend(_ name: String) -> Friend {
        Friend(profile: Profile(userID: UserID(), uid: 1, handle: "h", displayName: name), primaryCar: nil, since: .now)
    }

    @Test func scoreIsTheRoundedMeanOfTheThreeAxes() {
        #expect(RoadFormat.score(RoadRating(surface: 5, scenery: 5, traffic: 5)) == 5)
        #expect(RoadFormat.score(RoadRating(surface: 1, scenery: 1, traffic: 2)) == 1)   // 1.33
        #expect(RoadFormat.score(RoadRating(surface: 2, scenery: 2, traffic: 3)) == 2)   // 2.33
        #expect(RoadFormat.score(RoadRating(surface: 3, scenery: 4, traffic: 4)) == 4)   // 3.67
        #expect(RoadFormat.score(RoadRating(surface: 1, scenery: 2, traffic: 3)) == 2)
    }

    @Test func friendsRatedNamesThreeThenCountsTheRest() {
        let f = ["Omar", "Priya", "Sam", "Jae", "Devon"].map(friend)
        #expect(RoadFormat.friendsRated([(f[0], 4)]) == "Omar ★4")
        #expect(RoadFormat.friendsRated([(f[0], 4), (f[1], 5), (f[2], 3)]) == "Omar ★4, Priya ★5, Sam ★3")
        #expect(RoadFormat.friendsRated(f.map { ($0, 4) }) == "Omar ★4, Priya ★4, Sam ★4 and 2 more rated it")
        #expect(RoadFormat.friendsRated([]) == "")
    }

    @Test func unitsFollowTheLocale() {
        let l = Units.length(16093)
        if Units.metric {
            #expect(l.value == 16.1.formatted(.number.precision(.fractionLength(1))) && l.unit == "km")
        } else {
            #expect(l.value == 10.0.formatted(.number.precision(.fractionLength(1))) && l.unit == "mi")
        }
        #expect(Units.length(0).value == 0.0.formatted(.number.precision(.fractionLength(1))))
    }
}

@MainActor
@Suite struct SaveStretchTests {
    private let points = (0..<11).map { Coordinate(latitude: 39 + Double($0) * 0.001, longitude: -75) }

    @Test func wholeTraceByDefault() {
        #expect(SaveStretch.stretch(points, from: 0, to: 1) == points)
    }

    @Test func handlesPickTheMiddle() {
        #expect(SaveStretch.stretch(points, from: 0.2, to: 0.5) == Array(points[2...5]))
    }

    @Test func alwaysAtLeastTwoPoints() {
        #expect(SaveStretch.stretch(points, from: 0.5, to: 0.5).count == 2)
        #expect(SaveStretch.stretch(points, from: 1, to: 1) == Array(points[9...10]))
        #expect(SaveStretch.stretch([a], from: 0, to: 1) == [a])
        #expect(SaveStretch.stretch([], from: 0, to: 1).isEmpty)
    }
}

@MainActor
@Suite struct LoopStoreTests {
    @Test func loadsTheSignedInUsersLoops() async {
        let store = LoopStore()
        await store.load(PreviewEnvironment.make())
        #expect(store.loops != nil)
        #expect(!store.failed)
    }

    @Test func signedOutLoadFailsWithNothingShown() async {
        let store = LoopStore()
        await store.load(PreviewEnvironment.make(signedIn: false))
        #expect(store.loops == nil)
        #expect(store.failed)
    }

    @Test func aFailedReloadKeepsTheLoopsAlreadyShown() async {
        let store = LoopStore()
        await store.load(PreviewEnvironment.make())
        let shown = store.loops
        await store.load(PreviewEnvironment.make(signedIn: false))
        #expect(store.loops == shown)
        #expect(!store.failed)
    }
}

@Suite struct LoopShapeTests {
    @Test func drawsToScaleInsideTheFrame() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
        let box = LoopRoadsShape(paths: [[a, b], [c, d]]).path(in: rect).boundingRect
        #expect(rect.insetBy(dx: -0.5, dy: -0.5).contains(box))
        // A north-south line fills the height, centered horizontally.
        #expect(abs(box.height - 100) < 0.5)
        #expect(abs(box.midX - 100) < 0.5)
        #expect(LoopRoadsShape(paths: []).path(in: rect).isEmpty)
    }
}
