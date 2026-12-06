import Core
import Foundation
import Testing
@testable import Backend

/// LiveMeets, LiveReports, LiveRoads (incl. loops), LiveSpots. Writers: priya (03), omar (10).
@Suite(.serialized, .enabled(if: Live.available)) struct LiveMapContentTests {
    /// South Jersey and Philadelphia, where the seed content sits.
    let region = MapRegion(minLatitude: 39.0, minLongitude: -76.0, maxLatitude: 41.0, maxLongitude: -74.0)
    let sundayMeet = MeetID(raw: UUID(uuidString: "d0000000-0000-4000-8000-000000000001")!)

    @Test func meetsReadsRSVPsAndChoices() async throws {
        let ctx = try await Live.ctx(.omar)
        let meets = LiveMeets(ctx: ctx)
        let inRegion = try await meets.meets(in: region)
        #expect(inRegion.contains { $0.id == sundayMeet })
        #expect(try await meets.meets(in: MapRegion(minLatitude: -1, minLongitude: -1, maxLatitude: 0, maxLongitude: 0)).isEmpty)
        #expect(try await meets.meet(sundayMeet).hostID == Live.Seed.marcus.id)
        await #expect(throws: WaypointsError.notFound) { try await meets.meet(MeetID()) }
        _ = try await meets.upcomingMeets(for: Live.Seed.marcus.id)
        #expect(try await meets.upcomingMeets(for: UserID()).isEmpty)

        try await meets.clearRSVP(for: sundayMeet)
        #expect(try await meets.myRSVP(for: sundayMeet) == nil)
        try await meets.setRSVP(.maybe, for: sundayMeet, car: nil)
        #expect(try await meets.myRSVP(for: sundayMeet)?.status == .maybe)
        try await meets.setRSVP(.going, for: sundayMeet, car: nil)
        #expect(try await meets.rsvps(for: sundayMeet).contains { $0.userID == Live.Seed.omar.id && $0.status == .going })
        #expect(try await meets.upcomingMeets(for: Live.Seed.omar.id).contains { $0.id == sundayMeet })
        try await meets.clearRSVP(for: sundayMeet)
        #expect(try await meets.myRSVP(for: sundayMeet) == nil)

        #expect(try await !meets.isCheckedIn(sundayMeet))
        #expect(try await meets.myChoice(for: sundayMeet) == nil)
        try await meets.setChoice(nil, for: sundayMeet)  // clearing nothing is fine
        // Voting needs a check-in (meet_votes RLS); omar is not checked in.
        let car = try #require(try await LiveGarage(ctx: ctx, changes: FanoutTable()).cars(of: Live.Seed.marcus.id).first)
        #expect(await Live.error { try await meets.setChoice(car.id, for: sundayMeet) } != nil)
    }

    @Test func meetCommentsAndVenueNotes() async throws {
        let meets = LiveMeets(ctx: try await Live.ctx(.omar))
        let c = try await meets.addComment(Live.unique("see you"), to: sundayMeet)
        #expect(try await meets.comments(on: sundayMeet).contains { $0.id == c.id })
        try await meets.deleteMeetComment(c.id)
        #expect(try await !meets.comments(on: sundayMeet).contains { $0.id == c.id })

        let spot = Coordinate(latitude: 39.9 + Double.random(in: 0..<0.01), longitude: -75.1)
        let note = try await meets.addVenueNote(VenueNote(authorID: Live.Seed.omar.id, coordinate: spot, entrance: .flat,
                                                          lotSize: .large, lit: true, note: "test"))
        #expect(note.entrance == .flat && note.lit)
        #expect(try await meets.venueNotes(near: spot, meters: 200).contains { $0.id == note.id })
        let ctx = try await Live.ctx(.omar)
        try await ctx.run { _ = try await ctx.table("venue_notes").delete(returning: .minimal).eq("id", value: note.id.key).execute() }
    }

    @Test func reportsAndHazards() async throws {
        let reports = LiveReports(ctx: try await Live.ctx(.omar))
        let all = try await reports.reports(in: region)
        if let r = all.first {
            #expect(try await reports.report(r.id).id == r.id)
            #expect(try await reports.myVote(on: r.id) == nil)
        }
        await #expect(throws: WaypointsError.notFound) { try await reports.report(ReportID()) }
        #expect(try await reports.hazards(along: [Coordinate(latitude: 39.9, longitude: -75.1)], bufferMeters: 50).isEmpty)
        _ = try await reports.hazards(along: [Coordinate(latitude: 39.0, longitude: -76.0), Coordinate(latitude: 41.0, longitude: -74.0)],
                                      bufferMeters: 500)
    }

    @Test func roadsRatingsAndLoops() async throws {
        let ctx = try await Live.ctx(.priya)
        let roads = LiveRoads(ctx: ctx), rater = LiveRoads(ctx: try await Live.ctx(.omar))
        await #expect(throws: WaypointsError.invalid("path")) { try await roads.createRoad(name: "x", path: []) }
        let path = [Coordinate(latitude: 39.80, longitude: -74.70), Coordinate(latitude: 39.81, longitude: -74.71)]
        let road = try await roads.createRoad(name: Live.unique("Road"), path: path)
        #expect(road.lengthMeters > 1000 && road.ratings.count == 0)
        #expect(try await roads.roads(in: region).contains { $0.id == road.id })

        try await roads.rate(road.id, RoadRating(surface: 9, scenery: 0, traffic: 3))  // clamped to 1...5
        #expect(try await roads.myRating(for: road.id) == RoadRating(surface: 5, scenery: 1, traffic: 3))
        try await rater.rate(road.id, RoadRating(surface: 4, scenery: 4, traffic: 4))
        let summary = try await roads.road(road.id).ratings
        #expect(summary == RoadRatingSummary(surface: 4.5, scenery: 2.5, traffic: 3.5, count: 2))
        #expect(try await roads.roads(by: Live.Seed.priya.id).first { $0.id == road.id }?.ratings == summary)
        #expect(try await roads.ratings(for: road.id).count == 2)
        #expect(try await rater.myRating(for: RoadID()) == nil)

        let loop = try await roads.saveLoop(RoadLoop(ownerID: Live.Seed.priya.id, name: Live.unique("Loop"), roadIDs: [road.id]))
        #expect(try await roads.myLoops().contains { $0.id == loop.id })
        #expect(try await rater.loop(loop.id).roadIDs == [road.id])  // shared by link
        await #expect(throws: WaypointsError.notFound) { try await roads.loop(LoopID()) }
        try await roads.deleteLoop(loop.id)
        #expect(try await !roads.myLoops().contains { $0.id == loop.id })

        try await ctx.run { _ = try await ctx.table("roads").delete(returning: .minimal).eq("id", value: road.id.key).execute() }
        await #expect(throws: WaypointsError.notFound) { try await roads.road(road.id) }
    }

    @Test func spotsAddListDelete() async throws {
        let spots = LiveSpots(ctx: try await Live.ctx(.priya))
        let spot = try await spots.addSpot(Spot(spotterID: Live.Seed.priya.id, catalogModelID: 0, year: 1995, make: "Testmake",
                                                model: "Spotted", photoPath: "", city: ""))
        #expect(spot.make == "Testmake")
        #expect(try await spots.spots(by: Live.Seed.priya.id).contains { $0.id == spot.id })
        try await spots.deleteSpot(spot.id)
        #expect(try await !spots.spots(by: Live.Seed.priya.id).contains { $0.id == spot.id })
    }

    @Test func signedOutThrows() async {
        let ctx = Live.context()
        await #expect(throws: WaypointsError.notSignedIn) { try await LiveMeets(ctx: ctx).myRSVP(for: MeetID()) }
        await #expect(throws: WaypointsError.notSignedIn) { try await LiveRoads(ctx: ctx).myLoops() }
        await #expect(throws: WaypointsError.notSignedIn) { try await LiveSpots(ctx: ctx).addSpot(
            Spot(spotterID: UserID(), catalogModelID: 1, make: "a", model: "b", photoPath: "", city: "")) }
    }
}
