import Core
import Foundation

/// `GatewayService` against the Go gateway. Request and response shapes follow plan section 6;
/// coordinates are plain `lat`/`lng` degrees in JSON.
public struct LiveGatewayService: GatewayService {
    private let client: GatewayClient

    public init(baseURL: URL, auth: any AuthService) {
        let session = URLSession(configuration: .ephemeral)
        client = GatewayClient(baseURL: baseURL, auth: auth) { try await session.data(for: $0) }
    }

    init(client: GatewayClient) { self.client = client }

    // MARK: Privacy

    public func updatePrivacy(_ settings: PrivacySettings) async throws {
        try await client.send("PUT", "v1/privacy", body: PrivacyBody(settings))
    }

    // MARK: Reports

    public func postReport(kind: ReportKind, at coordinate: Coordinate, note: String?) async throws -> Report {
        try await client.send("POST", "v1/reports",
                              body: ReportBody(kind: kind, lat: coordinate.latitude, lng: coordinate.longitude, note: note),
                              as: ReportDTO.self).model
    }

    public func voteReport(_ id: ReportID, stillThere: Bool) async throws {
        try await client.send("POST", "v1/reports/\(id)/vote", body: VoteBody(stillThere: stillThere))
    }

    public func undoReport(_ id: ReportID) async throws {
        try await client.send("DELETE", "v1/reports/\(id)")
    }

    // MARK: Help requests

    public func helpRequests(in region: MapRegion) async throws -> [HelpRequest] {
        let query = [
            URLQueryItem(name: "min_lat", value: String(region.minLatitude)),
            URLQueryItem(name: "min_lng", value: String(region.minLongitude)),
            URLQueryItem(name: "max_lat", value: String(region.maxLatitude)),
            URLQueryItem(name: "max_lng", value: String(region.maxLongitude)),
        ]
        return try await client.send("GET", "v1/help", body: GatewayClient.Empty?.none, query: query, as: [HelpDTO].self)
            .map(\.model)
    }

    public func helpRequest(_ id: HelpRequestID) async throws -> HelpRequest {
        try await client.send("GET", "v1/help/\(id)", body: GatewayClient.Empty?.none, as: HelpDTO.self).model
    }

    public func postHelp(_ draft: HelpDraft) async throws -> HelpRequest {
        try await client.send("POST", "v1/help", body: HelpBody(draft), as: HelpDTO.self).model
    }

    public func respondToHelp(_ id: HelpRequestID) async throws -> HelpRequest {
        try await client.send("POST", "v1/help/\(id)/respond", body: GatewayClient.Empty?.none, as: HelpDTO.self).model
    }

    public func endHelp(_ id: HelpRequestID) async throws {
        try await client.send("DELETE", "v1/help/\(id)")
    }

    public func extendHelp(_ id: HelpRequestID) async throws -> HelpRequest {
        try await client.send("PUT", "v1/help/\(id)/extend", body: GatewayClient.Empty?.none, as: HelpDTO.self).model
    }

    // MARK: Meets

    public func createMeet(_ draft: MeetDraft) async throws -> Meet {
        try await client.send("POST", "v1/meets", body: MeetBody(draft), as: MeetDTO.self).model
    }

    public func updateMeet(_ id: MeetID, _ draft: MeetDraft) async throws -> Meet {
        try await client.send("PATCH", "v1/meets/\(id)", body: MeetBody(draft), as: MeetDTO.self).model
    }

    public func cancelMeet(_ id: MeetID) async throws {
        try await client.send("DELETE", "v1/meets/\(id)")
    }

    public func cancelMeetAndFollowing(_ id: MeetID) async throws {
        try await client.send("DELETE", "v1/meets/\(id)", body: CancelMeetBody(scope: "following"))
    }

    // MARK: Convoys

    public func createConvoy(name: String, destination: ConvoyDestination?, routePolyline: String?) async throws -> ConvoyInvite {
        try await client.send("POST", "v1/convoys",
                              body: CreateConvoyBody(name: name, destination: destination.map(PlaceDTO.init),
                                                     routePolyline: routePolyline),
                              as: ConvoyInvite.self)
    }

    public func joinConvoy(code: String) async throws -> ConvoyState {
        try await client.send("POST", "v1/convoys/join", body: JoinConvoyBody(joinCode: code), as: ConvoyDTO.self).model
    }

    public func setConvoyDestination(_ id: ConvoyID, _ destination: ConvoyDestination) async throws {
        try await client.send("PUT", "v1/convoys/\(id.raw)/destination", body: PlaceDTO(destination))
    }

    public func setConvoyRegroup(_ id: ConvoyID, at coordinate: Coordinate) async throws {
        try await client.send("PUT", "v1/convoys/\(id.raw)/regroup",
                              body: PointDTO(lat: coordinate.latitude, lng: coordinate.longitude))
    }

    public func clearConvoyRegroup(_ id: ConvoyID) async throws {
        try await client.send("DELETE", "v1/convoys/\(id.raw)/regroup")
    }

    public func inviteToConvoy(_ id: ConvoyID, users: [UserID]) async throws {
        try await client.send("POST", "v1/convoys/\(id.raw)/invite", body: InviteBody(userIds: users))
    }

    public func endConvoy(_ id: ConvoyID) async throws {
        try await client.send("DELETE", "v1/convoys/\(id.raw)")
    }

    // MARK: Voice

    public func voiceToken(for channel: ChannelID) async throws -> VoiceCredentials {
        try await client.send("POST", "v1/voice/token", body: VoiceBody(channelId: channel.description), as: VoiceCredentials.self)
    }

    public func voiceToken(forConvoy convoy: ConvoyID) async throws -> VoiceCredentials {
        try await client.send("POST", "v1/voice/token", body: ConvoyVoiceBody(convoyId: convoy), as: VoiceCredentials.self)
    }

    public func voiceOccupants(_ channels: [ChannelID]) async throws -> [ChannelID: [VoiceOccupant]] {
        guard !channels.isEmpty else { return [:] }
        let query = [URLQueryItem(name: "channel_ids", value: channels.map(\.description).joined(separator: ","))]
        let raw = try await client.send("GET", "v1/voice/occupants", body: GatewayClient.Empty?.none, query: query,
                                        as: [String: [VoiceOccupantDTO]].self)
        var out: [ChannelID: [VoiceOccupant]] = [:]
        for (key, list) in raw {
            guard let id = ChannelID(string: key) else { continue }
            out[id] = list.map { VoiceOccupant(userID: $0.userId, name: $0.name) }
        }
        return out
    }

    // MARK: Share ETA

    public func shareETA(_ share: ETAShare) async throws -> ETAShareResult {
        try await client.send("POST", "v1/eta",
                              body: ETABody(recipients: share.recipients, destination: share.destination,
                                            arriveAt: share.arriveAt, meetId: share.meet),
                              as: ETAShareResult.self)
    }
}

/// `GET /v1/voice/occupants` entry. The response's channel-id keys are UUID strings (hyphens,
/// no underscores), so `convertFromSnakeCase` leaves them unchanged.
private struct VoiceOccupantDTO: Decodable, Sendable {
    var userId: String
    var name: String
}

