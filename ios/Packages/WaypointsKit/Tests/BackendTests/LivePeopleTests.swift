import Core
import Foundation
import Testing
@testable import Backend

/// LiveProfiles and LiveFriends against the local stack. Friendship writes use sofia (06) and
/// kenji (08), who share no friendship or follow in the seed.
@Suite(.serialized, .enabled(if: Live.available)) struct LivePeopleTests {
    private func profiles(_ user: Live.Seed) async throws -> LiveProfiles {
        LiveProfiles(ctx: try await Live.ctx(user), changes: Fanout())
    }

    private func friends(_ user: Live.Seed) async throws -> LiveFriends {
        LiveFriends(ctx: try await Live.ctx(user), changes: Fanout())
    }

    @Test func readsProfilesByIdHandleUidAndBatch() async throws {
        let p = try await profiles(.marcus)
        let me = try await p.myProfile()
        #expect(me.userID == Live.Seed.marcus.id)
        #expect(me.handle == "marcus_s2k")
        #expect(try await p.profile(Live.Seed.dana.id).handle == "dana_gti")
        #expect(try await p.profile(handle: "DANA_GTI")?.userID == Live.Seed.dana.id)
        #expect(try await p.profile(handle: "nobody_here_\(UUID().uuidString.prefix(4))") == nil)
        #expect(try await p.profile(uid: me.uid)?.userID == me.userID)
        #expect(try await p.profile(uid: 0) == nil)
        let batch = try await p.profiles(Live.Seed.allCases.map(\.id))
        #expect(Set(batch.map(\.userID)).isSuperset(of: Live.Seed.allCases.prefix(12).map(\.id)))
        #expect(try await p.profiles([]).isEmpty)
        await #expect(throws: WaypointsError.notFound) { try await p.profile(UserID()) }
    }

    @Test func searchMatchesHandleOrNameAndSanitizes() async throws {
        let p = try await profiles(.marcus)
        #expect(try await p.search("dana", limit: 10).map(\.handle).contains("dana_gti"))
        #expect(try await p.search("Whitfield", limit: 10).map(\.handle).contains("dana_gti"))
        // Only filter metacharacters: nothing left to search for.
        #expect(try await p.search("%,()", limit: 10).isEmpty)
        #expect(try await p.search("a", limit: 2).count == 2)
        // The limit is clamped to at least one row.
        #expect(try await p.search("a", limit: 0).count == 1)
    }

    @Test func handleAvailability() async throws {
        let p = try await profiles(.marcus)
        #expect(try await p.isHandleAvailable("marcus_s2k"))  // my own handle
        #expect(try await !p.isHandleAvailable("DANA_GTI"))
        #expect(try await p.isHandleAvailable(Live.unique("free").replacingOccurrences(of: "-", with: "_")))
        #expect(try await !p.isHandleAvailable("x"))  // invalid
        #expect(try await !p.isHandleAvailable("has space"))
    }

    @Test func updateProfilePublishesAndRejectsInvalidHandle() async throws {
        let p = try await profiles(.sofia)
        let before = try await p.myProfile()
        let stream = await p.myProfileChanges()
        #expect(await first(stream)?.userID == before.userID)
        let bio = Live.unique("bio")
        let updated = try await p.updateMyProfile(ProfileUpdate(bio: bio))
        #expect(updated.bio == bio)
        #expect(await first(stream)?.bio == bio)
        #expect(try await p.myProfile().bio == bio)
        await #expect(throws: WaypointsError.invalid("handle")) { try await p.updateMyProfile(ProfileUpdate(handle: "no")) }
        // Taking someone else's handle is a unique violation.
        await #expect(throws: WaypointsError.self) { try await p.updateMyProfile(ProfileUpdate(handle: "dana_gti")) }
        _ = try await p.updateMyProfile(ProfileUpdate(bio: before.bio))
        try await p.acceptTerms()
        #expect(try await p.myProfile().acceptedCurrentTerms)
    }

    @Test func notificationPrefsRoundTrip() async throws {
        let p = try await profiles(.ray)
        let original = try await p.notificationPrefs()
        var changed = original
        changed.messages.toggle()
        changed.meetReminders.toggle()
        try await p.setNotificationPrefs(changed)
        #expect(try await p.notificationPrefs() == changed)
        try await p.setNotificationPrefs(original)
        #expect(try await p.notificationPrefs() == original)
    }

    @Test func privacySettingsAndExport() async throws {
        let p = try await profiles(.marcus)
        _ = try await p.myPrivacySettings()
        let data = try await p.exportMyData()
        let json = try JSONSerialization.jsonObject(with: data)
        #expect(json is [String: Any])
    }

    @Test func signedOutCallsThrowNotSignedIn() async {
        let p = LiveProfiles(ctx: Live.context(), changes: Fanout())
        await #expect(throws: WaypointsError.notSignedIn) { try await p.myProfile() }
        await #expect(throws: WaypointsError.notSignedIn) { try await p.updateMyProfile(ProfileUpdate(bio: "x")) }
        await #expect(throws: WaypointsError.notSignedIn) { try await p.notificationPrefs() }
        await #expect(throws: WaypointsError.notSignedIn) { try await p.acceptTerms() }
        let f = LiveFriends(ctx: Live.context(), changes: Fanout())
        await #expect(throws: WaypointsError.notSignedIn) { try await f.friends() }
        await #expect(throws: WaypointsError.notSignedIn) { try await f.sendRequest(to: UserID()) }
    }

    @Test func friendsListWithPrimaryCars() async throws {
        let f = try await friends(.marcus)
        let list = try await f.friends()
        // marcus is friends with priya, jaylen, alexis (accepted) but not dana (pending).
        let ids = Set(list.map(\.profile.userID))
        #expect(ids.isSuperset(of: [Live.Seed.priya.id, Live.Seed.jaylen.id, Live.Seed.alexis.id]))
        #expect(!ids.contains(Live.Seed.dana.id))
        #expect(list.map(\.profile.displayName) == list.map(\.profile.displayName).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        })
        #expect(try await f.incomingRequests().map(\.profile.userID).contains(Live.Seed.dana.id))
        #expect(try await friends(.dana).outgoingRequests().map(\.profile.userID).contains(Live.Seed.marcus.id))
        let stream = await f.friendChanges()
        #expect(await first(stream)?.count == list.count)
    }

    @Test func requestAcceptRemoveLifecycle() async throws {
        let sofia = try await friends(.sofia), kenji = try await friends(.kenji)
        try await sofia.remove(Live.Seed.kenji.id)  // clean slate after an aborted run
        #expect(try await sofia.friendship(with: Live.Seed.kenji.id) == nil)
        await #expect(throws: WaypointsError.invalid("user")) { try await sofia.sendRequest(to: Live.Seed.sofia.id) }
        // Accepting a request that does not exist.
        await #expect(throws: WaypointsError.notFound) { try await kenji.acceptRequest(from: Live.Seed.sofia.id) }

        try await sofia.sendRequest(to: Live.Seed.kenji.id)
        try await sofia.sendRequest(to: Live.Seed.kenji.id)  // already pending: no-op
        let pending = try #require(try await kenji.friendship(with: Live.Seed.sofia.id))
        #expect(pending.status == .pending && pending.requesterID == Live.Seed.sofia.id)
        #expect(try await kenji.incomingRequests().map(\.profile.userID).contains(Live.Seed.sofia.id))
        #expect(try await sofia.outgoingRequests().map(\.profile.userID).contains(Live.Seed.kenji.id))
        // The requester cannot accept their own request (RLS: addressee only).
        await #expect(throws: WaypointsError.notFound) { try await sofia.acceptRequest(from: Live.Seed.kenji.id) }
        // Sending back accepts.
        try await kenji.sendRequest(to: Live.Seed.sofia.id)
        #expect(try await sofia.friendship(with: Live.Seed.kenji.id)?.status == .accepted)
        #expect(try await sofia.friends().map(\.profile.userID).contains(Live.Seed.kenji.id))

        try await kenji.remove(Live.Seed.sofia.id)
        #expect(try await sofia.friendship(with: Live.Seed.kenji.id) == nil)

        try await sofia.sendRequest(to: Live.Seed.kenji.id)
        try await kenji.acceptRequest(from: Live.Seed.sofia.id)
        #expect(try await kenji.friendship(with: Live.Seed.sofia.id)?.status == .accepted)
        try await sofia.remove(Live.Seed.kenji.id)
    }
}
