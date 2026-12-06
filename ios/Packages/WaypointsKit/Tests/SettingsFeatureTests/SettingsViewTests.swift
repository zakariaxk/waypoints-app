import SwiftUI
import Testing
@testable import Core
@testable import SettingsFeature

@MainActor
@Suite(.serialized) struct SettingsViewTests {
    @Test func everyRegisteredScreenRenders() async {
        let registry = FeatureRegistry()
        SettingsFeature.register(in: registry, env: PreviewEnvironment.make())
        #expect(registry.presentation(for: .reportContent(.user(PreviewSeed.devon))) == .sheet)
        #expect(registry.routes[.reportContent]?.view(.settings) == nil)
        let routes: [Route] = [.settings, .settingsPrivacy]
            + ContentKind.allCases.map { .reportContent(ContentRef(kind: $0, id: $0 == .user ? PreviewSeed.devon.description : "x")) }
        // S3 asks UNUserNotificationCenter, which needs an app bundle the test runner lacks.
        #expect(await renderRegistered(registry, routes: routes, skipping: ["settings-notifications"], seconds: 0.3) == 6 + routes.count)
    }

    @Test func blockedListShowsWhoYouBlockedAndFailsSignedOut() async throws {
        let env = PreviewEnvironment.make()
        await render(NavigationStack { BlockedView(env: env) }, for: 0.3)   // nobody yet
        try await env.safety.block(PreviewSeed.chris)
        await render(NavigationStack { BlockedView(env: env) }, for: 0.3)
        await render(NavigationStack { BlockedView(env: PreviewEnvironment.make(signedIn: false)) }, for: 0.3)
    }

    @Test func accountPrivacyAndAboutRenderSignedInAndOut() async {
        for env in [PreviewEnvironment.make(), PreviewEnvironment.make(signedIn: false)] {
            await render(NavigationStack { AccountView(env: env) }, for: 0.3)
            await render(NavigationStack { PrivacyView(env: env) }, for: 0.3)
        }
        await render(NavigationStack { AboutView() }, for: 0.05)
    }

    @Test func metricKitPayloadsReadBackPrettyOrRaw() async throws {
        let dir = AppConfig.lastDiagnosticPayloadURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"b":1,"a":2}"#.utf8).write(to: AppConfig.lastDiagnosticPayloadURL)
        try Data("not json".utf8).write(to: AppConfig.lastMetricPayloadURL)
        await render(NavigationStack { MetricKitPayloadView() }, for: 0.1)
        try? FileManager.default.removeItem(at: AppConfig.lastDiagnosticPayloadURL)
        try? FileManager.default.removeItem(at: AppConfig.lastMetricPayloadURL)
        await render(NavigationStack { MetricKitPayloadView() }, for: 0.1)
    }

    @Test func languageChoiceSetsAndClearsTheDefaults() async {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: "appLanguage")
        defaults.set("es", forKey: "appLanguage")
        await render(NavigationStack { SettingsView(env: PreviewEnvironment.make()) }, for: 0.1)
        #expect(defaults.stringArray(forKey: "AppleLanguages") == ["es"])
        #expect(defaults.string(forKey: "AppleLocale") == "es_ES")
        defaults.set("", forKey: "appLanguage")
        await render(NavigationStack { SettingsView(env: PreviewEnvironment.make()) }, for: 0.1)
        // Cleared from the app domain; what is left is the device's own.
        #expect(defaults.stringArray(forKey: "AppleLanguages") != ["es"])
        #expect(defaults.string(forKey: "AppleLocale") != "es_ES")
        defaults.set(saved, forKey: "appLanguage")
    }

    @Test func homeZoneEditorRenders() async {
        await render(HomeZoneEditor { _ in }, for: 0.2)
    }
}

@MainActor
@Suite(.serialized) struct PrivacyModelTests {
    @Test func loadsSettingsMarkerAndZones() async throws {
        let model = PrivacyModel(env: PreviewEnvironment.make())
        let task = Task { await model.load() }
        #expect(await until { model.loaded && model.icon == PreviewSeed.profiles[0].markerIcon })
        #expect(model.error == nil)
        task.cancel()
    }

    @Test func savingBeforeLoadRefuses() {
        let model = PrivacyModel(env: PreviewEnvironment.make())
        var s = model.settings
        s.friendsLevel = .hidden
        model.save(s)
        #expect(model.error == "Couldn't save. Try again.")
        #expect(model.settings == PrivacySettings.defaults)
    }

    @Test func saveIsOptimisticAndLands() async throws {
        let env = PreviewEnvironment.make()
        let model = PrivacyModel(env: env)
        let task = Task { await model.load() }
        #expect(await until { model.loaded })
        var s = model.settings
        s.nearbyLevel = .hidden
        model.save(s)
        #expect(model.settings.nearbyLevel == .hidden)
        #expect(await until { (try? await env.profiles.myPrivacySettings().nearbyLevel) == .hidden })
        task.cancel()
    }

    @Test func aFailedLoadShowsTheError() async {
        let model = PrivacyModel(env: PreviewEnvironment.make(signedIn: false))
        let task = Task { await model.load() }
        #expect(await until { model.error != nil })
        #expect(!model.loaded)
        task.cancel()
    }

    @Test func zonesSaveThroughLocation() async throws {
        let env = PreviewEnvironment.make()
        let model = PrivacyModel(env: env)
        let task = Task { await model.load() }
        let zone = HomeZone(name: "Work", center: PreviewSeed.center)
        model.saveZones([zone])
        #expect(await until { model.zones.contains { $0.name == "Work" } })
        model.saveZones([])
        #expect(await until { model.zones.isEmpty })
        task.cancel()
    }
}
