import Foundation

/// In-memory implementation of every `Core` repository, the auth service, media, gateway,
/// and safety, seeded from `PreviewSeed`. Used by SwiftUI previews, UI tests, and the app when
/// no backend is configured. Reads and writes follow the RLS policies, RPCs, and gateway rules
/// in `supabase/migrations` and `server/`: a write the database would refuse throws
/// `.forbidden`, a check constraint `.invalid`, a missing row `.notFound`, a unique key
/// `.conflict`, and the `abuse_limit` triggers `.rateLimited`.
public actor PreviewStore {
    /// Shared instance the app uses when no backend is configured. Starts signed out.
    public static let shared = PreviewStore(signedIn: false)

    var session: AuthSession?
    var profiles: [UserID: Profile]
    var privacy: [UserID: PrivacySettings]
    var deviceTokens: [UserID: Set<String>] = [:]
    var cars: [CarID: Car]
    var carPhotos: [CarPhoto]
    var buildEntries: [BuildEntry]
    var buildCosts: [BuildEntryID: Int] = PreviewSeed.buildCosts
    var savedBuilds: [CarID: [SavedBuild]] = PreviewSeed.savedBuilds
    var friendships: [Friendship]
    var blocks: Set<Pair> = []
    var reported: Set<ContentRef> = []
    var reports: [ReportID: Report]
    var reportVotes: [Pair: Bool] = [:]
    var helpStore: [HelpRequestID: HelpRequest] = [:]
    var meets: [MeetID: Meet]
    var rsvps: [MeetRSVP]
    var meetChoices: [Pair: CarID] = [:]
    var meetComments: [MeetComment] = PreviewSeed.meetComments
    var venueNotes: [VenueNote]
    var roads: [RoadID: Road]
    var roadRatings: [Pair: RoadRating] = [:]
    var roadLoops: [LoopID: RoadLoop] = [PreviewSeed.roadLoop.id: PreviewSeed.roadLoop]
    var spots: [Spot]
    var teams: [TeamID: Team]
    var roles: [TeamRole]
    var members: [TeamMember]
    var channels: [ChannelID: Channel]
    var threads: [ThreadID: MessageThread]
    var messages: [Message]
    var readMarkers: [MessageTarget: MessageID] = [:]
    var reactions: Set<ReactionRow>
    /// SAFE-12: when each mute ends; `.distantFuture` until turned back on.
    var mutes: [MuteTarget: Date] = [:]
    var posts: [PostID: Post]
    var likes: Set<Pair> = []
    var hiddenPosts: Set<Pair> = []
    var comments: [PostComment] = []
    var follows: Set<Pair> = []
    var showdown: [CarID: ShowdownEntry]
    var showdownVotes: Set<[UUID]> = []
    var listings: [ListingID: Listing]
    /// listing × user → when it was saved (`saved_listings` orders by it).
    var saves: [Pair: Date] = [:]
    var achievements: [Achievement]
    var raceResults: [RaceResult] = []
    var weeklyRuns: [WeeklyRun] = PreviewSeed.weeklyRuns
    var guideVotes: Set<Pair> = []
    var notificationPrefs = NotificationPrefs()

    var sessionBroadcast = Broadcast<AuthSession?>()
    var profileBroadcast = Broadcast<Profile>()
    var carBroadcasts: [UserID: Broadcast<[Car]>] = [:]
    var friendBroadcast = Broadcast<[Friend]>()
    var blockedBroadcast = Broadcast<Set<UserID>>()
    var messageBroadcasts: [MessageTarget: Broadcast<Message>] = [:]
    var unreadBroadcast = Broadcast<Int>()

    /// Two ids as an ordered key: (row, user) or (from, to).
    struct Pair: Hashable, Sendable {
        let a: UUID, b: UUID
        init(_ a: UUID, _ b: UUID) { self.a = a; self.b = b }
    }

    /// One `message_reactions` row.
    struct ReactionRow: Hashable, Sendable {
        let message: MessageID, user: UserID, reaction: Reaction
    }

    public init(signedIn: Bool = true) {
        let seed = PreviewSeed.self
        session = signedIn ? PreviewStore.makeSession(for: seed.me, needsOnboarding: false) : nil
        profiles = Dictionary(uniqueKeysWithValues: seed.profiles.map { ($0.userID, $0) })
        privacy = seed.privacy
        cars = Dictionary(uniqueKeysWithValues: seed.cars.map { ($0.id, $0) })
        carPhotos = seed.carPhotos
        buildEntries = seed.buildEntries
        friendships = seed.friendships
        reports = Dictionary(uniqueKeysWithValues: seed.reports.map { ($0.id, $0) })
        meets = Dictionary(uniqueKeysWithValues: seed.meets.map { ($0.id, $0) })
        rsvps = seed.rsvps
        venueNotes = seed.venueNotes
        roads = Dictionary(uniqueKeysWithValues: seed.roads.map { ($0.id, $0) })
        spots = seed.spots
        teams = Dictionary(uniqueKeysWithValues: seed.teams.map { ($0.id, $0) })
        roles = seed.roles
        members = seed.members
        channels = Dictionary(uniqueKeysWithValues: seed.channels.map { ($0.id, $0) })
        threads = [seed.dmWithDevon.id: seed.dmWithDevon]
        messages = seed.messages
        reactions = Set(seed.reactions.map { ReactionRow(message: $0.0, user: $0.1, reaction: $0.2) })
        posts = Dictionary(uniqueKeysWithValues: seed.posts.map { ($0.id, $0) })
        showdown = Dictionary(uniqueKeysWithValues: seed.showdownEntries.map { ($0.carID, $0) })
        listings = Dictionary(uniqueKeysWithValues: seed.listings.map { ($0.id, $0) })
        achievements = seed.achievements
    }

    static func makeSession(for user: UserID, needsOnboarding: Bool) -> AuthSession {
        AuthSession(userID: user, email: "maya@example.com", accessToken: "preview-token",
                    expiresAt: .now.addingTimeInterval(3600), needsOnboarding: needsOnboarding)
    }

    // MARK: Shared helpers

    func me() throws -> UserID {
        guard let session else { throw WaypointsError.notSignedIn }
        return session.userID
    }

    /// A check constraint: throws `.invalid(field)` when `ok` is false.
    func check(_ ok: Bool, _ field: String) throws {
        guard ok else { throw WaypointsError.invalid(field) }
    }

    /// `abuse_limit(column, max, window)`: at most `max` rows in the last `window`.
    func limit(_ times: [Date], max: Int, per window: TimeInterval) throws {
        guard times.filter({ $0 > .now.addingTimeInterval(-window) }).count < max else { throw WaypointsError.rateLimited }
    }

    func isBlockedEitherWay(_ a: UserID, _ b: UserID) -> Bool {
        blocks.contains(Pair(a.raw, b.raw)) || blocks.contains(Pair(b.raw, a.raw))
    }

    /// `is_blocked_pair` against the viewer: content hidden from both sides of a block.
    func visible(_ author: UserID) -> Bool {
        guard let me = session?.userID else { return true }
        return !isBlockedEitherWay(me, author)
    }

    /// `can_read_profile`: hidden only when its owner blocked the viewer, so the blocker can
    /// still see (and unblock) who they blocked. Cars, photos, and timelines follow it.
    func profileReadable(_ owner: UserID) -> Bool {
        guard let me = session?.userID else { return true }
        return !blocks.contains(Pair(owner.raw, me.raw))
    }

    func areFriends(_ a: UserID, _ b: UserID) -> Bool {
        friendships.contains { $0.status == .accepted && Set([$0.requesterID, $0.addresseeID]) == Set([a, b]) }
    }

    func friendList() -> [Friend] {
        guard let me = session?.userID else { return [] }
        return friendships
            .filter { $0.status == .accepted && ($0.requesterID == me || $0.addresseeID == me) }
            .compactMap { f -> Friend? in
                let other = f.other(than: me)
                guard let profile = profiles[other], !isBlockedEitherWay(me, other) else { return nil }
                return Friend(profile: profile, primaryCar: profile.primaryCarID.flatMap { cars[$0] }, since: f.createdAt)
            }
            .sorted { $0.profile.displayName < $1.profile.displayName }
    }

    func carList(of owner: UserID) -> [Car] {
        cars.values.filter { $0.ownerID == owner }.sorted { ($0.sort, $0.createdAt) < ($1.sort, $1.createdAt) }
    }

    func unreadTotal() -> Int {
        guard let me = session?.userID else { return 0 }
        return messages.filter { message in
            guard message.authorID != me, message.deletedAt == nil else { return false }
            return message.id > (readMarkers[message.target] ?? MessageID(raw: 0)) && canRead(message.target, as: me)
        }.count
    }

    /// `messages_read`: team members read a channel; a thread's two people read it unless one blocked the other.
    func canRead(_ target: MessageTarget, as user: UserID) -> Bool {
        switch target {
        case .channel(let id):
            guard let channel = channels[id] else { return false }
            return isMember(channel.teamID, user)
        case .thread(let id):
            guard let thread = threads[id] else { return false }
            return (thread.aID == user || thread.bID == user) && !isBlockedEitherWay(thread.aID, thread.bID)
        }
    }

    func isMember(_ team: TeamID, _ user: UserID) -> Bool {
        members.contains { $0.teamID == team && $0.userID == user }
    }

    func profileChanged(_ profile: Profile) {
        profiles[profile.userID] = profile
        if profile.userID == session?.userID { profileBroadcast.send(profile) }
    }

    func carsChanged(of owner: UserID) {
        carBroadcasts[owner]?.send(carList(of: owner))
    }

    func setSession(_ newValue: AuthSession?) {
        session = newValue
        sessionBroadcast.send(newValue)
        friendBroadcast.send(friendList())
        unreadBroadcast.send(unreadTotal())
    }

    /// Offset pagination shared by the feeds and Market browse.
    func page<T: Sendable>(_ all: [T], after cursor: PageCursor?, limit: Int) -> Page<T> {
        let start = cursor.flatMap { Int($0.raw) } ?? 0
        let items = Array(all.dropFirst(start).prefix(limit))
        let end = start + items.count
        return Page(items: items, next: end < all.count ? PageCursor(raw: String(end)) : nil)
    }
}
