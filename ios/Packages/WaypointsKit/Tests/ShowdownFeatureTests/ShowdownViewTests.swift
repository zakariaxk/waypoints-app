import Core
import SwiftUI
import Testing
@testable import ShowdownFeature

@MainActor
@Suite(.serialized) struct ShowdownModelTests {
    @Test func nextLoadsAPairWithItsReadouts() async throws {
        let model = ShowdownModel(env: PreviewEnvironment.make())
        await model.choose(.street)
        let pair = try #require(model.pair)
        #expect(!model.loading && !model.failed)
        #expect(pair.left.entry.showdownClass == .street)
        for c in [pair.left, pair.right] { #expect(model.entryCounts[c.car.id] != nil) }
    }

    @Test func pickVotesShowsMovementAndLoadsTheNextPair() async throws {
        let env = PreviewEnvironment.make()
        let model = ShowdownModel(env: env)
        await model.choose(.street)
        let pair = try #require(model.pair)
        let task = try #require(model.pick(pair.left))
        #expect(model.winner == pair.left.car.id)
        #expect(model.thud == 1)
        // A second pick while one is held is ignored.
        #expect(model.pick(pair.right) == nil)
        await task.value
        #expect(model.toast == nil)
        #expect(model.winner == nil)   // the next pair replaced it
        // The vote landed: voting the same pair again conflicts.
        await #expect(throws: WaypointsError.self) {
            try await env.showdown.vote(winner: pair.left.car.id, loser: pair.right.car.id)
        }
    }

    @Test func aFailedVoteToastsAndAMidFlightClassChangeKeepsTheOldMovementOff() async throws {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        let model = ShowdownModel(env: env)
        await model.choose(.street)
        let pair = try #require(model.pair)
        // Vote first from outside, so the model's vote conflicts.
        try await env.showdown.vote(winner: pair.left.car.id, loser: pair.right.car.id)
        let task = try #require(model.pick(pair.right))
        model.cls = .classic
        await task.value
        #expect(model.toast != nil)
        #expect(model.movement == nil)
    }

    @Test func noPairLeftReadsAsDoneAndSignedOutFails() async throws {
        let model = ShowdownModel(env: PreviewEnvironment.make())
        await model.choose(.show)   // nobody entered Show in the seed
        #expect(model.pair == nil && !model.failed && !model.loading)
        #expect(model.pick(try contender()) == nil)

        let out = ShowdownModel(env: PreviewEnvironment.make(signedIn: false))
        await out.next()
        #expect(out.failed && out.pair == nil)
    }

    private func contender() throws -> ShowdownContender {
        let car = PreviewSeed.cars[0]
        let owner = try #require(PreviewSeed.profiles.first { $0.userID == car.ownerID })
        return ShowdownContender(car: car, owner: owner, photos: [], entry: PreviewSeed.showdownEntries[0])
    }
}

@MainActor
@Suite(.serialized) struct ShowdownViewTests {
    @Test func everyRegisteredScreenRenders() async {
        let env = PreviewEnvironment.make()
        let registry = FeatureRegistry()
        ShowdownFeature.register(in: registry, env: env)
        #expect(registry.feedModes.map(\.id) == ["showdown"])
        #expect(registry.feedModes.first?.title == "Showdown")
        #expect(registry.feedModes.first?.order == 10)
        #expect(await renderRegistered(registry) == 3)
    }

    @Test func rankingsRenderEveryClassAndState() async {
        let env = PreviewEnvironment.make()
        for cls in ShowdownClass.allCases { await render(NavigationStack { RankingsView(env: env, cls: cls) }) }
        // Maya's own built car puts a "Yours" section on top.
        await render(NavigationStack { RankingsView(env: env, cls: .built) })
        await render(NavigationStack { ShowdownView(env: PreviewEnvironment.make(signedIn: false)) })
        await render(NavigationStack { ShowdownView(env: env) }, for: 0.6)
    }
}
