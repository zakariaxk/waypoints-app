import Foundation

extension PreviewStore: ReportRepository {
    /// `reports_in_bbox`: unexpired; reports are not filtered by blocks (a hazard is a hazard).
    func liveReports(at date: Date = .now) -> [Report] {
        reports.values.filter { $0.permanent || ($0.expiresAt ?? .distantPast) > date }
    }
    public func reports(in region: MapRegion) async throws -> [Report] {
        _ = try me()
        return liveReports().filter { region.contains($0.coordinate) }.sorted { $0.createdAt > $1.createdAt }
    }
    public func report(_ id: ReportID) async throws -> Report {
        guard let report = reports[id] else { throw WaypointsError.notFound }
        return report
    }
    public func hazards(along path: [Coordinate], bufferMeters: Int) async throws -> [Report] {
        liveReports().filter { report in path.contains { $0.distance(to: report.coordinate) <= Double(bufferMeters) } }
    }
    public func myVote(on report: ReportID) async throws -> Bool? { reportVotes[Pair(report.raw, try me().raw)] }
}

extension PreviewStore: MeetRepository {
    /// `meet_visible`: the host always; otherwise no block either way, then public, friends, or team.
    /// A cancelled meet stays readable by id so it can show as cancelled.
    func canSee(_ meet: Meet) -> Bool {
        guard let me = session?.userID else { return false }
        if meet.hostID == me { return true }
        guard !isBlockedEitherWay(me, meet.hostID) else { return false }
        switch meet.visibility {
        case .public: return true
        case .friends: return areFriends(me, meet.hostID)
        case .team: return meet.teamID.map { isMember($0, me) } ?? false
        }
    }
    func isUpcoming(_ meet: Meet) -> Bool { meet.cancelledAt == nil && meet.endsAt > .now }

    public func meets(in region: MapRegion) async throws -> [Meet] {
        meets.values.filter { canSee($0) && isUpcoming($0) && region.contains($0.coordinate) }
            .sorted { $0.startsAt < $1.startsAt }
    }
    public func meet(_ id: MeetID) async throws -> Meet {
        guard let meet = meets[id], canSee(meet) else { throw WaypointsError.notFound }
        return meet
    }
    public func upcomingMeets(for user: UserID) async throws -> [Meet] {
        let ids = Set(rsvps.filter { $0.userID == user }.map(\.meetID))
        return meets.values.filter { ($0.hostID == user || ids.contains($0.id)) && isUpcoming($0) && canSee($0) }
            .sorted { $0.startsAt < $1.startsAt }
    }
    public func rsvps(for meet: MeetID) async throws -> [MeetRSVP] {
        guard let m = meets[meet], canSee(m) else { return [] }
        return rsvps.filter { $0.meetID == meet }
    }
    public func myRSVP(for meet: MeetID) async throws -> MeetRSVP? {
        let me = try me()
        return rsvps.first { $0.meetID == meet && $0.userID == me }
    }
    /// `meet_rsvps_insert_own` and `meet_rsvp_seat` (MEET-15): a visible meet that has not ended
    /// or been cancelled, your own car; Going past the cap waits, a seat or a place in line is kept.
    public func setRSVP(_ status: RSVPStatus, for meet: MeetID, car: CarID?) async throws {
        let me = try me()
        guard let m = meets[meet], canSee(m) else { throw WaypointsError.notFound }
        guard isUpcoming(m), car.map({ cars[$0]?.ownerID == me }) ?? true else { throw WaypointsError.forbidden }
        let status: RSVPStatus = status == .maybe ? .maybe : .going  // the trigger decides waitlist
        let old = rsvps.first { $0.meetID == meet && $0.userID == me }
        rsvps.removeAll { $0.meetID == meet && $0.userID == me }
        let full = m.capacity.map { cap in rsvps.filter { $0.meetID == meet && $0.status == .going }.count >= cap } ?? false
        let waits = status == .going && old?.status != .going && full
        rsvps.append(MeetRSVP(meetID: meet, userID: me, status: waits ? .waitlist : status, carID: car,
                              onTheWayUntil: old?.onTheWayUntil,
                              waitlistedAt: waits ? (old?.status == .waitlist ? old?.waitlistedAt : nil) ?? .now : nil))
        if old?.status == .going && status != .going { promoteWaitlist(meet) }
    }
    public func clearRSVP(for meet: MeetID) async throws {
        let me = try me()
        let wasGoing = rsvps.contains { $0.meetID == meet && $0.userID == me && $0.status == .going }
        rsvps.removeAll { $0.meetID == meet && $0.userID == me }
        if wasGoing { promoteWaitlist(meet) }
    }
    /// `promote_waitlist`: seats the first in line while there is room, on a meet that is still on.
    func promoteWaitlist(_ meet: MeetID) {
        guard let m = meets[meet], isUpcoming(m) else { return }
        while m.capacity.map({ cap in rsvps.filter { $0.meetID == meet && $0.status == .going }.count < cap }) ?? true,
              let i = rsvps.indices.filter({ rsvps[$0].meetID == meet && rsvps[$0].status == .waitlist })
                  .min(by: { (rsvps[$0].waitlistedAt ?? .distantPast, rsvps[$0].userID.description)
                        < (rsvps[$1].waitlistedAt ?? .distantPast, rsvps[$1].userID.description) }) {
            rsvps[i].status = .going
            rsvps[i].waitlistedAt = nil
        }
    }
    public func venueNotes(near coordinate: Coordinate, meters: Int) async throws -> [VenueNote] {
        venueNotes.filter { visible($0.authorID) && $0.coordinate.distance(to: coordinate) <= Double(meters) }
    }
    /// Like `LiveMeets`, the author is always the caller.
    public func addVenueNote(_ note: VenueNote) async throws -> VenueNote {
        let me = try me()
        try check((note.note ?? "").count <= 120, "note")
        let row = VenueNote(id: note.id, authorID: me, coordinate: note.coordinate, entrance: note.entrance,
                            lotSize: note.lotSize, lit: note.lit, note: note.note, createdAt: note.createdAt)
        venueNotes.append(row)
        return row
    }
    /// Preview: Going to a meet that is on counts as checked in (the gateway writes `meet_checkins`).
    public func isCheckedIn(_ meet: MeetID) async throws -> Bool {
        let me = try me()
        guard let m = meets[meet], m.isHappening() else { return false }
        return rsvps.contains { $0.meetID == meet && $0.userID == me && $0.status == .going }
    }
    public func myChoice(for meet: MeetID) async throws -> CarID? { meetChoices[Pair(meet.raw, try me().raw)] }
    /// `can_pick_car`: a meet or show that is on, you checked in, and the car is Going to it.
    public func setChoice(_ car: CarID?, for meet: MeetID) async throws {
        let me = try me()
        guard let m = meets[meet], [.meet, .show].contains(m.kind), try await isCheckedIn(meet) else {
            throw WaypointsError.forbidden
        }
        if let car {
            guard rsvps.contains(where: { $0.meetID == meet && $0.status == .going && $0.carID == car }) else {
                throw WaypointsError.forbidden
            }
        }
        meetChoices[Pair(meet.raw, me.raw)] = car
    }
    public func comments(on meet: MeetID) async throws -> [MeetComment] {
        meetComments.filter { $0.meetID == meet }.sorted { $0.createdAt < $1.createdAt }
    }
    public func addComment(_ body: String, to meet: MeetID) async throws -> MeetComment {
        let me = try me()
        guard let m = meets[meet], canSee(m) else { throw WaypointsError.forbidden }
        try check((1...300).contains(body.count), "body")
        try limit(meetComments.filter { $0.authorID == me }.map(\.createdAt), max: 30, per: 3600)
        let comment = MeetComment(meetID: meet, authorID: me, body: body)
        meetComments.append(comment)
        return comment
    }
    /// The author or the meet's host.
    public func deleteMeetComment(_ id: CommentID) async throws {
        let me = try me()
        guard let i = meetComments.firstIndex(where: { $0.id == id }) else { throw WaypointsError.notFound }
        guard meetComments[i].authorID == me || meets[meetComments[i].meetID]?.hostID == me else {
            throw WaypointsError.forbidden
        }
        meetComments.remove(at: i)
    }
}

extension PreviewStore: RoadRepository {
    public func roads(in region: MapRegion) async throws -> [Road] {
        roads.values.filter { $0.path.contains(where: region.contains) }.sorted { $0.name < $1.name }
    }
    public func road(_ id: RoadID) async throws -> Road {
        guard let road = roads[id] else { throw WaypointsError.notFound }
        return road
    }
    public func roads(by author: UserID) async throws -> [Road] {
        roads.values.filter { $0.authorID == author }.sorted { $0.createdAt > $1.createdAt }
    }
    /// `roads_length` computes the length; a road needs a name and at least two points.
    public func createRoad(name: String, path: [Coordinate]) async throws -> Road {
        let me = try me()
        try check((1...50).contains(name.count), "name")
        try check(path.count >= 2, "path")
        let length = zip(path, path.dropFirst()).reduce(0.0) { $0 + $1.0.distance(to: $1.1) }
        let road = Road(authorID: me, name: name, path: path, lengthMeters: Int(length.rounded()))
        roads[road.id] = road
        return road
    }
    /// One rating per user per road, each score 1–5; the summary is the mean.
    public func rate(_ road: RoadID, _ rating: RoadRating) async throws {
        let me = try me()
        guard roads[road] != nil else { throw WaypointsError.notFound }
        try check([rating.surface, rating.scenery, rating.traffic].allSatisfy { (1...5).contains($0) }, "rating")
        roadRatings[Pair(road.raw, me.raw)] = rating
        let all = roadRatings.filter { $0.key.a == road.raw }.map(\.value)
        let n = Double(all.count)
        roads[road]?.ratings = RoadRatingSummary(
            surface: all.map { Double($0.surface) }.reduce(0, +) / n,
            scenery: all.map { Double($0.scenery) }.reduce(0, +) / n,
            traffic: all.map { Double($0.traffic) }.reduce(0, +) / n,
            count: all.count)
    }
    public func myRating(for road: RoadID) async throws -> RoadRating? { roadRatings[Pair(road.raw, try me().raw)] }
    public func ratings(for road: RoadID) async throws -> [(user: UserID, rating: RoadRating)] {
        roadRatings.filter { $0.key.a == road.raw }.map { (UserID(raw: $0.key.b), $0.value) }
    }

    public func myLoops() async throws -> [RoadLoop] {
        let me = try me()
        return roadLoops.values.filter { $0.ownerID == me }.sorted { $0.createdAt > $1.createdAt }
    }
    /// `road_loop(id)`: yours, or anyone's you have the id of unless a block stands between you.
    public func loop(_ id: LoopID) async throws -> RoadLoop {
        let me = try me()
        guard let loop = roadLoops[id], loop.ownerID == me || !isBlockedEitherWay(me, loop.ownerID) else {
            throw WaypointsError.notFound
        }
        return loop
    }
    public func saveLoop(_ loop: RoadLoop) async throws -> RoadLoop {
        let me = try me()
        guard loop.ownerID == me, roadLoops[loop.id].map({ $0.ownerID == me }) ?? true else { throw WaypointsError.forbidden }
        try check((1...50).contains(loop.name.count), "name")
        roadLoops[loop.id] = loop
        return loop
    }
    public func deleteLoop(_ id: LoopID) async throws {
        let me = try me()
        guard let loop = roadLoops[id] else { throw WaypointsError.notFound }
        guard loop.ownerID == me else { throw WaypointsError.forbidden }
        roadLoops[id] = nil
    }
}

extension PreviewStore: GatewayService {
    public func updatePrivacy(_ settings: PrivacySettings) async throws {
        let me = try me()
        try check(settings.nearbyLevel != .precise, "nearby_level")
        privacy[me] = settings
    }
    /// A second report of the same kind within 30 m confirms the first instead.
    public func postReport(kind: ReportKind, at coordinate: Coordinate, note: String?) async throws -> Report {
        let me = try me()
        try check((note ?? "").count <= 120, "note")
        if let existing = liveReports().first(where: { $0.kind == kind && $0.coordinate.distance(to: coordinate) <= 30 }) {
            reports[existing.id]?.confirmations += 1
            return reports[existing.id] ?? existing
        }
        let report = Report(authorID: me, kind: kind, coordinate: coordinate, note: note,
                            expiresAt: kind.lifetime.map { Date.now.addingTimeInterval($0) },
                            permanent: kind.lifetime == nil)
        reports[report.id] = report
        return report
    }
    /// The gateway deletes only the author's own report, within 5 minutes; anything else is 404.
    public func undoReport(_ id: ReportID) async throws {
        let me = try me()
        guard let report = reports[id], report.authorID == me, report.createdAt > .now.addingTimeInterval(-300) else {
            throw WaypointsError.notFound
        }
        reports[id] = nil
    }
    /// "Still there" confirms and renews the lifetime; two "gone" votes remove it.
    public func voteReport(_ id: ReportID, stillThere: Bool) async throws {
        let me = try me()
        guard var report = reports[id] else { throw WaypointsError.notFound }
        reportVotes[Pair(id.raw, me.raw)] = stillThere
        if stillThere {
            report.confirmations += 1
            if let lifetime = report.kind.lifetime, !report.permanent {
                report.expiresAt = max(report.expiresAt ?? .now, .now.addingTimeInterval(lifetime))
            }
            reports[id] = report
        } else if reportVotes.filter({ $0.key.a == id.raw && !$0.value }).count >= 2 {
            reports[id] = nil
        }
    }
    public func helpRequests(in region: MapRegion) async throws -> [HelpRequest] {
        _ = try me()
        return helpStore.values.filter { $0.expiresAt > .now && ($0.isMine || region.contains($0.coordinate)) }
    }
    public func helpRequest(_ id: HelpRequestID) async throws -> HelpRequest {
        _ = try me()
        guard let r = helpStore[id], r.expiresAt > .now else { throw WaypointsError.notFound }
        return r
    }
    /// One active request per person.
    public func postHelp(_ draft: HelpDraft) async throws -> HelpRequest {
        let me = try me()
        try check((draft.note ?? "").count <= 120, "note")
        guard !helpStore.values.contains(where: { $0.isMine && $0.expiresAt > .now }) else {
            throw WaypointsError.conflict("already active")
        }
        let r = HelpRequest(requesterID: me, kind: draft.kind, coordinate: draft.coordinate, note: draft.note,
                            showNearby: draft.showNearby, displayName: profiles[me]?.displayName, isMine: true)
        helpStore[r.id] = r
        return r
    }
    public func respondToHelp(_ id: HelpRequestID) async throws -> HelpRequest {
        _ = try me()
        guard var r = helpStore[id], r.expiresAt > .now, !r.isMine else { throw WaypointsError.notFound }
        if !r.isComing { r.isComing = true; r.responderCount += 1 }
        helpStore[id] = r
        return r
    }
    public func endHelp(_ id: HelpRequestID) async throws {
        _ = try me()
        guard helpStore[id]?.isMine == true else { throw WaypointsError.notFound }
        helpStore[id] = nil
    }
    public func extendHelp(_ id: HelpRequestID) async throws -> HelpRequest {
        _ = try me()
        guard var r = helpStore[id], r.isMine, r.expiresAt > .now else { throw WaypointsError.notFound }
        r.expiresAt = .now.addingTimeInterval(HelpRequest.lifetime)
        helpStore[id] = r
        return r
    }
    func checkMeet(_ draft: MeetDraft, host: UserID) throws {
        try check((1...50).contains(draft.title.count), "title")
        try check(draft.placeName.count <= 80, "place_name")
        try check(draft.details.count <= 500, "details")
        try check(draft.endsAt > draft.startsAt, "ends_at")
        try check(draft.capacity.map { $0 > 0 } ?? true, "capacity")
        try check(draft.visibility != .team || draft.teamID != nil, "team_id")
        if draft.visibility == .team, let team = draft.teamID, !isMember(team, host) { throw WaypointsError.forbidden }
    }
    /// Three meets per user per day.
    public func createMeet(_ draft: MeetDraft) async throws -> Meet {
        let me = try me()
        try checkMeet(draft, host: me)
        try limit(meets.values.filter { $0.hostID == me }.map(\.createdAt), max: 3, per: 86_400)
        let meet = Meet(hostID: me, title: draft.title, kind: draft.kind, coordinate: draft.coordinate,
                        placeName: draft.placeName, startsAt: draft.startsAt, endsAt: draft.endsAt,
                        details: draft.details, visibility: draft.visibility, teamID: draft.teamID,
                        recurrence: draft.recurrence, seriesID: draft.recurrence == nil ? nil : UUID(),
                        destination: draft.destination, roadID: draft.roadID, capacity: draft.capacity)
        meets[meet.id] = meet
        return meet
    }
    public func updateMeet(_ id: MeetID, _ draft: MeetDraft) async throws -> Meet {
        let me = try me()
        guard var meet = meets[id] else { throw WaypointsError.notFound }
        guard meet.hostID == me else { throw WaypointsError.forbidden }
        try checkMeet(draft, host: me)
        meet.title = draft.title; meet.kind = draft.kind; meet.coordinate = draft.coordinate
        meet.placeName = draft.placeName; meet.startsAt = draft.startsAt; meet.endsAt = draft.endsAt
        meet.details = draft.details; meet.visibility = draft.visibility; meet.teamID = draft.teamID
        meet.recurrence = draft.recurrence; meet.destination = draft.destination; meet.roadID = draft.roadID
        if draft.recurrence != nil && meet.seriesID == nil { meet.seriesID = UUID() }
        meet.capacity = draft.capacity
        meets[id] = meet
        promoteWaitlist(id)
        return meet
    }
    public func cancelMeet(_ id: MeetID) async throws {
        let me = try me()
        guard let meet = meets[id] else { throw WaypointsError.notFound }
        guard meet.hostID == me else { throw WaypointsError.forbidden }
        meets[id]?.cancelledAt = meet.cancelledAt ?? .now
    }
    public func cancelMeetAndFollowing(_ id: MeetID) async throws {
        let me = try me()
        guard let meet = meets[id] else { throw WaypointsError.notFound }
        guard meet.hostID == me else { throw WaypointsError.forbidden }
        for (key, m) in meets where m.id == id || (meet.seriesID != nil && m.seriesID == meet.seriesID && m.startsAt >= meet.startsAt) {
            meets[key]?.cancelledAt = m.cancelledAt ?? .now
            meets[key]?.recurrence = nil
        }
    }
    public func createConvoy(name: String, destination: ConvoyDestination?, routePolyline: String?) async throws -> ConvoyInvite {
        _ = try me()
        let code = String((0..<6).map { _ in "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".randomElement()! })
        return ConvoyInvite(id: ConvoyID(raw: UUID().uuidString.lowercased()), joinCode: code)
    }
    public func joinConvoy(code: String) async throws -> ConvoyState {
        let me = try me()
        try check(!code.isEmpty, "code")
        let uid = profiles[me]?.uid ?? 0
        return ConvoyState(id: ConvoyID(raw: "preview-\(code.lowercased())"), leaderUID: 2, memberUIDs: [2, 3, uid],
                           destination: ConvoyDestination(coordinate: PreviewSeed.meets[1].coordinate,
                                                          name: PreviewSeed.meets[1].placeName),
                           routePolyline: Data(PreviewSeed.convoyPolyline.utf8),
                           regroup: ConvoyRegroup(coordinate: PreviewSeed.meets[0].coordinate, setAt: .now))
    }
    public func setConvoyDestination(_ id: ConvoyID, _ destination: ConvoyDestination) async throws { _ = try me() }
    public func setConvoyRegroup(_ id: ConvoyID, at coordinate: Coordinate) async throws { _ = try me() }
    public func clearConvoyRegroup(_ id: ConvoyID) async throws { _ = try me() }
    public func endConvoy(_ id: ConvoyID) async throws { _ = try me() }
    public func inviteToConvoy(_ id: ConvoyID, users: [UserID]) async throws { _ = try me() }
    public func voiceToken(for channel: ChannelID) async throws -> VoiceCredentials {
        let me = try me()
        guard canRead(.channel(channel), as: me), channels[channel]?.kind == .voice else { throw WaypointsError.forbidden }
        return VoiceCredentials(url: URL(string: "wss://preview.livekit.invalid")!, token: "preview")
    }
    public func voiceToken(forConvoy convoy: ConvoyID) async throws -> VoiceCredentials {
        _ = try me()
        return VoiceCredentials(url: URL(string: "wss://preview.livekit.invalid")!, token: "preview")
    }
    /// Preview: you are in the first voice channel you can see, alone.
    public func voiceOccupants(_ channels: [ChannelID]) async throws -> [ChannelID: [VoiceOccupant]] {
        let me = try me()
        guard let first = channels.first(where: { canRead(.channel($0), as: me) && self.channels[$0]?.kind == .voice }) else {
            return [:]
        }
        return [first: [VoiceOccupant(userID: me.description, name: profiles[me]?.displayName ?? "")]]
    }
    /// NAV-15: friends only, blocked pairs dropped; with a meet you are Going to, "on the way"
    /// lasts until 20 minutes past the arrival time.
    public func shareETA(_ share: ETAShare) async throws -> ETAShareResult {
        let me = try me()
        var onTheWay = false
        if let meet = share.meet, let i = rsvps.firstIndex(where: { $0.meetID == meet && $0.userID == me && $0.status == .going }) {
            rsvps[i].onTheWayUntil = share.arriveAt.addingTimeInterval(20 * 60)
            onTheWay = true
        }
        let sent = Set(share.recipients).filter { areFriends(me, $0) && !isBlockedEitherWay(me, $0) }.count
        return ETAShareResult(sent: sent, onTheWay: onTheWay)
    }
}
