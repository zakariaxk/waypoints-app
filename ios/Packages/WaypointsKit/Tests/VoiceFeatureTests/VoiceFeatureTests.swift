import Foundation
import Testing
@testable import VoiceFeature

@Suite struct VoiceLinkTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func connectedIsLive() {
        #expect(VoiceLink.connected.step(lostSince: nil, now: now) == .live)
        #expect(VoiceLink.connected.step(lostSince: now.addingTimeInterval(-10), now: now) == .live)
    }

    @Test func reconnectingStartsTheClockOnce() {
        #expect(VoiceLink.reconnecting.step(lostSince: nil, now: now) == .reconnecting(since: now))
        let since = now.addingTimeInterval(-5)
        #expect(VoiceLink.reconnecting.step(lostSince: since, now: now) == .reconnecting(since: since))
    }

    @Test func reconnectingGivesUpAfterFifteenSeconds() {
        #expect(VoiceLink.reconnecting.step(lostSince: now.addingTimeInterval(-15), now: now) == .reconnecting(since: now.addingTimeInterval(-15)))
        #expect(VoiceLink.reconnecting.step(lostSince: now.addingTimeInterval(-15.1), now: now) == .close(lost: true))
    }

    @Test func disconnectIsLostOnlyAfterReconnecting() {
        #expect(VoiceLink.disconnected.step(lostSince: nil, now: now) == .close(lost: false))
        #expect(VoiceLink.disconnected.step(lostSince: now.addingTimeInterval(-3), now: now) == .close(lost: true))
    }

    @Test func connectingWaits() {
        #expect(VoiceLink.connecting.step(lostSince: nil, now: now) == .wait)
    }
}
