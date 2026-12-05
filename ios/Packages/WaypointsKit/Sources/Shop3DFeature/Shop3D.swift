// Shop3DFeature — see docs/PRD.md section 4.27 (GME-1, GME-2, GME-5, GME-6).
import Core
import DesignSystem
import SwiftUI

/// The 3D shop. Entry points: `ShopView(car:)` from the car page (GME-5, wired on the
/// integration pass), and `waypoints://debug/shop` for the first car in the garage.
public enum Shop3DFeature: FeatureModule {
    public static let isAvailable = true

    @MainActor
    public static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        registry.registerRoute(.shop, presentation: .fullScreen) { route in
            guard case let .shop(id) = route else { return nil }
            return AnyView(ShopRoute(env: env, carID: id))
        }
        #if DEBUG
        // `waypoints://debug/shop`: the shop on my first car.
        registry.registerDebugScreen("shop") { AnyView(ShopRoute(env: env, carID: nil)) }
        #endif
    }
}

/// `Route.shop(carID)`: loads the car, then the shop. Body class from the owner's glyph.
/// Presented full screen, so it carries its own way out.
private struct ShopRoute: View {
    let env: AppEnvironment
    let carID: CarID?
    @State private var car: Car?
    @State private var shapeClass = "coupe"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let car { ShopView(car: car, shapeClass: shapeClass) } else { Color.asphalt.ignoresSafeArea() }
            }
            .toolbar { ToolbarItem(placement: .topBarLeading) { QuietButton("Done", bundle: .module) { dismiss() } } }
        }
        .task {
            var id = carID
            if id == nil, let me = await env.auth.currentSession()?.userID { id = (try? await env.garage.cars(of: me))?.first?.id }
            guard let id, let c = try? await env.garage.car(id) else { return }
            shapeClass = (try? await env.profiles.profile(c.ownerID).markerIcon) ?? "coupe"
            car = c
        }
    }
}
