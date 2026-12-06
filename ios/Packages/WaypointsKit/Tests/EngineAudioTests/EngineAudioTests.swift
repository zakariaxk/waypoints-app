import Foundation
import Testing
@testable import EngineAudio

@Suite struct FiringLayoutTests {
    @Test(arguments: FiringLayout.allCases)
    func tablesAreConsistent(_ l: FiringLayout) {
        #expect(l.banks.count == l.angles.count && l.jitterDegrees.count == l.angles.count)
        #expect(l.angles.count <= 16)   // the kernel's table slot
        #expect(zip(l.angles, l.jitterDegrees).allSatisfy { $0 >= 0 && $0 + $1 < 720 })
        #expect(l.angles == l.angles.sorted() && Set(l.angles).count == l.angles.count)
        #expect(l.banks.allSatisfy { $0 == 0 || $0 == 1 })
        #expect(!l.title.isEmpty)
    }

    @Test func eventsPerCycle() {
        let events: [FiringLayout: Int] = [.inline4: 4, .inline6: 6, .v6: 6, .crossPlaneV8: 8, .flatPlaneV8: 8, .boxer4: 4, .rotary: 4]
        for l in FiringLayout.allCases { #expect(l.angles.count == events[l], "\(l)") }
    }

    @Test func evenLayoutsFireEvenly() {
        for l in FiringLayout.allCases {
            let gaps = intervals(l.angles)
            #expect(Set(gaps).count == 1, "\(l) \(gaps)")
        }
    }

    @Test func crossPlaneBanksAreUnevenFlatPlaneBanksAlternate() {
        func bank(_ l: FiringLayout, _ b: Int) -> [Double] { zip(l.angles, l.banks).filter { $0.1 == b }.map(\.0) }
        for b in [0, 1] {
            #expect(intervals(bank(.crossPlaneV8, b)).sorted() == [90, 180, 180, 270])
            #expect(intervals(bank(.flatPlaneV8, b)) == [180, 180, 180, 180])
        }
    }

    @Test func dualBank() {
        #expect(!FiringLayout.inline4.dualBank && !FiringLayout.inline6.dualBank)
        for l in [FiringLayout.v6, .crossPlaneV8, .flatPlaneV8, .boxer4, .rotary] { #expect(l.dualBank, "\(l)") }
    }

    @Test func fromSpec() {
        #expect(FiringLayout.from(cylinders: 8, twoBank: false, crossPlane: true, rotary: false) == .crossPlaneV8)
        #expect(FiringLayout.from(cylinders: 8, twoBank: false, crossPlane: false, rotary: false) == .flatPlaneV8)
        #expect(FiringLayout.from(cylinders: 6, twoBank: true, crossPlane: false, rotary: false) == .v6)
        #expect(FiringLayout.from(cylinders: 6, twoBank: false, crossPlane: false, rotary: false) == .inline6)
        #expect(FiringLayout.from(cylinders: 4, twoBank: true, crossPlane: false, rotary: false) == .boxer4)
        #expect(FiringLayout.from(cylinders: 4, twoBank: false, crossPlane: false, rotary: false) == .inline4)
        #expect(FiringLayout.from(cylinders: 2, twoBank: false, crossPlane: false, rotary: true) == .rotary)
        #expect(FiringLayout.from(cylinders: 8, twoBank: false, crossPlane: true, rotary: true) == .rotary)
    }

    private func intervals(_ a: [Double]) -> [Double] {
        a.indices.map { i in i + 1 < a.count ? a[i + 1] - a[i] : a[0] + 720 - a[i] }
    }
}

@Suite struct CrankTests {
    @Test func crossing() {
        #expect(RenderKernel.crossed(90, before: 89, after: 91))
        #expect(RenderKernel.crossed(90, before: 89, after: 90))
        #expect(!RenderKernel.crossed(90, before: 90, after: 91))
        #expect(!RenderKernel.crossed(0, before: 0, after: 5))
        #expect(RenderKernel.crossed(0, before: 719, after: 1))
        #expect(RenderKernel.crossed(716, before: 715, after: 5))
        #expect(!RenderKernel.crossed(10, before: 715, after: 5))
    }

    /// Firing frequency = rpm / 60 × cylinders / 2: count events over one second of crank.
    @Test(arguments: [(FiringLayout.inline4, 3000.0), (.inline6, 2400), (.crossPlaneV8, 6000), (.flatPlaneV8, 9000), (.rotary, 8000)])
    func firingFrequency(_ l: FiringLayout, _ rpm: Double) {
        let sr = 48_000.0
        var crank = 0.0, fired = 0
        for _ in 0..<Int(sr) {
            let before = crank
            crank += rpm / 60 * 360 / sr
            if crank >= 720 { crank -= 720 }
            fired += zip(l.angles, l.jitterDegrees).filter { RenderKernel.crossed($0 + $1, before: before, after: crank) }.count
        }
        let expected = rpm / 60 * Double(l.angles.count) / 2
        #expect(abs(Double(fired) - expected) <= 1, "\(l): \(fired) vs \(expected)")
    }
}

@Suite struct RenderTests {
    private func render(_ k: RenderKernel, frames: Int = 48_000) -> (l: [Float], r: [Float]) {
        let l = UnsafeMutablePointer<Float>.allocate(capacity: frames), r = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        defer { l.deallocate(); r.deallocate() }
        var offset = 0
        while offset < frames {
            let n = min(512, frames - offset)
            k.render(frames: n, left: l + offset, right: r + offset)
            offset += n
        }
        return (Array(UnsafeBufferPointer(start: l, count: frames)), Array(UnsafeBufferPointer(start: r, count: frames)))
    }

    private func kernel(_ layout: FiringLayout = .crossPlaneV8, rpm: Double = 3000, load: Double = 0.5, flags: UInt32 = 1) -> RenderKernel {
        let k = RenderKernel(sampleRate: 48_000)
        k.layoutIndex.store(FiringLayout.allCases.firstIndex(of: layout)!, ordering: .relaxed)
        k.rpmBits.store(rpm.bitPattern, ordering: .relaxed)
        k.loadBits.store(load.bitPattern, ordering: .relaxed)
        k.flags.store(flags, ordering: .relaxed)
        return k
    }

    private func rms(_ x: [Float]) -> Double { sqrt(x.reduce(0) { $0 + Double($1 * $1) } / Double(x.count)) }

    @Test(arguments: FiringLayout.allCases)
    func finiteBoundedAndAudible(_ l: FiringLayout) {
        let out = render(kernel(l))
        #expect(out.l.allSatisfy { $0.isFinite && abs($0) <= 1 } && out.r.allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(rms(out.l) > 0.01 && rms(out.r) > 0.01)
    }

    @Test func extremesStayFiniteAndClipToUnity() {
        let k = kernel(rpm: 20_000, load: 1, flags: 2 | 4 | 8)
        k.gainBits.store(Double(100).bitPattern, ordering: .relaxed)
        k.reflBits.store(Double(1).bitPattern, ordering: .relaxed)
        k.brightBits.store(Double(1).bitPattern, ordering: .relaxed)
        k.cutoffBits.store(Double(20_000).bitPattern, ordering: .relaxed)
        var all: [Float] = []
        for i in 0..<10 {
            // Lift and stab the throttle so crackle and blow-off fire.
            k.loadBits.store(Double(i % 2).bitPattern, ordering: .relaxed)
            let out = render(k, frames: 9_600)
            all += out.l + out.r
        }
        #expect(all.allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(all.contains { abs($0) == 1 })
    }

    @Test func mutedIsSilent() {
        let out = render(kernel(flags: 1 | 16))
        #expect(out.l.allSatisfy { $0 == 0 } && out.r.allSatisfy { $0 == 0 })
    }

    @Test func monoRenderWithoutARightBuffer() {
        let k = kernel()
        let l = UnsafeMutablePointer<Float>.allocate(capacity: 256)
        defer { l.deallocate() }
        k.render(frames: 256, left: l, right: nil)
        let finite = UnsafeBufferPointer(start: l, count: 256).allSatisfy { $0.isFinite }
        #expect(finite)
    }

    @Test func deterministic() {
        #expect(render(kernel(), frames: 4800).l == render(kernel(), frames: 4800).l)
    }

    @Test func loudnessRisesWithLoadAndGain() {
        #expect(rms(render(kernel(load: 1)).l) > rms(render(kernel(load: 0)).l))
        let loud = kernel()
        loud.gainBits.store(Double(2).bitPattern, ordering: .relaxed)
        #expect(rms(render(loud).l) > rms(render(kernel()).l) * 1.5)
    }

    @Test func singleBankFeedsBothPipesDualBankSplits() {
        // An inline engine has one exhaust feeding both outputs: the channels match exactly.
        for l in [FiringLayout.inline4, .inline6] {
            let out = render(kernel(l))
            #expect(out.l == out.r, "\(l)")
        }
        // Two banks fire into two pipes: the channels differ.
        for l in [FiringLayout.crossPlaneV8, .boxer4, .v6] {
            let out = render(kernel(l))
            #expect(out.l != out.r, "\(l)")
        }
    }
}
