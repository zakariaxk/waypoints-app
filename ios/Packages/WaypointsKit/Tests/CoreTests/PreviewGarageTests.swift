import Foundation
import Testing
@testable import Core

@Suite struct PreviewGarageTests {
    @Test func carsInOrderAndTheirStream() async throws {
        let s = await makeStore()
        #expect(try await s.cars(of: Seed.me).map(\.id) == [S.mustang, S.typeR])
        var changes = await s.carChanges(of: Seed.me).makeAsyncIterator()
        #expect(await changes.next()?.count == 2)
        let new = try await s.createCar(NewCar(year: 2022, make: "Subaru", model: "BRZ", trim: "Limited"))
        #expect(new.ownerID == Seed.me && new.sort == 2)
        #expect(await changes.next()?.map(\.id) == [S.mustang, S.typeR, new.id])
        try await s.reorderCars([new.id, S.mustang, S.typeR, S.e46])  // someone else's id is ignored
        #expect(await changes.next()?.map(\.id) == [new.id, S.mustang, S.typeR])
        #expect(try await s.car(S.e46).sort == 0)
    }

    @Test func firstCarBecomesPrimary() async throws {
        let s = await makeStore()
        try await s.deleteCar(S.mustang)
        #expect(try await s.myProfile().primaryCarID == S.typeR)   // the next car takes over
        try await s.deleteCar(S.typeR)
        #expect(try await s.myProfile().primaryCarID == nil)
        let car = try await s.createCar(NewCar(year: 2019, make: "Ford", model: "Mustang"))
        #expect(try await s.myProfile().primaryCarID == car.id)
    }

    @Test func createAndUpdateCheckLengthsAndOwnership() async throws {
        let s = await makeStore()
        await #expect(throws: WaypointsError.invalid("make")) { try await s.createCar(NewCar(year: 2020, make: "", model: "X")) }
        await #expect(throws: WaypointsError.invalid("nickname")) {
            try await s.createCar(NewCar(year: 2020, make: "Ford", model: "Focus", nickname: String(repeating: "n", count: 31)))
        }
        var theirs = try await s.car(S.e46)
        theirs.nickname = "mine now"
        await #expect(throws: WaypointsError.forbidden) { try await s.updateCar(theirs) }
        await #expect(throws: WaypointsError.forbidden) { try await s.deleteCar(S.e46) }
        await #expect(throws: WaypointsError.notFound) { try await s.deleteCar(CarID()) }
        var mine = try await s.car(S.mustang)
        let stolen = Car(id: mine.id, ownerID: Seed.devon, year: mine.year, make: mine.make, model: mine.model)
        await #expect(throws: WaypointsError.forbidden) { try await s.updateCar(stolen) }  // owner never changes
        mine.paintName = "Kona Blue"
        #expect(try await s.updateCar(mine).paintName == "Kona Blue")
    }

    @Test func deleteCarCascades() async throws {
        let s = await makeStore()
        #expect(try await s.buildCosts(of: S.mustang).count == 2)
        try await s.deleteCar(S.mustang)
        #expect(try await s.photos(of: S.mustang).isEmpty)
        #expect(try await s.buildEntries(of: S.mustang).isEmpty)
        #expect(await s.buildCosts.isEmpty)
        #expect(try await s.entry(for: S.mustang) == nil)
        await #expect(throws: WaypointsError.notFound) { try await s.savedBuilds(for: S.mustang) }
        await #expect(throws: WaypointsError.notFound) { try await s.car(S.mustang) }
    }

    @Test func paintNamesAreDistinctSortedAndCaseInsensitive() async throws {
        let s = await makeStore()
        #expect(try await s.paintNames(forMake: "toyota") == ["Renaissance Red 2.0", "Track bRed"])
        _ = try await s.createCar(NewCar(year: 2021, make: "Toyota", model: "GR86", paintName: "Track bRed"))
        #expect(try await s.paintNames(forMake: "TOYOTA").count == 2)
        #expect(try await s.paintNames(forMake: "Lotus").isEmpty)
    }

    @Test func photosOwnerOnly() async throws {
        let s = await makeStore()
        let media = StoredMedia(bucket: .cars, path: "p.jpg", width: 10, height: 20)
        await #expect(throws: WaypointsError.forbidden) { try await s.addPhoto(to: S.e46, media: media) }
        await #expect(throws: WaypointsError.notFound) { try await s.addPhoto(to: CarID(), media: media) }
        let a = try await s.addPhoto(to: S.mustang, media: media)
        let b = try await s.addPhoto(to: S.mustang, media: StoredMedia(bucket: .cars, path: "q.jpg"))
        #expect(a.sort == 1 && b.sort == 2 && a.width == 10 && b.width == 0)
        let first = try await s.photos(of: S.mustang)[0].id
        try await s.reorderPhotos(of: S.mustang, [b.id, a.id, first])
        #expect(try await s.photos(of: S.mustang).map(\.id) == [b.id, a.id, first])
        await #expect(throws: WaypointsError.forbidden) { try await s.reorderPhotos(of: S.e46, []) }
        let theirPhoto = try await s.photos(of: S.e46)[0].id
        await #expect(throws: WaypointsError.forbidden) { try await s.removePhoto(theirPhoto) }
        await #expect(throws: WaypointsError.notFound) { try await s.removePhoto(CarPhotoID()) }
        try await s.removePhoto(a.id)
        #expect(try await s.photos(of: S.mustang).count == 2)
    }

    @Test func timelineOwnerOnlyAndPlannedPrivate() async throws {
        let s = await makeStore()
        #expect(try await s.buildEntries(of: S.mustang).map(\.title) == ["Coilovers", "Cold air intake", "Picked it up"])
        let planned = BuildEntry(carID: S.mustang, happenedOn: .now, title: "Headers", isPlanned: true)
        _ = try await s.addBuildEntry(planned)
        #expect(try await s.buildEntries(of: S.mustang).count == 4)
        await #expect(throws: WaypointsError.conflict("id")) { try await s.addBuildEntry(planned) }
        await #expect(throws: WaypointsError.invalid("title")) {
            try await s.addBuildEntry(BuildEntry(carID: S.mustang, happenedOn: .now, title: ""))
        }
        await #expect(throws: WaypointsError.invalid("body")) {
            try await s.addBuildEntry(BuildEntry(carID: S.mustang, happenedOn: .now, title: "x", body: String(repeating: "b", count: 501)))
        }
        await #expect(throws: WaypointsError.forbidden) {
            try await s.addBuildEntry(BuildEntry(carID: S.e46, happenedOn: .now, title: "Hacked"))
        }
        var moved = planned
        moved = BuildEntry(id: planned.id, carID: S.e46, happenedOn: .now, title: "Moved")
        await #expect(throws: WaypointsError.forbidden) { try await s.updateBuildEntry(moved) }
        await #expect(throws: WaypointsError.notFound) {
            try await s.updateBuildEntry(BuildEntry(carID: S.mustang, happenedOn: .now, title: "Ghost"))
        }
        await s.signIn(as: Seed.devon)
        #expect(try await s.buildEntries(of: S.mustang).count == 3)  // planned entries are the owner's alone
        let jaeEntry = try await s.buildEntries(of: S.civic)[0].id
        await #expect(throws: WaypointsError.forbidden) { try await s.deleteBuildEntry(jaeEntry) }
        await s.signIn(as: Seed.jae)
        try await s.deleteBuildEntry(jaeEntry)
        #expect(try await s.buildEntries(of: S.civic).isEmpty)
        await #expect(throws: WaypointsError.notFound) { try await s.deleteBuildEntry(jaeEntry) }
    }

    @Test func buildCostsNeverReachAnotherUser() async throws {
        let s = await makeStore()
        let entries = try await s.buildEntries(of: S.mustang)
        #expect(Set(try await s.buildCosts(of: S.mustang).values) == [34_900, 129_900])
        try await s.setBuildCost(entries[2].id, cents: 0)
        try await s.setBuildCost(entries[0].id, cents: nil)
        #expect(try await s.buildCosts(of: S.mustang)[entries[2].id] == 0)
        #expect(try await s.buildCosts(of: S.mustang)[entries[0].id] == nil)
        await #expect(throws: WaypointsError.invalid("cost_cents")) { try await s.setBuildCost(entries[2].id, cents: -1) }
        await #expect(throws: WaypointsError.notFound) { try await s.setBuildCost(BuildEntryID(), cents: 1) }
        await s.signIn(as: Seed.devon)
        #expect(try await s.buildCosts(of: S.mustang).isEmpty)
        await #expect(throws: WaypointsError.forbidden) { try await s.setBuildCost(entries[2].id, cents: 5) }
        await s.setSession(nil)
        #expect(try await s.buildCosts(of: S.mustang).isEmpty)
    }

    @Test func savedBuildsLimitAndOwner() async throws {
        let s = await makeStore()
        #expect(try await s.savedBuilds(for: S.mustang).map(\.name) == ["Street", "Track day"])
        #expect(try await s.savedBuilds(for: S.e46).isEmpty)
        let four = (1...4).map { SavedBuild(name: "B\($0)", mods: []) }
        await #expect(throws: WaypointsError.invalid("saved_builds")) { try await s.setSavedBuilds(four, for: S.mustang) }
        await #expect(throws: WaypointsError.invalid("saved_builds")) {
            try await s.setSavedBuilds([SavedBuild(name: String(repeating: "n", count: 31), mods: [])], for: S.mustang)
        }
        await #expect(throws: WaypointsError.forbidden) { try await s.setSavedBuilds([], for: S.e46) }
        try await s.setSavedBuilds(Array(four.prefix(3)), for: S.mustang)
        await s.signIn(as: Seed.devon)
        #expect(try await s.savedBuilds(for: S.mustang).count == 3)  // readable wherever the car is
        await #expect(throws: WaypointsError.notFound) { try await s.savedBuilds(for: CarID()) }
    }

    @Test func blockedOwnersCarsHidden() async throws {
        let s = await makeStore()
        await s.signIn(as: Seed.devon)
        try await s.block(Seed.me)
        await s.signIn(as: Seed.me)
        #expect(try await s.cars(of: Seed.devon).isEmpty)
        await #expect(throws: WaypointsError.notFound) { try await s.car(S.e46) }
        #expect(try await s.photos(of: S.e46).isEmpty)
        #expect(try await s.buildEntries(of: S.e46).isEmpty)
        #expect(!(try await s.paintNames(forMake: "BMW")).contains("Titanium Silver"))
    }
}

@Suite struct PreviewSpotsAndProgressTests {
    @Test func spotsAreTheCallersAndBlocksHideThem() async throws {
        let s = await makeStore()
        #expect(try await s.spots(by: Seed.me).count == 3)
        let forged = Spot(spotterID: Seed.devon, catalogModelID: 9, make: "Ferrari", model: "F40", photoPath: "", city: "Haddonfield")
        let added = try await s.addSpot(forged)
        #expect(added.spotterID == Seed.me)   // the spotter is always the caller
        await #expect(throws: WaypointsError.invalid("make")) {
            try await s.addSpot(Spot(spotterID: Seed.me, catalogModelID: 1, make: "", model: "X", photoPath: "", city: ""))
        }
        await s.signIn(as: Seed.devon)
        await #expect(throws: WaypointsError.forbidden) { try await s.deleteSpot(added.id) }
        try await s.block(Seed.me)
        #expect(try await s.spots(by: Seed.me).isEmpty)
        await s.signIn(as: Seed.me)
        #expect(try await s.spots(by: Seed.devon).isEmpty)
        try await s.deleteSpot(added.id)
        await #expect(throws: WaypointsError.notFound) { try await s.deleteSpot(added.id) }
    }

    @Test func progressCountsFromTheStore() async throws {
        let s = await makeStore()
        let p = Dictionary(uniqueKeysWithValues: try await s.myProgress().map { ($0.key, $0) })
        #expect(p["first_meet"]?.current == 1 && p["first_meet"]?.earnedAt != nil)
        #expect(p["spots_10"]?.current == 3 && p["spots_10"]?.target == 10)
        #expect(p["reports_10"]?.current == 1)   // Maya's steep entrance has 4 confirmations
        #expect(p["build_10"]?.current == 3)
        #expect(p["loop_saved"]?.current == 1)
        #expect(p["guide_logged"]?.current == 0)
        #expect(p.values.allSatisfy { $0.current <= $0.target })
        _ = try await s.addBuildEntry(BuildEntry(carID: S.typeR, happenedOn: .now, title: "Intake", body: "Waypoints guide · Cold air intake"))
        try await s.rate(Seed.roads[0].id, RoadRating(surface: 3, scenery: 5, traffic: 4))
        let q = Dictionary(uniqueKeysWithValues: try await s.myProgress().map { ($0.key, $0) })
        #expect(q["guide_logged"]?.current == 1 && q["roads_5"]?.current == 1)
        #expect(try await s.achievements(of: Seed.jae).map(\.key) == ["reports_10"])
    }

    @Test func raceResultsOwnRunsOwnCars() async throws {
        let s = await makeStore()
        func run(_ car: CarID, _ et: Int, user: UserID = Seed.me) -> RaceResult {
            RaceResult(userID: user, carID: car, mods: [], reactionMs: 450, etMs: et, trapMphX10: 1100, sixtyFtMs: 1900, inputLog: Data())
        }
        _ = try await s.saveRaceResult(run(S.mustang, 12_500))
        _ = try await s.saveRaceResult(run(S.typeR, 13_100))
        _ = try await s.saveRaceResult(run(S.mustang, 12_100))
        await #expect(throws: WaypointsError.forbidden) { try await s.saveRaceResult(run(S.e46, 9_000)) }
        await #expect(throws: WaypointsError.forbidden) { try await s.saveRaceResult(run(S.mustang, 9_000, user: Seed.devon)) }
        #expect(try await s.raceResults(for: S.mustang).map(\.etMs) == [12_100, 12_500])
        #expect(try await s.raceResults(by: Seed.me, limit: 2).map(\.etMs) == [12_100, 12_500])
        #expect(try await s.bestRaceResults(limit: 1).map(\.etMs) == [12_100])
    }

    @Test func carOfTheWeekBoard() async throws {
        let s = await makeStore()
        #expect(try await s.carOfWeek().variantID == 1001)
        #expect(Seed.catalogVariants.contains { $0.id == 1001 })
        // Best run each; Maya (you), Devon and Jae (friends), Lena (teammate).
        #expect(try await s.carOfWeekRuns().map(\.etMs) == [11_450, 11_980, 12_800, 15_100])
        await #expect(throws: WaypointsError.invalid("etMs")) {
            try await s.saveCarOfWeekRun(etMs: 3_999, trapMphX10: 1, reactionMs: 1, modelVersion: 2)
        }
        try await s.saveCarOfWeekRun(etMs: 11_000, trapMphX10: 1200, reactionMs: 300, modelVersion: 2)
        #expect(try await s.carOfWeekRuns().first?.userID == Seed.me)
        try await s.block(Seed.lena)
        #expect(!(try await s.carOfWeekRuns()).contains { $0.userID == Seed.lena })
        await s.signIn(as: Seed.theo)   // no friends or teammates on the board
        #expect(try await s.carOfWeekRuns().isEmpty)
    }
}
