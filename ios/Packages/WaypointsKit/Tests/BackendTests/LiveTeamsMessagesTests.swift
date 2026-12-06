import Core
import Foundation
import Testing
@testable import Backend

/// LiveTeams and LiveMessages. Each test builds its own team (owner tom, member nick) and
/// deletes it; DMs use one tom-nick thread, which the client cannot delete, so it is reused.
@Suite(.serialized, .enabled(if: Live.available)) struct LiveTeamsMessagesTests {
    private func teams(_ user: Live.Seed) async throws -> LiveTeams { LiveTeams(ctx: try await Live.ctx(user)) }
    private func messages(_ user: Live.Seed) async throws -> LiveMessages {
        LiveMessages(ctx: try await Live.ctx(user), unread: Fanout())
    }

    private func newTeam(_ t: LiveTeams, isPublic: Bool = true) async throws -> Team {
        let tag = String(UUID().uuidString.filter(\.isLetter).prefix(4))
        return try await t.createTeam(TeamDraft(name: Live.unique("Team"), tag: tag.lowercased(), about: "test", isPublic: isPublic))
    }

    @Test func readsSeedTeams() async throws {
        let t = try await teams(.marcus)
        let mine = try await t.myTeams()
        #expect(Set(mine.map(\.name)).isSuperset(of: ["Pine Barrens Drivers", "South Jersey Import Alliance"]))
        let found = try await t.publicTeams(matching: "pine")
        #expect(found.map(\.name) == ["Pine Barrens Drivers"])
        #expect(try await t.publicTeams(matching: nil).allSatisfy { $0.isPublic })
        #expect(try await t.publicTeams(matching: "").count == t.publicTeams(matching: nil).count)
        let all = try await t.publicTeams(matching: nil)
        #expect(all.map(\.memberCount) == all.map(\.memberCount).sorted(by: >))
        let standings = try await t.standings(including: mine.first?.id)
        #expect(standings.map(\.rank) == standings.map(\.rank).sorted())
    }

    @Test func teamLifecycleRolesChannelsMembers() async throws {
        let owner = try await teams(.tom), member = try await teams(.nick)
        let team = try await newTeam(owner)
        #expect(team.tag == team.tag.uppercased())
        #expect(team.ownerID == Live.Seed.tom.id)
        #expect(try await owner.myPermissions(in: team.id) == .all)
        #expect(try await owner.myTeams().contains { $0.id == team.id })

        var edited = team
        edited.about = "edited"
        #expect(try await owner.updateTeam(edited).about == "edited")

        // Public join, then roles.
        try await member.joinPublic(team.id)
        #expect(try await owner.members(of: team.id).map(\.userID).contains(Live.Seed.nick.id))
        #expect(try await member.myPermissions(in: team.id) == [])
        let role = try await owner.saveRole(TeamRole(teamID: team.id, name: "Mods", colorHex: "#FFAA00", rank: 5,
                                                     permissions: [.manageChannels]))
        #expect(try await owner.roles(of: team.id).contains { $0.id == role.id })
        try await owner.assign(role.id, to: Live.Seed.nick.id, in: team.id)
        #expect(try await member.myPermissions(in: team.id) == [.manageChannels])
        try await owner.assign(nil, to: Live.Seed.nick.id, in: team.id)
        #expect(try await member.myPermissions(in: team.id) == [])
        try await owner.deleteRole(role.id)
        #expect(try await !owner.roles(of: team.id).contains { $0.id == role.id })

        // Channels.
        let channel = try await owner.saveChannel(Channel(teamID: team.id, name: "test-chat", kind: .text, sort: 9))
        #expect(try await owner.channel(channel.id).name == "test-chat")
        #expect(try await member.channels(of: team.id).contains { $0.id == channel.id })
        // A plain member cannot add channels.
        let denied = await Live.error { try await member.saveChannel(Channel(teamID: team.id, name: "nope", kind: .text)) }
        #expect(denied == .forbidden)
        #expect(try await owner.meets(of: team.id).isEmpty)

        try await member.leave(team.id)
        #expect(try await !owner.members(of: team.id).map(\.userID).contains(Live.Seed.nick.id))
        try await owner.deleteChannel(channel.id)
        try await owner.deleteTeam(team.id)
        await #expect(throws: WaypointsError.notFound) { try await owner.team(team.id) }
    }

    @Test func privateTeamJoinsByCodeOnly() async throws {
        let owner = try await teams(.tom), member = try await teams(.nick)
        let team = try await newTeam(owner, isPublic: false)
        let code = try #require(try await owner.team(team.id).inviteCode)
        let joined = try await member.join(code: code)
        #expect(joined.id == team.id)
        let err = await Live.error { try await member.join(code: "no-such-code-\(UUID().uuidString.prefix(4))") }
        #expect(err != nil)
        try await owner.kick(Live.Seed.nick.id, from: team.id)
        #expect(try await !member.myTeams().contains { $0.id == team.id })
        try await owner.deleteTeam(team.id)
    }

    @Test func channelMessagesReadMarkersReactionsAndLive() async throws {
        let owner = try await teams(.tom)
        let team = try await newTeam(owner)
        let channel = try #require(try await owner.channels(of: team.id).first)
        let tom = try await messages(.tom)
        let target = MessageTarget.channel(channel.id)

        let live = await tom.live(target)
        try await Task.sleep(for: .seconds(1))  // let the Realtime join land
        let m1 = try await tom.send("one", attachmentPath: nil, to: target)
        let m2 = try await tom.send("two", attachmentPath: nil, to: target)
        #expect(m1.authorID == Live.Seed.tom.id && m2.id.raw > m1.id.raw)
        _ = await first(live, wait: .seconds(3))  // Realtime may be off in a minimal stack

        #expect(try await tom.messages(in: target, before: nil, limit: 10).map(\.id) == [m2.id, m1.id])
        #expect(try await tom.messages(in: target, before: m2.id, limit: 10).map(\.id) == [m1.id])

        try await tom.setReaction(.fire, on: m1.id, to: true)
        try await tom.setReaction(.fire, on: m1.id, to: true)  // duplicate ignored
        let counts = try await tom.reactions(for: [m1.id, m2.id])
        #expect(counts[m1.id] == [ReactionCount(reaction: .fire, count: 1, mine: true)])
        #expect(counts[m2.id] == nil)
        #expect(try await tom.reactions(for: []).isEmpty)
        try await tom.setReaction(.fire, on: m1.id, to: false)
        #expect(try await tom.reactions(for: [m1.id]).isEmpty)

        try await tom.markRead(target, upTo: m2.id)
        #expect(try await tom.unreadCounts(in: [channel.id])[channel.id] ?? 0 == 0)
        #expect(try await tom.unreadCounts(in: []).isEmpty)

        // A delete is soft: the row stays, marked, so the thread can show "deleted".
        try await tom.delete(m2.id)
        let after = try await tom.messages(in: target, before: nil, limit: 10)
        #expect(after.first { $0.id == m2.id }?.deletedAt != nil)
        #expect(after.first { $0.id == m1.id }?.deletedAt == nil)
        try await owner.deleteTeam(team.id)
    }

    @Test func directThreadsUnreadAndRateLimit() async throws {
        let tom = try await messages(.tom), nick = try await messages(.nick)
        let thread = try await tom.openThread(with: Live.Seed.nick.id, listing: nil)
        #expect(thread.kind == .dm)
        #expect(try await nick.openThread(with: Live.Seed.tom.id, listing: nil).id == thread.id)  // same thread either way

        let unread = await nick.unreadCount()
        #expect(await first(unread) != nil)
        let sent = try await tom.send(Live.unique("hello"), attachmentPath: nil, to: .thread(thread.id))
        let listed = try await nick.threads()
        let mine = try #require(listed.first { $0.id == thread.id })
        #expect(mine.lastMessage?.id == sent.id)
        #expect(mine.unreadCount == 1)
        // My own last message is never unread to me.
        #expect(try await tom.threads().first { $0.id == thread.id }?.unreadCount == 0)
        try await nick.markRead(.thread(thread.id), upTo: sent.id)
        #expect(try await nick.threads().first { $0.id == thread.id }?.unreadCount == 0)

        // Mutes.
        try await nick.setMute(.thread(thread.id), for: .eightHours)
        try await nick.setMute(.user(Live.Seed.tom.id), for: .untilTurnedOn)
        let muted = try await nick.mutes()
        #expect(muted.contains(.thread(thread.id)) && muted.contains(.user(Live.Seed.tom.id)))
        try await nick.setMute(.thread(thread.id), for: nil)
        try await nick.setMute(.user(Live.Seed.tom.id), for: nil)
        #expect(try await nick.mutes().isEmpty)

        // SAFE-9: at most five messages per five seconds.
        try await Task.sleep(for: .seconds(5))
        var error: WaypointsError?
        for i in 0..<6 where error == nil {
            error = await Live.error { try await tom.send("burst \(i)", attachmentPath: nil, to: .thread(thread.id)) }
        }
        #expect(error == .rateLimited)
    }

    @Test func outsidersCannotPostIntoAThread() async throws {
        let tom = try await messages(.tom)
        let thread = try await tom.openThread(with: Live.Seed.nick.id, listing: nil)
        let outsider = try await messages(.omar)
        let err = await Live.error { try await outsider.send("hi", attachmentPath: nil, to: .thread(thread.id)) }
        #expect(err == .forbidden)
        #expect(try await outsider.messages(in: .thread(thread.id), before: nil, limit: 5).isEmpty)
    }

    @Test func signedOutThrows() async {
        let m = LiveMessages(ctx: Live.context(), unread: Fanout())
        await #expect(throws: WaypointsError.notSignedIn) { try await m.threads() }
        await #expect(throws: WaypointsError.notSignedIn) { try await m.send("x", attachmentPath: nil, to: .thread(ThreadID())) }
        await #expect(throws: WaypointsError.notSignedIn) { try await m.mutes() }
        let t = LiveTeams(ctx: Live.context())
        await #expect(throws: WaypointsError.notSignedIn) { try await t.myTeams() }
        await #expect(throws: WaypointsError.notSignedIn) { try await t.createTeam(TeamDraft(name: "x", tag: "x")) }
    }
}
