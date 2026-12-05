import Foundation
import Testing
@testable import Core
@testable import PushKitBridge

@MainActor
@Suite struct ActivityModelTests {
    @Test func loadsAndOpensSubjectLinks() async {
        let router = PreviewRouter()
        let model = ActivityModel(env: PreviewEnvironment.make(store: PreviewStore(), router: router))
        await model.load()
        #expect(model.phase == .loaded)
        for item in model.items { model.open(item) }
        #expect(router.opened.count == model.items.filter { $0.subjectURL.flatMap { Route(url: $0, host: Route.linkHost) } != nil }.count)
    }

    @Test func reportedActorsAreHidden() async throws {
        let env = PreviewEnvironment.make()
        let first = ActivityModel(env: env)
        await first.load()
        let actor = try #require(first.items.compactMap(\.actorID).first)
        try await env.safety.report(.user(actor), reason: .harassment, note: nil)
        let second = ActivityModel(env: env)
        await second.load()
        #expect(!second.items.contains { $0.actorID == actor })
    }
}
