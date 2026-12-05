import Core
import Foundation
import Supabase

/// Arguments of the `*_in_bbox` RPCs.
private struct BBox: Encodable, Sendable {
    let minLng: Double, minLat: Double, maxLng: Double, maxLat: Double
    init(_ r: MapRegion) {
        minLng = r.minLongitude; minLat = r.minLatitude; maxLng = r.maxLongitude; maxLat = r.maxLatitude
    }
}

/// `meets` (read; writes go through the gateway), `meet_rsvps`, `venue_notes`.
struct LiveMeets: MeetRepository {
    let ctx: BackendContext

    func meets(in region: MapRegion) async throws -> [Meet] {
        try await ctx.run {
            let rows: [MeetRow] = try await ctx.client.rpc("meets_in_bbox", params: BBox(region)).execute().value
            return rows.map(\.model)
        }
    }

    func meet(_ id: MeetID) async throws -> Meet {
        try await ctx.run {
            let row: MeetRow = try await ctx.table("meets").select().eq("id", value: id.key).single().execute().value
            return row.model
        }
    }

    func upcomingMeets(for user: UserID) async throws -> [Meet] {
        try await ctx.run {
            struct Row: Decodable { let meetId: UUID }
            // Newest 100 RSVPs keep the `in` filter inside a URL; a user attends far fewer.
            let rsvps: [Row] = try await ctx.table("meet_rsvps").select("meet_id").eq("user_id", value: user.key)
                .order("created_at", ascending: false).limit(100).execute().value
            var filter = "host_id.eq.\(user.key)"
            if !rsvps.isEmpty {
                filter += ",id.in.(\(rsvps.map { $0.meetId.uuidString.lowercased() }.joined(separator: ",")))"
            }
            let rows: [MeetRow] = try await ctx.table("meets").select().or(filter)
                .gt("ends_at", value: Date.now).is("cancelled_at", value: nil)
                .order("starts_at").limit(100).execute().value
            return rows.map(\.model)
        }
    }

    func rsvps(for meet: MeetID) async throws -> [MeetRSVP] {
        try await ctx.run {
            let rows: [RSVPRow] = try await ctx.table("meet_rsvps").select().eq("meet_id", value: meet.key)
                .order("created_at").limit(1000).execute().value
            return rows.map(\.model)
        }
    }

    func myRSVP(for meet: MeetID) async throws -> MeetRSVP? {
        let me = try ctx.me()
        return try await ctx.run {
            let rows: [RSVPRow] = try await ctx.table("meet_rsvps").select().eq("meet_id", value: meet.key)
                .eq("user_id", value: me.key).limit(1).execute().value
            return rows.first?.model
        }
    }

    func setRSVP(_ status: RSVPStatus, for meet: MeetID, car: CarID?) async throws {
        let me = try ctx.me()
        struct Body: Encodable { let meetId: UUID; let userId: UUID; let status: RSVPStatus; let carId: Nullable<UUID> }
        try await ctx.run {
            _ = try await ctx.table("meet_rsvps")
                .upsert(Body(meetId: meet.raw, userId: me.raw, status: status, carId: .init(car?.raw)),
                        onConflict: "meet_id,user_id", returning: .minimal)
                .execute()
        }
    }

    func clearRSVP(for meet: MeetID) async throws {
        let me = try ctx.me()
        try await ctx.run {
            _ = try await ctx.table("meet_rsvps").delete(returning: .minimal).eq("meet_id", value: meet.key)
                .eq("user_id", value: me.key).execute()
        }
    }

    func venueNotes(near coordinate: Coordinate, meters: Int) async throws -> [VenueNote] {
        struct Params: Encodable { let lng: Double; let lat: Double; let meters: Int }
        return try await ctx.run {
            let rows: [VenueNoteRow] = try await ctx.client
                .rpc("venue_notes_near", params: Params(lng: coordinate.longitude, lat: coordinate.latitude, meters: meters))
                .execute().value
            return rows.map(\.model)
        }
    }

    func addVenueNote(_ note: VenueNote) async throws -> VenueNote {
        let me = try ctx.me()
        struct Body: Encodable {
            let id: UUID; let authorId: UUID; let geom: String; let entrance: EntranceGrade; let lotSize: LotSize
            let lit: Bool; let note: Nullable<String>
        }
        let body = Body(id: note.id.raw, authorId: me.raw, geom: Geo.ewkt(note.coordinate), entrance: note.entrance,
                        lotSize: note.lotSize, lit: note.lit, note: .init(note.note))
        return try await ctx.run {
            let row: VenueNoteRow = try await ctx.table("venue_notes").insert(body, returning: .representation)
                .select().single().execute().value
            return row.model
        }
    }

    func isCheckedIn(_ meet: MeetID) async throws -> Bool {
        let me = try ctx.me()
        return try await ctx.run {
            struct Row: Decodable { let userId: UUID }
            let rows: [Row] = try await ctx.table("meet_checkins").select("user_id").eq("meet_id", value: meet.key)
                .eq("user_id", value: me.key).limit(1).execute().value
            return !rows.isEmpty
        }
    }

    func myChoice(for meet: MeetID) async throws -> CarID? {
        let me = try ctx.me()
        return try await ctx.run {
            struct Row: Decodable { let carId: UUID }
            let rows: [Row] = try await ctx.table("meet_votes").select("car_id").eq("meet_id", value: meet.key)
                .eq("voter_id", value: me.key).limit(1).execute().value
            return rows.first.map { CarID(raw: $0.carId) }
        }
    }

    func setChoice(_ car: CarID?, for meet: MeetID) async throws {
        let me = try ctx.me()
        struct Body: Encodable { let meetId: UUID; let voterId: UUID; let carId: UUID }
        try await ctx.run {
            if let car {
                _ = try await ctx.table("meet_votes")
                    .upsert(Body(meetId: meet.raw, voterId: me.raw, carId: car.raw), onConflict: "meet_id,voter_id",
                            returning: .minimal)
                    .execute()
            } else {
                _ = try await ctx.table("meet_votes").delete(returning: .minimal).eq("meet_id", value: meet.key)
                    .eq("voter_id", value: me.key).execute()
            }
        }
    }

    func comments(on meet: MeetID) async throws -> [MeetComment] {
        try await ctx.run {
            let rows: [MeetCommentRow] = try await ctx.table("meet_comments").select().eq("meet_id", value: meet.key)
                .order("created_at").limit(200).execute().value
            return rows.map(\.model)
        }
    }

    func addComment(_ body: String, to meet: MeetID) async throws -> MeetComment {
        let me = try ctx.me()
        struct Body: Encodable { let meetId: UUID; let authorId: UUID; let body: String }
        return try await ctx.run {
            let row: MeetCommentRow = try await ctx.table("meet_comments")
                .insert(Body(meetId: meet.raw, authorId: me.raw, body: body))
                .select().single().execute().value
            return row.model
        }
    }

    func deleteMeetComment(_ id: CommentID) async throws {
        try await ctx.run { _ = try await ctx.table("meet_comments").delete(returning: .minimal).eq("id", value: id.key).execute() }
    }
}

/// `reports` (read). Posting and voting go through the gateway.
struct LiveReports: ReportRepository {
    let ctx: BackendContext

    func reports(in region: MapRegion) async throws -> [Report] {
        try await ctx.run {
            let rows: [ReportRow] = try await ctx.client.rpc("reports_in_bbox", params: BBox(region)).execute().value
            return rows.map(\.model)
        }
    }

    func report(_ id: ReportID) async throws -> Report {
        try await ctx.run {
            let row: ReportRow = try await ctx.table("reports").select().eq("id", value: id.key).single().execute().value
            return row.model
        }
    }

    func hazards(along path: [Coordinate], bufferMeters: Int) async throws -> [Report] {
        guard path.count >= 2 else { return [] }
        struct Params: Encodable { let path: String; let bufferM: Int }
        return try await ctx.run {
            let rows: [ReportRow] = try await ctx.client
                .rpc("hazards_along", params: Params(path: Geo.ewkt(path), bufferM: bufferMeters)).execute().value
            return rows.map(\.model)
        }
    }

    /// `report_votes` is service-role only (section 5.3), so the client cannot read its own
    /// vote back; features keep the choice locally after voting through the gateway.
    func myVote(on report: ReportID) async throws -> Bool? { nil }
}

/// `roads`, `road_ratings`.
struct LiveRoads: RoadRepository {
    let ctx: BackendContext

    func roads(in region: MapRegion) async throws -> [Road] {
        try await ctx.run {
            let rows: [RoadRow] = try await ctx.client.rpc("roads_in_bbox", params: BBox(region)).execute().value
            return rows.map { $0.model() }
        }
    }

    private func summary(_ road: UUID) async throws -> RoadRatingSummary {
        // 10k cap keeps the average honest while bounding a very popular road's read.
        let ratings: [RoadRatingRow] = try await ctx.table("road_ratings").select("surface, scenery, traffic")
            .eq("road_id", value: road).limit(10000).execute().value
        guard !ratings.isEmpty else { return RoadRatingSummary() }
        let n = Double(ratings.count)
        func avg(_ k: KeyPath<RoadRatingRow, Int>) -> Double {
            (Double(ratings.reduce(0) { $0 + $1[keyPath: k] }) / n * 10).rounded() / 10
        }
        return RoadRatingSummary(surface: avg(\.surface), scenery: avg(\.scenery), traffic: avg(\.traffic),
                                 count: ratings.count)
    }

    func road(_ id: RoadID) async throws -> Road {
        try await ctx.run {
            let row: RoadRow = try await ctx.table("roads").select().eq("id", value: id.key).single().execute().value
            return row.model(ratings: try await summary(row.id))
        }
    }

    func roads(by author: UserID) async throws -> [Road] {
        try await ctx.run {
            let rows: [RoadRow] = try await ctx.table("roads").select().eq("author_id", value: author.key)
                .order("created_at", ascending: false).limit(100).execute().value
            let sums = try await summaries(rows.map(\.id))
            return rows.map { $0.model(ratings: sums[$0.id] ?? RoadRatingSummary()) }
        }
    }

    /// Ratings for many roads in one query (was one `road_ratings` read per road).
    private func summaries(_ roads: [UUID]) async throws -> [UUID: RoadRatingSummary] {
        guard !roads.isEmpty else { return [:] }
        struct Rated: Decodable { let roadId: UUID; let surface: Int; let scenery: Int; let traffic: Int }
        let rows: [Rated] = try await ctx.table("road_ratings").select("road_id, surface, scenery, traffic")
            .in("road_id", values: roads.map { $0.uuidString.lowercased() }).limit(5000).execute().value
        var grouped: [UUID: [(Int, Int, Int)]] = [:]
        for r in rows { grouped[r.roadId, default: []].append((r.surface, r.scenery, r.traffic)) }
        var out: [UUID: RoadRatingSummary] = [:]
        for (id, rs) in grouped {
            let n = Double(rs.count)
            out[id] = RoadRatingSummary(
                surface: (Double(rs.reduce(0) { $0 + $1.0 }) / n * 10).rounded() / 10,
                scenery: (Double(rs.reduce(0) { $0 + $1.1 }) / n * 10).rounded() / 10,
                traffic: (Double(rs.reduce(0) { $0 + $1.2 }) / n * 10).rounded() / 10,
                count: rs.count)
        }
        return out
    }

    func createRoad(name: String, path: [Coordinate]) async throws -> Road {
        let me = try ctx.me()
        guard path.count >= 2 else { throw WaypointsError.invalid("path") }
        struct Body: Encodable { let authorId: UUID; let name: String; let path: String; let lengthM: Int }
        return try await ctx.run {
            let row: RoadRow = try await ctx.table("roads")
                .insert(Body(authorId: me.raw, name: name, path: Geo.ewkt(path), lengthM: Geo.length(of: path)),
                        returning: .representation)
                .select().single().execute().value
            return row.model(ratings: RoadRatingSummary())
        }
    }

    func rate(_ road: RoadID, _ rating: RoadRating) async throws {
        let me = try ctx.me()
        struct Body: Encodable { let roadId: UUID; let userId: UUID; let surface: Int; let scenery: Int; let traffic: Int }
        let clamp = { (v: Int) in min(max(v, 1), 5) }
        try await ctx.run {
            _ = try await ctx.table("road_ratings")
                .upsert(Body(roadId: road.raw, userId: me.raw, surface: clamp(rating.surface),
                             scenery: clamp(rating.scenery), traffic: clamp(rating.traffic)),
                        onConflict: "road_id,user_id", returning: .minimal)
                .execute()
        }
    }

    func myRating(for road: RoadID) async throws -> RoadRating? {
        let me = try ctx.me()
        return try await ctx.run {
            let rows: [RoadRatingRow] = try await ctx.table("road_ratings").select("surface, scenery, traffic")
                .eq("road_id", value: road.key).eq("user_id", value: me.key).limit(1).execute().value
            return rows.first.map { RoadRating(surface: $0.surface, scenery: $0.scenery, traffic: $0.traffic) }
        }
    }

    func ratings(for road: RoadID) async throws -> [(user: UserID, rating: RoadRating)] {
        try await ctx.run {
            struct Row: Decodable { let userId: UUID; let surface: Int; let scenery: Int; let traffic: Int }
            let rows: [Row] = try await ctx.table("road_ratings").select("user_id, surface, scenery, traffic")
                .eq("road_id", value: road.key).limit(1000).execute().value
            return rows.map { (UserID(raw: $0.userId), RoadRating(surface: $0.surface, scenery: $0.scenery, traffic: $0.traffic)) }
        }
    }
}

/// `spots`. City level only; there is no coordinate column to leak.
struct LiveSpots: SpotRepository {
    let ctx: BackendContext

    func spots(by spotter: UserID) async throws -> [Spot] {
        try await ctx.run {
            let rows: [SpotRow] = try await ctx.table("spots").select().eq("spotter_id", value: spotter.key)
                .order("created_at", ascending: false).limit(200).execute().value
            return rows.map(\.spot)
        }
    }

    func addSpot(_ spot: Spot) async throws -> Spot {
        let me = try ctx.me()
        struct Body: Encodable {
            let id: UUID; let spotterId: UUID; let catalogModelId: Int64?; let year: Int?; let make: String
            let model: String; let photoPath: String?; let city: String?
        }
        let body = Body(id: spot.id.raw, spotterId: me.raw, catalogModelId: spot.catalogModelID > 0 ? spot.catalogModelID : nil,
                        year: spot.year, make: spot.make, model: spot.model,
                        photoPath: spot.photoPath.isEmpty ? nil : spot.photoPath, city: spot.city.isEmpty ? nil : spot.city)
        return try await ctx.run {
            let row: SpotRow = try await ctx.table("spots").insert(body, returning: .representation)
                .select().single().execute().value
            return row.spot
        }
    }

    /// `spots_delete_own` (W11-H) grants the owner delete; insert stays owner-only.
    func deleteSpot(_ id: SpotID) async throws {
        try await ctx.run {
            _ = try await ctx.table("spots").delete(returning: .minimal).eq("id", value: id.key).execute()
        }
    }
}
