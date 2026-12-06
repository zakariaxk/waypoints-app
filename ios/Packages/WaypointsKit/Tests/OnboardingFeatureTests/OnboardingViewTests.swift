import SwiftUI
import Testing
@testable import Core
@testable import OnboardingFeature

@MainActor
@Suite(.serialized) struct OnboardingViewTests {
    @Test func everyRegisteredScreenRenders() async {
        let registry = FeatureRegistry()
        OnboardingFeature.register(in: registry, env: PreviewEnvironment.make(signedIn: false))
        #expect(registry.onboarding != nil)
        #expect(Set(registry.debugScreens.keys) == ["onboarding-car", "onboarding-location", "terms"])
        #expect(await renderRegistered(registry, seconds: 0.3) == 4)
    }

    @Test func eachStepRenders() async {
        let env = PreviewEnvironment.make()
        await render(SignInView(env: env), for: 0.1)
        await render(NavigationStack { YouView(env: env) {} }, for: 0.6)
        await render(NavigationStack { CarStepView(env: env) {} }, for: 0.3)
        await render(NavigationStack { LocationStepView(env: env) {} }, for: 0.1)
    }

    @Test func aSuspendedAccountShowsTheMessageOnceOnSignIn() async {
        UserDefaults.standard.set(true, forKey: AccountSuspension.defaultsKey)
        await render(SignInView(env: PreviewEnvironment.make(signedIn: false)), for: 0.1)
        #expect(UserDefaults.standard.bool(forKey: AccountSuspension.defaultsKey) == false)
    }

    @Test func rootFollowsTheSession() async throws {
        let store = PreviewStore(signedIn: false)
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        let model = OnboardingModel(env: env)
        let task = Task { await model.observe() }
        #expect(await until { model.step == .signIn && model.session == nil })
        // Maya has a handle and has never agreed: the gate, then O3.
        await store.setSession(PreviewStore.makeSession(for: PreviewSeed.me, needsOnboarding: true))
        #expect(await until { model.step != .signIn })
        #expect(model.session?.userID == PreviewSeed.me)
        #expect([OnboardingModel.Step.terms, .car].contains(model.step))
        await store.setSession(nil)
        #expect(await until { model.step == .signIn })
        #expect(!model.termsOnly)
        task.cancel()
        await render(OnboardingRoot(env: env), for: 0.2)
    }

    @Test func signInErrorsReadPlainly() {
        #expect(SignInView.message(for: WaypointsError.offline) == "You're offline. Connect to sign in.")
        #expect(SignInView.message(for: WaypointsError.invalid("code")) == "That code didn't match. Check the email and try again.")
        #expect(SignInView.message(for: WaypointsError.invalid("email")) == "Couldn't sign in. Check your connection and try again.")
        #expect(SignInView.message(for: WaypointsError.rateLimited) == "Too many tries. Wait a minute and try again.")
        #expect(SignInView.message(for: WaypointsError.suspended) == AccountSuspension.message)
        #expect(SignInView.message(for: CancellationError()) == "Couldn't sign in. Check your connection and try again.")
    }

    @Test func nonceAndHash() {
        let n = SignInView.randomNonce()
        #expect(n.count == 64 && n.allSatisfy(\.isHexDigit))
        #expect(n != SignInView.randomNonce())
        #expect(SignInView.sha256("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
