import Foundation
import Testing
@testable import Core

@Suite struct PreviewAuthTests {
    @Test func signedOutStoreRefusesWrites() async throws {
        let s = PreviewStore(signedIn: false)
        #expect(await s.currentSession() == nil)
        await #expect(throws: WaypointsError.notSignedIn) { try await s.accessToken() }
        await #expect(throws: WaypointsError.notSignedIn) { try await s.myProfile() }
        await #expect(throws: WaypointsError.notSignedIn) { try await s.createCar(NewCar(year: 2020, make: "Ford", model: "Focus")) }
        await #expect(throws: WaypointsError.notSignedIn) { try await s.completeOnboarding() }
        #expect(await s.needsTermsAcceptance())
        #expect(PreviewStore.shared !== s)
    }

    @Test func emailCodeSignInAndSessionsStream() async throws {
        let s = PreviewStore(signedIn: false)
        var sessions = await s.sessions().makeAsyncIterator()
        #expect(await sessions.next()! == nil)
        await #expect(throws: WaypointsError.invalid("email")) { try await s.sendEmailCode(to: "nope") }
        try await s.sendEmailCode(to: "maya@example.com")
        for bad in ["000000", "12345", "1234567", "12a456", "１２３４５６"] {
            await #expect(throws: WaypointsError.invalid("code")) { try await s.verifyEmailCode(bad, email: "m@x.y") }
        }
        let session = try await s.verifyEmailCode("123456", email: "m@x.y")
        #expect(session.userID == Seed.me && !session.needsOnboarding)
        #expect(await sessions.next()!?.userID == Seed.me)
        #expect(try await s.accessToken() == "preview-token")
        try await s.signOut()
        #expect(await sessions.next()! == nil)
        _ = try await s.signInWithApple(idToken: "t", nonce: "n")
        #expect(await s.currentSession()?.userID == Seed.me)
    }

    @Test func deleteAccountRemovesOwnedRowsAndSignsOut() async throws {
        let s = await makeStore()
        try await s.deleteAccount()
        #expect(await s.currentSession() == nil)
        await s.signIn(as: Seed.devon)
        await #expect(throws: WaypointsError.notFound) { try await s.profile(Seed.me) }
        #expect(try await s.cars(of: Seed.me).isEmpty)
        #expect(try await s.posts(by: Seed.me).isEmpty)
        #expect(try await s.listings(by: Seed.me).isEmpty)
        #expect(try await s.friends().allSatisfy { $0.id != Seed.me })
        #expect(try await s.members(of: Seed.jlc).allSatisfy { $0.userID != Seed.me })
    }
}

@Suite struct PreviewProfileTests {
    @Test func readsAndSearch() async throws {
        let s = await makeStore()
        #expect(try await s.myProfile().handle == "mayadrives")
        #expect(try await s.profile(handle: "DEV_E46")?.userID == Seed.devon)
        #expect(try await s.profile(handle: "nobody") == nil)
        #expect(try await s.profile(uid: 3)?.userID == Seed.jae)
        #expect(try await s.profiles([Seed.jae, UserID(), Seed.rosa]).map(\.userID) == [Seed.jae, Seed.rosa])
        let found = try await s.search("PARK", limit: 10)
        #expect(found.map(\.userID) == [Seed.jae])
        #expect(try await s.search("_", limit: 3).count == 3)
        await #expect(throws: WaypointsError.notFound) { try await s.profile(UserID()) }
    }

    @Test func blockHidesProfileOnlyFromTheBlockedSide() async throws {
        let s = await makeStore()
        try await s.block(Seed.theo)
        // The blocker still reads the profile (can_read_profile), so it can be unblocked.
        #expect(try await s.profile(Seed.theo).handle == "tkowalski")
        #expect(try await s.blockedUsers().map(\.userID) == [Seed.theo])
        await s.signIn(as: Seed.theo)
        await #expect(throws: WaypointsError.notFound) { try await s.profile(Seed.me) }
        #expect(try await s.cars(of: Seed.me).isEmpty)
        #expect(try await s.search("maya", limit: 5).isEmpty)
        #expect(try await s.profile(handle: "mayadrives") == nil)
    }

    @Test func handleRules() async throws {
        let s = await makeStore()
        #expect(try await s.isHandleAvailable("mayadrives"))   // your own
        #expect(!(try await s.isHandleAvailable("dev_e46")))
        #expect(!(try await s.isHandleAvailable("No")))
        #expect(try await s.isHandleAvailable("maya_new"))
        await #expect(throws: WaypointsError.conflict("handle")) { try await s.updateMyProfile(ProfileUpdate(handle: "dev_e46")) }
        await #expect(throws: WaypointsError.invalid("handle")) { try await s.updateMyProfile(ProfileUpdate(handle: "Bad Handle")) }
        #expect(try await s.updateMyProfile(ProfileUpdate(handle: "maya_new")).handle == "maya_new")
        #expect(try await s.profile(handle: "maya_new")?.userID == Seed.me)
    }

    @Test func profileUpdateChecksAndStream() async throws {
        let s = await makeStore()
        var changes = await s.myProfileChanges().makeAsyncIterator()
        #expect(await changes.next()?.handle == "mayadrives")
        await #expect(throws: WaypointsError.invalid("display_name")) { try await s.updateMyProfile(ProfileUpdate(displayName: "")) }
        await #expect(throws: WaypointsError.invalid("bio")) {
            try await s.updateMyProfile(ProfileUpdate(bio: String(repeating: "x", count: 161)))
        }
        await #expect(throws: WaypointsError.forbidden) { try await s.updateMyProfile(ProfileUpdate(primaryCarID: S.e46)) }
        let p = try await s.updateMyProfile(ProfileUpdate(displayName: "Maya O.", bio: "", primaryCarID: S.typeR))
        #expect(p.displayName == "Maya O." && p.bio == "" && p.primaryCarID == S.typeR && p.handle == "mayadrives")
        #expect(await changes.next()?.displayName == "Maya O.")
        try await s.acceptTerms()
        #expect(await changes.next()?.acceptedCurrentTerms == true)
        #expect(!(await s.needsTermsAcceptance()))
    }

    @Test func privacyPrefsAndTokens() async throws {
        let s = await makeStore()
        #expect(try await s.myPrivacySettings().notifyRadiusKm == 25)
        var precise = PrivacySettings()
        precise.nearbyLevel = .precise
        await #expect(throws: WaypointsError.invalid("nearby_level")) { try await s.updatePrivacy(precise) }
        try await s.updatePrivacy(PrivacySettings(friendsLevel: .approx))
        #expect(try await s.myPrivacySettings().friendsLevel == .approx)
        await s.signIn(as: Seed.jae)
        #expect(try await s.myPrivacySettings() == .defaults)
        var prefs = NotificationPrefs()
        prefs.messages = false
        try await s.setNotificationPrefs(prefs)
        #expect(try await s.notificationPrefs().messages == false)
        try await s.registerDeviceToken("abc", environment: .sandbox)
        #expect(await s.deviceTokens[Seed.jae] == ["abc"])
        await #expect(throws: WaypointsError.invalid("apns_token")) { try await s.registerDeviceToken("", environment: .sandbox) }
        try await s.removeDeviceToken("abc")
        #expect(await s.deviceTokens[Seed.jae] == [])
    }

    @Test func exportHoldsOnlyMyRowsInSnakeCase() async throws {
        let s = await makeStore()
        let json = try JSONSerialization.jsonObject(with: try await s.exportMyData()) as! [String: Any]
        #expect(Set(json.keys) == ["profile", "privacy_settings", "notification_settings", "cars", "posts", "listings", "messages"])
        #expect((json["cars"] as! [[String: Any]]).count == 2)
        #expect((json["posts"] as! [[String: Any]]).count == 1)
        #expect((json["listings"] as! [[String: Any]]).count == 1)
        #expect((json["messages"] as! [[String: Any]]).count == 2)
        #expect((json["profile"] as! [String: Any])["display_name"] as? String == "Maya Ortiz")
    }
}

@Suite struct PreviewFriendTests {
    @Test func seededLists() async throws {
        let s = await makeStore()
        #expect(try await s.friends().map(\.profile.handle) == ["dev_e46", "jpark_si", "nina_gr86", "rosa_wrx"])
        #expect(try await s.friends().first?.primaryCar?.id == S.e46)
        #expect(try await s.incomingRequests().map(\.id) == [Seed.sam])
        #expect(try await s.outgoingRequests().map(\.id) == [Seed.chris])
        #expect(try await s.friendship(with: Seed.devon)?.status == .accepted)
        #expect(try await s.friendship(with: Seed.theo) == nil)
    }

    @Test func requestAcceptRemove() async throws {
        let s = await makeStore()
        var changes = await s.friendChanges().makeAsyncIterator()
        #expect(await changes.next()?.count == 4)
        await #expect(throws: WaypointsError.invalid("user")) { try await s.sendRequest(to: Seed.me) }
        try await s.sendRequest(to: Seed.theo)
        #expect(try await s.friendship(with: Seed.theo)?.status == .pending)
        try await s.sendRequest(to: Seed.theo)  // again: no duplicate
        #expect(await s.friendships.filter { $0.addresseeID == Seed.theo }.count == 1)
        await #expect(throws: WaypointsError.notFound) { try await s.acceptRequest(from: Seed.theo) }  // only the addressee accepts
        // Asking someone who already asked you accepts their request.
        try await s.sendRequest(to: Seed.sam)
        #expect(try await s.friendship(with: Seed.sam)?.status == .accepted)
        #expect(await changes.next()?.map(\.id).contains(Seed.sam) == true)
        await s.signIn(as: Seed.theo)
        try await s.acceptRequest(from: Seed.me)
        #expect(try await s.friends().map(\.id) == [Seed.me])
        try await s.remove(Seed.me)
        #expect(try await s.friends().isEmpty)
    }

    @Test func blockEndsFriendshipAndFollowsAndRefusesRequests() async throws {
        let s = await makeStore()
        try await s.follow(Seed.devon)
        var blocked = await s.blockedChanges().makeAsyncIterator()
        #expect(await blocked.next() == [])
        try await s.block(Seed.devon)
        #expect(await blocked.next() == [Seed.devon])
        #expect(try await s.friendship(with: Seed.devon) == nil)
        #expect(!(try await s.isFollowing(Seed.devon)))
        await #expect(throws: WaypointsError.forbidden) { try await s.sendRequest(to: Seed.devon) }
        await #expect(throws: WaypointsError.forbidden) { try await s.follow(Seed.devon) }
        await #expect(throws: WaypointsError.invalid("user")) { try await s.block(Seed.me) }
        await s.signIn(as: Seed.devon)
        await #expect(throws: WaypointsError.forbidden) { try await s.sendRequest(to: Seed.me) }
        await s.signIn(as: Seed.me)
        try await s.unblock(Seed.devon)
        #expect(await blocked.next() == [])
        try await s.sendRequest(to: Seed.devon)
    }

    @Test func friendRequestRateLimit() async throws {
        let s = await makeStore()
        for _ in 0..<30 { await s.appendPendingRequest() }
        await #expect(throws: WaypointsError.rateLimited) { try await s.sendRequest(to: Seed.theo) }
    }
}

@Suite struct PreviewSafetyTests {
    @Test func reportsAreRememberedAndNotesChecked() async throws {
        let s = await makeStore()
        let ref = ContentRef(kind: .post, id: "x")
        try await s.report(ref, reason: .spam, note: nil)
        #expect(try await s.reportedTargets() == [ref])
        await #expect(throws: WaypointsError.invalid("note")) {
            try await s.report(ref, reason: .other, note: String(repeating: "x", count: 501))
        }
        #expect(await s.check("anything") == .ok)
        #expect(!(await s.needsTermsAcceptance()))
    }
}

extension PreviewStore {
    /// A pending request to a stranger, created now, from the signed-in user.
    func appendPendingRequest() {
        friendships.append(Friendship(requesterID: session!.userID, addresseeID: UserID(), status: .pending))
    }
}
