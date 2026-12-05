import Foundation
import Testing
@testable import Core

@Suite struct RouteTests {
    static let id = UUID(uuidString: "0A1B2C3D-0000-4000-8000-000000000001")!
    static var lower: String { id.uuidString.lowercased() }

    /// Every route with a share link, and its path.
    static let shareable: [(Route, String)] = [
        (.profile(UserID(raw: id)), "profile/\(lower)"),
        (.car(CarID(raw: id)), "car/\(lower)"),
        (.meet(MeetID(raw: id)), "meet/\(lower)"),
        (.team(TeamID(raw: id)), "team/\(lower)"),
        (.listing(ListingID(raw: id)), "listing/\(lower)"),
        (.post(PostID(raw: id)), "post/\(lower)"),
        (.thread(ThreadID(raw: id)), "thread/\(lower)"),
        (.channel(ChannelID(raw: id)), "channel/\(lower)"),
        (.help(HelpRequestID(raw: id)), "help/\(lower)"),
        (.loop(LoopID(raw: id)), "loop/\(lower)"),
        (.joinTeam(code: "LOWJLC"), "invite/team/LOWJLC"),
        (.joinConvoy(code: "AB12CD"), "invite/convoy/AB12CD"),
    ]

    @Test func linkPathsAndTheirInverse() {
        for (route, path) in Self.shareable {
            #expect(route.linkPath == path)
            #expect(Route(pathComponents: path.split(separator: "/").map(String.init)) == route)
        }
    }

    @Test func shareURLForms() {
        let route = Route.meet(MeetID(raw: Self.id))
        #expect(route.shareURL(host: nil)?.absoluteString == "waypoints://meet/\(Self.lower)")
        #expect(route.shareURL(host: "waypoints.github.io")?.absoluteString == "https://waypoints.github.io/meet/\(Self.lower)")
        #expect(Route.settings.shareURL(host: "x.app") == nil)
        #expect(Route.settings.linkPath == nil)
        #expect(Route.thread(ThreadID(raw: Self.id), draft: "Is it still for sale?").linkPath == "thread/\(Self.lower)")
    }

    @Test func parsesBothSchemes() {
        for (route, path) in Self.shareable {
            #expect(Route(url: URL(string: "waypoints://\(path)")!, host: nil) == route)
            #expect(Route(url: URL(string: "https://links.example/\(path)")!, host: "links.example") == route)
            #expect(Route(url: route.shareURL(host: "links.example")!, host: "links.example") == route)
        }
    }

    @Test func rejectsForeignAndMalformedLinks() {
        let path = "meet/\(Self.lower)"
        #expect(Route(url: URL(string: "https://evil.example/\(path)")!, host: "links.example") == nil)
        #expect(Route(url: URL(string: "https://links.example/\(path)")!, host: nil) == nil)
        #expect(Route(url: URL(string: "http://links.example/\(path)")!, host: "links.example") == nil)
        #expect(Route(url: URL(string: "mailto:a@b.c")!, host: nil) == nil)
        #expect(Route(url: URL(string: "waypoints://meet/not-a-uuid")!, host: nil) == nil)
        #expect(Route(url: URL(string: "waypoints://meet")!, host: nil) == nil)
        #expect(Route(url: URL(string: "waypoints://garage/\(Self.lower)")!, host: nil) == nil)
        #expect(Route(pathComponents: []) == nil)
        #expect(Route(pathComponents: ["invite", "team"]) == nil)
        #expect(Route(pathComponents: ["invite", "team", ""]) == nil)
        #expect(Route(pathComponents: ["invite", "garage", "ABC"]) == nil)
    }

    @Test func caseInsensitiveSchemeHostAndKind() {
        let path = "Meet/\(Self.id.uuidString)"
        #expect(Route(url: URL(string: "WAYPOINTS://\(path)")!, host: nil) == .meet(MeetID(raw: Self.id)))
        #expect(Route(url: URL(string: "https://Links.Example/\(path)")!, host: "links.example") == .meet(MeetID(raw: Self.id)))
        #expect(Route(pathComponents: ["INVITE", "Convoy", "ab12cd"]) == .joinConvoy(code: "ab12cd"))
    }

    @Test func kindCoversEveryCase() {
        let c = Coordinate(latitude: 0, longitude: 0)
        let all: [Route] = [
            .profile(UserID()), .car(CarID()), .meet(MeetID()), .team(TeamID()), .channel(ChannelID()), .voice(ChannelID()),
            .thread(ThreadID()), .listing(ListingID()), .post(PostID()), .report(ReportID()), .vehiclePicker(forCar: nil),
            .modSim(CarID()), .race(CarID()), .drive(CarID()), .shop(CarID()), .reportContent(.user(UserID())), .settings,
            .settingsPrivacy, .createMeet(nil), .createReport(c), .spotCar, .navigate(to: c, name: nil),
            .navigatePath(path: [c], name: nil), .joinTeam(code: "A"), .joinConvoy(code: "B"), .convoyVoice(ConvoyID(raw: "x")),
            .activity, .askForHelp(c), .help(HelpRequestID()), .loop(LoopID()), .road(RoadID()), .compose(road: RoadID()),
            .guides, .guide(GuideID()),
        ]
        #expect(Set(all.map(\.kind)) == Set(Route.Kind.allCases))
        #expect(all.count == Route.Kind.allCases.count)
    }
}
