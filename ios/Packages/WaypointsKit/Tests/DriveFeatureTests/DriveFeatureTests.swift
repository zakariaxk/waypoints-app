import simd
import Testing
@testable import DriveFeature

@Suite struct DriveSceneTests {
    @Test func loopIsClosedAndSmooth() {
        let line = DriveScene.sampleLine(spans: 14)
        #expect(line.count == 15 * 14)
        #expect(line.allSatisfy { $0.y == 0 })
        // Catmull-Rom passes through each control point, and the loop closes on itself:
        // no step between neighbours (including last to first) is longer than 15 m.
        #expect(line[0] == SIMD3<Float>(0, 0, 0))
        let steps = zip(line, line.dropFirst() + [line[0]]).map { simd_distance($0, $1) }
        #expect(steps.allSatisfy { $0 > 0 && $0 < 15 })
        let lap = steps.reduce(0, +)
        #expect(lap > 900 && lap < 1100)   // ~0.95 km
    }
}

@Suite struct TrackTests {
    @MainActor @Test func theTrackHasAGridSlotFacingAlongTheLine() {
        let t = DriveScene.make()
        #expect(t.line.count == 15 * 14)
        #expect(t.startPosition.x == t.line[0].x && t.startPosition.z == t.line[0].z && t.startPosition.y == 0.9)
        #expect(t.startHeading == DriveScene.heading(t.line, 0))
        #expect(t.camera.camera != nil)
        // Ground, four ribbons, the gantry, 60 trees, markers every 8th sample, two lights, the camera.
        #expect(t.scene.rootNode.childNodes.count == 1 + 4 + 1 + 60 + (t.line.count + 7) / 8 + 2 + 1)
    }

    @Test func headingPointsDownTheLine() {
        // Travelling -Z is yaw 0; travelling +X is yaw -90°.
        #expect(DriveScene.heading([SIMD3(0, 0, 0), SIMD3(0, 0, -1)], 0) == 0)
        #expect(abs(DriveScene.heading([SIMD3(0, 0, 0), SIMD3(1, 0, 0)], 0) + .pi / 2) < 1e-6)
        // The last index wraps to the first.
        #expect(abs(DriveScene.heading([SIMD3(1, 0, 0), SIMD3(0, 0, 0)], 1) + .pi / 2) < 1e-6)
    }
}
