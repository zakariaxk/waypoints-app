import Foundation
import Testing
@testable import Core
@testable import OnboardingFeature

@MainActor
@Suite struct LandingTests {
    @Test func signedOutOrNoProfileStartsAtYou() async {
        #expect(await OnboardingModel(env: PreviewEnvironment.make(signedIn: false)).landingStep() == .you)
        let store = PreviewStore(signedIn: false)
        await store.setSession(PreviewStore.makeSession(for: UserID(), needsOnboarding: true))
        #expect(await OnboardingModel(env: PreviewEnvironment.make(store: store, router: PreviewRouter())).landingStep() == .you)
    }

    @Test func agreedToCurrentTermsResumesAtTheCar() async throws {
        let env = PreviewEnvironment.make()
        try await env.safety.acceptTerms()
        let model = OnboardingModel(env: env)
        #expect(await model.landingStep() == .car)
        #expect(!model.termsOnly)
    }

    @Test func afterTermsContinuesOnboardingOrFinishes() async throws {
        let model = OnboardingModel(env: PreviewEnvironment.make())
        model.termsOnly = false
        model.afterTerms()
        #expect(model.step == .car)

        let store = PreviewStore(signedIn: false)
        await store.setSession(PreviewStore.makeSession(for: PreviewSeed.me, needsOnboarding: true))
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        let reprompt = OnboardingModel(env: env)
        reprompt.termsOnly = true
        reprompt.afterTerms()
        #expect(reprompt.step == .signIn)
        for _ in 0..<50 where await env.auth.currentSession()?.needsOnboarding == true { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await env.auth.currentSession()?.needsOnboarding == false)
    }
}
