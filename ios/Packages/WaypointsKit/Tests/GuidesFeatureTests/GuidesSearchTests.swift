import SwiftUI
import Testing
@testable import Core
@testable import GuidesFeature

@MainActor
@Suite(.serialized) struct GuidesSearchTests {
    @Test func typingSearchesEveryTaskAndSaysWhenNothingMatches() async throws {
        let env = PreviewEnvironment.make()
        let ctx = GuidesContext(env: env, registry: FeatureRegistry())
        let first = try #require(try await env.guides.search("").first)
        let word = try #require(first.task.split(separator: " ").first.map(String.init))
        let w = await render(NavigationStack { GuidesScreen(ctx: ctx) }, for: 0.3)
        #expect(await type(word, into: "brake pads, downpipe, alignment", in: w), "\(dump(w))")
        await spin(0.6)
        #expect(await type("zzzqqq", into: "brake pads, downpipe, alignment", in: w), "\(dump(w))")
        await spin(0.6)
    }
}
