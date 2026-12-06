import SwiftUI
import Testing
@testable import Core
@testable import RoadsFeature

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct LoopStateTests {
    let loop = PreviewSeed.roadLoop

    @Test func aLoopWhoseRoadsAreAllReportedHasNothingToDrive() async throws {
        let env = PreviewEnvironment.make()
        for id in loop.roadIDs { try await env.safety.report(ContentRef(kind: .road, id: id.description), reason: .spam, note: nil) }
        #expect(try await env.safety.reportedTargets().count >= loop.roadIDs.count)
        await render(LoopDetail(env: env, loopID: loop.id), for: 0.6)
    }

    @Test func someoneElsesLoopOffersReportAndBlock() async {
        let store = PreviewStore()
        await store.setSession(PreviewStore.makeSession(for: PreviewSeed.devon, needsOnboarding: false))
        let w = await render(LoopDetail(env: makeEnv(store), loopID: loop.id), for: 0.6)
        #expect(await until { shows("More options", in: w) }, "\(dump(w))")
    }

    @Test func addToLoopWithNoLoopsAndWithAFullOne() async throws {
        let road = PreviewSeed.roads[2]
        let store = PreviewStore()
        let env = makeEnv(store)
        try await env.roads.deleteLoop(loop.id)
        #expect(try await env.roads.myLoops().isEmpty)
        await render(AddToLoop(env: env, road: road) { _ in }, for: 0.5)
        let full = RoadLoop(ownerID: PreviewSeed.me, name: "Long way round",
                            roadIDs: Array(repeating: PreviewSeed.roads[0].id, count: LoopEditor.maxRoads))
        _ = try await env.roads.saveLoop(full)
        #expect(try await env.roads.myLoops().map(\.roadIDs.count) == [LoopEditor.maxRoads])
        await render(AddToLoop(env: env, road: road) { _ in }, for: 0.5)
    }

    @Test func theEditorSaysWhenThereAreNoSavedRoads() async throws {
        let store = PreviewStore()
        await store.setSession(PreviewStore.makeSession(for: PreviewSeed.devon, needsOnboarding: false))
        #expect(try await store.roads(by: PreviewSeed.devon).isEmpty)
        await render(LoopEditor(env: makeEnv(store), loop: nil, roads: []) { _ in }, for: 0.5)
    }
}
