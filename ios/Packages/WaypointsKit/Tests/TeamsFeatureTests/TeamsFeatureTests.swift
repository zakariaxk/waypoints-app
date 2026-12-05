import Core
import Foundation
import Testing
@testable import TeamsFeature

private let me = UserID(), friend = UserID(), stranger = UserID()

private func thread(with other: UserID, kind: ThreadKind = .dm, lastFrom author: UserID?, unread: Int = 0) -> MessageThread {
    let id = ThreadID()
    let last = author.map { Message(id: MessageID(raw: 1), target: .thread(id), authorID: $0, body: "Bring them Saturday.") }
    return MessageThread(id: id, kind: kind, aID: me, bID: other, lastMessage: last, unreadCount: unread)
}

@Suite struct BadgeTests {
    let team = TeamID(), general = ChannelID(), meets = ChannelID(), other = ChannelID()
    var channelTeam: [ChannelID: TeamID] { [general: team, meets: team] }
    var unread: [ChannelID: Int] { [general: 5, meets: 2, other: 7] }

    @Test func nothingMutedKeepsTheTotal() {
        let t = thread(with: friend, lastFrom: friend, unread: 3)
        #expect(TeamsRules.badge(total: 17, threads: [t], me: me, channelUnread: unread, channelTeam: channelTeam, mutes: []) == 17)
    }

    @Test func mutedThreadAndMutedPersonBothDropTheirUnread() {
        let a = thread(with: friend, lastFrom: friend, unread: 3)
        let b = thread(with: stranger, lastFrom: stranger, unread: 4)
        #expect(TeamsRules.badge(total: 7, threads: [a, b], me: me, channelUnread: [:], channelTeam: [:], mutes: [.thread(a.id)]) == 4)
        #expect(TeamsRules.badge(total: 7, threads: [a, b], me: me, channelUnread: [:], channelTeam: [:], mutes: [.user(stranger)]) == 3)
        // Muted twice over still only subtracts once.
        #expect(TeamsRules.badge(total: 7, threads: [a, b], me: me, channelUnread: [:], channelTeam: [:],
                                 mutes: [.thread(a.id), .user(friend)]) == 4)
    }

    @Test func mutedChannelAndMutedTeam() {
        #expect(TeamsRules.badge(total: 14, threads: [], me: me, channelUnread: unread, channelTeam: channelTeam,
                                 mutes: [.channel(general)]) == 9)
        #expect(TeamsRules.badge(total: 14, threads: [], me: me, channelUnread: unread, channelTeam: channelTeam,
                                 mutes: [.team(team)]) == 7)
        // A channel with no known team is untouched by team mutes.
        #expect(TeamsRules.badge(total: 14, threads: [], me: me, channelUnread: unread, channelTeam: [:], mutes: [.team(team)]) == 14)
    }

    @Test func neverNegative() {
        #expect(TeamsRules.badge(total: 1, threads: [], me: me, channelUnread: unread, channelTeam: channelTeam, mutes: [.team(team)]) == 0)
    }
}

@Suite struct RequestTests {
    @Test func strangerWritingFirstIsARequest() {
        #expect(TeamsRules.isRequest(thread(with: stranger, lastFrom: stranger), me: me, friends: [friend]))
    }

    @Test func friendsMyOwnLastMessageEmptyAndListingThreadsAreNot() {
        #expect(!TeamsRules.isRequest(thread(with: friend, lastFrom: friend), me: me, friends: [friend]))
        #expect(!TeamsRules.isRequest(thread(with: stranger, lastFrom: me), me: me, friends: []))
        #expect(!TeamsRules.isRequest(thread(with: stranger, lastFrom: nil), me: me, friends: []))
        #expect(!TeamsRules.isRequest(thread(with: stranger, kind: .listing, lastFrom: stranger), me: me, friends: []))
    }
}

@Suite struct TextRuleTests {
    @Test(arguments: [(0, "0"), (1, "1"), (98, "98"), (99, "99+"), (150, "99+")])
    func unreadLabel(_ n: Int, _ label: String) { #expect(TeamsRules.unreadLabel(n) == label) }

    @Test(arguments: [("LOWJLC", true), ("abc123", true), ("short", false), ("", false), ("two words", false), ("tab\tcode", false)])
    func invite(_ s: String, _ yes: Bool) { #expect(TeamsRules.looksLikeInvite(s) == yes) }

    @Test(arguments: [("jlc", "JLC"), ("j-l c1", "JLC"), ("subaru", "SUBAR"), ("12", "")])
    func tag(_ s: String, _ out: String) { #expect(TeamsRules.tag(s) == out) }

    @Test(arguments: [("General", "general"), ("  Night Run  ", "night-run"), ("for  sale", "for-sale"), ("", ""), ("   ", ""),
                      (String(repeating: "a", count: 40), String(repeating: "a", count: 30))])
    func channelName(_ s: String, _ out: String) { #expect(TeamsRules.channelName(s) == out) }

    @Test func summary() {
        #expect(TeamsRules.summary([]) == "No permissions")
        #expect(TeamsRules.summary([.kick]) == "remove members")
        #expect(TeamsRules.summary([.hostMeets, .manageTeam]) == "team and host meets")
        #expect(TeamsRules.summary(.all).hasPrefix("team, channels, roles"))
    }
}

@Suite struct ChannelMoveTests {
    let team = TeamID()
    var list: [Channel] { ["general", "meets", "for-sale"].enumerated().map { Channel(teamID: team, name: $1, kind: .text, sort: $0) } }

    @Test func swapsWithTheNeighbourAndSavesOnlyChangedSorts() {
        let l = list
        let changed = TeamsRules.moved(l[2], by: -1, in: l)
        #expect(changed.map(\.name) == ["for-sale", "meets"])
        #expect(changed.map(\.sort) == [1, 2])
    }

    @Test func edgesDoNothing() {
        let l = list
        #expect(TeamsRules.moved(l[0], by: -1, in: l).isEmpty)
        #expect(TeamsRules.moved(l[2], by: 1, in: l).isEmpty)
        #expect(TeamsRules.moved(Channel(teamID: team, name: "gone", kind: .text), by: 1, in: l).isEmpty)
    }

    @Test func repairsGappedSorts() {
        var l = list
        l[1].sort = 7
        let changed = TeamsRules.moved(l[0], by: 1, in: l)
        #expect(Set(changed.map(\.name)) == ["general", "meets"])
        #expect(changed.first { $0.name == "meets" }?.sort == 0)
    }
}

@Suite struct RoleRankTests {
    let team = TeamID()
    func role(_ rank: Int) -> TeamRole { TeamRole(teamID: team, name: "r\(rank)", rank: rank, permissions: []) }

    /// Core's ranks match the DB: Owner 100, Member 0, highest first.
    @Test func newRoleSitsBetweenMemberAndOwner() {
        #expect(TeamsRules.newRoleRank([role(100), role(0)]) == 10)
        #expect(TeamsRules.newRoleRank([role(100), role(30), role(0)]) == 40)
    }

    @Test func neverReachesTheOwner() {
        #expect(TeamsRules.newRoleRank([role(100), role(95)]) == 99)
        #expect(TeamsRules.newRoleRank([role(100), role(99)]) == 99)
    }

    @Test func noRolesBelowTheOwner() {
        #expect(TeamsRules.newRoleRank([]) == 10)
        #expect(TeamsRules.newRoleRank([role(100)]) == 10)
    }
}

@MainActor
@Suite struct TeamsModelTests {
    @Test func loadsMyTeamsAndSelectsTheFirst() async {
        let model = TeamsModel(env: PreviewEnvironment.make(), registry: FeatureRegistry())
        await model.load()
        #expect(model.loaded && !model.failed)
        #expect(Set(model.teams.map(\.id)) == [PreviewSeed.jlc, PreviewSeed.sjs])
        #expect(model.selected == model.teams.first?.id)
        #expect(model.channels.count == 4)
        #expect(model.channels.allSatisfy { $0.teamID == model.selected })
        #expect(model.people[PreviewSeed.devon] != nil)
    }

    @Test func reportedTeamIsHiddenAndSelectionMoves() async throws {
        let env = PreviewEnvironment.make()
        let model = TeamsModel(env: env, registry: FeatureRegistry())
        await model.load()
        let first = try #require(model.selected)
        try await env.safety.report(ContentRef(kind: .team, id: first.description), reason: .spam, note: nil)
        await model.load()
        #expect(!model.teams.contains { $0.id == first })
        #expect(model.selected != first)
        #expect(model.selected != nil)
    }

    @Test func mutingATeamTakesItsChannelsOutOfTheBadge() async throws {
        let model = TeamsModel(env: PreviewEnvironment.make(), registry: FeatureRegistry())
        await model.load()
        let total = model.allChannelUnread.values.reduce(0, +) + model.threads.map(\.unreadCount).reduce(0, +)
        model.unread = total
        #expect(model.badgeUnread == total)
        let jlcUnread = PreviewSeed.channels.filter { $0.teamID == PreviewSeed.jlc }.compactMap { model.allChannelUnread[$0.id] }.reduce(0, +)
        #expect(jlcUnread > 0)
        #expect(await model.setMute(.team(PreviewSeed.jlc), .week))
        #expect(model.isMuted(.team(PreviewSeed.jlc)))
        #expect(model.badgeUnread == total - jlcUnread)
        #expect(await model.setMute(.team(PreviewSeed.jlc), nil))
        #expect(model.badgeUnread == total)
    }

    @Test func signedOutLoadFails() async {
        let model = TeamsModel(env: PreviewEnvironment.make(signedIn: false), registry: FeatureRegistry())
        await model.load()
        #expect(model.failed)
        #expect(model.teams.isEmpty)
        #expect(model.selected == nil)
        #expect(model.channels.isEmpty)
    }
}
