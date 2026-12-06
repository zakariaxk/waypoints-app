import Core
import Foundation
import Testing
@testable import Backend

/// LiveGarage (cars, photos, build entries, costs, saved builds) on a fresh car per test.
@Suite(.enabled(if: Live.available)) struct LiveGarageTests {
    private func garage(_ user: Live.Seed) async throws -> LiveGarage {
        LiveGarage(ctx: try await Live.ctx(user), changes: FanoutTable())
    }

    /// A throwaway car owned by `user`; the caller deletes it.
    private func newCar(_ g: LiveGarage, make: String = "Testmake") async throws -> Car {
        try await g.createCar(NewCar(year: 2001, make: make, model: Live.unique("Model"), paintName: "Test Silver"))
    }

    @Test func carCrudAndOrdering() async throws {
        let g = try await garage(.kenji)
        let me = Live.Seed.kenji.id
        let stream = await g.carChanges(of: me)
        let initial = try #require(await first(stream))
        let a = try await newCar(g)
        let b = try await newCar(g)
        #expect(a.ownerID == me && b.sort == a.sort + 1)
        #expect(await first(stream)?.contains { $0.id == a.id } == true)  // after a's insert
        #expect(await first(stream)?.contains { $0.id == b.id } == true)
        #expect(try await g.car(a.id).model == a.model)

        var edited = a
        edited.nickname = "Tester"
        #expect(try await g.updateCar(edited).nickname == "Tester")

        try await g.reorderCars([b.id, a.id])
        let mine = try await g.cars(of: me)
        let ia = try #require(mine.firstIndex { $0.id == a.id }), ib = try #require(mine.firstIndex { $0.id == b.id })
        #expect(ib < ia)

        #expect(try await g.paintNames(forMake: "testmake").contains("Test Silver"))
        #expect(try await g.paintNames(forMake: "zz_no_such_make").isEmpty)

        try await g.deleteCar(a.id)
        try await g.deleteCar(b.id)
        await #expect(throws: WaypointsError.notFound) { try await g.car(a.id) }
        #expect(try await g.cars(of: me).count == initial.count)
    }

    @Test func othersCannotEditMyCar() async throws {
        let mine = try await garage(.kenji), theirs = try await garage(.omar)
        let car = try await newCar(mine)
        var hijack = car
        hijack.nickname = "Stolen"
        // RLS hides the row from the update, so `single()` finds nothing.
        await #expect(throws: WaypointsError.notFound) { try await theirs.updateCar(hijack) }
        await #expect(throws: WaypointsError.notFound) { try await theirs.setSavedBuilds([], for: car.id) }
        try await theirs.deleteCar(car.id)  // silently matches nothing
        #expect(try await mine.car(car.id).nickname == nil)
        // Inserting a car for someone else is refused outright.
        let other = Live.Seed.kenji.id
        let ctx = try await Live.ctx(.omar)
        let err = await Live.error {
            try await ctx.run {
                _ = try await ctx.table("cars").insert(CarWrite(NewCar(year: 2000, make: "X", model: "Y"), owner: other, sort: 0),
                                                       returning: .minimal).execute()
            }
        }
        #expect(err == .forbidden)
        try await mine.deleteCar(car.id)
    }

    @Test func invalidCarIsRejected() async throws {
        let g = try await garage(.kenji)
        let err = await Live.error { try await g.createCar(NewCar(year: 1800, make: "Old", model: "Timer")) }
        guard case .invalid = err else { Issue.record("expected invalid, got \(String(describing: err))"); return }
    }

    @Test func photosAddReorderRemove() async throws {
        let g = try await garage(.kenji)
        let car = try await newCar(g)
        let p1 = try await g.addPhoto(to: car.id, media: StoredMedia(bucket: .cars, path: "\(Live.Seed.kenji.id.key)/a.jpg", width: 10, height: 20))
        let p2 = try await g.addPhoto(to: car.id, media: StoredMedia(bucket: .cars, path: "\(Live.Seed.kenji.id.key)/b.jpg", width: 0, height: nil))
        #expect(p1.sort == 0 && p2.sort == 1)
        #expect(p1.width == 10 && p1.height == 20)
        try await g.reorderPhotos(of: car.id, [p2.id, p1.id])
        #expect(try await g.photos(of: car.id).map(\.id) == [p2.id, p1.id])
        try await g.removePhoto(p2.id)
        #expect(try await g.photos(of: car.id).map(\.id) == [p1.id])
        try await g.deleteCar(car.id)
    }

    @Test func buildEntriesCostsAndSavedBuilds() async throws {
        let g = try await garage(.kenji)
        let car = try await newCar(g)
        let day = Date(timeIntervalSince1970: 1_780_000_000)
        let entry = try await g.addBuildEntry(BuildEntry(carID: car.id, happenedOn: day, title: "Coilovers", odometer: 1200,
                                                         odometerUnit: .mi))
        let later = try await g.addBuildEntry(BuildEntry(carID: car.id, happenedOn: day.addingTimeInterval(86400 * 3),
                                                         title: "Oil", isService: true))
        #expect(try await g.buildEntries(of: car.id).map(\.id) == [later.id, entry.id])  // newest first
        var edited = entry
        edited.title = "Coilovers v2"
        #expect(try await g.updateBuildEntry(edited).title == "Coilovers v2")

        try await g.setBuildCost(entry.id, cents: 129_900)
        #expect(try await g.buildCosts(of: car.id) == [entry.id: 129_900])
        try await g.setBuildCost(entry.id, cents: nil)
        #expect(try await g.buildCosts(of: car.id).isEmpty)
        // Costs are the owner's: another user's read returns nothing.
        #expect(try await garage(.omar).buildCosts(of: car.id).isEmpty)

        let builds = [SavedBuild(name: "Track", mods: ["coilovers"]), SavedBuild(name: "Street", mods: [])]
        try await g.setSavedBuilds(builds, for: car.id)
        #expect(try await g.savedBuilds(for: car.id) == builds)
        // More than three is a check violation.
        let four = (0..<4).map { SavedBuild(name: "b\($0)", mods: []) }
        let err = await Live.error { try await g.setSavedBuilds(four, for: car.id) }
        guard case .invalid = err else { Issue.record("expected invalid, got \(String(describing: err))"); return }

        try await g.deleteBuildEntry(later.id)
        #expect(try await g.buildEntries(of: car.id).map(\.id) == [entry.id])
        try await g.deleteCar(car.id)
    }

    @Test func signedOutWritesThrow() async {
        let g = LiveGarage(ctx: Live.context(), changes: FanoutTable())
        await #expect(throws: WaypointsError.notSignedIn) { try await g.createCar(NewCar(year: 2000, make: "A", model: "B")) }
        await #expect(throws: WaypointsError.notSignedIn) { try await g.deleteCar(CarID()) }
        await #expect(throws: WaypointsError.notSignedIn) { try await g.reorderCars([]) }
    }
}
