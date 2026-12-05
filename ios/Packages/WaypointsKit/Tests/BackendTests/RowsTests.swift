import Core
import Foundation
import Testing
@testable import Backend

/// Every row type decoded from JSON shaped like PostgREST's output for the real schema
/// (supabase/migrations): snake_case keys, timestamptz with microseconds and offsets, nulls.
@Suite struct RowsTests {
    @Test func profile() throws {
        let row: ProfileRow = try decode("""
        {"user_id":"\(uA)","uid":42,"handle":"marcus_s2k","display_name":"Marcus","bio":null,
         "avatar_path":"\(uA)/a.jpg","home_region":"South Jersey","marker_icon":"roadster","marker_trail":null,
         "primary_car_id":"\(uB)","birth_year":1994,"accepted_terms_at":"2026-11-09T18:30:00.123456+00:00",
         "created_at":"2026-11-01T00:00:00+00:00","suspended_at":null,"hidden_at":null}
        """)
        let p = row.model
        #expect(p.userID.key == uA)
        #expect(p.uid == 42)
        #expect(p.handle == "marcus_s2k")
        #expect(p.bio == "")
        #expect(p.markerIcon == "roadster")
        #expect(p.primaryCarID?.key == uB)
        #expect(p.birthYear == 1994)
        #expect(p.acceptedTermsAt == utc("2026-11-09T18:30:00.123Z"))
        #expect(p.createdAt == utc("2026-11-01T00:00:00Z"))
    }

    @Test func profileMissingNotNullColumnFails() {
        // marker_icon is NOT NULL: a body without it is a server bug and must not decode.
        #expect(throws: DecodingError.self) {
            let _: ProfileRow = try decode("""
            {"user_id":"\(uA)","uid":1,"handle":"x_y","display_name":"X","created_at":"2026-11-01T00:00:00+00:00"}
            """)
        }
    }

    @Test func privacy() throws {
        let row: PrivacyRow = try decode("""
        {"user_id":"\(uA)","friends_level":"precise","team_level":"approx","nearby_level":"hidden",
         "ghost_until":null,"notify_meets_nearby":true,"notify_radius_km":25,"created_at":"2026-11-01T00:00:00+00:00"}
        """)
        let m = row.model
        #expect(m.friendsLevel == .precise && m.teamLevel == .approx && m.nearbyLevel == .hidden)
        #expect(m.ghostUntil == nil && m.notifyMeetsNearby && m.notifyRadiusKm == 25)
    }

    @Test func friendship() throws {
        let row: FriendshipRow = try decode("""
        {"requester_id":"\(uA)","addressee_id":"\(uB)","status":"pending","created_at":"2026-11-02T10:00:00+00"}
        """)
        #expect(row.model.requesterID.key == uA && row.model.addresseeID.key == uB && row.model.status == .pending)
        #expect(row.model.createdAt == utc("2026-11-02T10:00:00Z"))
    }

    @Test func car() throws {
        let row: CarRow = try decode("""
        {"id":"\(uB)","owner_id":"\(uA)","catalog_variant_id":1201,"year":2004,"make":"Honda","model":"S2000",
         "trim":"AP2","nickname":null,"color_family":"silver","color_hex":"#C0C0C0","paint_name":"Silverstone Metallic",
         "clearance":"lowered","spec_overrides":{"hp":240,"torque":162,"weight":2864,"drivetrain":"rwd","redline":8000,
         "gears":[3.13,2.05,1.48]},"mods":["intake","coilovers"],"sort":0,"created_at":"2026-11-01T00:00:00+00:00",
         "saved_builds":[]}
        """)
        let c = row.car
        #expect(c.id.key == uB && c.ownerID.key == uA && c.catalogVariantID == 1201)
        #expect(c.clearance == .lowered && c.paintName == "Silverstone Metallic" && c.nickname == nil)
        #expect(c.specOverrides.hp == 240 && c.specOverrides.torqueLbFt == 162 && c.specOverrides.weightLb == 2864)
        #expect(c.specOverrides.drivetrain == .rwd && c.specOverrides.redline == 8000)
        #expect(c.specOverrides.gears == [3.13, 2.05, 1.48])
        #expect(c.mods == ["intake", "coilovers"])
    }

    @Test func carWithDefaultJSONColumns() throws {
        let row: CarRow = try decode("""
        {"id":"\(uB)","owner_id":"\(uA)","catalog_variant_id":null,"year":1989,"make":"Ford","model":"Mustang",
         "trim":null,"nickname":null,"color_family":null,"color_hex":null,"paint_name":null,"clearance":"stock",
         "spec_overrides":{},"mods":[],"sort":3,"created_at":"2026-11-01T00:00:00+00:00"}
        """)
        #expect(row.car.specOverrides == SpecOverrides())
        #expect(row.car.mods.isEmpty && row.car.sort == 3 && row.car.catalogVariantID == nil)
    }

    @Test func paintRowReadsSnakeCaseColumn() throws {
        // The bug: a `paint_name` property never matched the decoder's camelCase key, so
        // paint suggestions were always empty.
        let rows: [PaintRow] = try decode(#"[{"paint_name":"Championship White"},{"paint_name":"Rallye Red"}]"#)
        #expect(rows.map(\.paintName) == ["Championship White", "Rallye Red"])
    }

    @Test func carPhoto() throws {
        let row: CarPhotoRow = try decode("""
        {"id":"\(uC)","car_id":"\(uB)","path":"\(uA)/p.jpg","width":null,"height":1536,"sort":2,"created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(row.model.width == 0 && row.model.height == 1536 && row.model.sort == 2 && row.model.carID.key == uB)
    }

    @Test func buildEntry() throws {
        let row: BuildEntryRow = try decode("""
        {"id":"\(uC)","car_id":"\(uB)","happened_on":"2026-03-14","title":"Oil change","body":null,"photo_path":null,
         "mod_id":null,"is_service":true,"odometer":61200,"odometer_unit":"mi","remind_on":"2026-09-14",
         "is_planned":false,"created_at":"2026-03-14T12:00:00.5+00:00"}
        """)
        let e = row.model
        let day = Calendar.current.dateComponents([.year, .month, .day], from: e.happenedOn)
        #expect(day.year == 2026 && day.month == 3 && day.day == 14)
        #expect(e.body == "" && e.isService && e.odometer == 61200 && e.odometerUnit == .mi && !e.isPlanned)
        #expect(e.remindOn.map(PostgresDate.day) == "2026-09-14")
    }

    @Test func buildEntryColumnsExcludeCost() {
        // cost_cents has no SELECT grant (W10-4): naming it would fail every read.
        let columns = LiveGarage.buildEntryColumns.split(separator: ",").map(String.init)
        #expect(!columns.contains("cost_cents"))
        #expect(Set(columns) == ["id", "car_id", "happened_on", "title", "body", "photo_path", "mod_id", "is_service",
                                 "odometer", "odometer_unit", "remind_on", "is_planned", "created_at"])
    }

    @Test func reportFromRPC() throws {
        let row: ReportRow = try decode("""
        {"id":"\(uC)","author_id":"\(uA)","kind":"speed_camera","latitude":39.94,"longitude":-75.02,"note":null,
         "confirmations":3,"expires_at":null,"permanent":true,"created_at":"2026-11-09T18:30:00+00:00"}
        """)
        let r = row.model
        #expect(r.kind == .speedCamera && r.permanent && r.confirmations == 3)
        #expect(r.coordinate == Coordinate(latitude: 39.94, longitude: -75.02))
    }

    @Test func reportFromHazardsAlong() throws {
        // hazards_along returns no author_id or created_at, plus along_m and offset_m.
        let row: ReportRow = try decode("""
        {"id":"\(uC)","kind":"pothole","latitude":40.0,"longitude":-75.1,"note":"deep","confirmations":1,
         "expires_at":"2026-11-10T00:00:00+00:00","permanent":false,"along_m":120,"offset_m":4}
        """)
        #expect(row.model.authorID.raw == nilUUID && row.model.createdAt == .distantPast)
        #expect(row.model.expiresAt == utc("2026-11-10T00:00:00Z"))
    }

    @Test func reportFromTableUsesEWKB() throws {
        let geom = "0101000020E61000004A406DD06E4253C09B42DFC42D884340"
        let row: ReportRow = try decode("""
        {"id":"\(uC)","author_id":"\(uA)","kind":"police","geom":"\(geom)","h3_r7":1,"note":null,"confirmations":1,
         "expires_at":"2026-11-10T00:00:00+00:00","permanent":false,"created_at":"2026-11-09T18:30:00+00:00","hidden_at":null}
        """)
        #expect(abs(row.model.coordinate.latitude - 39.06389676) < 1e-7)
        #expect(abs(row.model.coordinate.longitude - -77.03801356) < 1e-7)
    }

    @Test func meetFromBBoxRPC() throws {
        let row: MeetRow = try decode("""
        {"id":"\(uC)","host_id":"\(uA)","title":"Cars & Coffee","kind":"cruise","latitude":39.9,"longitude":-75.0,
         "place_name":"Wawa","starts_at":"2026-11-14T13:00:00+00:00","ends_at":"2026-11-14T15:00:00+00:00",
         "visibility":"public","team_id":null,"going_count":7,"details":null,"recurrence":"biweekly",
         "series_id":"\(uB)","dest_lat":40.1,"dest_lng":-74.9,"dest_name":"Lake"}
        """)
        let m = row.model
        #expect(m.kind == .cruise && m.recurrence == .biweekly && m.seriesID?.uuidString.lowercased() == uB)
        #expect(m.destination?.coordinate == Coordinate(latitude: 40.1, longitude: -74.9) && m.destination?.name == "Lake")
        #expect(m.details == "" && m.createdAt == .distantPast && m.capacity == nil && m.roadID == nil)
    }

    @Test func meetFromTable() throws {
        let geom = ewkb([(-75.25, 39.75)], line: false)
        let row: MeetRow = try decode("""
        {"id":"\(uC)","host_id":"\(uA)","title":"Team run","kind":"meet","geom":"\(geom)","h3_r7":null,
         "place_name":null,"starts_at":"2026-11-14T13:00:00+00:00","ends_at":"2026-11-14T15:00:00+00:00",
         "details":"bring radios","visibility":"team","team_id":"\(uB)","cancelled_at":null,
         "created_at":"2026-11-01T00:00:00+00:00","recurrence":null,"series_id":null,"time_zone":"America/New_York",
         "dest_lat":null,"dest_lng":null,"dest_name":null,"road_id":"\(uB)","winner_car_id":null,
         "choice_settled_at":null,"capacity":20,"hidden_at":null}
        """)
        let m = row.model
        #expect(m.coordinate == Coordinate(latitude: 39.75, longitude: -75.25))
        #expect(m.teamID?.key == uB && m.roadID?.key == uB && m.capacity == 20 && m.destination == nil)
        #expect(m.placeName == "" && m.details == "bring radios")
    }

    @Test func rsvp() throws {
        let row: RSVPRow = try decode("""
        {"meet_id":"\(uC)","user_id":"\(uA)","status":"waitlist","car_id":null,"created_at":"2026-11-01T00:00:00Z",
         "on_the_way_until":null,"waitlisted_at":"2026-11-02T00:00:00Z"}
        """)
        #expect(row.model.status == .waitlist && row.model.waitlistedAt == utc("2026-11-02T00:00:00Z"))
        #expect(row.model.carID == nil && row.model.onTheWayUntil == nil)
    }

    @Test func venueNote() throws {
        let row: VenueNoteRow = try decode("""
        {"id":"\(uC)","author_id":"\(uA)","latitude":39.9,"longitude":-75.1,"entrance":null,"lot_size":"large",
         "lit":null,"note":null,"distance_m":12,"created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(row.model.entrance == .flat && row.model.lotSize == .large && !row.model.lit)
    }

    @Test func roadFromBBoxRPC() throws {
        let row: RoadRow = try decode("""
        {"id":"\(uC)","author_id":"\(uA)","name":"Route 9","length_m":null,
         "path_geojson":"{\\"type\\":\\"LineString\\",\\"coordinates\\":[[-75.0,39.9],[-75.0,40.0]]}",
         "surface_avg":4.5,"scenery_avg":3.25,"traffic_avg":2,"rating_count":4,"created_at":"2026-11-01T00:00:00Z"}
        """)
        let r = row.model()
        #expect(r.path == [Coordinate(latitude: 39.9, longitude: -75.0), Coordinate(latitude: 40.0, longitude: -75.0)])
        #expect(r.ratings.surface == 4.5 && r.ratings.scenery == 3.25 && r.ratings.traffic == 2 && r.ratings.count == 4)
        // No stored length: measured from the path, about 11.1 km for 0.1 degree of latitude.
        #expect((11_000...11_200).contains(r.lengthMeters))
    }

    @Test func roadFromTableUsesEWKBAndGivenRatings() throws {
        let path = ewkb([(-75.0, 39.9), (-75.1, 39.95), (-75.2, 40.0)], line: true)
        let row: RoadRow = try decode("""
        {"id":"\(uC)","author_id":"\(uA)","name":"Loop","path":"\(path)","length_m":4200,"h3_r7":null,
         "created_at":"2026-11-01T00:00:00Z","hidden_at":null}
        """)
        let summary = RoadRatingSummary(surface: 5, scenery: 4, traffic: 3, count: 1)
        let r = row.model(ratings: summary)
        #expect(r.path.count == 3 && r.path[1] == Coordinate(latitude: 39.95, longitude: -75.1))
        #expect(r.lengthMeters == 4200 && r.ratings == summary)
    }

    @Test func spot() throws {
        let row: SpotRow = try decode("""
        {"id":"\(uC)","spotter_id":"\(uA)","catalog_model_id":null,"year":null,"make":"Porsche","model":"911",
         "photo_path":null,"city":null,"h3_r5":null,"created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(row.spot.catalogModelID == 0 && row.spot.photoPath == "" && row.spot.city == "")
    }

    @Test func teamWithEmbeddedCount() throws {
        let row: TeamRow = try decode("""
        {"id":"\(uC)","owner_id":"\(uA)","name":"Jersey Shore","tag":"JSR","about":null,"icon_path":null,
         "is_public":true,"invite_code":"abc123def0","created_at":"2026-11-01T00:00:00Z","team_members":[{"count":12}]}
        """)
        #expect(row.model.memberCount == 12 && row.model.about == "" && row.model.inviteCode == "abc123def0")
        #expect(teamColumns == "*, team_members(count)")
    }

    @Test func teamRoleMemberChannel() throws {
        let role: TeamRoleRow = try decode("""
        {"id":"\(uC)","team_id":"\(uB)","name":"Lead","color_hex":null,"rank":10,"permissions":63,"created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(role.model.permissions == TeamPermissions(rawValue: 63) && role.model.rank == 10)
        let member: TeamMemberRow = try decode("""
        {"team_id":"\(uB)","user_id":"\(uA)","role_id":null,"joined_at":"2026-11-01T00:00:00Z","created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(member.model.roleID == nil && member.model.userID.key == uA)
        let channel: ChannelRow = try decode("""
        {"id":"\(uC)","team_id":"\(uB)","name":"general","kind":"voice","sort":1,"created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(channel.model.kind == .voice && channel.model.sort == 1)
    }

    @Test func threadAndMessages() throws {
        let thread: ThreadRow = try decode("""
        {"id":"\(uC)","kind":"listing","listing_id":"\(uB)","a_id":"\(uA)","b_id":"\(uB)","created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(thread.model(unread: 1).listingID?.key == uB && thread.model(unread: 1).unreadCount == 1)
        let inThread: MessageRow = try decode("""
        {"id":9007199254740993,"channel_id":null,"thread_id":"\(uC)","author_id":"\(uA)","body":"",
         "attachment_path":"\(uA)/x.jpg","deleted_at":null,"created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(inThread.model?.id.raw == 9_007_199_254_740_993)
        #expect(inThread.model?.target == .thread(ThreadID(raw: UUID(uuidString: uC)!)))
        let inChannel: MessageRow = try decode("""
        {"id":5,"channel_id":"\(uB)","thread_id":null,"author_id":"\(uA)","body":"hi","attachment_path":null,
         "deleted_at":"2026-11-01T01:00:00Z","created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(inChannel.model?.target == .channel(ChannelID(raw: UUID(uuidString: uB)!)))
        #expect(inChannel.model?.deletedAt != nil)
        let orphan: MessageRow = try decode("""
        {"id":6,"channel_id":null,"thread_id":null,"author_id":"\(uA)","body":"x","attachment_path":null,
         "deleted_at":null,"created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(orphan.model == nil)
    }

    @Test func readMarker() throws {
        let rows: [ReadMarkerRow] = try decode("""
        [{"channel_id":"\(uB)","thread_id":null,"last_read_message_id":77}]
        """)
        #expect(rows[0].lastReadMessageId == 77 && rows[0].threadId == nil)
    }

    @Test func postSortsPhotos() throws {
        let row: PostRow = try decode("""
        {"id":"\(uC)","author_id":"\(uA)","car_id":null,"meet_id":"\(uB)","road_id":null,"video_path":null,
         "poster_path":null,"caption":null,"duration_ms":null,"like_count":3,"comment_count":1,
         "created_at":"2026-11-01T00:00:00Z","hidden_at":null,
         "post_photos":[{"path":"b.jpg","sort":1},{"path":"a.jpg","sort":0}]}
        """)
        let p = row.model(liked: true)
        #expect(p.photoPaths == ["a.jpg", "b.jpg"] && p.videoPath == nil && p.posterPath == "" && p.durationMs == 0)
        #expect(p.likedByMe && p.likeCount == 3 && p.meetID?.key == uB)
    }

    @Test func comments() throws {
        let c: CommentRow = try decode("""
        {"id":"\(uC)","post_id":"\(uB)","author_id":"\(uA)","body":"clean","created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(c.model.postID.key == uB && c.model.body == "clean")
        let m: MeetCommentRow = try decode("""
        {"id":"\(uC)","meet_id":"\(uB)","author_id":"\(uA)","body":"see you","created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(m.model.meetID.key == uB)
    }

    @Test func showdown() throws {
        let row: ShowdownRow = try decode("""
        {"car_id":"\(uB)","rating":1250,"wins":4,"losses":2,"class":"classic","created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(row.model.showdownClass == .classic && row.model.rating == 1250 && row.model.losses == 2)
    }

    @Test func listing() throws {
        let row: ListingRow = try decode("""
        {"id":"\(uC)","seller_id":"\(uA)","kind":"part","title":"Coilovers","price_cents":90000,"condition":"for_parts",
         "description":null,"fits_make":"BMW","fits_model":null,"fits_year_from":1999,"fits_year_to":null,
         "car_id":null,"region":null,"h3_r5":null,"status":"active","created_at":"2026-11-01T00:00:00Z",
         "category":"suspension","lat_c":39.9,"lng_c":-75.0,"updated_at":"2026-11-05T00:00:00Z","hidden_at":null,
         "listing_photos":[{"id":"\(uB)","path":"2.jpg","sort":2},{"id":"\(uA)","path":"1.jpg","sort":0}]}
        """)
        let l = row.model(saved: true)
        #expect(l.condition == .forParts && l.category == .suspension && l.savedByMe)
        #expect(l.fits == Fitment(make: "BMW", model: nil, yearFrom: 1999, yearTo: nil))
        #expect(l.photos.map(\.path) == ["1.jpg", "2.jpg"] && l.region == "" && l.description == "")
        #expect(l.updatedAt == utc("2026-11-05T00:00:00Z"))
    }

    @Test func listingWithoutFitment() throws {
        let row: ListingRow = try decode("""
        {"id":"\(uC)","seller_id":"\(uA)","kind":"wanted","title":"WTB","price_cents":0,"condition":"used",
         "description":"","fits_make":null,"fits_model":"ignored","fits_year_from":null,"fits_year_to":null,
         "car_id":null,"region":"PA","status":"sold","created_at":"2026-11-01T00:00:00Z","category":null,
         "updated_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(row.model(saved: false).fits == nil && row.model(saved: false).photos.isEmpty)
        #expect(row.model(saved: false).kind == .wanted && row.model(saved: false).status == .sold)
    }

    @Test func achievementAndRace() throws {
        let a: AchievementRow = try decode("""
        {"user_id":"\(uA)","key":"first_meet","earned_at":"2026-11-01T00:00:00Z","created_at":"2026-11-01T00:00:00Z"}
        """)
        #expect(a.model.key == "first_meet")
        let r: RaceResultRow = try decode("""
        {"id":"\(uC)","user_id":"\(uA)","car_id":"\(uB)","mods":[],"reaction_ms":null,"et_ms":12345,
         "trap_mph_x10":1101,"sixty_ft_ms":null,"input_log":"\\\\x00ff10","created_at":"2026-11-01T00:00:00Z",
         "model_version":2}
        """)
        #expect(r.model.inputLog == Data([0x00, 0xFF, 0x10]) && r.model.reactionMs == 0 && r.model.modelVersion == 2)
        #expect(r.model.etMs == 12345 && r.model.trapMphX10 == 1101 && r.model.sixtyFtMs == 0)
    }

    @Test func guide() throws {
        let row: GuideRow = try decode("""
        {"id":"\(uC)","task":"Oil change","make":"Honda","model":"S2000","variant_id":null,"difficulty":1,
         "time_min_minutes":30,"time_max_minutes":60,"tools":["17mm socket"],
         "parts":[{"name":"Oil filter","est_cost_cents_low":800,"est_cost_cents_high":1400,"part_number":"15400-PCX-004"},
                  {"name":"Oil","est_cost_cents_low":4500,"est_cost_cents_high":7000,"part_number":null}],
         "steps":["Drain","Fill"],"tradeoffs":null,"mistakes":null,"sources":["https://example.com/a"],
         "linked_mod_ids":[],"votes_count":5,"created_at":"2026-11-01T00:00:00Z"}
        """)
        let g = row.guide
        #expect(g.parts == [GuidePart(name: "Oil filter", estCostCentsLow: 800, estCostCentsHigh: 1400, partNumber: "15400-PCX-004"),
                            GuidePart(name: "Oil", estCostCentsLow: 4500, estCostCentsHigh: 7000)])
        #expect(g.sources == [URL(string: "https://example.com/a")!] && g.votesCount == 5 && g.steps.count == 2)
    }

    @Test func notificationPrefsSelectList() throws {
        // LiveProfiles selects exactly these columns; Core's synthesized Decodable needs every key.
        let prefs: NotificationPrefs = try decode("""
        {"friend_requests":false,"messages":true,"mentions":true,"convoy_invites":false,"meet_reminders":true}
        """)
        #expect(!prefs.friendRequests && !prefs.convoyInvites && prefs.meetReminders)
    }

    @Test func idAndCountRows() throws {
        let id: IDRow = try decode(#"{"id":"\#(uA)"}"#)
        #expect(id.id.uuidString.lowercased() == uA)
        let count: [CountRow] = try decode(#"[{"count":3}]"#)
        #expect(count[0].count == 3)
    }
}
