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
