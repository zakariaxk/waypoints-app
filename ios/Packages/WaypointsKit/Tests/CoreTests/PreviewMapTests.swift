import Foundation
import Testing
@testable import Core

@Suite struct PreviewReportTests {
    @Test func liveReportsInRegionNewestFirst() async throws {
        let s = await makeStore()
        let all = try await s.reports(in: MapRegion(minLatitude: -90, minLongitude: -180, maxLatitude: 90, maxLongitude: 180))
        #expect(all.count == Seed.reports.count)
        #expect(all.map(\.createdAt) == all.map(\.createdAt).sorted(by: >))
        let tiny = MapRegion(center: Seed.reports[0].coordinate, latitudeDelta: 0.0001, longitudeDelta: 0.0001)
        #expect(try await s.reports(in: tiny).map(\.id) == [Seed.reports[0].id])
        await s.expire(Seed.reports[4].id)
        #expect(try await s.reports(in: Seed.region).allSatisfy { $0.id != Seed.reports[4].id })
        #expect(try await s.report(Seed.reports[4].id).kind == .police)  // still readable by id
        await #expect(throws: WaypointsError.notFound) { try await s.report(ReportID()) }
    }

    @Test func reportsAreNotHiddenByBlocks() async throws {
        let s = await makeStore()
        try await s.block(Seed.jae)
        let near = MapRegion(center: Seed.reports[0].coordinate, latitudeDelta: 0.001, longitudeDelta: 0.001)
        #expect(try await s.reports(in: near).count == 1)
    }

    @Test func hazardsAlongAPath() async throws {
        let s = await makeStore()
        let bump = Seed.reports[0].coordinate
        let path = [Coordinate(latitude: bump.latitude + 0.0005, longitude: bump.longitude)]  // ~56 m north
        #expect(try await s.hazards(along: path, bufferMeters: 60).map(\.id) == [Seed.reports[0].id])
        #expect(try await s.hazards(along: path, bufferMeters: 50).isEmpty)
        #expect(try await s.hazards(along: [], bufferMeters: 10_000).isEmpty)
    }

    @Test func postMergesWithin30MetersAndUndoWithin5Minutes() async throws {
        let s = await makeStore()
        let r = try await s.postReport(kind: .police, at: here, note: "Speed trap")
        #expect(r.authorID == Seed.me && r.confirmations == 1 && !r.permanent)
        #expect(abs(r.expiresAt!.timeIntervalSinceNow - 45 * 60) < 5)
        let near = Coordinate(latitude: here.latitude + 0.0002, longitude: here.longitude)   // ~22 m
        #expect(try await s.postReport(kind: .police, at: near, note: nil).id == r.id)
        #expect(try await s.report(r.id).confirmations == 2)
        #expect(try await s.postReport(kind: .hazard, at: near, note: nil).id != r.id)  // other kind
        let bump = try await s.postReport(kind: .speedBump, at: Coordinate(latitude: 0, longitude: 0), note: nil)
        #expect(bump.permanent && bump.expiresAt == nil)
        await #expect(throws: WaypointsError.invalid("note")) {
            try await s.postReport(kind: .hazard, at: here, note: String(repeating: "n", count: 121))
        }
        await #expect(throws: WaypointsError.notFound) { try await s.undoReport(Seed.reports[0].id) }  // not yours
        await #expect(throws: WaypointsError.notFound) { try await s.undoReport(Seed.reports[2].id) }  // yours, but old
        try await s.undoReport(r.id)
        await #expect(throws: WaypointsError.notFound) { try await s.report(r.id) }
    }

    @Test func votesRenewOrDismiss() async throws {
        let s = await makeStore()
        let police = Seed.reports[4]
        #expect(try await s.myVote(on: police.id) == nil)
        try await s.voteReport(police.id, stillThere: true)
        let renewed = try await s.report(police.id)
        #expect(renewed.confirmations == 2 && renewed.expiresAt! > police.expiresAt!)
        #expect(try await s.myVote(on: police.id) == true)
        try await s.voteReport(police.id, stillThere: false)
        #expect(try await s.report(police.id).confirmations == 2)   // one "gone" does nothing yet
        await s.signIn(as: Seed.devon)
        try await s.voteReport(police.id, stillThere: false)
        await #expect(throws: WaypointsError.notFound) { try await s.report(police.id) }
        await #expect(throws: WaypointsError.notFound) { try await s.voteReport(ReportID(), stillThere: true) }
    }
}

@Suite struct PreviewMeetTests {
    @Test func visibilityFollowsMeetVisible() async throws {
        let s = await makeStore()
        await s.signIn(as: Seed.theo)
        let friends = try await s.createMeet(meetDraft(title: "Friends only", visibility: .friends))
        let team = try await s.createMeet(meetDraft(title: "DVM only", visibility: .team, team: Seed.dvm))
        #expect(try await s.meet(friends.id).id == friends.id)   // the host always
        await s.signIn(as: Seed.me)
        await #expect(throws: WaypointsError.notFound) { try await s.meet(friends.id) }
        await #expect(throws: WaypointsError.notFound) { try await s.meet(team.id) }
        await s.signIn(as: Seed.marcus)   // DVM member, not Theo's friend
        #expect(try await s.meet(team.id).title == "DVM only")
        await #expect(throws: WaypointsError.notFound) { try await s.meet(friends.id) }
        await s.signIn(as: Seed.me)
        try await s.block(Seed.devon)
        await #expect(throws: WaypointsError.notFound) { try await s.meet(S.coffee) }
        #expect(try await s.meets(in: Seed.region).allSatisfy { $0.hostID != Seed.devon })
        await s.setSession(nil)
        await #expect(throws: WaypointsError.notFound) { try await s.meet(S.classics) }
    }

    @Test func cancelledMeetsStayReadableButLeaveTheMap() async throws {
        let s = await makeStore()
        await s.signIn(as: Seed.devon)
        await #expect(throws: WaypointsError.forbidden) {
            await s.signIn(as: Seed.me); try await s.cancelMeet(S.coffee)
        }
        await s.signIn(as: Seed.devon)
        try await s.cancelMeet(S.coffee)
        await s.signIn(as: Seed.me)
        #expect(try await s.meet(S.coffee).cancelledAt != nil)
        #expect(!(try await s.meets(in: Seed.region)).contains { $0.id == S.coffee })
        #expect(!(try await s.upcomingMeets(for: Seed.me)).contains { $0.id == S.coffee })
        await #expect(throws: WaypointsError.forbidden) { try await s.setRSVP(.going, for: S.coffee, car: nil) }
        await #expect(throws: WaypointsError.notFound) { try await s.cancelMeet(MeetID()) }
    }

    @Test func upcomingIncludesHostedAndRSVPd() async throws {
        let s = await makeStore()
        let mine = try await s.upcomingMeets(for: Seed.me).map(\.id)
        #expect(mine == [S.coffee, S.waterfront])
        let hosted = try await s.createMeet(meetDraft(startsIn: 60))
        #expect(try await s.upcomingMeets(for: Seed.me).first?.id == hosted.id)
        #expect(try await s.meets(in: Seed.region).map(\.startsAt) == (try await s.meets(in: Seed.region)).map(\.startsAt).sorted())
    }

    @Test func rsvpRulesAndCars() async throws {
        let s = await makeStore()
        await #expect(throws: WaypointsError.forbidden) { try await s.setRSVP(.going, for: S.classics, car: S.e46) }
        await #expect(throws: WaypointsError.notFound) { try await s.setRSVP(.going, for: MeetID(), car: nil) }
        try await s.setRSVP(.maybe, for: S.classics, car: S.typeR)
        #expect(try await s.myRSVP(for: S.classics)?.status == .maybe)
        try await s.setRSVP(.going, for: S.classics, car: S.mustang)
        let rsvp = try await s.myRSVP(for: S.classics)
        #expect(rsvp?.status == .going && rsvp?.carID == S.mustang)
        #expect(try await s.rsvps(for: S.classics).count == 1)
        try await s.clearRSVP(for: S.classics)
        #expect(try await s.myRSVP(for: S.classics) == nil)
    }

    @Test func capacityWaitlistAndPromotion() async throws {
        let s = await makeStore()
        func status(_ u: UserID) async throws -> RSVPStatus? {
            try await s.rsvps(for: S.waterfront).first { $0.userID == u }?.status
        }
        let before = try await s.myRSVP(for: S.waterfront)
        #expect(before?.status == .waitlist)
        // Asking for Going again keeps your place in line.
        try await s.setRSVP(.going, for: S.waterfront, car: S.mustang)
        #expect(try await s.myRSVP(for: S.waterfront)?.waitlistedAt == before?.waitlistedAt)
        // A seat opens: the first in line (Nina) gets it, then Maya.
        await s.signIn(as: Seed.jae)
        try await s.clearRSVP(for: S.waterfront)
        #expect(try await status(Seed.nina) == .going)
        #expect(try await status(Seed.me) == .waitlist)
        await s.signIn(as: Seed.devon)
        try await s.setRSVP(.maybe, for: S.waterfront, car: nil)
        #expect(try await status(Seed.me) == .going)
        #expect(try await status(Seed.sam) == .waitlist)
        // Going stays Going even when the meet is full.
        await s.signIn(as: Seed.me)
        try await s.setRSVP(.going, for: S.waterfront, car: S.typeR)
        #expect(try await status(Seed.me) == .going)
        // A newcomer joins the end of the line; a waitlist request is the same as Going.
        await s.signIn(as: Seed.chris)
        try await s.setRSVP(.waitlist, for: S.waterfront, car: nil)
        #expect(try await status(Seed.chris) == .waitlist)
        // Raising the cap seats everyone waiting, in order.
        await s.signIn(as: Seed.marcus)
        var draft = meetDraft(title: "Waterfront night meet", capacity: 6)
        draft.coordinate = Seed.meets[5].coordinate
        _ = try await s.updateMeet(S.waterfront, draft)
        #expect(try await status(Seed.sam) == .going)
        #expect(try await status(Seed.chris) == .going)
        #expect(try await s.rsvps(for: S.waterfront).filter { $0.status == .going }.count == 6)
    }

    @Test func createMeetChecksAndDailyLimit() async throws {
        let s = await makeStore()
        await #expect(throws: WaypointsError.invalid("title")) { try await s.createMeet(meetDraft(title: "")) }
        var backwards = meetDraft()
        backwards.endsAt = backwards.startsAt
        await #expect(throws: WaypointsError.invalid("ends_at")) { try await s.createMeet(backwards) }
        await #expect(throws: WaypointsError.invalid("capacity")) { try await s.createMeet(meetDraft(capacity: 0)) }
        await #expect(throws: WaypointsError.invalid("team_id")) { try await s.createMeet(meetDraft(visibility: .team)) }
        await #expect(throws: WaypointsError.forbidden) { try await s.createMeet(meetDraft(visibility: .team, team: Seed.dvm)) }
        var recurring = meetDraft()
        recurring.recurrence = .weekly
        let first = try await s.createMeet(recurring)
        #expect(first.seriesID != nil && first.hostID == Seed.me)
        _ = try await s.createMeet(meetDraft(visibility: .team, team: Seed.jlc))
        _ = try await s.createMeet(meetDraft())
        await #expect(throws: WaypointsError.rateLimited) { try await s.createMeet(meetDraft()) }
        await #expect(throws: WaypointsError.forbidden) { try await s.updateMeet(S.coffee, meetDraft()) }
        await #expect(throws: WaypointsError.notFound) { try await s.updateMeet(MeetID(), meetDraft()) }
    }

    @Test func cancelSeriesEndsLaterOccurrences() async throws {
        let s = await makeStore()
        let series = UUID()
        let ids = await s.seedSeries(series, host: Seed.me, count: 3)
        await #expect(throws: WaypointsError.forbidden) {
            await s.signIn(as: Seed.devon); try await s.cancelMeetAndFollowing(ids[1])
        }
        await s.signIn(as: Seed.me)
        try await s.cancelMeetAndFollowing(ids[1])
        #expect(try await s.meet(ids[0]).cancelledAt == nil)
        #expect(try await s.meet(ids[0]).recurrence == .weekly)
        #expect(try await s.meet(ids[1]).cancelledAt != nil)
        #expect(try await s.meet(ids[2]).cancelledAt != nil)
        #expect(try await s.meet(ids[2]).recurrence == nil)
    }

    @Test func venueNotes() async throws {
        let s = await makeStore()
        #expect(try await s.venueNotes(near: here, meters: 100).count == 1)
        #expect(try await s.venueNotes(near: here, meters: 50_000).count == 2)
        let forged = VenueNote(authorID: Seed.devon, coordinate: here, entrance: .steep, lotSize: .small, lit: false)
        #expect(try await s.addVenueNote(forged).authorID == Seed.me)
        await #expect(throws: WaypointsError.invalid("note")) {
            try await s.addVenueNote(VenueNote(authorID: Seed.me, coordinate: here, entrance: .flat, lotSize: .large, lit: true,
                                               note: String(repeating: "n", count: 121)))
        }
        try await s.block(Seed.jae)
        #expect(try await s.venueNotes(near: here, meters: 100).map(\.authorID) == [Seed.me])
    }

    @Test func checkInAndPeoplesChoice() async throws {
        let s = await makeStore()
        // The hangout is on now; Devon is Going in the E46, but it is a hangout, not a meet or show.
        await s.signIn(as: Seed.devon)
        #expect(try await s.isCheckedIn(S.hangout))
        await #expect(throws: WaypointsError.forbidden) { try await s.setChoice(S.e46, for: S.hangout) }
        await s.signIn(as: Seed.me)
        #expect(!(try await s.isCheckedIn(S.hangout)))
        #expect(!(try await s.isCheckedIn(S.coffee)))   // not started
        // A meet that is on, with you and a car checked in.
        let now = await s.seedHappeningMeet(host: Seed.jae, going: [(Seed.me, S.mustang), (Seed.devon, S.e46)])
        #expect(try await s.isCheckedIn(now))
        try await s.setChoice(S.e46, for: now)
        #expect(try await s.myChoice(for: now) == S.e46)
        await #expect(throws: WaypointsError.forbidden) { try await s.setChoice(S.camaro, for: now) }  // not brought
        try await s.setChoice(nil, for: now)
        #expect(try await s.myChoice(for: now) == nil)
    }

    @Test func meetCommentsAndTheRenamedDeleteAreIndependentOfPostComments() async throws {
        let s = await makeStore()
        #expect(try await s.comments(on: S.coffee).map(\.authorID) == [Seed.jae, Seed.devon])
        let meetComment = try await s.addComment("See you there", to: S.coffee)
        let postComment = try await s.addComment("Clean build", to: Seed.posts[0].id)
        #expect(meetComment.meetID == S.coffee && postComment.postID == Seed.posts[0].id)
        // Deleting a meet comment id through the post API (and the reverse) finds nothing.
        await #expect(throws: WaypointsError.notFound) { try await s.deleteComment(meetComment.id) }
        await #expect(throws: WaypointsError.notFound) { try await s.deleteMeetComment(postComment.id) }
        try await s.deleteMeetComment(meetComment.id)
        #expect(try await s.comments(on: S.coffee).count == 2)
        #expect(try await s.comments(on: Seed.posts[0].id).map(\.id) == [postComment.id])
        try await s.deleteComment(postComment.id)
        #expect(try await s.comments(on: Seed.posts[0].id).isEmpty)
    }

    @Test func meetCommentRules() async throws {
        let s = await makeStore()
        let jaes = try await s.comments(on: S.coffee)[0].id
        await #expect(throws: WaypointsError.forbidden) { try await s.deleteMeetComment(jaes) }  // not author, not host
        await #expect(throws: WaypointsError.invalid("body")) { try await s.addComment("", to: S.coffee) }
        await #expect(throws: WaypointsError.invalid("body")) { try await s.addComment(String(repeating: "x", count: 301), to: S.coffee) }
        await #expect(throws: WaypointsError.notFound) { try await s.deleteMeetComment(CommentID()) }
        await s.signIn(as: Seed.theo)
        let friendsOnly = try await s.createMeet(meetDraft(visibility: .friends))
        await s.signIn(as: Seed.me)
        await #expect(throws: WaypointsError.forbidden) { try await s.addComment("hi", to: friendsOnly.id) }
        await s.signIn(as: Seed.devon)   // the host deletes anyone's comment
        try await s.deleteMeetComment(jaes)
        for i in 0..<30 { _ = try await s.addComment("c\(i)", to: S.coffee) }
        await #expect(throws: WaypointsError.rateLimited) { try await s.addComment("one more", to: S.coffee) }
    }

    @Test func teamMeets() async throws {
        let s = await makeStore()
        #expect(try await s.meets(of: Seed.sjs).map(\.id) == [S.cruise])
        #expect(try await s.meets(of: Seed.dvm).isEmpty)
    }
}

@Suite struct PreviewRoadTests {
    @Test func createRateAndRead() async throws {
        let s = await makeStore()
        await #expect(throws: WaypointsError.invalid("name")) { try await s.createRoad(name: "", path: [here, here]) }
        await #expect(throws: WaypointsError.invalid("path")) { try await s.createRoad(name: "Dot", path: [here]) }
        let end = Coordinate(latitude: here.latitude + 0.01, longitude: here.longitude)
        let road = try await s.createRoad(name: "Kings Highway", path: [here, end])
        #expect(road.authorID == Seed.me && abs(road.lengthMeters - 1112) <= 1)
        #expect(try await s.roads(by: Seed.me).first?.id == road.id)
        #expect(try await s.roads(in: MapRegion(center: end, latitudeDelta: 0.001, longitudeDelta: 0.001)).map(\.id) == [road.id])
        await #expect(throws: WaypointsError.invalid("rating")) { try await s.rate(road.id, RoadRating(surface: 0, scenery: 3, traffic: 3)) }
        await #expect(throws: WaypointsError.notFound) { try await s.rate(RoadID(), RoadRating(surface: 1, scenery: 1, traffic: 1)) }
        try await s.rate(road.id, RoadRating(surface: 5, scenery: 4, traffic: 1))
        await s.signIn(as: Seed.devon)
        try await s.rate(road.id, RoadRating(surface: 3, scenery: 2, traffic: 5))
        try await s.rate(road.id, RoadRating(surface: 1, scenery: 2, traffic: 5))   // replaces Devon's own
        let summary = try await s.road(road.id).ratings
        #expect(summary == RoadRatingSummary(surface: 3, scenery: 3, traffic: 3, count: 2))
        #expect(try await s.myRating(for: road.id)?.surface == 1)
        #expect(Set(try await s.ratings(for: road.id).map(\.user)) == [Seed.me, Seed.devon])
        await #expect(throws: WaypointsError.notFound) { try await s.road(RoadID()) }
    }

    @Test func loopsOwnedAndSharedById() async throws {
        let s = await makeStore()
        let mine = try await s.myLoops()
        #expect(mine.map(\.id) == [Seed.roadLoop.id])
        let loop = RoadLoop(ownerID: Seed.me, name: "Evening loop", roadIDs: [Seed.roads[2].id])
        _ = try await s.saveLoop(loop)
        #expect(try await s.myLoops().first?.id == loop.id)
        await #expect(throws: WaypointsError.invalid("name")) { try await s.saveLoop(RoadLoop(ownerID: Seed.me, name: "", roadIDs: [])) }
        await #expect(throws: WaypointsError.forbidden) { try await s.saveLoop(RoadLoop(ownerID: Seed.devon, name: "x", roadIDs: [])) }
        await s.signIn(as: Seed.devon)
        #expect(try await s.myLoops().isEmpty)
        #expect(try await s.loop(loop.id).name == "Evening loop")   // by link
        var hijack = loop
        hijack.ownerID = Seed.devon
        await #expect(throws: WaypointsError.forbidden) { try await s.saveLoop(hijack) }  // someone else's id
        await #expect(throws: WaypointsError.forbidden) { try await s.deleteLoop(loop.id) }
        try await s.block(Seed.me)
        await #expect(throws: WaypointsError.notFound) { try await s.loop(loop.id) }
        await s.signIn(as: Seed.me)
        try await s.deleteLoop(loop.id)
        await #expect(throws: WaypointsError.notFound) { try await s.deleteLoop(loop.id) }
        await #expect(throws: WaypointsError.notFound) { try await s.loop(LoopID()) }
    }
}

@Suite struct PreviewGatewayTests {
    @Test func helpRequestLifecycle() async throws {
        let s = await makeStore()
        let r = try await s.postHelp(HelpDraft(kind: .flatTire, coordinate: here, note: "Rear left"))
        #expect(r.isMine && r.displayName == "Maya Ortiz" && abs(r.expiresAt.timeIntervalSinceNow - HelpRequest.lifetime) < 5)
        await #expect(throws: WaypointsError.conflict("already active")) { try await s.postHelp(HelpDraft(kind: .stuck, coordinate: here)) }
        await #expect(throws: WaypointsError.notFound) { try await s.respondToHelp(r.id) }  // not your own
        #expect(try await s.helpRequests(in: MapRegion(center: Coordinate(latitude: 0, longitude: 0), latitudeDelta: 1, longitudeDelta: 1))
            .map(\.id) == [r.id])   // yours shows anywhere
        let extended = try await s.extendHelp(r.id)
        #expect(extended.expiresAt >= r.expiresAt)
        try await s.endHelp(r.id)
        await #expect(throws: WaypointsError.notFound) { try await s.helpRequest(r.id) }
        await #expect(throws: WaypointsError.notFound) { try await s.endHelp(r.id) }
        await #expect(throws: WaypointsError.invalid("note")) {
            try await s.postHelp(HelpDraft(kind: .other, coordinate: here, note: String(repeating: "n", count: 121)))
        }
    }

    @Test func respondingToAnotherDriversRequest() async throws {
        let s = await makeStore()
        let theirs = await s.seedHelp(from: Seed.devon)
        let once = try await s.respondToHelp(theirs)
        let twice = try await s.respondToHelp(theirs)
        #expect(once.isComing && once.responderCount == 1 && twice.responderCount == 1)
        await #expect(throws: WaypointsError.notFound) { try await s.extendHelp(theirs) }
        await #expect(throws: WaypointsError.notFound) { try await s.endHelp(theirs) }
    }

    @Test func convoysVoiceAndETA() async throws {
        let s = await makeStore()
        let invite = try await s.createConvoy(name: "Pine run", destination: nil)
        #expect(invite.joinCode.count == 6 && invite.joinCode.allSatisfy { $0.isUppercase || $0.isNumber })
        let state = try await s.joinConvoy(code: "AB12CD")
        #expect(state.memberUIDs.contains(1) && state.id.raw == "preview-ab12cd" && !state.routePolyline.isEmpty)
        await #expect(throws: WaypointsError.invalid("code")) { try await s.joinConvoy(code: "") }
        #expect(try await s.voiceToken(for: S.jlcGarage).token == "preview")
        await #expect(throws: WaypointsError.forbidden) { try await s.voiceToken(for: S.jlcGeneral) }   // a text channel
        await #expect(throws: WaypointsError.forbidden) { try await s.voiceToken(for: Seed.channels[11].id) }  // not a member
        let occupants = try await s.voiceOccupants([S.jlcGeneral, Seed.channels[11].id, S.jlcGarage])
        #expect(Array(occupants.keys) == [S.jlcGarage] && occupants[S.jlcGarage]?.first?.name == "Maya Ortiz")
        // NAV-15: only friends count; your Going RSVP gets the flag.
        let result = try await s.shareETA(ETAShare(recipients: [Seed.devon, Seed.devon, Seed.theo, Seed.jae],
                                                  destination: "Cherry Hill Mall", arriveAt: .now.addingTimeInterval(600), meet: S.coffee))
        #expect(result == ETAShareResult(sent: 2, onTheWay: true))
        #expect(try await s.myRSVP(for: S.coffee)?.isOnTheWay() == true)
        let notGoing = try await s.shareETA(ETAShare(recipients: [], destination: "x", arriveAt: .now, meet: S.classics))
        #expect(!notGoing.onTheWay)
        await s.setSession(nil)
        await #expect(throws: WaypointsError.notSignedIn) { try await s.endConvoy(invite.id) }
    }
}

extension PreviewStore {
    func expire(_ id: ReportID) { reports[id]?.expiresAt = .now.addingTimeInterval(-1) }

    func seedSeries(_ series: UUID, host: UserID, count: Int) -> [MeetID] {
        (0..<count).map { i in
            let m = Meet(hostID: host, title: "Weekly \(i)", kind: .meet, coordinate: here, placeName: "Lot",
                         startsAt: .now.addingTimeInterval(Double(i + 1) * 7 * 86_400),
                         endsAt: .now.addingTimeInterval(Double(i + 1) * 7 * 86_400 + 3600),
                         createdAt: .now.addingTimeInterval(-86_400 * 10), recurrence: .weekly, seriesID: series)
            meets[m.id] = m
            return m.id
        }
    }

    func seedHappeningMeet(host: UserID, going: [(UserID, CarID)]) -> MeetID {
        let m = Meet(hostID: host, title: "Now", kind: .meet, coordinate: here, placeName: "Lot",
                     startsAt: .now.addingTimeInterval(-600), endsAt: .now.addingTimeInterval(3600))
        meets[m.id] = m
        rsvps += going.map { MeetRSVP(meetID: m.id, userID: $0.0, status: .going, carID: $0.1) }
        return m.id
    }

    func seedHelp(from user: UserID) -> HelpRequestID {
        let r = HelpRequest(requesterID: user, kind: .jumpStart, coordinate: here)
        helpStore[r.id] = r
        return r.id
    }
}
