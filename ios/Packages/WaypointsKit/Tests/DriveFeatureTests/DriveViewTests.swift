import PerformanceModel
import SceneKit
import SwiftUI
import Testing
@testable import Core
@testable import DriveFeature

private let spec = VehicleSpec(hpCrank: 300, torqueLbFt: 280, weightLb: 3300, redline: 7000,
                               gearRatios: [3.5, 2.1, 1.5, 1.2, 1.0, 0.8], finalDrive: 3.7)

@MainActor
private func rig(_ s: VehicleSpec = spec, paint: String? = nil) -> (CarRig, SCNScene) {
    let track = DriveScene.make()
    let rig = CarRig(spec: s, paintHex: paint, at: track.startPosition, heading: track.startHeading)
    track.scene.rootNode.addChildNode(rig.node)
    return (rig, track.scene)
}

@MainActor
@Suite(.serialized) struct CarRigTests {
    @Test func drivenWheelsFollowTheDrivetrain() {
        for (d, wheels) in [(Drivetrain.rwd, 4), (.fwd, 4), (.awd, 4), (.fourWD, 4)] {
            var s = spec
            s.drivetrain = d
            let (r, _) = rig(s)
            #expect(r.vehicle.wheels.count == wheels)
            #expect(r.node.physicsBody?.mass ?? 0 > 1400)   // 3300 lb in kg
        }
    }

    @Test func paintComesFromTheHexWithAGreyForNoneOrJunk() {
        func color(_ hex: String?) -> UIColor? {
            rig(paint: hex).0.node.childNodes.first?.geometry?.firstMaterial?.diffuse.contents as? UIColor
        }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color("#FF8000")?.getRed(&r, green: &g, blue: &b, alpha: &a)
        #expect(r == 1 && abs(g - 128.0 / 255) < 0.001 && b == 0)
        color("00FF00")?.getRed(&r, green: &g, blue: &b, alpha: &a)
        #expect(r == 0 && g == 1 && b == 0)
        var w: CGFloat = 0
        color("nothex")?.getWhite(&w, alpha: &a)
        #expect(abs(w - 0.36) < 0.001)
        #expect(color(nil) != nil)
    }

    @Test func theBoxShiftsUpWithSpeedAndBackDownWhenStopped() throws {
        let (r, _) = rig()
        let body = try #require(r.node.physicsBody)
        r.drive(throttle: 0, brake: 0, steer: 0, dt: 1.0 / 60)
        #expect(r.gear == 0)
        #expect(r.rpm == 900)   // idle floor
        body.velocity = SCNVector3(0, 0, -40)
        for _ in 0..<40 { r.drive(throttle: 1, brake: 0, steer: 0.5, dt: 0.25) }
        #expect(abs(r.speedMps - 40) < 0.01)
        #expect(r.gear > 1)
        #expect(r.rpm <= spec.redline * 1.02)
        let top = r.gear
        body.velocity = SCNVector3(0, 0, 0)
        for _ in 0..<40 { r.drive(throttle: 0, brake: 1, steer: -1, dt: 0.25) }
        #expect(r.gear < top)
        #expect(r.gear == 0)
        r.reset(to: SCNVector3(5, 0, 7), heading: 0.5)
        #expect(r.gear == 0)
        #expect(r.node.position.x == 5 && r.node.position.y == 0.9 && r.node.position.z == 7)
    }

    @Test func automaticsShiftQuicker() {
        var s = spec
        s.automatic = true
        let (r, _) = rig(s)
        r.node.physicsBody?.velocity = SCNVector3(0, 0, -40)
        r.drive(throttle: 1, brake: 0, steer: 0, dt: 0.01)
        #expect(r.gear == 1)
        // 0.12 s shift: still shifting after 0.1 s, free to shift again after 0.13 s.
        r.drive(throttle: 1, brake: 0, steer: 0, dt: 0.1)
        #expect(r.gear == 1)
        r.drive(throttle: 1, brake: 0, steer: 0, dt: 0.03)
        r.drive(throttle: 1, brake: 0, steer: 0, dt: 0.01)
        #expect(r.gear == 2)
    }
}

@MainActor
@Suite(.serialized) struct DriveModelTests {
    @Test func framesFollowTheRigAndTheCameraChases() throws {
        let car = PreviewSeed.cars[0]
        let model = DriveModel(car: car, spec: spec, mods: [])
        #expect(model.rig.node.parent === model.track.scene.rootNode)
        #expect(model.rig.vehicle.wheels.allSatisfy { $0.node.parent === model.rig.node })
        let renderer = SCNRenderer(device: nil, options: nil)
        let cam0 = model.track.camera.simdPosition
        model.throttle = 1
        model.renderer(renderer, didSimulatePhysicsAtTime: 1)
        model.renderer(renderer, didSimulatePhysicsAtTime: 1.5)   // a long frame is clamped
        #expect(model.track.camera.simdPosition != cam0)
        #expect(model.gear == model.rig.gear)
        #expect(model.speed.value == 0)
        model.reset()
        #expect(model.rig.gear == 0)
        model.start()
        model.stop()
    }

    @Test func rendersTheLoopForASpeccedCar() async {
        let env = PreviewEnvironment.make()
        let w = await render(DriveScreen(env: env, carID: PreviewSeed.cars[0].id), for: 1)
        #expect(await until { shows("Reset", in: w) }, "\(dump(w))")
        #expect(shows("Steering", in: w))
        #expect(await adjust("Throttle", up: true, in: w))
        #expect(await adjust("Brake", up: false, in: w))
        #expect(await adjust("Steering", up: true, in: w))
        #expect(await adjust("Steering", up: false, in: w))
        #expect(await tap("Reset", in: w))
        #expect(await tap("Close", in: w))
    }

    @Test func aMissingCarCannotGoOnTheLoop() async {
        let w = await render(DriveScreen(env: PreviewEnvironment.make(), carID: CarID()))
        #expect(await until { shows("We couldn't put this car on the loop.", in: w) })
        #expect(await tap("Close", in: w))
    }

    @Test func registersTheRouteAndDebugScreen() async {
        let registry = FeatureRegistry()
        DriveFeature.register(in: registry, env: PreviewEnvironment.make())
        let route = Route.drive(PreviewSeed.cars[0].id)
        #expect(registry.presentation(for: route) == .fullScreen)
        #expect(registry.view(for: route) != nil)
        #expect(registry.routes[.drive]?.view(.settings) == nil)
        let w = await render(registry.debugScreens["drive"]!(), for: 1)
        #expect(await until { shows("Reset", in: w) })
    }
}
