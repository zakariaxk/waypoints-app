import Core
import Foundation
import SwiftUI
import UIKit
import Testing
@testable import AppShell
@testable import Core

/// A realtime service that reports one suspension, then nothing.
private struct SuspendingRealtime: RealtimeService {
    func events() async -> AsyncStream<ServerEvent> { AsyncStream { $0.finish() } }
    func connectionState() async -> AsyncStream<ConnectionState> { AsyncStream { $0.finish() } }
    func setViewport(_ region: MapRegion) async {}
    func send(_ sample: LocationSample) async {}
    func joinConvoy(_ id: ConvoyID) async {}
    func leaveConvoy() async {}
    func activeConvoy() async -> AsyncStream<ConvoyState?> { AsyncStream { $0.finish() } }
    func currentConvoy() async -> ConvoyState? { nil }
    func suspensions() async -> AsyncStream<Void> { AsyncStream { $0.yield(()); $0.finish() } }
}

@MainActor
private func makeShell(store: PreviewStore = PreviewStore(), realtime: (any RealtimeService)? = nil) -> ShellModel {
    ShellModel { router in
        let env = PreviewEnvironment.make(store: store, router: router)
        guard let realtime else { return env }
        return AppEnvironment(auth: env.auth, profiles: env.profiles, garage: env.garage, friends: env.friends, meets: env.meets,
                              reports: env.reports, teams: env.teams, messages: env.messages, posts: env.posts,
                              showdown: env.showdown, market: env.market, spots: env.spots, roads: env.roads,
                              progress: env.progress, media: env.media, realtime: realtime, location: env.location,
                              gateway: env.gateway, catalog: env.catalog, safety: env.safety, router: router,
                              activity: env.activity, guides: env.guides)
    }
}

/// Starts `observeAuth` and waits for `phase`.
@MainActor
private func observe(_ shell: ShellModel, until phase: ShellModel.Phase) async -> Bool {
    Task { await shell.observeAuth() }
    return await eventually { shell.phase == phase }
}

@MainActor @Suite(.serialized) struct ShellModelTests {
    @Test func registersEveryAvailableFeature() {
        let shell = makeShell()
        #expect(shell.phase == .launching)
        #expect(shell.registry.availableTabs == [.map, .feed, .market, .teams, .garage])
        #expect(shell.registry.onboarding != nil)
        #expect(shell.router.selectedTab == .map)
        for name in ["gallery/silhouettes", "gallery/glyphs", "gallery/markers", "gallery/media"] {
            #expect(shell.registry.debugScreens[name] != nil, "\(name)")
        }
        #expect(UITabBar.appearance().standardAppearance.backgroundColor != nil)
    }

    @Test func authDrivesThePhase() async throws {
        let store = PreviewStore()
        let shell = makeShell(store: store)
        #expect(await observe(shell, until: .signedIn))
        #expect(await shell.waitUntilSignedIn())
        await store.setSession(PreviewStore.makeSession(for: PreviewSeed.me, needsOnboarding: true))
        #expect(await eventually { shell.phase == .onboarding })
        try await store.completeOnboarding()
        #expect(await eventually { shell.phase == .signedIn })
    }

    @Test func signedOutAtLaunchKeepsAccountState() async {
        let defaults = UserDefaults.standard
        defaults.set(["x"], forKey: "map.recents")
        defer { defaults.removeObject(forKey: "map.recents") }
        let shell = makeShell(store: PreviewStore(signedIn: false))
        #expect(await observe(shell, until: .signedOut))
        #expect(await shell.waitUntilSignedIn(timeout: .milliseconds(200)) == false)
        // A nil first session is not a sign-out: nothing is wiped.
        #expect(defaults.object(forKey: "map.recents") != nil)
    }

    @Test func signingOutClearsAccountStateButKeepsDeviceState() async throws {
        let defaults = UserDefaults.standard
        let account = ["map.recents", "progress.seen", "recordDrives", "strip.ladder.opened", "strip.tree",
                       "meet.remind.abc", "gearing.car", "guide.steps.g1"]
        for key in account { defaults.set(true, forKey: key) }
        defaults.set("en", forKey: "appLanguage")
        defer { defaults.removeObject(forKey: "appLanguage") }
        let drives = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "drives")
        try FileManager.default.createDirectory(at: drives, withIntermediateDirectories: true)

        let store = PreviewStore()
        let shell = makeShell(store: store)
        #expect(await observe(shell, until: .signedIn))
        try await shell.environment.location.setHomeZones([HomeZone(name: "Home", center: Coordinate(latitude: 1, longitude: 1))])
        shell.router.open(.settings)
        try await store.signOut()
        #expect(await eventually { shell.phase == .signedOut })
        #expect(await eventually { account.allSatisfy { defaults.object(forKey: $0) == nil } })
        #expect(defaults.string(forKey: "appLanguage") == "en")
        #expect(!FileManager.default.fileExists(atPath: drives.path()))
        let location = shell.environment.location
        #expect(await eventually(async: {
            var zones = await location.homeZones().makeAsyncIterator()
            return await zones.next() == []
        }))
        #expect(shell.router.fullScreen == nil && shell.router.sheet == nil)
    }

    @Test func suspensionSignsOutAndLeavesTheFlag() async {
        let store = PreviewStore()
        let shell = makeShell(store: store, realtime: SuspendingRealtime())
        defer { UserDefaults.standard.removeObject(forKey: AccountSuspension.defaultsKey) }
        await shell.observeSuspension()
        #expect(UserDefaults.standard.bool(forKey: AccountSuspension.defaultsKey))
        #expect(await store.currentSession() == nil)
        // Previews are never suspended: the default stream just ends.
        await makeShell().observeSuspension()
    }

    @Test func deepLinksOpenThroughTheRouterOnceSignedIn() async {
        let shell = makeShell()
        let user = PreviewSeed.me
        shell.open(url: URL(string: "waypoints://profile/\(user)")!)
        #expect(shell.router.paths.isEmpty)               // waits for sign-in
        #expect(await observe(shell, until: .signedIn))
        #expect(await eventually { shell.router.paths.values.contains { $0.contains(.profile(user)) } })
    }
}

@MainActor @Suite(.serialized) struct DebugLinkTests {
    private func signedIn() async -> ShellModel {
        let shell = makeShell()
        _ = await observe(shell, until: .signedIn)
        return shell
    }

    private func open(_ name: String, _ shell: ShellModel) async {
        await DebugLinks.open(URL(string: "waypoints://debug/\(name)")!, shell: shell)
    }

    @Test func tabsSelectAndPopToRoot() async {
        let shell = await signedIn()
        for (name, tab) in [("feed", AppTab.feed), ("market", .market), ("teams", .teams), ("garage", .garage), ("map", .map)] {
            shell.router.paths[tab] = [.settings]
            shell.router.sheet = PresentedRoute(route: .settings)
            await open(name, shell)
            #expect(shell.router.selectedTab == tab && shell.router.paths[tab] == [] && shell.router.sheet == nil, "\(name)")
        }
    }

    @Test func registeredScreensWinAndOpenInADebugSheet() async {
        let shell = await signedIn()
        await open("gallery/markers", shell)
        #expect(shell.router.debugScreen?.name == "gallery/markers")
        await open("GALLERY/GLYPHS", shell)
        #expect(shell.router.debugScreen?.name == "gallery/glyphs")
    }

    /// Every built-in name resolves on the preview seed and opens something.
    @Test func everyBuiltInNameOpensSomething() async {
        let shell = await signedIn()
        var dead: [String] = []
        for (name, _) in DebugLinks.names where shell.registry.debugScreens[name] == nil {
            let router = shell.router
            router.paths = [:]; router.sheet = nil; router.fullScreen = nil; router.debugScreen = nil
            router.selectedTab = .map
            let before = router.selectedTab
            await open(name, shell)
            let opened = router.sheet != nil || router.fullScreen != nil || router.paths.values.contains { !$0.isEmpty }
                || router.selectedTab != before || name == "map"
            if !opened { dead.append(name) }
        }
        #expect(dead.isEmpty, "names that open nothing: \(dead)")
    }

    @Test func aliasesAndUnknownNames() async {
        let shell = await signedIn()
        for name in ["navigation", "report-new", "meet-create", "report-content", "dm", "garage-car", "mod-simulator",
                     "race", "run", "privacy", "rankings", "market-new", "market-yours", "comments", "team-channel"] {
            shell.router.sheet = nil; shell.router.fullScreen = nil; shell.router.paths = [:]
            await open(name, shell)
        }
        shell.router.sheet = nil; shell.router.fullScreen = nil; shell.router.paths = [:]
        await open("no-such-screen", shell)
        #expect(shell.router.sheet == nil && shell.router.fullScreen == nil && shell.router.paths.isEmpty)
        await open("list", shell)
        await DebugLinks.open(URL(string: "waypoints://debug")!, shell: shell)
        #expect(shell.router.sheet == nil && shell.router.debugScreen == nil)
    }

    @Test func seedLookupsFindNothingWhenSignedOut() async {
        let shell = makeShell(store: PreviewStore(signedIn: false))
        for name in ["car", "modsim", "strip"] {
            await open(name, shell)
            #expect(shell.router.sheet == nil && shell.router.paths.isEmpty, "\(name)")
        }
    }

    @Test func shellRoutesDebugLinksAndDeepLinksApart() async {
        let shell = await signedIn()
        shell.open(url: URL(string: "waypoints://debug/gallery/silhouettes")!)
        #expect(await eventually { shell.router.debugScreen?.name == "gallery/silhouettes" })
        shell.router.debugScreen = nil
        shell.open(url: URL(string: "waypoints://settings")!)
        #expect(shell.router.debugScreen == nil)
    }
}

@MainActor @Suite(.serialized) struct ShellRenderTests {
    @Test func everyPhaseRenders() async {
        let shell = makeShell(store: PreviewStore(signedIn: false))
        await render(AppShellView(shell: shell))             // launching, then signed out: onboarding
        #expect(await eventually { shell.phase == .signedOut })
        await render(SignedOutPlaceholder())
    }

    @Test func tabsRenderWithEveryPendingPresentation() async {
        let shell = makeShell()
        _ = await observe(shell, until: .signedIn)
        shell.router.sheet = PresentedRoute(route: .settings)
        shell.router.fullScreen = PresentedRoute(route: .activity)
        shell.router.debugScreen = PresentedDebugScreen(name: "gallery/glyphs")
        let host = await render(AppShellView(shell: shell), for: 1)
        #expect(host.view.window != nil)
        #expect(await eventually { shell.router.sheet != nil && shell.router.debugScreen != nil })
        for tab in shell.registry.availableTabs {
            shell.router.tabSelection.wrappedValue = tab
            shell.router.path(for: tab).wrappedValue = []
            await spin(0.2)
        }
        shell.router.path(for: .garage).wrappedValue = [.settings]
        #expect(shell.router.paths[.garage] == [.settings])
        await spin(0.3)
    }

    @Test func designScreensRender() async {
        let shell = makeShell()
        for name in ["gallery/silhouettes", "gallery/glyphs", "gallery/markers", "gallery/media"] {
            await render(shell.registry.debugScreens[name]!(), for: 0.3)
        }
    }
}
