import Core
import Foundation
import SwiftUI
import Testing
@testable import AppShell

private let user = UserID(string: "6f1c2a52-8d0e-4c43-9a51-3b8f6d1e2c77")!
private let meet = MeetID(string: "11111111-2222-3333-4444-555555555555")!

/// Every route with a share link (LINK-1, LINK-3, HELP-4, ROAD-6).
private let shareable: [Route] = [
    .profile(user), .car(CarID()), .meet(meet), .team(TeamID()), .listing(ListingID()), .post(PostID()),
    .thread(ThreadID()), .channel(ChannelID()), .help(HelpRequestID()), .loop(LoopID()),
    .joinTeam(code: "K7Q2ZP"), .joinConvoy(code: "R70RUN"),
]

@Suite struct DeepLinkTests {
    @Test(arguments: shareable)
    func customSchemeRoundTrips(_ route: Route) throws {
        let url = try #require(route.shareURL(host: nil))
        #expect(url.scheme == "waypoints")
        #expect(Route(url: url, host: nil) == route)
        #expect(Route(url: url, host: "waypoints.example") == route)   // waypoints:// works with a host set too
    }

    @Test(arguments: shareable)
    func universalLinkRoundTrips(_ route: Route) throws {
        let url = try #require(route.shareURL(host: "waypoints.example"))
        #expect(url.absoluteString.hasPrefix("https://waypoints.example/"))
        #expect(Route(url: url, host: "waypoints.example") == route)
        // Only the configured host opens the app.
        #expect(Route(url: url, host: nil) == nil)
        #expect(Route(url: url, host: "evil.example") == nil)
    }

    @Test func parsingIsForgivingAboutCase() throws {
        #expect(Route(url: URL(string: "WAYPOINTS://Profile/\(user)")!, host: nil) == .profile(user))
        #expect(Route(url: URL(string: "https://Waypoints.Example/meet/\(meet)")!, host: "waypoints.example") == .meet(meet))
        #expect(Route(url: URL(string: "waypoints://profile/\(user.raw.uuidString)")!, host: nil) == .profile(user))
        #expect(Route(url: URL(string: "waypoints://invite/Team/K7Q2ZP")!, host: nil) == .joinTeam(code: "K7Q2ZP"))
        // A trailing slash or query does not change the target.
        #expect(Route(url: URL(string: "waypoints://meet/\(meet)/?ref=share")!, host: nil) == .meet(meet))
    }

    @Test(arguments: [
        "waypoints://profile",                       // no id
        "waypoints://profile/not-a-uuid",
        "waypoints://garage/\(UUID())",              // not a link path
        "waypoints://invite/team",                   // no code
        "waypoints://invite/team/",
        "waypoints://invite/race/ABC",
        "waypoints://",
        "http://waypoints.example/profile/\(UUID())", // plain http never opens
        "mailto:support@waypoints.app",
        "waypoints://road/\(UUID())",                // roads share as posts (FEED-12), not links
        "waypoints://guide/\(UUID())",               // guides share as cards (KNW-10)
    ])
    func rejects(_ link: String) throws {
        let url = try #require(URL(string: link))
        #expect(Route(url: url, host: "waypoints.example") == nil)
    }

    @Test func routesWithoutALinkHaveNone() {
        for route: Route in [.settings, .activity, .spotCar, .guides, .road(RoadID()), .modSim(CarID()), .createReport(Coordinate(latitude: 0, longitude: 0))] {
            #expect(route.linkPath == nil && route.shareURL(host: "waypoints.example") == nil)
        }
        // A thread's composer draft never leaves the phone in a link.
        #expect(Route.thread(ThreadID(), draft: "Still for sale?").linkPath?.contains("Still") == false)
    }

    @MainActor @Test func debugLinksAreRecognised() {
        #expect(DebugLinks.handles(URL(string: "waypoints://debug/gallery/silhouettes")!))
        #expect(DebugLinks.handles(URL(string: "WAYPOINTS://DEBUG/map")!))
        #expect(!DebugLinks.handles(URL(string: "waypoints://profile/\(user)")!))
        #expect(!DebugLinks.handles(URL(string: "https://waypoints.example/debug/map")!))
        #expect(Set(DebugLinks.names.map(\.name)).count == DebugLinks.names.count)
    }
}

@MainActor @Suite struct AppRouterTests {
    final class Calls { var reselected = 0 }

    func makeRouter(_ calls: Calls = Calls()) -> AppRouter {
        let registry = FeatureRegistry()
        registry.registerTab(.garage) { AnyView(EmptyView()) }
        registry.registerTab(.map, onReselect: { calls.reselected += 1 }) { AnyView(EmptyView()) }
        registry.registerRoute(.profile, presentation: .push(tab: .garage)) { _ in AnyView(EmptyView()) }
        registry.registerRoute(.car, presentation: .push(tab: .feed)) { _ in AnyView(EmptyView()) }   // feed is not registered
        registry.registerRoute(.post) { _ in AnyView(EmptyView()) }
        registry.registerRoute(.meet, presentation: .sheet) { _ in AnyView(EmptyView()) }
        registry.registerRoute(.settings, presentation: .fullScreen) { _ in AnyView(EmptyView()) }
        let router = AppRouter()
        router.attach(registry)
        return router
    }

    @Test func startsOnTheFirstAvailableTab() {
        #expect(makeRouter().selectedTab == .map)
    }

    @Test func linksWaitForSignIn() {
        let router = makeRouter()
        router.open(.profile(user))
        #expect(router.paths.isEmpty && router.sheet == nil)
        router.setSignedIn(true)
        #expect(router.selectedTab == .garage && router.paths[.garage] == [.profile(user)])
        // Only the latest pending link survives.
        let other = makeRouter()
        other.open(.profile(user))
        other.open(.meet(meet))
        other.setSignedIn(true)
        #expect(other.paths.isEmpty && other.sheet?.route == .meet(meet))
    }

    @Test func presentations() {
        let router = makeRouter()
        router.setSignedIn(true)
        router.open(.meet(meet))
        #expect(router.sheet?.route == .meet(meet))
        // Pushing closes the sheet and switches to the route's tab.
        router.open(.profile(user))
        #expect(router.sheet == nil && router.selectedTab == .garage && router.paths[.garage] == [.profile(user)])
        // The same route twice does not stack.
        router.open(.profile(user))
        #expect(router.paths[.garage]?.count == 1)
        // A route for a missing tab pushes onto the current one; no tab preference pushes there too.
        let car = CarID()
        router.open(.car(car))
        #expect(router.selectedTab == .garage && router.paths[.garage]?.last == .car(car))
        let post = PostID()
        router.open(.post(post))
        #expect(router.paths[.garage]?.last == .post(post))
        router.open(.settings)
        #expect(router.fullScreen?.route == .settings)
        // Unregistered routes do nothing.
        router.open(.activity)
        #expect(router.paths[.garage]?.count == 3 && router.fullScreen?.route == .settings)
    }

    @Test func openURL() {
        let router = makeRouter()
        router.setSignedIn(true)
        router.open(url: URL(string: "waypoints://profile/\(user)")!)
        #expect(router.paths[.garage] == [.profile(user)])
        router.open(url: URL(string: "waypoints://nowhere/1")!)
        #expect(router.paths[.garage] == [.profile(user)] && router.sheet == nil)
    }

    @Test func tappingTheCurrentTab() {
        let calls = Calls()
        let router = makeRouter(calls)
        router.setSignedIn(true)
        router.select(.map)
        #expect(calls.reselected == 1)       // at the root: Map recenters
        router.paths[.map] = [.profile(user)]
        router.select(.map)
        #expect(router.paths[.map] == [] && calls.reselected == 1)   // pops first
        router.select(.garage)
        #expect(router.selectedTab == .garage && calls.reselected == 1)
        router.tabSelection.wrappedValue = .map
        #expect(router.selectedTab == .map)
    }

    @Test func signingOutClearsEverything() {
        let router = makeRouter()
        router.setSignedIn(true)
        router.open(.profile(user))
        router.open(.settings)
        router.debugScreen = PresentedDebugScreen(name: "gallery")
        router.setSignedIn(false)
        #expect(router.paths.isEmpty && router.sheet == nil && router.fullScreen == nil && router.debugScreen == nil)
        #expect(router.selectedTab == .map)
        // Signed out, links queue again rather than open.
        router.open(.meet(meet))
        #expect(router.sheet == nil)
    }
}
