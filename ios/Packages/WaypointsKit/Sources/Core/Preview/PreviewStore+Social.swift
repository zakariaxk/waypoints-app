import Foundation

extension PreviewStore: TeamRepository {
    func withCount(_ team: Team) -> Team {
        var t = team
        t.memberCount = members.filter { $0.teamID == team.id }.count
        return t
    }
    /// `team_permissions`: the owner holds every permission, others their role's.
    func permissions(in team: TeamID, for user: UserID) -> TeamPermissions {
        if teams[team]?.ownerID == user { return .all }
        guard let member = members.first(where: { $0.teamID == team && $0.userID == user }),
              let role = roles.first(where: { $0.id == member.roleID }) else { return [] }
        return role.permissions
    }
    func require(_ permission: TeamPermissions, in team: TeamID) throws {
        guard permissions(in: team, for: try me()).contains(permission) else { throw WaypointsError.forbidden }
    }
    /// `teams_read`: the owner; otherwise no block with the owner, and public or a member.
    func canSee(_ team: Team, as me: UserID) -> Bool {
        team.ownerID == me || (!isBlockedEitherWay(me, team.ownerID) && (team.isPublic || isMember(team.id, me)))
    }
    /// The role `team_members_default_role` hands a new member: the lowest with no permissions.
    func defaultRole(of team: TeamID) -> TeamRoleID? {
        roles.filter { $0.teamID == team && $0.permissions.isEmpty }.min { $0.rank < $1.rank }?.id
    }
    func checkTeam(name: String, tag: String, about: String) throws {
        try check((1...40).contains(name.count), "name")
        try check((2...5).contains(tag.count) && tag.allSatisfy { $0.isASCII && $0.isUppercase }, "tag")
        try check(about.count <= 300, "about")
    }

    public func myTeams() async throws -> [Team] {
        let me = try me()
        return teams.values.filter { isMember($0.id, me) }.map(withCount).sorted { $0.name < $1.name }
    }
    public func team(_ id: TeamID) async throws -> Team {
        let me = try me()
        guard let team = teams[id], canSee(team, as: me) else { throw WaypointsError.notFound }
        return withCount(team)
    }
    public func publicTeams(matching query: String?) async throws -> [Team] {
        let me = try me()
        let q = query?.lowercased() ?? ""
        return teams.values
            .filter { $0.isPublic && canSee($0, as: me) && (q.isEmpty || $0.name.lowercased().contains(q) || $0.tag.lowercased().contains(q)) }
            .map(withCount).sorted { ($0.memberCount, $1.name) > ($1.memberCount, $0.name) }
    }
    /// `teams_bootstrap`: roles Owner (rank 100, all) and Member (rank 0, none), the owner as
    /// Owner, channels `general` and `Garage`. Three teams per user per day.
    public func createTeam(_ draft: TeamDraft) async throws -> Team {
        let me = try me()
        try checkTeam(name: draft.name, tag: draft.tag, about: draft.about)
        guard !teams.values.contains(where: { $0.tag == draft.tag }) else { throw WaypointsError.conflict("tag") }
        try limit(teams.values.filter { $0.ownerID == me }.map(\.createdAt), max: 3, per: 86_400)
        let team = Team(ownerID: me, name: draft.name, tag: draft.tag, about: draft.about, iconPath: draft.iconPath,
                        isPublic: draft.isPublic, inviteCode: String(UUID().uuidString.prefix(6)))
        teams[team.id] = team
        let owner = TeamRole(teamID: team.id, name: "Owner", rank: 100, permissions: .all)
        roles += [owner, TeamRole(teamID: team.id, name: "Member", rank: 0, permissions: [])]
        members.append(TeamMember(teamID: team.id, userID: me, roleID: owner.id))
        for (i, (name, kind)) in [("general", ChannelKind.text), ("Garage", .voice)].enumerated() {
            let channel = Channel(teamID: team.id, name: name, kind: kind, sort: i)
            channels[channel.id] = channel
        }
        return withCount(team)
    }
    /// Column grants: name, tag, about, icon, visibility, invite code.
    public func updateTeam(_ team: Team) async throws -> Team {
        guard var stored = teams[team.id] else { throw WaypointsError.notFound }
        try require(.manageTeam, in: team.id)
        try checkTeam(name: team.name, tag: team.tag, about: team.about)
        guard !teams.values.contains(where: { $0.tag == team.tag && $0.id != team.id }) else { throw WaypointsError.conflict("tag") }
        stored.name = team.name; stored.tag = team.tag; stored.about = team.about; stored.iconPath = team.iconPath
        stored.isPublic = team.isPublic; stored.inviteCode = team.inviteCode
        teams[team.id] = stored
        return withCount(stored)
    }
    public func deleteTeam(_ id: TeamID) async throws {
        let me = try me()
        guard let team = teams[id] else { throw WaypointsError.notFound }
        guard team.ownerID == me else { throw WaypointsError.forbidden }
        let gone = Set(channels.values.filter { $0.teamID == id }.map(\.id))
        teams[id] = nil
        members.removeAll { $0.teamID == id }
        roles.removeAll { $0.teamID == id }
        channels = channels.filter { $0.value.teamID != id }
        messages.removeAll { if case .channel(let c) = $0.target { gone.contains(c) } else { false } }
        for (key, meet) in meets where meet.teamID == id { meets[key]?.teamID = nil }
    }
    /// `join_team(code)`: the code matches exactly after trimming.
    public func join(code: String) async throws -> Team {
        let me = try me()
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let team = teams.values.first(where: { $0.inviteCode == code }) else { throw WaypointsError.notFound }
        if !isMember(team.id, me) { members.append(TeamMember(teamID: team.id, userID: me, roleID: defaultRole(of: team.id))) }
        return withCount(team)
    }
    public func joinPublic(_ id: TeamID) async throws {
        let me = try me()
        guard let team = teams[id] else { throw WaypointsError.notFound }
        guard team.isPublic, !isBlockedEitherWay(me, team.ownerID) else { throw WaypointsError.forbidden }
        guard !isMember(id, me) else { throw WaypointsError.conflict("member") }
        members.append(TeamMember(teamID: id, userID: me, roleID: defaultRole(of: id)))
    }
    public func leave(_ id: TeamID) async throws {
        try await kick(try me(), from: id)
    }
    public func members(of team: TeamID) async throws -> [TeamMember] {
        guard isMember(team, try me()) else { return [] }
        return members.filter { $0.teamID == team }.sorted { $0.joinedAt < $1.joinedAt }
    }
    public func roles(of team: TeamID) async throws -> [TeamRole] {
        guard isMember(team, try me()) else { return [] }
        return roles.filter { $0.teamID == team }.sorted { $0.rank > $1.rank }
    }
    /// `team_roles_write`: Manage roles, and never more than the editor holds.
    public func saveRole(_ role: TeamRole) async throws -> TeamRole {
        let me = try me()
        guard teams[role.teamID] != nil else { throw WaypointsError.notFound }
        try require(.manageRoles, in: role.teamID)
        guard permissions(in: role.teamID, for: me).isSuperset(of: role.permissions) else { throw WaypointsError.forbidden }
        try check((1...30).contains(role.name.count), "name")
        roles.removeAll { $0.id == role.id }
        roles.append(role)
        return role
    }
    public func deleteRole(_ id: TeamRoleID) async throws {
        guard let role = roles.first(where: { $0.id == id }) else { throw WaypointsError.notFound }
        try require(.manageRoles, in: role.teamID)
        roles.removeAll { $0.id == id }
        for i in members.indices where members[i].roleID == id { members[i].roleID = nil }
    }
    /// `team_members_set_role`: Manage roles, a role of this team, no more than the editor holds.
    public func assign(_ role: TeamRoleID?, to user: UserID, in team: TeamID) async throws {
        let me = try me()
        try require(.manageRoles, in: team)
        guard let i = members.firstIndex(where: { $0.teamID == team && $0.userID == user }) else { throw WaypointsError.notFound }
        if let role {
            guard let r = roles.first(where: { $0.id == role }), r.teamID == team else { throw WaypointsError.invalid("role") }
            guard permissions(in: team, for: me).isSuperset(of: r.permissions) else { throw WaypointsError.forbidden }
        }
        members[i].roleID = role
    }
    /// `team_members_leave_or_kick`: yourself, or anyone with Kick; never the owner.
    public func kick(_ user: UserID, from team: TeamID) async throws {
        let me = try me()
        guard let t = teams[team], isMember(team, user) else { throw WaypointsError.notFound }
        guard user != t.ownerID, user == me || permissions(in: team, for: me).contains(.kick) else {
            throw WaypointsError.forbidden
        }
        members.removeAll { $0.teamID == team && $0.userID == user }
        unreadBroadcast.send(unreadTotal())
    }
    public func myPermissions(in team: TeamID) async throws -> TeamPermissions { permissions(in: team, for: try me()) }
    public func channels(of team: TeamID) async throws -> [Channel] {
        guard isMember(team, try me()) else { return [] }
        return channels.values.filter { $0.teamID == team }.sorted { $0.sort < $1.sort }
    }
    public func channel(_ id: ChannelID) async throws -> Channel {
        guard let channel = channels[id], isMember(channel.teamID, try me()) else { throw WaypointsError.notFound }
        return channel
    }
    public func saveChannel(_ channel: Channel) async throws -> Channel {
        try require(.manageChannels, in: channel.teamID)
        try check((1...30).contains(channel.name.count), "name")
        if let old = channels[channel.id], old.teamID != channel.teamID { throw WaypointsError.forbidden }
        channels[channel.id] = channel
        return channel
    }
    public func deleteChannel(_ id: ChannelID) async throws {
        guard let channel = channels[id] else { throw WaypointsError.notFound }
        try require(.manageChannels, in: channel.teamID)
        channels[id] = nil
        messages.removeAll { $0.target == .channel(id) }
    }
    /// The team's meets that have not ended or been cancelled, soonest first.
    public func meets(of team: TeamID) async throws -> [Meet] {
        _ = try me()
        return meets.values.filter { $0.teamID == team && isUpcoming($0) && canSee($0) }.sorted { $0.startsAt < $1.startsAt }
    }
    /// `team_standings`: this week's Showdown wins by members' cars; the caller's teams and public ones.
    public func standings(including team: TeamID?) async throws -> [TeamStanding] {
        let me = try me()
        var scores: [TeamID: Int] = [:]
        for car in cars.values {
            guard let wins = PreviewSeed.weekWins[car.id] else { continue }
            for m in members where m.userID == car.ownerID { scores[m.teamID, default: 0] += wins }
        }
        return scores.compactMap { id, score -> TeamStanding? in
            guard let t = teams[id], t.isPublic || isMember(id, me) else { return nil }
            let rank = 1 + scores.values.filter { $0 > score }.count
            return TeamStanding(id: id, name: t.name, tag: t.tag, iconPath: t.iconPath, score: score, rank: rank)
        }.sorted { ($0.rank, $0.name) < ($1.rank, $1.name) }
    }
}

extension PreviewStore: MessageRepository {
    public func messages(in target: MessageTarget, before: MessageID?, limit: Int) async throws -> [Message] {
        guard canRead(target, as: try me()) else { throw WaypointsError.forbidden }
        return Array(messages
            .filter { message in message.target == target && (before.map { message.id < $0 } ?? true) }
            .sorted { $0.id > $1.id }
            .prefix(limit))
    }
    /// `messages_insert`: a member or thread party; body ≤2000, not empty without an
    /// attachment; five per five seconds.
    public func send(_ body: String, attachmentPath: String?, to target: MessageTarget) async throws -> Message {
        let me = try me()
        guard canRead(target, as: me) else { throw WaypointsError.forbidden }
        try check(body.count <= 2000 && (!body.isEmpty || attachmentPath != nil), "body")
        try limit(messages.filter { $0.authorID == me }.map(\.createdAt), max: 5, per: 5)
        let message = Message(id: MessageID(raw: (messages.map(\.id.raw).max() ?? 0) + 1), target: target,
                              authorID: me, body: body, attachmentPath: attachmentPath)
        messages.append(message)
        readMarkers[target] = message.id
        messageBroadcasts[target]?.send(message)
        return message
    }
    /// `messages_soft_delete`: the author, or Delete messages in the channel's team.
    public func delete(_ id: MessageID) async throws {
        let me = try me()
        guard let i = messages.firstIndex(where: { $0.id == id }), canRead(messages[i].target, as: me) else {
            throw WaypointsError.notFound
        }
        let moderator: Bool = if case .channel(let c) = messages[i].target, let team = channels[c]?.teamID {
            permissions(in: team, for: me).contains(.deleteMessages)
        } else { false }
        guard messages[i].authorID == me || moderator else { throw WaypointsError.forbidden }
        messages[i].deletedAt = messages[i].deletedAt ?? .now
        messageBroadcasts[messages[i].target]?.send(messages[i])
        unreadBroadcast.send(unreadTotal())
    }
    public func live(_ target: MessageTarget) async -> AsyncStream<Message> {
        messageBroadcasts[target, default: Broadcast()].subscribe()
    }
    public func threads() async throws -> [MessageThread] {
        let me = try me()
        return threads.values.filter { canRead(.thread($0.id), as: me) }.map { thread in
            var t = thread
            let target = MessageTarget.thread(thread.id)
            t.lastMessage = messages.filter { $0.target == target }.max { $0.id < $1.id }
            t.unreadCount = messages.filter {
                $0.target == target && $0.authorID != me && $0.deletedAt == nil
                    && $0.id > (readMarkers[target] ?? MessageID(raw: 0))
            }.count
            return t
        }.sorted { ($0.lastMessage?.id.raw ?? 0) > ($1.lastMessage?.id.raw ?? 0) }
    }
    /// `threads_insert`: not with yourself or across a block; a listing thread needs the seller in it.
    public func openThread(with user: UserID, listing: ListingID?) async throws -> MessageThread {
        let me = try me()
        try check(me != user, "user")
        guard !isBlockedEitherWay(me, user) else { throw WaypointsError.forbidden }
        if let existing = threads.values.first(where: { Set([$0.aID, $0.bID]) == Set([me, user]) && $0.listingID == listing }) {
            return existing
        }
        if let listing {
            guard let seller = listings[listing]?.sellerID else { throw WaypointsError.notFound }
            guard seller == me || seller == user else { throw WaypointsError.forbidden }
        }
        let thread = MessageThread(kind: listing == nil ? .dm : .listing, listingID: listing, aID: me, bID: user)
        threads[thread.id] = thread
        return thread
    }
    /// Read markers only move forward.
    public func markRead(_ target: MessageTarget, upTo id: MessageID) async throws {
        guard canRead(target, as: try me()) else { throw WaypointsError.forbidden }
        readMarkers[target] = max(readMarkers[target] ?? id, id)
        unreadBroadcast.send(unreadTotal())
    }
    public func unreadCount() async -> AsyncStream<Int> { unreadBroadcast.subscribe(initial: unreadTotal()) }
    /// Unread per text channel the caller belongs to, capped at 99; channels with none are absent.
    public func unreadCounts(in channels: [ChannelID]) async throws -> [ChannelID: Int] {
        let me = try me()
        var out: [ChannelID: Int] = [:]
        for c in channels where canRead(.channel(c), as: me) {
            let read = readMarkers[.channel(c)] ?? MessageID(raw: 0)
            let n = messages.filter { $0.target == .channel(c) && $0.authorID != me && $0.deletedAt == nil && $0.id > read }.count
            if n > 0 { out[c] = min(n, 99) }
        }
        return out
    }

    /// `message_reaction_counts`: reactions by blocked users either way are left out.
    public func reactions(for ids: [MessageID]) async throws -> [MessageID: [ReactionCount]] {
        let me = try me()
        let wanted = Set(ids)
        var out: [MessageID: [ReactionCount]] = [:]
        for (message, rows) in Dictionary(grouping: reactions.filter { wanted.contains($0.message) && visible($0.user) }, by: \.message) {
            out[message] = Reaction.allCases.compactMap { r in
                let these = rows.filter { $0.reaction == r }
                return these.isEmpty ? nil : ReactionCount(reaction: r, count: these.count, mine: these.contains { $0.user == me })
            }
        }
        return out
    }
    /// `message_reactions_insert_own`: a live message you can read, not across a block.
    public func setReaction(_ reaction: Reaction, on message: MessageID, to on: Bool) async throws {
        let me = try me()
        let row = ReactionRow(message: message, user: me, reaction: reaction)
        guard on else { reactions.remove(row); return }
        guard let m = messages.first(where: { $0.id == message }), canRead(m.target, as: me) else { throw WaypointsError.notFound }
        guard m.deletedAt == nil, !isBlockedEitherWay(me, m.authorID) else { throw WaypointsError.forbidden }
        reactions.insert(row)
    }
    public func mutes() async throws -> Set<MuteTarget> {
        _ = try me()
        return Set(mutes.filter { $0.value > .now }.keys)
    }
    public func setMute(_ target: MuteTarget, for duration: MuteDuration?) async throws {
        _ = try me()
        mutes[target] = duration.map { $0.end() ?? .distantFuture }
    }
}

extension PreviewStore: PostRepository {
    func decorated(_ post: Post) -> Post {
        var p = post
        if let me = session?.userID { p.likedByMe = likes.contains(Pair(post.id.raw, me.raw)) }
        return p
    }
    /// Visible to the viewer and not hidden by them (FEED-5).
    func inFeed(_ post: Post) -> Bool {
        visible(post.authorID) && !(session.map { hiddenPosts.contains(Pair($0.userID.raw, post.id.raw)) } ?? false)
    }
    /// `feed_for_you`: posts from the viewer's region first, then likes against age.
    public func forYou(after cursor: PageCursor?, limit: Int) async throws -> Page<Post> {
        _ = try me()
        let region = session.flatMap { profiles[$0.userID]?.homeRegion?.lowercased() }
        func local(_ p: Post) -> Int { region != nil && profiles[p.authorID]?.homeRegion?.lowercased() == region ? 1 : 0 }
        func score(_ p: Post) -> Double { log(1 + Double(p.likeCount)) - Date.now.timeIntervalSince(p.createdAt) / 86400 }
        let all = posts.values.filter(inFeed).sorted { (local($0), score($0)) > (local($1), score($1)) }
        return page(all.map(decorated), after: cursor, limit: limit)
    }
    public func followingFeed(after cursor: PageCursor?, limit: Int) async throws -> Page<Post> {
        let me = try me()
        let all = posts.values.filter { inFeed($0) && follows.contains(Pair(me.raw, $0.authorID.raw)) }
            .sorted { $0.createdAt > $1.createdAt }
        return page(all.map(decorated), after: cursor, limit: limit)
    }
    public func posts(by author: UserID) async throws -> [Post] {
        guard visible(author) else { return [] }
        return posts.values.filter { $0.authorID == author }.sorted { $0.createdAt > $1.createdAt }.map(decorated)
    }
    public func postsFromMeet(_ meet: MeetID) async throws -> [Post] {
        posts.values.filter { $0.meetID == meet && visible($0.authorID) }.sorted { $0.createdAt > $1.createdAt }
            .map(decorated)
    }
    public func post(_ id: PostID) async throws -> Post {
        guard let post = posts[id], visible(post.authorID) else { throw WaypointsError.notFound }
        return decorated(post)
    }
    /// `posts_insert_own`: your own car, a meet you can see; caption ≤150; ten a day.
    public func createPost(_ new: NewPost) async throws -> Post {
        let me = try me()
        try check(new.caption.count <= 150, "caption")
        try check(new.videoPath != nil || !new.photoPaths.isEmpty, "media")
        if let car = new.carID, cars[car]?.ownerID != me { throw WaypointsError.forbidden }
        if let meet = new.meetID, !(meets[meet].map { canSee($0) } ?? false) { throw WaypointsError.forbidden }
        try limit(posts.values.filter { $0.authorID == me }.map(\.createdAt), max: 10, per: 86_400)
        let post = Post(authorID: me, carID: new.carID, meetID: new.meetID, roadID: new.roadID, videoPath: new.videoPath,
                        photoPaths: Array(new.photoPaths.prefix(Post.maxPhotos)), posterPath: new.posterPath,
                        caption: new.caption, durationMs: new.durationMs)
        posts[post.id] = post
        return post
    }
    public func deletePost(_ id: PostID) async throws {
        let me = try me()
        guard let post = posts[id] else { throw WaypointsError.notFound }
        guard post.authorID == me else { throw WaypointsError.forbidden }
        posts[id] = nil
        comments.removeAll { $0.postID == id }
        likes = likes.filter { $0.a != id.raw }
    }
    public func updateCaption(_ id: PostID, caption: String) async throws -> Post {
        let me = try me()
        guard let post = posts[id] else { throw WaypointsError.notFound }
        guard post.authorID == me else { throw WaypointsError.forbidden }
        try check(caption.count <= 150, "caption")
        posts[id]?.caption = caption
        return decorated(posts[id] ?? post)
    }
    /// `post_likes_insert_own` needs a visible post; the count trigger keeps `likeCount`.
    public func like(_ id: PostID) async throws {
        let me = try me()
        guard let post = posts[id], visible(post.authorID) else { throw WaypointsError.notFound }
        if likes.insert(Pair(id.raw, me.raw)).inserted { posts[id]?.likeCount += 1 }
    }
    public func unlike(_ id: PostID) async throws {
        if likes.remove(Pair(id.raw, try me().raw)) != nil { posts[id]?.likeCount -= 1 }
    }
    public func hidePost(_ id: PostID) async throws {
        hiddenPosts.insert(Pair(try me().raw, id.raw))
    }
    /// `post_comments_read`: every comment on a post the viewer can see.
    public func comments(on post: PostID) async throws -> [PostComment] {
        guard let p = posts[post], visible(p.authorID) else { return [] }
        return comments.filter { $0.postID == post }.sorted { $0.createdAt < $1.createdAt }
    }
    /// 1–300 characters on a visible post; thirty an hour.
    public func addComment(_ body: String, to post: PostID) async throws -> PostComment {
        let me = try me()
        guard let p = posts[post], visible(p.authorID) else { throw WaypointsError.forbidden }
        try check((1...300).contains(body.count), "body")
        try limit(comments.filter { $0.authorID == me }.map(\.createdAt), max: 30, per: 3600)
        let comment = PostComment(postID: post, authorID: me, body: body)
        comments.append(comment)
        posts[post]?.commentCount += 1
        return comment
    }
    /// The comment's author or the post's author.
    public func deleteComment(_ id: CommentID) async throws {
        let me = try me()
        guard let comment = comments.first(where: { $0.id == id }) else { throw WaypointsError.notFound }
        guard comment.authorID == me || posts[comment.postID]?.authorID == me else { throw WaypointsError.forbidden }
        comments.removeAll { $0.id == id }
        posts[comment.postID]?.commentCount -= 1
    }
    /// `follows_owner`: not yourself, not across a block.
    public func follow(_ user: UserID) async throws {
        let me = try me()
        try check(me != user, "followee")
        guard !isBlockedEitherWay(me, user) else { throw WaypointsError.forbidden }
        follows.insert(Pair(me.raw, user.raw))
    }
    public func unfollow(_ user: UserID) async throws { follows.remove(Pair(try me().raw, user.raw)) }
    public func isFollowing(_ user: UserID) async throws -> Bool { follows.contains(Pair(try me().raw, user.raw)) }
    public func followingCount() async throws -> Int { let id = try me().raw; return follows.filter { $0.a == id }.count }
}

extension PreviewStore: ShowdownRepository {
    func contender(_ entry: ShowdownEntry) -> ShowdownContender? {
        guard let car = cars[entry.carID], let owner = profiles[car.ownerID], profileReadable(owner.userID) else { return nil }
        return ShowdownContender(car: car, owner: owner, photos: carPhotos.filter { $0.carID == car.id }, entry: entry)
    }
    public func entry(for car: CarID) async throws -> ShowdownEntry? { showdown[car] }
    /// `showdown_entries_enter_own`: your car, with a photo; entered once.
    public func enter(_ car: CarID, class showdownClass: ShowdownClass) async throws -> ShowdownEntry {
        try requireOwnCar(car)
        guard carPhotos.contains(where: { $0.carID == car }) else { throw WaypointsError.forbidden }
        guard showdown[car] == nil else { throw WaypointsError.conflict("entry") }
        let entry = ShowdownEntry(carID: car, showdownClass: showdownClass)
        showdown[car] = entry
        return entry
    }
    public func withdraw(_ car: CarID) async throws {
        try requireOwnCar(car)
        showdown[car] = nil
    }
    /// `showdown_next_pair`: two same-class cars within 150 rating, neither yours, not yet judged.
    public func nextPair(in showdownClass: ShowdownClass) async throws -> ShowdownPair? {
        let me = try me()
        let pool = showdown.values.filter { $0.showdownClass == showdownClass && cars[$0.carID]?.ownerID != me }
            .compactMap(contender).shuffled()
        for (i, a) in pool.enumerated() {
            for b in pool.dropFirst(i + 1) where abs(a.entry.rating - b.entry.rating) <= 150
                && !showdownVotes.contains(votePair(me, a.car.id, b.car.id)) {
                return ShowdownPair(left: a, right: b)
            }
        }
        return nil
    }
    /// Unordered pair per voter, like the `showdown_votes` key (`car_lo`, `car_hi`).
    func votePair(_ voter: UserID, _ x: CarID, _ y: CarID) -> [UUID] {
        [voter.raw] + [x.raw, y.raw].sorted { $0.uuidString < $1.uuidString }
    }
    /// `cast_showdown_vote`: two different entered cars of one class, neither yours, once per pair; Elo K=24.
    public func vote(winner: CarID, loser: CarID) async throws {
        let me = try me()
        try check(winner != loser, "pair")
        guard cars[winner]?.ownerID != me, cars[loser]?.ownerID != me else { throw WaypointsError.forbidden }
        guard var w = showdown[winner], var l = showdown[loser] else { throw WaypointsError.notFound }
        try check(w.showdownClass == l.showdownClass, "class")
        guard showdownVotes.insert(votePair(me, winner, loser)).inserted else { throw WaypointsError.conflict("vote") }
        let expected = 1 / (1 + pow(10, Double(l.rating - w.rating) / 400))
        let delta = Int((24 * (1 - expected)).rounded())
        w.rating += delta; w.wins += 1
        l.rating -= delta; l.losses += 1
        showdown[winner] = w; showdown[loser] = l
    }
    public func rankings(in showdownClass: ShowdownClass, period: RankingPeriod, limit: Int) async throws -> [ShowdownContender] {
        Array(showdown.values.filter { $0.showdownClass == showdownClass }.sorted { $0.rating > $1.rating }
            .compactMap(contender).prefix(limit))
    }
}

extension PreviewStore: MarketRepository {
    func decorated(_ listing: Listing) -> Listing {
        var l = listing
        if let me = session?.userID { l.savedByMe = saves[Pair(listing.id.raw, me.raw)] != nil }
        return l
    }
    func matches(_ listing: Listing, _ filter: ListingFilter) -> Bool {
        if let kind = filter.kind, listing.kind != kind { return false }
        if let category = filter.category, listing.category != category { return false }
        if let min = filter.minPriceCents, listing.priceCents < min { return false }
        if let max = filter.maxPriceCents, listing.priceCents > max { return false }
        if !filter.conditions.isEmpty && !filter.conditions.contains(listing.condition) { return false }
        if let q = filter.query?.lowercased(), !q.isEmpty,
           !listing.title.lowercased().contains(q), !listing.description.lowercased().contains(q) { return false }
        if let want = filter.fits {
            guard let fits = listing.fits, fits.make.caseInsensitiveCompare(want.make) == .orderedSame else { return false }
            if let model = want.model, let m = fits.model, model.caseInsensitiveCompare(m) != .orderedSame { return false }
            if let year = want.yearFrom, let to = fits.yearTo, year > to { return false }
            if let year = want.yearTo, let from = fits.yearFrom, year < from { return false }
        }
        return true
    }
    func isLive(_ listing: Listing) -> Bool { listing.status == .active && !listing.isExpired() }
    func checkListing(title: String, description: String, priceCents: Int, region: String) throws {
        try check((1...70).contains(title.count), "title")
        try check(description.count <= 1500, "description")
        try check(priceCents >= 0, "price_cents")
        try check(region.count <= 60, "region")
    }
    /// Browse: active, unexpired, newest first. `listings_read` hides no seller for blocks.
    public func listings(_ filter: ListingFilter, after cursor: PageCursor?, limit: Int) async throws -> Page<Listing> {
        let all = listings.values.filter { isLive($0) && matches($0, filter) }.sorted { $0.createdAt > $1.createdAt }
        return page(all.map(decorated), after: cursor, limit: limit)
    }
    public func listing(_ id: ListingID) async throws -> Listing {
        guard let listing = listings[id] else { throw WaypointsError.notFound }
        return decorated(listing)
    }
    public func listings(by seller: UserID) async throws -> [Listing] {
        listings.values.filter { $0.sellerID == seller }.sorted { $0.createdAt > $1.createdAt }.map(decorated)
    }
    public func activeListing(forCar car: CarID) async throws -> Listing? {
        listings.values.filter { $0.carID == car && isLive($0) }.max { $0.createdAt < $1.createdAt }.map(decorated)
    }
    /// `listings_insert_own`: your own car; ten a day.
    public func createListing(_ draft: ListingDraft) async throws -> Listing {
        let me = try me()
        try checkListing(title: draft.title, description: draft.description, priceCents: draft.priceCents, region: draft.region)
        if let car = draft.carID, cars[car]?.ownerID != me { throw WaypointsError.forbidden }
        try limit(listings.values.filter { $0.sellerID == me }.map(\.createdAt), max: 10, per: 86_400)
        let listing = Listing(sellerID: me, kind: draft.kind, title: draft.title, priceCents: draft.priceCents,
                              condition: draft.condition, description: draft.description, fits: draft.fits,
                              carID: draft.carID, region: draft.region,
                              photos: draft.photoPaths.enumerated().map { ListingPhoto(path: $0.element, sort: $0.offset) },
                              category: draft.category, updatedAt: .now)
        listings[listing.id] = listing
        return listing
    }
    func requireOwnListing(_ id: ListingID) throws {
        guard let listing = listings[id] else { throw WaypointsError.notFound }
        guard listing.sellerID == (try me()) else { throw WaypointsError.forbidden }
    }
    /// `listings_touch` stamps `updatedAt`; seller and creation time never change.
    public func updateListing(_ listing: Listing) async throws -> Listing {
        try requireOwnListing(listing.id)
        let me = try me()
        try checkListing(title: listing.title, description: listing.description, priceCents: listing.priceCents, region: listing.region)
        if let car = listing.carID, cars[car]?.ownerID != me { throw WaypointsError.forbidden }
        var l = listing
        l.createdAt = listings[listing.id]?.createdAt ?? l.createdAt
        l.savedByMe = false
        l.updatedAt = .now
        listings[listing.id] = l
        return decorated(l)
    }
    public func setStatus(_ status: ListingStatus, for id: ListingID) async throws {
        try requireOwnListing(id)
        listings[id]?.status = status
        listings[id]?.updatedAt = .now
    }
    /// `relist_listing`: an active or pending listing of yours; anything else is not found.
    public func relist(_ id: ListingID) async throws {
        let me = try me()
        guard let l = listings[id], l.sellerID == me, [.active, .pending].contains(l.status) else { throw WaypointsError.notFound }
        listings[id]?.status = .active
        listings[id]?.updatedAt = .now
    }
    public func save(_ id: ListingID) async throws {
        let me = try me()
        guard listings[id] != nil else { throw WaypointsError.notFound }
        let key = Pair(id.raw, me.raw)
        saves[key] = saves[key] ?? .now
    }
    public func unsave(_ id: ListingID) async throws { saves[Pair(id.raw, try me().raw)] = nil }
    /// `saved_listings`: most recently saved first.
    public func savedListings() async throws -> [Listing] {
        let me = try me()
        return saves.filter { $0.key.b == me.raw }.sorted { $0.value > $1.value }
            .compactMap { listings[ListingID(raw: $0.key.a)] }.map(decorated)
    }
}
