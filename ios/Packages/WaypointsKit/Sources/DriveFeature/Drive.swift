// DriveFeature — the closed-loop test drive (docs/PRD.md section 4.27, GME-3/4/5/6).
// SceneKit's raycast vehicle (SCNPhysicsVehicle) fed by PerformanceModel's torque curve and
// gearing; the exhaust is EngineAudio's synth under the car's mod SoundDelta.
import Core
import DesignSystem
import SwiftUI
import VehicleCatalog

public enum DriveFeature: FeatureModule {
    public static let isAvailable = true

    @MainActor
    public static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        registry.registerRoute(.drive, presentation: .fullScreen) { route in
            guard case let .drive(id) = route else { return nil }
            return AnyView(DriveScreen(env: env, carID: id))
        }
        #if DEBUG
        registry.registerDebugScreen("drive") { AnyView(DebugDrive(env: env)) }
        #endif
    }
}

#if DEBUG
/// `waypoints://debug/drive`: the loop with the signed-in driver's first specced car.
private struct DebugDrive: View {
    let env: AppEnvironment
    @State private var carID: CarID?

    var body: some View {
        ZStack {
            Color.asphalt.ignoresSafeArea()
            if let carID { DriveScreen(env: env, carID: carID) } else { ProgressView() }
        }
        .preferredColorScheme(.dark)
        .task {
            guard let me = await env.auth.currentSession()?.userID else { return }
            carID = try? await env.garage.cars(of: me).first?.id
        }
    }
}
#endif
