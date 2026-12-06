import SwiftUI
import Testing
@testable import Core
@testable import TeamsFeature

/// The preview store, with the SAFE-4 word check refusing everything.
struct BlockingSafety: SafetyService {
    let store: PreviewStore
    func report(_ target: ContentRef, reason: ContentReportReason, note: String?) async throws { try await store.report(target, reason: reason, note: note) }
    func reportedTargets() async throws -> Set<ContentRef> { try await store.reportedTargets() }
    func block(_ user: UserID) async throws { try await store.block(user) }
    func unblock(_ user: UserID) async throws { try await store.unblock(user) }
    func blockedUsers() async throws -> [Profile] { try await store.blockedUsers() }
    func blockedChanges() async -> AsyncStream<Set<UserID>> { await store.blockedChanges() }
    func check(_ text: String) async -> TextCheck { .blocked(reason: "word") }
    func needsTermsAcceptance() async -> Bool { false }
    func acceptTerms() async throws {}
}

@MainActor
func blockingEnv(_ store: PreviewStore = PreviewStore(), router: any Router = PreviewRouter()) -> AppEnvironment {
    AppEnvironment(
        auth: store, profiles: store, garage: store, friends: store, meets: store, reports: store,
        teams: store, messages: store, posts: store, showdown: store, market: store, spots: store,
        roads: store, progress: store, media: store, realtime: PreviewRealtimeService(), location: PreviewLocationService(),
        gateway: store, catalog: PreviewVehicleCatalogService(), safety: BlockingSafety(store: store), router: router,
        activity: PreviewActivity(), guides: store)
}

@MainActor
private func teams(_ env: AppEnvironment = PreviewEnvironment.make()) async -> TeamsModel {
    let m = TeamsModel(env: env, registry: FeatureRegistry())
    await m.load()
    return m
}

private func unique(_ prefix: String) -> String { "\(prefix) \(UUID().uuidString.prefix(4))" }

@MainActor
@Suite(.serialized) struct FindOrStartModelTests {
    @Test func searchHidesReportedTeams() async throws {
        let env = PreviewEnvironment.make()
        let t = await teams(env)
        let find = FindOrStartModel(teams: t, code: "", mode: .find)
        await find.search()
        #expect(find.results.contains { $0.id == PreviewSeed.sjs })
        try await env.safety.report(ContentRef(kind: .team, id: PreviewSeed.sjs.description), reason: .spam, note: nil)
        await t.load()
        await find.search()
        #expect(!find.results.contains { $0.id == PreviewSeed.sjs })
    }

    @Test func inviteJoinsOpensTheTeamAndDismisses() async {
        let router = PreviewRouter()
        let t = await teams(PreviewEnvironment.make(router: router))
        let find = FindOrStartModel(teams: t, code: "DVM396", mode: .find)
        var closed = false
        await find.joinInvite { closed = true }
        #expect(closed && find.error == nil && !find.working)
        #expect(router.opened == [.team(PreviewSeed.dvm)])
        find.code = "NOPE00"
        closed = false
        await find.joinInvite { closed = true }
        #expect(!closed && find.error == "No team with that invite.")
    }

    @Test func joinPublicDismissesOrSaysWhy() async {
        let t = await teams()
        let find = FindOrStartModel(teams: t, code: "", mode: .find)
        var closed = 0
        // Already a member of JLC.
        await find.joinPublic(PreviewSeed.jlc) { closed += 1 }
        #expect(closed == 0 && find.error == "Couldn't do that. Check your connection and try again.")
        await find.joinPublic(TeamID()) { closed += 1 }
        #expect(find.error == "No team with that invite.")
        let out = FindOrStartModel(teams: await teams(PreviewEnvironment.make(signedIn: false)), code: "", mode: .find)
        await out.joinPublic(PreviewSeed.sjs) { closed += 1 }
        #expect(closed == 0 && out.error != nil)
    }

    @Test func startCreatesSelectsAndOpensGeneral() async {
        let router = PreviewRouter()
        let t = await teams(PreviewEnvironment.make(router: router))
        let start = FindOrStartModel(teams: t, code: "", mode: .start)
        #expect(!start.canStart)
        start.name = unique("Starters")
        start.tag = "q1z-x"
        #expect(start.tag == "QZX")
        #expect(start.canStart)
        var closed = false
        await start.start { closed = true }
        #expect(closed && start.error == nil)
        #expect(t.selected != nil)
        if case .channel? = router.opened.last {} else { Issue.record("expected the general channel, got \(router.opened)") }
        // The same tag again is taken.
        let again = FindOrStartModel(teams: t, code: "", mode: .start)
        again.name = unique("Again")
        again.tag = "QZX"
        await again.start { closed = false }
        #expect(again.error == "That tag is taken.")
    }

    @Test func startIsRateLimitedAfterThreeADay() async {
        let t = await teams()
        var last: String?
        for i in 0..<4 {
            let m = FindOrStartModel(teams: t, code: "", mode: .start)
            m.name = unique("Limit \(i)")
            m.tag = String("ABCDEFGHIJ".shuffled().prefix(5))
            await m.start {}
            last = m.error
        }
        #expect(last == "You're doing that a lot. Try again in a few minutes.")
    }

    @Test func theWordCheckRefusesTheName() async {
        let t = await teams(blockingEnv())
        let m = FindOrStartModel(teams: t, code: "", mode: .start)
        m.name = "Bad"
        m.tag = "BAD"
        var closed = false
        await m.start { closed = true }
        #expect(!closed && m.error == "That team can't be created.")
    }

    @Test func busyIgnoresASecondTap() async {
        let t = await teams()
        let m = FindOrStartModel(teams: t, code: "LOWJLC", mode: .find)
        m.working = true
        var closed = false
        await m.joinInvite { closed = true }
        await m.start { closed = true }
        #expect(!closed)
    }

    @Test func bothModesRenderWithResultsAndAnInvite() async {
        let t = await teams()
        await render(FindOrStart(model: t, code: "LOWJLC"), for: 0.5)
        await render(FindOrStart(model: t, code: "", mode: .start), for: 0.1)
    }
}

@MainActor
@Suite(.serialized) struct MembersModelTests {
    @Test func ownerKicksAndAssignsAndFailuresShow() async throws {
        let env = PreviewEnvironment.make()
        let t = await teams(env)
        let team = try await env.teams.createTeam(TeamDraft(name: unique("Members"), tag: String("KLMNOP".shuffled().prefix(4))))
        let list = MembersModel(teams: t, teamID: team.id)
        await list.load()
        #expect(list.members.map(\.userID) == [PreviewSeed.me])
        #expect(list.profiles[PreviewSeed.me] != nil)
        #expect(list.cars[PreviewSeed.me] != nil)
        let roles = try await env.teams.roles(of: team.id)
        // Assigning a role from another team is refused; the list reloads either way.
        await list.assign(PreviewSeed.roles[0].id, to: PreviewSeed.me)
        #expect(list.error == "Couldn't do that. Check your connection and try again.")
        await list.assign(roles.last!.id, to: PreviewSeed.me)
        #expect(list.error == nil)
        // The owner can't be removed.
        await list.kick(PreviewSeed.me)
        #expect(list.error != nil)
    }

    @Test func reportedMembersAreHidden() async throws {
        let env = PreviewEnvironment.make()
        try await env.safety.report(.user(PreviewSeed.jae), reason: .spam, note: nil)
        let t = await teams(env)
        let list = MembersModel(teams: t, teamID: PreviewSeed.jlc)
        await list.load()
        #expect(!list.members.isEmpty)
        #expect(!list.members.contains { $0.userID == PreviewSeed.jae })
    }
}

@MainActor
@Suite(.serialized) struct TeamDetailModelTests {
    func ownTeam(_ env: AppEnvironment) async throws -> (TeamsModel, TeamDetailModel, Team) {
        let t = await teams(env)
        let team = try await env.teams.createTeam(TeamDraft(name: unique("Detail"), tag: String("RSTUVW".shuffled().prefix(4))))
        let d = TeamDetailModel(teams: t, teamID: team.id)
        await d.reload()
        return (t, d, team)
    }

    @Test func reloadSelectsTheTeamAndReadsPermsRolesAndStandings() async throws {
        let (t, d, team) = try await ownTeam(PreviewEnvironment.make())
        #expect(d.team?.id == team.id && t.selected == team.id)
        #expect(d.perms == .all && !d.roles.isEmpty)
        #expect(d.standings != nil && !d.standingsFailed && d.standingNote != nil)
        let missing = TeamDetailModel(teams: t, teamID: TeamID())
        await missing.reload()
        #expect(missing.failed)
        #expect(missing.standingNote == nil)
        missing.standingsFailed = true
        #expect(missing.standingNote != nil)
        missing.standingsFailed = false
        missing.standings = [TeamStanding(id: missing.teamID, name: "x", tag: "X", score: 3, rank: 2)]
        #expect(missing.standingNote != nil)
    }

    @Test func channelsAddRenameMoveAndDelete() async throws {
        let env = PreviewEnvironment.make()
        let (t, d, _) = try await ownTeam(env)
        let before = t.channels.count
        await d.addChannel("  ")   // nothing to add
        #expect(t.channels.count == before)
        await d.addChannel("Track Days")
        #expect(t.channels.contains { $0.name == "track-days" })
        let added = t.channels.first { $0.name == "track-days" }!
        await d.rename(added, to: "")
        #expect(t.channels.contains { $0.name == "track-days" })
        await d.rename(added, to: "Pit Lane")
        #expect(t.channels.contains { $0.name == "pit-lane" })
        let moved = t.channels.last!
        await d.move(moved, by: -1)
        #expect(t.channels.firstIndex { $0.id == moved.id } == t.channels.count - 2)
        await d.deleteChannel(moved.id)
        #expect(!t.channels.contains { $0.id == moved.id } && d.error == nil)
        await d.deleteChannel(ChannelID())
        #expect(d.error == "Couldn't do that. Check your connection and try again.")
    }

    @Test func deleteAndLeaveCloseTheScreen() async throws {
        let env = PreviewEnvironment.make()
        let (t, d, team) = try await ownTeam(env)
        var closed = 0
        await d.leave { closed += 1 }   // the owner can't leave
        #expect(closed == 0 && d.error != nil)
        await d.deleteTeam { closed += 1 }
        #expect(closed == 1 && t.selected != team.id)
        let sjs = TeamDetailModel(teams: t, teamID: PreviewSeed.sjs)
        await sjs.leave { closed += 1 }
        #expect(closed == 2)
    }

    @Test func detailScreensRenderEveryState() async throws {
        let env = PreviewEnvironment.make()
        let (t, _, team) = try await ownTeam(env)
        _ = try await env.teams.saveChannel(Channel(teamID: team.id, name: "voice", kind: .voice, sort: 9))
        await render(NavigationStack { TeamDetail(model: t, teamID: team.id) }, for: 0.5)
        await render(NavigationStack { TeamDetail(model: t, teamID: PreviewSeed.sjs) }, for: 0.4)
        await render(NavigationStack { TeamDetail(model: t, teamID: TeamID()) }, for: 0.3)
    }
}

@MainActor
@Suite(.serialized) struct TeamSaveTests {
    @Test func editTeamSavesOrSaysWhy() async throws {
        let env = PreviewEnvironment.make()
        let t = await teams(env)
        var team = try await env.teams.createTeam(TeamDraft(name: unique("Save"), tag: String("EFGHIJ".shuffled().prefix(4))))
        team.about = "New about"
        if case let .success(saved) = await t.save(team: team) { #expect(saved.about == "New about") } else { Issue.record("not saved") }
        team.tag = "JLC"   // taken
        #expect(await t.save(team: team) == .failure(.failed))
        let jlc = PreviewSeed.teams[0]
        #expect(await t.save(team: jlc) == .failure(.failed))   // not mine to manage
        let blocked = await teams(blockingEnv())
        #expect(await blocked.save(team: jlc) == .failure(TeamSaveFailure(message: "That team can't be saved.")))
        #expect(TeamSaveFailure.from(WaypointsError.rateLimited) == .rateLimited)
    }

    @Test func rolesSaveTrimmedDeleteAndRefuse() async throws {
        let env = PreviewEnvironment.make()
        let t = await teams(env)
        let team = try await env.teams.createTeam(TeamDraft(name: unique("Roles"), tag: String("ABCXYZ".shuffled().prefix(4))))
        let role = TeamRole(teamID: team.id, name: "  Crew  ", rank: 10, permissions: [.hostMeets])
        #expect(await t.save(role: role) == nil)
        #expect(try await env.teams.roles(of: team.id).contains { $0.name == "Crew" })
        #expect(await t.save(role: TeamRole(teamID: team.id, name: "", rank: 10, permissions: [])) == .failed)
        #expect(await t.deleteRole(role.id) == nil)
        #expect(await t.deleteRole(role.id) == .failed)
        let blocked = await teams(blockingEnv())
        #expect(await blocked.save(role: role) == TeamSaveFailure(message: "That role can't be saved."))
    }
}

@MainActor
@Suite(.serialized) struct TeamsHomeStateTests {
    @Test func withoutTeamsTheMessagesShowAndRequestsAnswer() async throws {
        let env = PreviewEnvironment.make()
        for t in try await env.teams.myTeams() where t.ownerID != PreviewSeed.me { try await env.teams.leave(t.id) }
        let model = await teams(env)
        #expect(model.teams.isEmpty)
        await render(NavigationStack { TeamsHome(model: model) }, for: 0.5)
        let other = try #require(model.threads.first.map { $0.other(than: PreviewSeed.me) })
        model.error = "x"
        await render(NavigationStack { TeamsHome(model: model) }, for: 0.2)
        await model.answer(other, accept: true)
        #expect(model.error == nil)
        await model.answer(other, accept: false)
        #expect(model.error == nil)
        try await env.auth.signOut()
        await model.answer(PreviewSeed.jae, accept: true)
        #expect(model.error == "Couldn't do that. Check your connection and try again.")
    }

    @Test func voiceChannelsShowWhoIsIn() async throws {
        let registry = FeatureRegistry()
        registry.registerRoute(.voice) { _ in AnyView(EmptyView()) }
        let model = TeamsModel(env: PreviewEnvironment.make(), registry: registry)
        await model.load()
        let voice = try #require(model.channels.first { $0.kind == .voice })
        let w = await render(NavigationStack { TeamsHome(model: model) }, for: 0.5)
        model.occupants = [voice.id: (0..<6).map { VoiceOccupant(userID: $0 == 0 ? PreviewSeed.jae.description : "u\($0)", name: "Driver \($0)") }]
        await spin(0.3)
        _ = w
    }

    @Test func theRolePickerRendersAndPicks() async {
        let roles = PreviewSeed.roles.filter { $0.teamID == PreviewSeed.jlc }
        let member = TeamMember(teamID: PreviewSeed.jlc, userID: PreviewSeed.me, roleID: roles.first?.id)
        var picked: TeamRoleID?
        await render(RolePicker(roles: roles, member: member) { picked = $0 }, for: 0.2)
        #expect(picked == nil)
    }
}
