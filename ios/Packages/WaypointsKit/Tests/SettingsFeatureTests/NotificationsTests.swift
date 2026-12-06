import SwiftUI
import Testing
@testable import Core
@testable import SettingsFeature

@MainActor
@Suite(.serialized) struct NotificationsTests {
    init() { UserDefaults.standard.set(true, forKey: "notifications.asked") }   // never reach the system prompt

    @Test func screenRendersOnAndOffAndSignedOut() async {
        let w = await render(NavigationStack { NotificationsView(env: PreviewEnvironment.make()) { .denied } }, for: 0.4)
        _ = w
        let on = await render(NavigationStack { NotificationsView(env: PreviewEnvironment.make()) { .authorized } }, for: 0.4)
        _ = on
        await render(NavigationStack { NotificationsView(env: PreviewEnvironment.make(signedIn: false)) { .notDetermined } }, for: 0.3)
    }

    @Test func loadReadsPrefsAndStatus() async {
        let model = NotificationsModel(env: PreviewEnvironment.make())
        await model.load(status: .denied)
        #expect(model.systemOff && model.loaded && model.error == nil)
        await model.load(status: .authorized)
        #expect(!model.systemOff)
    }

    @Test func loadFailsSignedOut() async {
        let model = NotificationsModel(env: PreviewEnvironment.make(signedIn: false))
        await model.load(status: .authorized)
        #expect(!model.loaded)
        #expect(model.error == "Couldn't load your settings. Check your connection and try again.")
    }

    @Test func savingBeforeLoadRefuses() {
        let model = NotificationsModel(env: PreviewEnvironment.make())
        model.set(\.messages, !model.prefs.messages)
        #expect(model.error == "Couldn't save. Try again.")
        #expect(model.prefs == NotificationPrefs())
        model.error = nil
        model.setMeetsNearby(true)
        #expect(model.error == "Couldn't save. Try again.")
        #expect(!model.privacy.notifyMeetsNearby)
    }

    @Test func prefsSaveAndRevertOnFailure() async throws {
        let env = PreviewEnvironment.make()
        let model = NotificationsModel(env: env)
        await model.load(status: .authorized)
        let was = model.prefs.mentions
        model.set(\.mentions, !was)
        #expect(model.prefs.mentions == !was)
        #expect(await until { (try? await env.profiles.notificationPrefs().mentions) == !was })
        try await env.auth.signOut()
        model.set(\.mentions, was)
        #expect(await until { model.error == "Couldn't save. Try again." })
        #expect(model.prefs.mentions == !was)
    }

    @Test func meetsNearbyAndRadiusSaveAndRevert() async throws {
        let env = PreviewEnvironment.make()
        let model = NotificationsModel(env: env)
        await model.load(status: .authorized)
        model.setMeetsNearby(true)
        model.setRadius(30)
        #expect(model.privacy.notifyMeetsNearby && model.privacy.notifyRadiusKm == 30)
        #expect(await until { (try? await env.profiles.myPrivacySettings().notifyRadiusKm) == 30 })
        let w = await render(NavigationStack { NotificationsView(env: env) { .authorized } }, for: 0.4)
        _ = w
        try await env.auth.signOut()
        model.setRadius(45)
        #expect(await until { model.error == "Couldn't save. Try again." })
        #expect(model.privacy.notifyRadiusKm == 30)
    }
}

@MainActor
@Suite(.serialized) struct AccountModelTests {
    @Test func loadsEmailAndHandleAndArmsDeleteOnTheHandle() async {
        let model = AccountModel(env: PreviewEnvironment.make())
        #expect(!model.confirms(""))   // no handle yet: never armed
        await model.load()
        let handle = PreviewSeed.profiles.first { $0.userID == PreviewSeed.me }!.handle
        #expect(model.handle == handle)
        #expect(model.confirms(handle.uppercased()))
        #expect(!model.confirms(handle + "x"))
        let out = AccountModel(env: PreviewEnvironment.make(signedIn: false))
        await out.load()
        #expect(out.handle.isEmpty && out.email == nil)
    }

    @Test func exportWritesPrettyJSONOrFails() async throws {
        let model = AccountModel(env: PreviewEnvironment.make())
        await model.downloadData()
        let file = try #require(model.exportFile)
        #expect(!model.exporting && model.exportError == nil)
        let text = try String(contentsOf: file.url, encoding: .utf8)
        #expect(text.contains("\n  \""))
        #expect(file.id == file.url)
        try? FileManager.default.removeItem(at: file.url)
        let out = AccountModel(env: PreviewEnvironment.make(signedIn: false))
        await out.downloadData()
        #expect(out.exportFile == nil)
        #expect(out.exportError == "Couldn't get your data. Check your connection and try again.")
    }

    @Test func signOutAndDeleteEndTheSessionOrSayWhyNot() async {
        let env = PreviewEnvironment.make()
        let model = AccountModel(env: env)
        await model.deleteAccount()
        #expect(model.error == nil && !model.deleting)
        #expect(await env.auth.currentSession() == nil)
        await model.deleteAccount()   // signed out now
        #expect(model.error == "Couldn't delete the account. Check your connection and try again.")
        let env2 = PreviewEnvironment.make()
        let other = AccountModel(env: env2)
        await other.signOut()
        #expect(await env2.auth.currentSession() == nil && other.error == nil)
    }

    @Test func screenRendersWithAnExportError() async {
        let model = AccountModel(env: PreviewEnvironment.make(signedIn: false))
        await model.downloadData()
        await render(NavigationStack { AccountView(env: PreviewEnvironment.make(signedIn: false)) }, for: 0.2)
    }
}

@MainActor
@Suite(.serialized) struct BlockedModelTests {
    @Test func unblockRemovesThePersonOrSaysWhyNot() async throws {
        let env = PreviewEnvironment.make()
        try await env.safety.block(PreviewSeed.chris)
        let model = BlockedModel(env: env)
        await model.load()
        #expect(model.people?.map(\.userID) == [PreviewSeed.chris])
        await model.unblock(PreviewSeed.chris)
        #expect(model.people?.isEmpty == true && model.error == nil)
        try await env.auth.signOut()
        await model.unblock(PreviewSeed.devon)
        #expect(model.error == "Couldn't unblock. Check your connection and try again.")
        await model.load()
        #expect(model.failed)
    }
}

@MainActor
@Suite(.serialized) struct PrivacyActionTests {
    @Test func ghostAndLevelsSave() async throws {
        let env = PreviewEnvironment.make()
        let model = PrivacyModel(env: env)
        let task = Task { await model.load() }
        #expect(await until { model.loaded })
        model.ghost(until: .distantFuture)
        #expect(model.settings.isGhost())
        model.ghost(until: nil)
        #expect(!model.settings.isGhost())
        model.set(\.teamLevel, .approx)
        #expect(await until { (try? await env.profiles.myPrivacySettings().teamLevel) == .approx })
        // Precise to strangers is refused by the server and rolls back.
        model.set(\.nearbyLevel, .precise)
        #expect(await until { model.error == "Couldn't save. Try again." })
        #expect(model.settings.nearbyLevel != .precise)
        task.cancel()
    }
}
