import Core
import Foundation
import Testing
@testable import GatewayAPI

/// Paths, methods, and JSON field names are checked against the Go handlers in
/// server/internal/{api,convoy,help,voice,eta,privacy}.

struct TokenAuth: AuthService {
    var token = "tok"
    func sessions() async -> AsyncStream<AuthSession?> { AsyncStream { $0.finish() } }
    func currentSession() async -> AuthSession? { nil }
    func accessToken() async throws -> String {
        if token.isEmpty { throw WaypointsError.notSignedIn }
        return token
    }
    func signInWithApple(idToken: String, nonce: String) async throws -> AuthSession { throw WaypointsError.notSignedIn }
    func sendEmailCode(to email: String) async throws {}
    func verifyEmailCode(_ code: String, email: String) async throws -> AuthSession { throw WaypointsError.notSignedIn }
    func completeOnboarding() async throws {}
    func signOut() async throws {}
    func deleteAccount() async throws {}
}

/// Records every request and answers with one canned response.
actor Gateway {
    private(set) var requests: [URLRequest] = []
    var status = 200
    var body = Data()
    var failure: URLError?

    func respond(_ status: Int, _ json: String) { self.status = status; body = Data(json.utf8) }
    func fail(_ code: URLError.Code) { failure = URLError(code) }

    func handle(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        if let failure { throw failure }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (body, response)
    }

    var last: URLRequest { requests.last! }


    func service(auth: TokenAuth = TokenAuth()) -> LiveGatewayService {
        LiveGatewayService(client: GatewayClient(baseURL: URL(string: "https://gw.test")!, auth: auth) { [self] in
            try await self.handle($0)
        })
    }
}

/// A request's JSON body as a dictionary.
func body(_ request: URLRequest) -> [String: Any] {
    guard let data = request.httpBody else { return [:] }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

let userA = UserID(string: "AAAAAAAA-0000-0000-0000-000000000001")!
let reportID = ReportID(string: "BBBBBBBB-0000-0000-0000-000000000002")!
let meetID = MeetID(string: "CCCCCCCC-0000-0000-0000-000000000003")!
let channelID = ChannelID(string: "DDDDDDDD-0000-0000-0000-000000000004")!
let helpID = HelpRequestID(string: "EEEEEEEE-0000-0000-0000-000000000005")!

let reportJSON = """
{"id":"bbbbbbbb-0000-0000-0000-000000000002","author_id":"aaaaaaaa-0000-0000-0000-000000000001","kind":"police",
 "lat":1.5,"lng":-2.5,"note":null,"confirmations":2,"expires_at":"2026-01-01T10:00:00.123456789Z","permanent":false,
 "created_at":"2026-01-01T09:15:00+01:00"}
"""

let meetJSON = """
{"id":"cccccccc-0000-0000-0000-000000000003","host_id":"aaaaaaaa-0000-0000-0000-000000000001","title":"Cars & Coffee",
 "kind":"track_day","lat":10,"lng":20,"place_name":"Lot","starts_at":"2026-01-01T10:00:00Z","ends_at":"2026-01-01T12:00:00Z",
 "details":"","visibility":"public","team_id":null,"cancelled_at":null,"created_at":"2025-12-01T00:00:00Z",
 "recurrence":"weekly","series_id":"ffffffff-0000-0000-0000-000000000009","destination":{"lat":1,"lng":2,"name":"Pass"},
 "road_id":null,"winner_car_id":null,"capacity":40}
"""

let helpJSON = """
{"id":"eeeeeeee-0000-0000-0000-000000000005","requester_id":null,"kind":"flat_tire","lat":1,"lng":2,"note":null,
 "show_nearby":true,"display_name":null,"car_label":null,"expires_at":"2026-01-01T10:00:00Z",
 "created_at":"2026-01-01T09:00:00Z","mine":false,"coming":true,"responders":null,"responder_count":3}
"""

@Suite struct GatewayRequestTests {
    let gw = Gateway()

    func expectRequest(_ method: String, _ path: String, query: String? = nil) async throws {
        let r = await gw.last
        #expect(r.httpMethod == method)
        #expect(r.url?.path() == path)
        #expect(r.url?.query() == query)
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(r.value(forHTTPHeaderField: "Accept") == "application/json")
    }

    func expectNoBody() async {
        let r = await gw.last
        #expect(r.httpBody == nil)
        #expect(r.value(forHTTPHeaderField: "Content-Type") == nil)
    }

    @Test func privacyAlwaysSendsGhostAndNeverNearbyPrecise() async throws {
        let api = await gw.service()
        var s = PrivacySettings(friendsLevel: .hidden, teamLevel: .precise, nearbyLevel: .approx, notifyMeetsNearby: true,
                                notifyRadiusKm: 25)
        s.nearbyLevel = .precise // bypass the init's guard; the body must still cap it
        try await api.updatePrivacy(s)
        try await expectRequest("PUT", "/v1/privacy")
        let json = body(await gw.last)
        #expect(await gw.last.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(Set(json.keys) == ["friends_level", "team_level", "nearby_level", "ghost_until", "notify_meets_nearby",
                                   "notify_radius_km"])
        #expect(json["friends_level"] as? String == "hidden")
        #expect(json["team_level"] as? String == "precise")
        #expect(json["nearby_level"] as? String == "approx")
        #expect(json["ghost_until"] is NSNull)
        #expect(json["notify_meets_nearby"] as? Bool == true)
        #expect(json["notify_radius_km"] as? Int == 25)

        s.ghostUntil = Date(timeIntervalSince1970: 1_767_225_600.5)
        try await api.updatePrivacy(s)
        #expect(body(await gw.last)["ghost_until"] as? String == "2026-01-01T00:00:00.500Z")
    }

    @Test func reports() async throws {
        let api = await gw.service()
        await gw.respond(201, reportJSON)
        let report = try await api.postReport(kind: .speedCamera, at: Coordinate(latitude: 1.5, longitude: -2.5), note: "x")
        try await expectRequest("POST", "/v1/reports")
        let json = body(await gw.last)
        #expect(Set(json.keys) == ["kind", "lat", "lng", "note"])
        #expect(json["kind"] as? String == "speed_camera")
        #expect(json["lat"] as? Double == 1.5 && json["lng"] as? Double == -2.5)
        #expect(report.id == reportID)
        #expect(report.authorID == userA)
        #expect(report.confirmations == 2 && !report.permanent && report.note == nil)
        #expect(abs(report.expiresAt!.timeIntervalSince1970 - 1_767_261_600.123) < 0.001)
        #expect(report.createdAt == Date(timeIntervalSince1970: 1_767_255_300))

        try await api.voteReport(reportID, stillThere: false)
        try await expectRequest("POST", "/v1/reports/bbbbbbbb-0000-0000-0000-000000000002/vote")
        #expect(body(await gw.last) as NSDictionary == ["still_there": false] as NSDictionary)

        await gw.respond(204, "")
        try await api.undoReport(reportID)
        try await expectRequest("DELETE", "/v1/reports/bbbbbbbb-0000-0000-0000-000000000002")
        await expectNoBody()
    }

    @Test func reportWithoutNoteOmitsIt() async throws {
        let api = await gw.service()
        await gw.respond(201, reportJSON)
        _ = try await api.postReport(kind: .police, at: Coordinate(latitude: 0, longitude: 0), note: nil)
        #expect(body(await gw.last)["note"] == nil)
    }

    @Test func helpRequests() async throws {
        let api = await gw.service()
        await gw.respond(200, "[\(helpJSON)]")
        let list = try await api.helpRequests(in: MapRegion(minLatitude: -1, minLongitude: -2.5, maxLatitude: 3, maxLongitude: 4))
        try await expectRequest("GET", "/v1/help", query: "min_lat=-1.0&min_lng=-2.5&max_lat=3.0&max_lng=4.0")
        await expectNoBody()
        #expect(list.count == 1)
        let h = try #require(list.first)
        #expect(h.id == helpID && h.requesterID == nil && h.kind == .flatTire)
        #expect(h.showNearby && h.isComing && !h.isMine && h.responders.isEmpty && h.responderCount == 3)

        await gw.respond(200, helpJSON)
        _ = try await api.helpRequest(helpID)
        try await expectRequest("GET", "/v1/help/eeeeeeee-0000-0000-0000-000000000005")

        await gw.respond(201, helpJSON)
        _ = try await api.postHelp(HelpDraft(kind: .jumpStart, coordinate: Coordinate(latitude: 1, longitude: 2), showNearby: true))
        try await expectRequest("POST", "/v1/help")
        let json = body(await gw.last)
        #expect(Set(json.keys) == ["kind", "lat", "lng", "show_nearby"])
        #expect(json["kind"] as? String == "jump_start" && json["show_nearby"] as? Bool == true)

        await gw.respond(200, helpJSON)
        _ = try await api.respondToHelp(helpID)
        try await expectRequest("POST", "/v1/help/eeeeeeee-0000-0000-0000-000000000005/respond")
        await expectNoBody()
        _ = try await api.extendHelp(helpID)
        try await expectRequest("PUT", "/v1/help/eeeeeeee-0000-0000-0000-000000000005/extend")
        await expectNoBody()
        await gw.respond(204, "")
        try await api.endHelp(helpID)
        try await expectRequest("DELETE", "/v1/help/eeeeeeee-0000-0000-0000-000000000005")
    }

    @Test func helpResponderNamesDecode() async throws {
        let api = await gw.service()
        let mine = helpJSON.replacingOccurrences(of: "\"responders\":null",
            with: "\"responders\":[{\"user_id\":\"aaaaaaaa-0000-0000-0000-000000000001\",\"display_name\":\"Sam\"}]")
            .replacingOccurrences(of: "\"mine\":false", with: "\"mine\":true")
        await gw.respond(200, mine)
        let h = try await api.helpRequest(helpID)
        #expect(h.isMine)
        #expect(h.responders == [HelpResponder(userID: userA, displayName: "Sam")])
    }

    @Test func meets() async throws {
        let api = await gw.service()
        await gw.respond(201, meetJSON)
        let team = TeamID(string: "12345678-0000-0000-0000-000000000000")!
        let draft = MeetDraft(title: "T", kind: .trackDay, coordinate: Coordinate(latitude: 10, longitude: 20), placeName: "Lot",
                              startsAt: Date(timeIntervalSince1970: 0), endsAt: Date(timeIntervalSince1970: 3600),
                              visibility: .team, teamID: team, recurrence: .monthly,
                              destination: ConvoyDestination(coordinate: Coordinate(latitude: 1, longitude: 2), name: "Pass"),
                              capacity: 5)
        let meet = try await api.createMeet(draft)
        try await expectRequest("POST", "/v1/meets")
        let json = body(await gw.last)
        // Every key the Go meetBody knows; it rejects unknown fields.
        let goFields: Set<String> = ["title", "kind", "lat", "lng", "place_name", "starts_at", "ends_at", "details", "visibility",
                                     "team_id", "recurrence", "time_zone", "destination", "road_id", "capacity"]
        #expect(Set(json.keys).isSubset(of: goFields))
        #expect(json["kind"] as? String == "track_day")
        #expect(json["visibility"] as? String == "team")
        #expect((json["team_id"] as? String)?.lowercased() == team.description)
        #expect(json["recurrence"] as? String == "monthly")
        #expect(json["time_zone"] as? String == TimeZone.current.identifier)
        #expect(json["starts_at"] as? String == "1970-01-01T00:00:00.000Z")
        #expect(json["destination"] as? NSDictionary == ["lat": 1, "lng": 2, "name": "Pass"] as NSDictionary)
        #expect(json["capacity"] as? Int == 5)
        #expect(json["road_id"] == nil)

        #expect(meet.id == meetID && meet.kind == .trackDay && meet.recurrence == .weekly && meet.capacity == 40)
        #expect(meet.destination?.name == "Pass")
        #expect(meet.coordinate == Coordinate(latitude: 10, longitude: 20))

        await gw.respond(200, meetJSON)
        _ = try await api.updateMeet(meetID, draft)
        try await expectRequest("PATCH", "/v1/meets/cccccccc-0000-0000-0000-000000000003")

        await gw.respond(204, "")
        try await api.cancelMeet(meetID)
        try await expectRequest("DELETE", "/v1/meets/cccccccc-0000-0000-0000-000000000003")
        await expectNoBody()
        try await api.cancelMeetAndFollowing(meetID)
        try await expectRequest("DELETE", "/v1/meets/cccccccc-0000-0000-0000-000000000003")
        #expect(body(await gw.last) as NSDictionary == ["scope": "following"] as NSDictionary)
    }

    @Test func convoys() async throws {
        let api = await gw.service()
        await gw.respond(201, #"{"id":"cv1","join_code":"ABC123"}"#)
        let invite = try await api.createConvoy(name: "Sunday", destination: nil, routePolyline: "_p~iF")
        try await expectRequest("POST", "/v1/convoys")
        #expect(body(await gw.last) as NSDictionary == ["name": "Sunday", "route_polyline": "_p~iF"] as NSDictionary)
        #expect(invite == ConvoyInvite(id: ConvoyID(raw: "cv1"), joinCode: "ABC123"))

        await gw.respond(200, """
        {"id":"cv1","join_code":"ABC123","name":"Sunday","leader_id":"x","leader_uid":7,"member_uids":[7,8],
         "destination":{"lat":1,"lng":2,"name":"D"},"route_polyline":"_p~iF",
         "regroup":{"lat":3,"lng":4,"set_at":"2026-01-01T00:00:00Z"},"ended":false}
        """)
        let state = try await api.joinConvoy(code: "ABC123")
        try await expectRequest("POST", "/v1/convoys/join")
        #expect(body(await gw.last) as NSDictionary == ["join_code": "ABC123"] as NSDictionary)
        #expect(state.id == ConvoyID(raw: "cv1") && state.leaderUID == 7 && state.memberUIDs == [7, 8])
        #expect(state.destination == ConvoyDestination(coordinate: Coordinate(latitude: 1, longitude: 2), name: "D"))
        #expect(state.routePolyline == Data("_p~iF".utf8))
        #expect(state.regroup?.coordinate == Coordinate(latitude: 3, longitude: 4))
        #expect(state.regroup?.setAt == Date(timeIntervalSince1970: 1_767_225_600))

        // Go writes a nil slice as null and omits empty destination/regroup.
        await gw.respond(200, #"{"id":"cv1","leader_uid":7,"member_uids":null,"route_polyline":"","ended":true}"#)
        let ended = try await api.joinConvoy(code: "ABC123")
        #expect(ended.memberUIDs.isEmpty && ended.ended && ended.destination == nil && ended.regroup == nil)

        let id = ConvoyID(raw: "cv1")
        await gw.respond(204, "")
        try await api.setConvoyDestination(id, ConvoyDestination(coordinate: Coordinate(latitude: 1, longitude: 2), name: "D"))
        try await expectRequest("PUT", "/v1/convoys/cv1/destination")
        #expect(body(await gw.last) as NSDictionary == ["lat": 1, "lng": 2, "name": "D"] as NSDictionary)
        try await api.setConvoyRegroup(id, at: Coordinate(latitude: 3, longitude: 4))
        try await expectRequest("PUT", "/v1/convoys/cv1/regroup")
        #expect(body(await gw.last) as NSDictionary == ["lat": 3, "lng": 4] as NSDictionary)
        try await api.clearConvoyRegroup(id)
        try await expectRequest("DELETE", "/v1/convoys/cv1/regroup")
        await expectNoBody()
        try await api.inviteToConvoy(id, users: [userA])
        try await expectRequest("POST", "/v1/convoys/cv1/invite")
        let ids = body(await gw.last)["user_ids"] as? [String]
        #expect(ids?.map { $0.lowercased() } == [userA.description])
        try await api.endConvoy(id)
        try await expectRequest("DELETE", "/v1/convoys/cv1")
        await expectNoBody()
    }

    @Test func createConvoyWithDestinationOnly() async throws {
        let api = await gw.service()
        await gw.respond(201, #"{"id":"cv1","join_code":"A"}"#)
        _ = try await api.createConvoy(name: "N", destination: ConvoyDestination(coordinate: Coordinate(latitude: 1, longitude: 2), name: "D"))
        #expect(body(await gw.last) as NSDictionary == ["name": "N", "destination": ["lat": 1, "lng": 2, "name": "D"]] as NSDictionary)
    }

    @Test func voice() async throws {
        let api = await gw.service()
        await gw.respond(200, #"{"url":"wss://lk.test","token":"jwt"}"#)
        let creds = try await api.voiceToken(for: channelID)
        try await expectRequest("POST", "/v1/voice/token")
        // Lowercase, so the room matches the one `voiceOccupants` asks about.
        #expect(body(await gw.last) as NSDictionary == ["channel_id": "dddddddd-0000-0000-0000-000000000004"] as NSDictionary)
        #expect(creds == VoiceCredentials(url: URL(string: "wss://lk.test")!, token: "jwt"))

        _ = try await api.voiceToken(forConvoy: ConvoyID(raw: "cv1"))
        #expect(body(await gw.last) as NSDictionary == ["convoy_id": "cv1"] as NSDictionary)

        await gw.respond(200, #"{"dddddddd-0000-0000-0000-000000000004":[{"user_id":"u1","name":"Sam"}],"not-a-uuid":[]}"#)
        let other = ChannelID(string: "DDDDDDDD-0000-0000-0000-000000000099")!
        let occupants = try await api.voiceOccupants([channelID, other])
        try await expectRequest("GET", "/v1/voice/occupants",
                                query: "channel_ids=dddddddd-0000-0000-0000-000000000004,dddddddd-0000-0000-0000-000000000099")
        #expect(occupants == [channelID: [VoiceOccupant(userID: "u1", name: "Sam")]])
    }

    @Test func noChannelsMeansNoRequest() async throws {
        let api = await gw.service()
        #expect(try await api.voiceOccupants([]).isEmpty)
        #expect(await gw.requests.isEmpty)
    }

    @Test func shareETA() async throws {
        let api = await gw.service()
        await gw.respond(200, #"{"sent":2,"on_the_way":true}"#)
        let result = try await api.shareETA(ETAShare(recipients: [userA], destination: "Lot",
                                                     arriveAt: Date(timeIntervalSince1970: 60), meet: meetID))
        try await expectRequest("POST", "/v1/eta")
        let json = body(await gw.last)
        #expect(Set(json.keys) == ["recipients", "destination", "arrive_at", "meet_id"])
        #expect(json["arrive_at"] as? String == "1970-01-01T00:01:00.000Z")
        #expect((json["meet_id"] as? String)?.lowercased() == meetID.description)
        #expect(result == ETAShareResult(sent: 2, onTheWay: true))

        _ = try await api.shareETA(ETAShare(recipients: [userA], destination: "Lot", arriveAt: .now))
        #expect(body(await gw.last)["meet_id"] == nil)
    }
}

@Suite struct GatewayErrorTests {
    let gw = Gateway()

    func error(_ status: Int, _ body: String) async -> WaypointsError? {
        let api = await gw.service()
        await gw.respond(status, body)
        do { try await api.endHelp(helpID); return nil } catch let e as WaypointsError { return e } catch { return nil }
    }

    @Test func statusMapping() async {
        #expect(await error(401, #"{"error":"unauthorized"}"#) == .notSignedIn)
        #expect(await error(403, #"{"error":"suspended"}"#) == .suspended)
        #expect(await error(403, #"{"error":"leader only"}"#) == .forbidden)
        #expect(await error(404, #"{"error":"not found"}"#) == .notFound)
        #expect(await error(409, #"{"error":"already active"}"#) == .conflict("already active"))
        #expect(await error(400, #"{"error":"title"}"#) == .invalid("title"))
        #expect(await error(422, #"{"message":"m"}"#) == .invalid("m"))
        #expect(await error(429, #"{"error":"rate limited"}"#) == .rateLimited)
        #expect(await error(503, #"{"error":"database unavailable"}"#) == .server("503 database unavailable"))
        #expect(await error(500, "plain text") == .server("500 plain text"))
        #expect(await error(204, "") == nil)
    }

    @Test func networkErrors() async {
        let api = await gw.service()
        for code in [URLError.Code.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .timedOut,
                     .cannotFindHost, .dataNotAllowed] {
            await gw.fail(code)
            await #expect(throws: WaypointsError.offline) { try await api.endHelp(helpID) }
        }
        await gw.fail(.badServerResponse)
        do { try await api.endHelp(helpID); Issue.record("no throw") } catch let e as WaypointsError {
            if case .server = e {} else { Issue.record("got \(e)") }
        } catch { Issue.record("got \(error)") }
    }

    @Test func noTokenSendsNothing() async {
        let api = await gw.service(auth: TokenAuth(token: ""))
        await #expect(throws: WaypointsError.notSignedIn) { try await api.endHelp(helpID) }
        #expect(await gw.requests.isEmpty)
    }

    @Test func malformedResponseIsAServerError() async {
        let api = await gw.service()
        await gw.respond(200, #"{"id":"nope"}"#)
        do { _ = try await api.helpRequest(helpID); Issue.record("no throw") } catch let e as WaypointsError {
            if case .server(let m) = e { #expect(m.hasPrefix("decode")) } else { Issue.record("got \(e)") }
        } catch { Issue.record("got \(error)") }
    }

    @Test func goDates() throws {
        #expect(GatewayClient.parseDate("2026-01-01T00:00:00Z") == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(GatewayClient.parseDate("2026-01-01T00:00:00.5Z") == Date(timeIntervalSince1970: 1_767_225_600.5))
        let nanos = try #require(GatewayClient.parseDate("2026-01-01T02:00:00.123456789+02:00"))
        #expect(abs(nanos.timeIntervalSince1970 - 1_767_225_600.123) < 0.001)
        #expect(GatewayClient.parseDate("2026-01-01") == nil)
        #expect(GatewayClient.parseDate("") == nil)
    }
}
