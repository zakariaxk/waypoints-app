import SwiftUI
import Testing
@testable import Core
@testable import TeamsFeature

@MainActor
@Suite(.serialized) struct TeamsViewTests {
    @Test func everyRegisteredScreenRenders() async {
        let registry = FeatureRegistry()
        TeamsFeature.register(in: registry, env: PreviewEnvironment.make())
        #expect(registry.availableTabs == [.teams])
        #expect(registry.presentation(for: .joinTeam(code: "LOWJLC")) == .sheet)
        #expect(registry.routes[.team]?.view(.settings) == nil)
        #expect(registry.routes[.joinTeam]?.view(.settings) == nil)
        let routes: [Route] = PreviewSeed.teams.map { .team($0.id) } + [.joinTeam(code: "LOWJLC"), .joinTeam(code: "")]
        #expect(await renderRegistered(registry, routes: routes, seconds: 0.6) == 2 + routes.count)
        #expect(registry.tabs[.teams]?.badge?() ?? -1 >= 0)
    }

    @Test func homeRendersLoadedFailedAndEmpty() async {
        let model = TeamsModel(env: PreviewEnvironment.make(), registry: FeatureRegistry())
        await model.load()
        await render(NavigationStack { TeamsHome(model: model) }, for: 0.5)
        // Switching teams reloads its channels.
        model.selected = PreviewSeed.sjs
        await model.loadTeam()
        #expect(model.channels.allSatisfy { $0.teamID == PreviewSeed.sjs })
        await render(NavigationStack { TeamsHome(model: model) }, for: 0.3)

        let out = TeamsModel(env: PreviewEnvironment.make(signedIn: false), registry: FeatureRegistry())
        await render(NavigationStack { TeamsHome(model: out) }, for: 0.5)
        #expect(out.failed)
        out.selected = nil
        await out.loadTeam()
        #expect(out.channels.isEmpty && out.upcoming == nil && out.occupants.isEmpty)
    }

    @Test func ownerScreensRenderWithEveryPermission() async throws {
        let env = PreviewEnvironment.make()
        let team = try await env.teams.createTeam(TeamDraft(name: "Test Owners \(UUID().uuidString.prefix(4))", tag: "TOWN"))
        let model = TeamsModel(env: env, registry: FeatureRegistry())
        await model.load()
        model.selected = team.id
        await model.loadTeam()
        let perms = try await env.teams.myPermissions(in: team.id)
        #expect(perms == .all)
        let roles = try await env.teams.roles(of: team.id)
        await render(NavigationStack { TeamDetail(model: model, teamID: team.id) }, for: 0.6)
        await render(NavigationStack { MembersView(model: model, teamID: team.id, ownerID: PreviewSeed.me, perms: .all, roles: roles) }, for: 0.4)
        await render(EditTeam(model: model, team: team) { _ in }, for: 0.2)
        for role in roles {
            await render(RoleEditor(model: model, role: role, isTop: role.rank >= 100), for: 0.1)
        }
        let blank = TeamRole(teamID: team.id, name: "", rank: TeamsRules.newRoleRank(roles), permissions: [])
        await render(RoleEditor(model: model, role: blank, isTop: false), for: 0.1)
    }

    @Test func memberScreensRender() async {
        let model = TeamsModel(env: PreviewEnvironment.make(), registry: FeatureRegistry())
        await model.load()
        let jlc = PreviewSeed.jlc
        let roles = PreviewSeed.roles.filter { $0.teamID == jlc }
        await render(NavigationStack { MembersView(model: model, teamID: jlc, ownerID: PreviewSeed.jae, perms: [], roles: roles) }, for: 0.4)
        await render(NavigationStack { TeamMeets(model: model, teamID: jlc) }, for: 0.3)
        await render(NavigationStack { TeamMeets(model: model, teamID: PreviewSeed.dvm) }, for: 0.3)
        await render(TeamGarage(model: model, teamID: jlc), for: 0.3)
        await render(NavigationStack { StandingsView(model: model) }, for: 0.3)
        await render(NavigationStack { StandingsView(model: TeamsModel(env: PreviewEnvironment.make(signedIn: false), registry: FeatureRegistry())) }, for: 0.3)
        for t in PreviewSeed.teams { await render(TeamIcon(team: t, env: model.env, size: 40, selected: t.id == jlc), for: 0.05) }
        await render(MutedGlyph(), for: 0.05)
        // A team I'm not in renders its join state.
        await render(NavigationStack { TeamDetail(model: model, teamID: PreviewSeed.dvm) }, for: 0.4)
        await render(NavigationStack { TeamDetail(model: model, teamID: TeamID()) }, for: 0.3)
    }

    @Test func findAndStartRenderBothModes() async {
        let model = TeamsModel(env: PreviewEnvironment.make(), registry: FeatureRegistry())
        await render(FindOrStart(model: model, code: ""), for: 0.4)
        await render(FindOrStart(model: model, code: "Jersey"), for: 0.6)
        await render(FindOrStart(model: model, code: "", mode: .start), for: 0.2)
    }

    @Test func muteDialogRendersMutedAndNot() async throws {
        let model = TeamsModel(env: PreviewEnvironment.make(), registry: FeatureRegistry())
        await model.load()
        var prompt: MutePrompt? = MutePrompt(target: .team(PreviewSeed.jlc), name: "Jersey Low Club")
        let binding = Binding(get: { prompt }, set: { prompt = $0 })
        await render(Color.clear.muteDialog(binding, model: model), for: 0.1)
        #expect(await model.setMute(.team(PreviewSeed.jlc), .eightHours))
        await render(Color.clear.muteDialog(binding, model: model), for: 0.1)
        #expect(muteDurationTitle(.week) == "1 week")
        let out = TeamsModel(env: PreviewEnvironment.make(signedIn: false), registry: FeatureRegistry())
        #expect(await out.setMute(.team(PreviewSeed.jlc), .week) == false)
        #expect(out.error != nil)
    }

    @Test func unreadStreamFeedsTheModel() async {
        let model = TeamsModel(env: PreviewEnvironment.make(), registry: FeatureRegistry())
        model.start()
        #expect(await until { model.unread > 0 })
    }
}
