import SwiftUI
import Testing
import UIKit
@testable import Core
@testable import SpotsFeature

/// A plain 300x200 photo with nothing Vision would call a plate or a face.
@MainActor private func photo() -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200), format: format).image { ctx in
        UIColor.darkGray.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
    }
}

@MainActor
@Suite(.serialized) struct SpotFlowTests {
    @Test func registersTheActionRouteAndDebugScreen() async {
        let env = PreviewEnvironment.make()
        let registry = FeatureRegistry()
        SpotsFeature.register(in: registry, env: env)
        #expect(registry.mapActions.map(\.id) == ["spot"])
        #expect(registry.presentation(for: .spotCar) == .fullScreen)
        #expect(registry.view(for: .spotCar) != nil)
        let router = PreviewRouter()
        SpotAction().perform(at: PreviewSeed.center, router: router)
        #expect(router.opened == [.spotCar])
        // The debug review loads the first seed spot's photo.
        await render(registry.debugScreens["spot/review"]!(), for: 0.5)
    }

    @Test func reviewShowsThePhotoAndBlursOnRequest() async {
        let w = await render(SpotFlow(env: PreviewEnvironment.make(), photo: photo()), for: 0.8)
        #expect(await until { shows("What is it?", in: w) }, "\(dump(w))")
        #expect(shows("Plates and faces are blurred", in: w))
        #expect(!shows("Blurred area", in: w))   // nothing Vision would call a plate
        // VoiceOver's action blurs the middle of the photo.
        #expect(await perform("Blur the middle of the photo", in: w))
        #expect(await until { shows("Blurred area", in: w) })
        #expect(await tap("What is it?", in: w))
        #expect(await tap("Cancel", in: w))
    }

    @Test func addingStoresTheSpotAndCountsTheModel() async throws {
        let env = PreviewEnvironment.make()
        let miata = SpotFlow.PickedModel(make: "Mazda", model: "MX-5 Miata", id: 109, year: nil)
        let before = try await env.spots.spots(by: PreviewSeed.me).count
        let first = try await SpotFlow.add(miata, photo: photo(), blurring: [], env: env, city: "Cherry Hill")
        #expect(first.line == "Mazda MX-5 Miata · 1st spotted")
        let box = BlurBox(rect: CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.2))
        let second = try await SpotFlow.add(miata, photo: photo(), blurring: [box], env: env, city: "")
        #expect(second.line == "Mazda MX-5 Miata · 2nd spotted")
        let spots = try await env.spots.spots(by: PreviewSeed.me)
        #expect(spots.count == before + 2)
        #expect(spots.filter { $0.catalogModelID == 109 }.map(\.city).sorted() == ["", "Cherry Hill"])
        #expect(spots.allSatisfy { $0.year == nil || $0.catalogModelID != 109 })
    }

    @Test func addingFailsSignedOutAndExplainsWhy() async {
        let miata = SpotFlow.PickedModel(make: "Mazda", model: "MX-5 Miata", id: 109, year: 1991)
        await #expect(throws: WaypointsError.notSignedIn) {
            _ = try await SpotFlow.add(miata, photo: photo(), blurring: [], env: PreviewEnvironment.make(signedIn: false), city: "")
        }
        // An image with no bitmap can't be blurred, so it is never uploaded.
        await #expect(throws: SpotFlow.BlurFailed.self) {
            _ = try await SpotFlow.add(miata, photo: UIImage(), blurring: [BlurBox(rect: .zero)], env: PreviewEnvironment.make(), city: "")
        }
        #expect(SpotFlow.failure(SpotFlow.BlurFailed()) == "Couldn't blur the photo. Try again.")
        #expect(SpotFlow.failure(WaypointsError.rateLimited).hasPrefix("You're doing that a lot"))
        #expect(SpotFlow.failure(WaypointsError.offline).hasPrefix("Couldn't add it"))
    }

    @Test func cityIsEmptyWithoutAFix() async {
        #expect(await SpotFlow.city() == "")
    }

    @Test func withoutAPhotoTheCaptureChoicesShow() async {
        let w = await render(SpotFlow(env: PreviewEnvironment.make()), for: 0.5)
        #expect(shows("Take a photo", in: w) || shows("Cancel", in: w), "\(dump(w))")
    }
}
