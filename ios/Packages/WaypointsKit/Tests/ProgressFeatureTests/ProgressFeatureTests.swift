import Core
import Foundation
import SwiftUI
import DesignSystem
import Testing
@testable import ProgressFeature

@Suite struct UnlockTests {
    @Test func firstRunMarksEverythingSeen() {
        let r = ProgressFeature.announce(earned: ["first_meet", "reports_1"], seenRaw: "")
        #expect(r.key == nil)
        #expect(r.seenRaw == "-,first_meet,reports_1")
        // Even with nothing earned the sentinel is stored, so the next earn is announced.
        #expect(ProgressFeature.announce(earned: [], seenRaw: "").seenRaw == "-")
        #expect(ProgressFeature.announce(earned: ["roads_5"], seenRaw: "-").key == "roads_5")
    }

    @Test func announcesFirstUnseenKnownKey() {
        let r = ProgressFeature.announce(earned: ["first_meet", "made_up", "host_3"], seenRaw: "-,first_meet")
        #expect(r.key == "host_3")   // an unknown key never blocks a real unlock
        #expect(r.seenRaw == "-,first_meet")
        #expect(ProgressFeature.announce(earned: ["first_meet"], seenRaw: "-,first_meet").key == nil)
    }

    @Test func dismissingAppendsTheKey() {
        #expect(ProgressFeature.seen("-,a", adding: "b") == "-,a,b")
        #expect(ProgressFeature.seen("", adding: "b") == "b")
        let raw = ProgressFeature.seen("-", adding: "host_3")
        #expect(ProgressFeature.announce(earned: ["host_3"], seenRaw: raw).key == nil)
    }

    @Test func unlockTableMatchesTheIconSet() {
        // Core cannot see DesignSystem, so the drift check against the drawn icons lives here.
        #expect(Set(Unlock.all.filter { !$0.trail }.map(\.name)) == Set(MapIconSet.earnedVehicles))
        #expect(Set(Unlock.all.filter(\.trail).map(\.name)) == Set(MapIconSet.trails.filter { $0 != "none" }))
    }
}

@MainActor @Suite(.serialized) struct UnlockViewTests {
    private let key = "progress.seen"

    /// The first earned unlock the preview user has, which a "-" seen list announces.
    private func earned(_ env: AppEnvironment) async throws -> Unlock {
        let keys = try await env.progress.myProgress().filter { $0.earnedAt != nil }.map(\.key)
        return try #require(keys.compactMap { Unlock.byKey[$0] }.first)
    }

    @Test func registersTheSheetSection() {
        let registry = FeatureRegistry()
        ProgressFeature.register(in: registry, env: PreviewEnvironment.make())
        #expect(registry.mapSheetSections.map(\.id) == ["unlocks"])
        #expect(registry.mapSheetSections.first?.order == 1)
    }

    @Test func firstRunStoresTheSeenListAndShowsNothing() async {
        UserDefaults.standard.removeObject(forKey: key)
        let section = UnlockSection(env: PreviewEnvironment.make())
        let w = await render(section.view(region: MapRegion(minLatitude: 39, minLongitude: -76, maxLatitude: 40, maxLongitude: -74)))
        #expect(UserDefaults.standard.string(forKey: key)?.hasPrefix("-") == true)
        #expect(!shows("Use it", in: w))
    }

    @Test func signedOutShowsNothingAndStoresNothing() async {
        UserDefaults.standard.removeObject(forKey: key)
        let w = await render(UnlockView(env: PreviewEnvironment.make(signedIn: false)))
        #expect(UserDefaults.standard.string(forKey: key) == nil)
        #expect(labels(w).isEmpty)
    }

    @Test func aNewUnlockIsAnnouncedAndUseItPutsItOn() async throws {
        let env = PreviewEnvironment.make()
        let unlock = try await earned(env)
        UserDefaults.standard.set("-", forKey: key)
        let w = await render(UnlockView(env: env))
        #expect(shows(MapIconSet.title(unlock.name), in: w), "\(dump(w))")
        #expect(await tap("Use it", in: w))
        #expect(await until { !shows("Use it", in: w) })
        let me = try await env.profiles.myProfile()
        #expect(unlock.trail ? me.markerTrail == unlock.name : me.markerIcon == unlock.name)
        #expect(UserDefaults.standard.string(forKey: key) == "-,\(unlock.key)")
    }

    @Test func dismissMarksItSeenWithoutChangingTheMarker() async throws {
        let env = PreviewEnvironment.make()
        let unlock = try await earned(env)
        let before = try await env.profiles.myProfile()
        UserDefaults.standard.set("-", forKey: key)
        let w = await render(UnlockView(env: env))
        #expect(await tap("Dismiss", in: w))
        #expect(!shows("Use it", in: w))
        #expect(UserDefaults.standard.string(forKey: key) == "-,\(unlock.key)")
        #expect(try await env.profiles.myProfile() == before)
    }

    @Test func aFailedChangeSaysSoAndKeepsTheCard() async throws {
        let env = PreviewEnvironment.make()
        _ = try await earned(env)
        UserDefaults.standard.set("-", forKey: key)
        let w = await render(UnlockView(env: env))
        try await env.auth.signOut()
        #expect(await tap("Use it", in: w))
        #expect(await until { shows("Couldn't change your marker", in: w) })
        #expect(shows("Use it", in: w))
        #expect(UserDefaults.standard.string(forKey: key) == "-")
    }
}
