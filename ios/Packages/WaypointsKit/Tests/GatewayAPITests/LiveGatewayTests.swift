import Core
import Foundation
import Testing
@testable import GatewayAPI

/// The local stack `make test-ios-live` exposes; these suites skip without it.
private enum LiveStack {
    static let env = ProcessInfo.processInfo.environment
    static let supabaseURL = env["WAYPOINTS_TEST_SUPABASE_URL"].flatMap(URL.init(string:))
    static let anonKey = env["WAYPOINTS_TEST_SUPABASE_ANON_KEY"] ?? ""
    static let gatewayURL = env["WAYPOINTS_TEST_GATEWAY_URL"].flatMap(URL.init(string:))
    static var available: Bool { supabaseURL != nil && !anonKey.isEmpty && gatewayURL != nil }

    /// Password sign-in for a seed account (supabase/seed.sql, password `waypoints-dev`).
    static func signIn(_ email: String) async throws -> (token: String, user: UserID) {
        var request = URLRequest(url: supabaseURL!.appending(path: "auth/v1/token")
            .appending(queryItems: [.init(name: "grant_type", value: "password")]))
        request.httpMethod = "POST"
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["email": email, "password": "waypoints-dev"])
        let (data, _) = try await URLSession.shared.data(for: request)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let token = try #require(json["access_token"] as? String)
        let id = try #require((json["user"] as? [String: Any])?["id"] as? String)
        let user = try #require(UserID(string: id))
        return (token, user)
    }

    /// The first voice channel Kenji's teams have, read through PostgREST as him.
    static func voiceChannel(token: String) async throws -> ChannelID? {
        var request = URLRequest(url: supabaseURL!.appending(path: "rest/v1/channels")
            .appending(queryItems: [.init(name: "kind", value: "eq.voice"), .init(name: "select", value: "id"), .init(name: "limit", value: "1")]))
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        return (rows?.first?["id"] as? String).flatMap(ChannelID.init(string:))
    }

    static func service(_ email: String) async throws -> (any GatewayService, UserID) {
        let (token, user) = try await signIn(email)
        let config = AppConfig(supabaseURL: supabaseURL!, supabaseAnonKey: anonKey, gatewayURL: gatewayURL!, appVersion: "test")
        return (GatewayAPI.makeLive(config: config, auth: TokenAuth(token: token)), user)
    }
}

/// `LiveGatewayService` against the local gateway as Kenji and Nick, friends in the seed.
/// Everything a test creates it removes again.
@Suite(.serialized, .enabled(if: LiveStack.available)) struct LiveGatewayTests {
    static let kenji = "kenji.watanabe@waypoints.test"
    static let nick = "nick.ferraro@waypoints.test"
    let here = Coordinate(latitude: 39.3 + Double.random(in: 0..<0.2), longitude: -75.3 + Double.random(in: 0..<0.2))

    @Test func privacyRoundTripsAndRejectsGarbageTokens() async throws {
        let (gw, _) = try await LiveStack.service(Self.kenji)
        try await gw.updatePrivacy(PrivacySettings(ghostUntil: .now.addingTimeInterval(60)))
        try await gw.updatePrivacy(PrivacySettings())     // the seed's values: precise, approx, hidden, off, 15
        let stranger = LiveGatewayService(baseURL: LiveStack.gatewayURL!, auth: TokenAuth(token: "garbage"))
        await #expect(throws: WaypointsError.notSignedIn) { try await stranger.updatePrivacy(PrivacySettings()) }
    }

    @Test func reportsPostVoteAndUndo() async throws {
        let (kenji, _) = try await LiveStack.service(Self.kenji)
        let (nick, _) = try await LiveStack.service(Self.nick)
        let report = try await kenji.postReport(kind: .pothole, at: here, note: "test \(UUID())")
        #expect(report.kind == .pothole)
        #expect(abs(report.coordinate.latitude - here.latitude) < 0.001)
        try await nick.voteReport(report.id, stillThere: true)
        try await kenji.undoReport(report.id)
        await #expect(throws: WaypointsError.self) { try await kenji.undoReport(report.id) }
    }

    @Test func helpRequestLifecycle() async throws {
        let (kenji, _) = try await LiveStack.service(Self.kenji)
        let (nick, _) = try await LiveStack.service(Self.nick)
        let help = try await kenji.postHelp(HelpDraft(kind: .jumpStart, coordinate: here, note: "test"))
        defer { Task { try? await kenji.endHelp(help.id) } }
        #expect(help.isMine && help.kind == .jumpStart)
        let box = MapRegion(minLatitude: here.latitude - 0.05, minLongitude: here.longitude - 0.05,
                            maxLatitude: here.latitude + 0.05, maxLongitude: here.longitude + 0.05)
        #expect(try await nick.helpRequests(in: box).contains { $0.id == help.id })
        #expect(try await nick.helpRequest(help.id).id == help.id)
        let responded = try await nick.respondToHelp(help.id)
        #expect(responded.isComing)
        let extended = try await kenji.extendHelp(help.id)
        #expect(extended.expiresAt >= help.expiresAt)
        try await kenji.endHelp(help.id)
    }

    @Test func meetCreateUpdateCancel() async throws {
        let (kenji, _) = try await LiveStack.service(Self.kenji)
        let start = Date.now.addingTimeInterval(86_400 * 3)
        var draft = MeetDraft(title: "Test meet \(UUID().uuidString.prefix(6))", kind: .meet, coordinate: here,
                              placeName: "Test lot", startsAt: start, endsAt: start.addingTimeInterval(7200))
        let meet = try await kenji.createMeet(draft)
        #expect(meet.title == draft.title)
        draft.title += " moved"
        #expect(try await kenji.updateMeet(meet.id, draft).title == draft.title)
        try await kenji.cancelMeet(meet.id)

        draft.recurrence = .weekly
        let series = try await kenji.createMeet(draft)
        try await kenji.cancelMeetAndFollowing(series.id)
    }

    @Test func convoyLifecycle() async throws {
        let (kenji, _) = try await LiveStack.service(Self.kenji)
        let (nick, nickID) = try await LiveStack.service(Self.nick)
        let destination = ConvoyDestination(coordinate: here, name: "Test end")
        let invite = try await kenji.createConvoy(name: "Test \(UUID().uuidString.prefix(6))", destination: destination)
        defer { Task { try? await kenji.endConvoy(invite.id) } }
        try await kenji.inviteToConvoy(invite.id, users: [nickID])
        let joined = try await nick.joinConvoy(code: invite.joinCode)
        #expect(joined.id == invite.id && joined.memberUIDs.count == 2)
        try await kenji.setConvoyDestination(invite.id, ConvoyDestination(coordinate: here, name: "Elsewhere"))
        try await kenji.setConvoyRegroup(invite.id, at: here)
        try await kenji.clearConvoyRegroup(invite.id)
        _ = try? await kenji.voiceToken(forConvoy: invite.id)   // needs LiveKit; the call itself is the check
        try await kenji.endConvoy(invite.id)
        await #expect(throws: WaypointsError.self) { try await nick.joinConvoy(code: invite.joinCode) }
    }

    @Test func voiceAndETA() async throws {
        let (kenji, _) = try await LiveStack.service(Self.kenji)
        let (_, nickID) = try await LiveStack.service(Self.nick)
        #expect(try await kenji.voiceOccupants([]).isEmpty)
        // A channel that does not exist is refused.
        await #expect(throws: WaypointsError.self) { try await kenji.voiceToken(for: ChannelID()) }
        let (token, _) = try await LiveStack.signIn(Self.kenji)
        let channel = try #require(try await LiveStack.voiceChannel(token: token))
        let occupants = try await kenji.voiceOccupants([channel, ChannelID()])
        let empty = occupants.values.allSatisfy { $0.isEmpty }
        #expect(empty)
        _ = try? await kenji.voiceToken(for: channel)          // needs LiveKit; the call itself is the check
        let result = try await kenji.shareETA(ETAShare(recipients: [nickID], destination: "Test lot",
                                                       arriveAt: .now.addingTimeInterval(900)))
        #expect(result.sent == 1)
    }
}
