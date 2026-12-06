import SwiftUI
import Testing
@testable import Core
@testable import GuidesFeature

@MainActor
private func context(_ env: AppEnvironment = PreviewEnvironment.make(), modSim: Bool = true) -> GuidesContext {
    let registry = FeatureRegistry()
    if modSim { registry.registerRoute(.modSim) { _ in AnyView(EmptyView()) } }
    return GuidesContext(env: env, registry: registry)
}

@MainActor
@Suite(.serialized) struct GuidesViewTests {
    @Test func everyRegisteredScreenRenders() async throws {
        let env = PreviewEnvironment.make()
        let registry = FeatureRegistry()
        GuidesFeature.register(in: registry, env: env)
        #expect(registry.presentation(for: .guides) == .push(tab: .garage))
        #expect(registry.routes[.guides]?.view(.settings) == nil)
        #expect(registry.routes[.guide]?.view(.settings) == nil)
        let first = try #require(try await env.guides.search("").first)
        let routes: [Route] = [.guides, .guide(first.id), .guide(GuideID())]
        #expect(await renderRegistered(registry, routes: routes, seconds: 0.5) == 2 + routes.count)
    }

    @Test func browseRendersForYourCarsSignedOutAndEmpty() async {
        await render(NavigationStack { GuidesScreen(ctx: context()) }, for: 0.4)
        await render(NavigationStack { GuidesScreen(ctx: context(PreviewEnvironment.make(signedIn: false))) }, for: 0.3)
    }

    @Test func everyGuideRendersWithAllStepsDone() async throws {
        let env = PreviewEnvironment.make()
        let ctx = context(env)
        for guide in try await env.guides.search("") {
            UserDefaults.standard.set(Array(guide.steps.indices), forKey: "guide.steps.\(guide.id)")
            await render(NavigationStack { GuideDetailScreen(ctx: ctx, guide: guide) }, for: 0.2)
            await render(NavigationStack { GuideDetailScreen(ctx: ctx, guide: guide, carID: PreviewSeed.cars[0].id) }, for: 0.1)
            UserDefaults.standard.removeObject(forKey: "guide.steps.\(guide.id)")
        }
        // Loading by id, without a mod-sim route, and a missing guide.
        let first = try #require(try await env.guides.search("").first)
        await render(NavigationStack { GuideDetailScreen(ctx: context(env, modSim: false), guideID: first.id) }, for: 0.3)
        await render(NavigationStack { GuideDetailScreen(ctx: ctx, guideID: GuideID()) }, for: 0.3)
    }

    @Test func everyDifficultyAndTheShareCardRender() async {
        for d in 1...5 {
            let g = Guide(id: GuideID(), task: "Oil change", make: "Honda", difficulty: d, timeMinMinutes: 30, timeMaxMinutes: 60,
                          tools: ["10 mm"], parts: [GuidePart(name: "Filter", estCostCentsLow: 900, estCostCentsHigh: 1_500)],
                          steps: ["Drain", "Fill"], tradeoffs: "None", mistakes: "Overfilling",
                          sources: [URL(string: "https://example.com/oil")!], linkedModIDs: ["catback"], votedByMe: d.isMultiple(of: 2))
            await render(NavigationStack { GuideDetailScreen(ctx: context(), guide: g) }, for: 0.05)
            #expect(GuideShare.render(guide: g, time: GuideLogic.timeLabel(g), scale: 1) != nil)
        }
        await render(GuideCard(guide: Guide(id: GuideID(), task: "Pads", make: "Ford", model: "Mustang", difficulty: 1,
                                            timeMinMinutes: 20, timeMaxMinutes: 20), time: "20 min"), for: 0.05)
    }
}
