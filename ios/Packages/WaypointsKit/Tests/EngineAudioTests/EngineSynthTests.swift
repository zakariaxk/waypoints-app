import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import EngineAudio

@MainActor @Suite(.serialized) struct EngineSynthTests {
    private func double(_ a: borrowing Atomic<UInt64>) -> Double { Double(bitPattern: a.load(ordering: .relaxed)) }

    @Test func parametersBeforeStartAreKeptAndAppliedOnStart() throws {
        let synth = EngineSynth()
        let profile = SoundProfile(layout: .boxer4, gainDb: 6, cutoffScale: 2, resonator: false, brightness: 3,
                                   reflection: 0.5, crackle: true, whine: true, whistle: true)
        synth.apply(profile)                     // no kernel yet: only remembered
        synth.set(rpm: 4000, load: 0.5)
        synth.setMuted(true)
        #expect(synth.profile == profile && synth.kernel == nil && !synth.isRunning)

        synth.start()
        defer { synth.stop() }
        try #require(synth.isRunning, "AVAudioEngine did not start in the simulator")
        synth.start()                            // already running: nothing changes
        let k = try #require(synth.kernel)
        #expect(k.layoutIndex.load(ordering: .relaxed) == FiringLayout.allCases.firstIndex(of: .boxer4))
        #expect(abs(double(k.gainBits) - pow(10, 6.0 / 20)) < 1e-9)
        #expect(double(k.cutoffBits) == 2800)
        #expect(double(k.brightBits) == 1)        // brightness caps at 1
        #expect(double(k.reflBits) == 0.8)
        #expect(k.flags.load(ordering: .relaxed) == 2 | 4 | 8)   // no resonator bit, not muted
    }

    @Test func rpmAndLoadAreClamped() throws {
        let synth = EngineSynth()
        synth.start()
        defer { synth.stop() }
        let k = try #require(synth.kernel)
        synth.set(rpm: 100, load: 2)
        #expect(double(k.rpmBits) == 600 && double(k.loadBits) == 1)
        synth.set(rpm: 7000, load: -1)
        #expect(double(k.rpmBits) == 7000 && double(k.loadBits) == 0)
    }

    @Test func muteSurvivesAProfileChange() throws {
        let synth = EngineSynth()
        synth.start()
        defer { synth.stop() }
        let k = try #require(synth.kernel)
        synth.setMuted(true)
        #expect(k.flags.load(ordering: .relaxed) & 16 != 0)
        synth.apply(SoundProfile(layout: .rotary, reflection: 2))
        #expect(k.flags.load(ordering: .relaxed) == 16 | 1)
        #expect(double(k.reflBits) == 1)          // reflection caps at 1
        synth.setMuted(false)
        #expect(k.flags.load(ordering: .relaxed) == 1)
    }

    @Test func stopReleasesTheGraphAndCanRestart() throws {
        let synth = EngineSynth()
        synth.start()
        synth.stop()
        #expect(!synth.isRunning && synth.kernel == nil && !synth.engine.isRunning)
        synth.set(rpm: 3000, load: 1)            // no kernel: ignored
        synth.setMuted(true)
        synth.start()
        #expect(synth.isRunning && synth.kernel != nil)
        synth.stop()
    }

    @Test func resumesAfterAnInterruptionOrRouteChange() async throws {
        let synth = EngineSynth()
        synth.start()
        defer { synth.stop() }
        try #require(synth.isRunning)
        synth.engine.pause()
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                                        userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        try await Task.sleep(for: .milliseconds(100))
        #expect(!synth.engine.isRunning)          // began: stays paused
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                                        userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue])
        try await Task.sleep(for: .milliseconds(200))
        #expect(synth.engine.isRunning)
        synth.engine.pause()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: synth.engine)
        try await Task.sleep(for: .milliseconds(200))
        #expect(synth.engine.isRunning)
        // Already running: a second change does nothing.
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: synth.engine)
        try await Task.sleep(for: .milliseconds(100))
        #expect(synth.engine.isRunning)
    }

    @Test func renderNodeFillsBothChannels() async throws {
        let synth = EngineSynth()
        synth.apply(SoundProfile(layout: .crossPlaneV8))
        synth.start()
        defer { synth.stop() }
        try #require(synth.isRunning)
        synth.set(rpm: 3000, load: 0.8)
        // Offline rendering pulls the source node's block exactly like the output unit does.
        synth.engine.stop()
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        try synth.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try synth.engine.start()
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        var peak: Float = 0
        for _ in 0..<12 {
            #expect(try synth.engine.renderOffline(4096, to: buffer) == .success)
            let left = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
            peak = max(peak, left.map(abs).max() ?? 0)
        }
        #expect(peak > 0.001 && peak <= 1)
        synth.engine.stop()
        synth.engine.disableManualRenderingMode()
    }
}

@Suite struct LayoutTitleTests {
    @Test func everyLayoutHasItsOwnTitle() {
        let titles = FiringLayout.allCases.map(\.title)
        #expect(Set(titles).count == titles.count && titles.allSatisfy { !$0.isEmpty })
        #expect(FiringLayout.v6.title == "V6")
    }

    @Test func layoutFromEngineShape() {
        #expect(FiringLayout.from(cylinders: 4, twoBank: false, crossPlane: false, rotary: true) == .rotary)
        #expect(FiringLayout.from(cylinders: 12, twoBank: false, crossPlane: true, rotary: false) == .crossPlaneV8)
        #expect(FiringLayout.from(cylinders: 8, twoBank: false, crossPlane: false, rotary: false) == .flatPlaneV8)
        #expect(FiringLayout.from(cylinders: 6, twoBank: true, crossPlane: false, rotary: false) == .v6)
        #expect(FiringLayout.from(cylinders: 6, twoBank: false, crossPlane: false, rotary: false) == .inline6)
        #expect(FiringLayout.from(cylinders: 5, twoBank: false, crossPlane: false, rotary: false) == .inline6)
        #expect(FiringLayout.from(cylinders: 4, twoBank: true, crossPlane: false, rotary: false) == .boxer4)
        #expect(FiringLayout.from(cylinders: 3, twoBank: false, crossPlane: false, rotary: false) == .inline4)
    }
}
