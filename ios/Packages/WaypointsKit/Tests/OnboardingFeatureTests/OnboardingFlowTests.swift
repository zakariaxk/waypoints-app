import SwiftUI
import Testing
@testable import Core
@testable import OnboardingFeature
import VehicleCatalog

/// Drives each onboarding step through its controls against the preview store.
@MainActor
@Suite(.serialized) struct OnboardingFlowTests {
    @Test func emailSignInSendsACodeRejectsAWrongOneAndSignsIn() async {
        let store = PreviewStore(signedIn: false)
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        let w = await render(SignInView(env: env), for: 0.2)
        #expect(await tap("Continue with email", in: w), "\(dump(w))")
        #expect(await type("  maya@example.com ", into: "you@example.com", in: w), "\(dump(w))")
        #expect(await tap("Send code", in: w, settle: 0.5), "\(dump(w))")
        #expect(await until { shows("Use a different email", in: w) }, "\(dump(w))")
        // "000000" is the preview's wrong code: the error line shows and the field clears.
        #expect(await type("000000", into: "6 digits", in: w), "\(dump(w))")
        #expect(await until { shows("That code didn't match", in: w) }, "\(dump(w))")
        #expect(await store.currentSession() == nil)
        #expect(await type("12a3456", into: "6 digits", in: w), "\(dump(w))")
        #expect(await until { await store.currentSession() != nil }, "\(dump(w))")
        #expect(await tap("Use a different email", in: w), "\(dump(w))")
        #expect(await until { shows("Send code", in: w) }, "\(dump(w))")
        #expect(!shows("That code didn't match", in: w))
    }

    @Test func handleCheckSavesTheProfileAndMovesOn() async throws {
        let store = PreviewStore()
        let form = YouForm(env: PreviewEnvironment.make(store: store, router: PreviewRouter()))
        #expect(!form.valid)
        form.handle = "Dev_E46"
        form.available = true
        form.handleChanged()
        #expect(form.handle == "dev_e46" && form.available == nil)
        await form.checkHandle()
        #expect(form.available == false)
        form.handle = "x"
        form.handleChanged()
        await form.checkHandle()
        #expect(form.available == nil, "an invalid handle is not asked about")
        form.handle = "dev_e46x"
        form.handleChanged()
        await form.checkHandle()
        #expect(form.available == true && form.error == nil)
        #expect(!form.valid, "a name is required")
        form.name = "Dev X"
        #expect(form.valid)
        form.birthYear = form.currentYear - Profile.minimumAge + 1
        #expect(!form.oldEnough && !form.valid)
        form.birthYear = form.currentYear - Profile.minimumAge
        #expect(form.oldEnough && form.valid)
        #expect(await form.save())
        #expect(!form.saving)
        let me = try await store.myProfile()
        #expect(me.handle == "dev_e46x" && me.displayName == "Dev X" && me.birthYear == form.birthYear)
    }

    @Test func aTakenHandleOnSaveFlipsToTakenAndOtherFailuresSaySo() async {
        let store = PreviewStore()
        let form = YouForm(env: PreviewEnvironment.make(store: store, router: PreviewRouter()))
        form.handle = "dev_e46"
        form.name = "Dev"
        form.available = true
        #expect(await form.save() == false)
        #expect(form.available == false && form.error == nil)

        let signedOut = YouForm(env: PreviewEnvironment.make(signedIn: false))
        signedOut.handle = "newdriver"
        signedOut.name = "New"
        #expect(await signedOut.save() == false)
        #expect(signedOut.error == "Couldn't save. Check your connection and try again.")
        #expect(!signedOut.saving)
    }

    @Test func youScreenChecksTheHandleAsItIsTyped() async {
        var advanced = false
        let w = await render(NavigationStack { YouView(env: PreviewEnvironment.make()) { advanced = true } }, for: 0.2)
        #expect(await type("NewDriver", into: "lowercase, numbers, _", in: w), "\(dump(w))")
        await spin(0.8)
        #expect(!advanced)
    }

    @Test func addingACarMakesItPrimaryAndOtherPicksDoNothing() async throws {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        var steps = 0
        let error = await CarStepView.add(.car(NewCar(year: 2004, make: "Mazda", model: "RX-8")), env: env) { steps += 1 }
        #expect(error == nil && steps == 1)
        let primary = try #require(try await store.myProfile().primaryCarID)
        #expect(try await store.car(primary).model == "RX-8")
        #expect(await CarStepView.add(.model(make: "Mazda", model: "RX-8", modelID: 1, year: nil), env: env) { steps += 1 } == nil)
        #expect(steps == 1)

        let signedOut = PreviewEnvironment.make(signedIn: false)
        let failure = await CarStepView.add(.car(NewCar(year: 2004, make: "Mazda", model: "RX-8")), env: signedOut) { steps += 1 }
        #expect(failure == "Couldn't add the car. Check your connection and try again.")
        #expect(steps == 1)
    }

    @Test func carStepCanBeSkipped() async {
        var skipped = false
        let w = await render(NavigationStack { CarStepView(env: PreviewEnvironment.make()) { skipped = true } }, for: 0.3)
        #expect(await tap("Skip for now", in: w), "\(dump(w))")
        #expect(skipped)
    }

    @Test func showingNearbySavesApproximateAndTurnsLocationOn() async throws {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        var finished = 0
        let w = await render(NavigationStack { LocationStepView(env: env) { finished += 1 } }, for: 0.2)
        #expect(await tap("Show drivers nearby roughly where I am (within half a mile)", in: w), "\(dump(w))")
        #expect(await tap("Turn on location", in: w, settle: 0.5), "\(dump(w))")
        #expect(await until { finished == 1 })
        #expect(try await store.myPrivacySettings().nearbyLevel == .approx)
    }

    @Test func notNowKeepsNearbyHiddenAndAFailedFinishSaysSo() async throws {
        let store = PreviewStore()
        let env = PreviewEnvironment.make(store: store, router: PreviewRouter())
        let before = try await store.myPrivacySettings().nearbyLevel
        var calls = 0
        let w = await render(NavigationStack {
            LocationStepView(env: env) { calls += 1; throw WaypointsError.offline }
        }, for: 0.2)
        #expect(await tap("Hide me from drivers nearby", in: w), "\(dump(w))")
        #expect(await tap("Not now", in: w, settle: 0.5), "\(dump(w))")
        #expect(await until { shows("Couldn't save", in: w) }, "\(dump(w))")
        #expect(calls == 1)
        #expect(try await store.myPrivacySettings().nearbyLevel == before)
    }

    @Test func neverAgreedLandsOnTheGateAsPartOfOnboarding() async throws {
        let store = PreviewStore()
        var profile = try await store.myProfile()
        profile.acceptedTermsAt = nil
        await store.profileChanged(profile)
        let model = OnboardingModel(env: PreviewEnvironment.make(store: store, router: PreviewRouter()))
        #expect(await model.landingStep() == .terms)
        #expect(!model.termsOnly)
    }
}
