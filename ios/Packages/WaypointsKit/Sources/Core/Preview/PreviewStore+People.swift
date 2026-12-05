import Foundation

extension PreviewStore: AuthService {
    public func sessions() async -> AsyncStream<AuthSession?> { sessionBroadcast.subscribe(initial: .some(session)) }
    public func currentSession() async -> AuthSession? { session }
    public func accessToken() async throws -> String {
        guard let session else { throw WaypointsError.notSignedIn }
        return session.accessToken
    }

    public func signInWithApple(idToken: String, nonce: String) async throws -> AuthSession {
        let new = PreviewStore.makeSession(for: PreviewSeed.me, needsOnboarding: false)
        setSession(new)
        return new
    }
    public func sendEmailCode(to email: String) async throws {
        try check(email.contains("@"), "email")
    }
    /// Any six digits sign in as the seed user, except "000000", which is treated as wrong.
    public func verifyEmailCode(_ code: String, email: String) async throws -> AuthSession {
        try check(code.count == 6 && code.allSatisfy(\.isASCII) && code.allSatisfy(\.isNumber) && code != "000000", "code")
        let new = PreviewStore.makeSession(for: PreviewSeed.me, needsOnboarding: false)
        setSession(new)
        return new
    }
    public func completeOnboarding() async throws {
        guard var current = session else { throw WaypointsError.notSignedIn }
        current.needsOnboarding = false
        setSession(current)
    }
    public func signOut() async throws { setSession(nil) }
    /// `delete_account`: everything the user owns goes, then the session.
    public func deleteAccount() async throws {
        let me = try me()
        let myCars = Set(carList(of: me).map(\.id))
        profiles[me] = nil
        privacy[me] = nil
        cars = cars.filter { $0.value.ownerID != me }
        carPhotos.removeAll { myCars.contains($0.carID) }
        buildEntries.removeAll { myCars.contains($0.carID) }
        friendships.removeAll { $0.requesterID == me || $0.addresseeID == me }
        posts = posts.filter { $0.value.authorID != me }
        comments.removeAll { $0.authorID == me }
        listings = listings.filter { $0.value.sellerID != me }
        rsvps.removeAll { $0.userID == me }
        members.removeAll { $0.userID == me }
        spots.removeAll { $0.spotterID == me }
        roadLoops = roadLoops.filter { $0.value.ownerID != me }
        setSession(nil)
    }
}

extension PreviewStore: ProfileRepository {
    public func myProfile() async throws -> Profile {
        guard let profile = profiles[try me()] else { throw WaypointsError.notFound }
        return profile
    }
    public func profile(_ id: UserID) async throws -> Profile {
        guard let profile = profiles[id], profileReadable(id) else { throw WaypointsError.notFound }
        return profile
    }
    public func profile(handle: String) async throws -> Profile? {
        profiles.values.first { $0.handle == handle.lowercased() && profileReadable($0.userID) }
    }
    public func profiles(_ ids: [UserID]) async throws -> [Profile] {
        ids.compactMap { profiles[$0] }.filter { profileReadable($0.userID) }
    }
    public func profile(uid: RealtimeUID) async throws -> Profile? {
        profiles.values.first { $0.uid == uid && profileReadable($0.userID) }
    }
    public func search(_ query: String, limit: Int) async throws -> [Profile] {
        let q = query.lowercased()
        return profiles.values
            .filter { profileReadable($0.userID) && ($0.handle.contains(q) || $0.displayName.lowercased().contains(q)) }
            .sorted { $0.handle < $1.handle }
            .prefix(limit).map { $0 }
    }
    public func isHandleAvailable(_ handle: String) async throws -> Bool {
        let mine = session.flatMap { profiles[$0.userID]?.handle }
        return Profile.isValidHandle(handle) && (handle == mine || !profiles.values.contains { $0.handle == handle })
    }
    /// Column grants and checks of `profiles`: handle format, unique handle, lengths, own primary car.
    public func updateMyProfile(_ update: ProfileUpdate) async throws -> Profile {
        var profile = try await myProfile()
        if let handle = update.handle {
            try check(Profile.isValidHandle(handle), "handle")
            guard try await isHandleAvailable(handle) else { throw WaypointsError.conflict("handle") }
            profile.handle = handle
        }
        if let v = update.displayName { try check((1...30).contains(v.count), "display_name"); profile.displayName = v }
        if let v = update.bio { try check(v.count <= 160, "bio"); profile.bio = v }
        if let v = update.avatarPath { profile.avatarPath = v }
        if let v = update.homeRegion { try check(v.count <= 60, "home_region"); profile.homeRegion = v }
        if let v = update.markerIcon { profile.markerIcon = v }
        if let v = update.markerTrail { profile.markerTrail = v }
        if let v = update.primaryCarID {
            guard cars[v]?.ownerID == profile.userID else { throw WaypointsError.forbidden }
            profile.primaryCarID = v
        }
        if let v = update.birthYear { profile.birthYear = v }
        profileChanged(profile)
        return profile
    }
    public func acceptTerms() async throws {
        var profile = try await myProfile()
        profile.acceptedTermsAt = .now
        profileChanged(profile)
    }
    public func myPrivacySettings() async throws -> PrivacySettings { privacy[try me()] ?? .defaults }
    public func notificationPrefs() async throws -> NotificationPrefs { _ = try me(); return notificationPrefs }
    public func setNotificationPrefs(_ prefs: NotificationPrefs) async throws { _ = try me(); notificationPrefs = prefs }
    public func registerDeviceToken(_ apnsToken: String, environment: APNsEnvironment) async throws {
        let me = try me()
        try check((1...200).contains(apnsToken.count), "apns_token")
        deviceTokens[me, default: []].insert(apnsToken)
    }
    public func removeDeviceToken(_ apnsToken: String) async throws {
        deviceTokens[try me()]?.remove(apnsToken)
    }
    public func myProfileChanges() async -> AsyncStream<Profile> {
        profileBroadcast.subscribe(initial: session.flatMap { profiles[$0.userID] })
    }

    /// ACC-12: the preview stand-in for `export_my_data`, built from the rows the user owns.
    public func exportMyData() async throws -> Data {
        struct Export: Encodable {
            let profile: Profile?
            let privacySettings: PrivacySettings?
            let notificationSettings: NotificationPrefs
            let cars: [Car]
            let posts: [Post]
            let listings: [Listing]
            let messages: [Message]
        }
        let me = try me()
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Export(
            profile: profiles[me],
            privacySettings: privacy[me],
            notificationSettings: notificationPrefs,
            cars: carList(of: me),
            posts: posts.values.filter { $0.authorID == me }.sorted { $0.createdAt < $1.createdAt },
            listings: listings.values.filter { $0.sellerID == me }.sorted { $0.createdAt < $1.createdAt },
            messages: messages.filter { $0.authorID == me && $0.deletedAt == nil }
        ))
    }
}

extension PreviewStore: FriendRepository {
    public func friends() async throws -> [Friend] { _ = try me(); return friendList() }

    private func requests(incoming: Bool) throws -> [FriendRequest] {
        let me = try me()
        return friendships
            .filter { $0.status == .pending && (incoming ? $0.addresseeID == me : $0.requesterID == me) }
            .compactMap { f in profiles[f.other(than: me)].map { FriendRequest(profile: $0, sentAt: f.createdAt) } }
            .sorted { $0.sentAt > $1.sentAt }
    }
    public func incomingRequests() async throws -> [FriendRequest] { try requests(incoming: true) }
    public func outgoingRequests() async throws -> [FriendRequest] { try requests(incoming: false) }
    public func friendship(with user: UserID) async throws -> Friendship? {
        let me = try me()
        return friendships.first { Set([$0.requesterID, $0.addresseeID]) == Set([me, user]) }
    }
    /// Like `LiveFriends`: asking someone who already asked you accepts; a blocked pair is refused.
    public func sendRequest(to user: UserID) async throws {
        let me = try me()
        try check(me != user, "user")
        if let existing = try await friendship(with: user) {
            if existing.status == .pending, existing.requesterID == user { try await acceptRequest(from: user) }
            return
        }
        guard !isBlockedEitherWay(me, user) else { throw WaypointsError.forbidden }
        try limit(friendships.filter { $0.requesterID == me }.map(\.createdAt), max: 30, per: 86_400)
        friendships.append(Friendship(requesterID: me, addresseeID: user, status: .pending))
    }
    public func acceptRequest(from user: UserID) async throws {
        let me = try me()
        guard let index = friendships.firstIndex(where: {
            $0.requesterID == user && $0.addresseeID == me && $0.status == .pending
        }) else { throw WaypointsError.notFound }
        friendships[index].status = .accepted
        friendBroadcast.send(friendList())
    }
    public func remove(_ user: UserID) async throws {
        let me = try me()
        friendships.removeAll { Set([$0.requesterID, $0.addresseeID]) == Set([me, user]) }
        friendBroadcast.send(friendList())
    }
    public func friendChanges() async -> AsyncStream<[Friend]> { friendBroadcast.subscribe(initial: friendList()) }
}

extension PreviewStore: SafetyService {
    public func report(_ target: ContentRef, reason: ContentReportReason, note: String?) async throws {
        _ = try me()
        try check((note ?? "").count <= 500, "note")
        reported.insert(target)
    }
    public func reportedTargets() async throws -> Set<ContentRef> { _ = try me(); return reported }
    /// `blocks_cleanup`: a block ends the friendship and follows in both directions.
    public func block(_ user: UserID) async throws {
        let me = try me()
        try check(me != user, "user")
        blocks.insert(Pair(me.raw, user.raw))
        friendships.removeAll { Set([$0.requesterID, $0.addresseeID]) == Set([me, user]) }
        follows.remove(Pair(me.raw, user.raw))
        follows.remove(Pair(user.raw, me.raw))
        blockedBroadcast.send(blockedSet())
        friendBroadcast.send(friendList())
        unreadBroadcast.send(unreadTotal())
    }
    public func unblock(_ user: UserID) async throws {
        blocks.remove(Pair(try me().raw, user.raw))
        blockedBroadcast.send(blockedSet())
        unreadBroadcast.send(unreadTotal())
    }
    public func blockedUsers() async throws -> [Profile] {
        _ = try me()
        return blockedSet().compactMap { profiles[$0] }.sorted { $0.handle < $1.handle }
    }
    public func blockedChanges() async -> AsyncStream<Set<UserID>> { blockedBroadcast.subscribe(initial: blockedSet()) }
    public func check(_ text: String) async -> TextCheck { .ok }
    public func needsTermsAcceptance() async -> Bool {
        guard let me = session?.userID, let profile = profiles[me] else { return true }
        return !profile.acceptedCurrentTerms
    }

    private func blockedSet() -> Set<UserID> {
        guard let me = session?.userID else { return [] }
        return Set(blocks.filter { $0.a == me.raw }.map { UserID(raw: $0.b) })
    }
}
