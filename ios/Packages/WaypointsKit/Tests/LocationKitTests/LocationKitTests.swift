import Core
import CoreLocation
import Foundation
import Testing
@testable import LocationKit

@Suite struct AdaptiveSamplerTests {
    let t0 = Date(timeIntervalSince1970: 1000)

    func sample(_ t: TimeInterval, speed: Double, stationary: Bool = false) -> LocationSample {
        LocationSample(coordinate: Coordinate(latitude: 1, longitude: 2), heading: nil, speed: speed,
                       horizontalAccuracy: 5, timestamp: t0.addingTimeInterval(t), isStationary: stationary)
    }

    @Test func modeBoundaries() {
        #expect(AdaptiveSampler.mode(speed: 5, stationary: false) == .driving)
        #expect(AdaptiveSampler.mode(speed: 4.99, stationary: false) == .slow)
        #expect(AdaptiveSampler.mode(speed: 1, stationary: false) == .slow)
        #expect(AdaptiveSampler.mode(speed: 0, stationary: false) == .slow)
        #expect(AdaptiveSampler.mode(speed: 40, stationary: true) == .stationary)
    }

    @Test func drivingSendsAboutOnceASecond() {
        var s = AdaptiveSampler()
        #expect(s.admit(sample(0, speed: 20)) == .driving)
        #expect(s.admit(sample(0.5, speed: 20)) == nil)
        #expect(s.admit(sample(0.89, speed: 20)) == nil)
        #expect(s.admit(sample(0.95, speed: 20)) == .driving)
        #expect(s.admit(sample(1.9, speed: 20)) == .driving)
    }

    @Test func drivingNeverBeatsTheGatewayFloor() {
        // The gateway drops LocationUpdate frames closer than 400 ms.
        var s = AdaptiveSampler()
        var sent: [Date] = []
        for i in 0..<100 {
            let x = sample(Double(i) * 0.1, speed: 20)
            if s.admit(x) != nil { sent.append(x.timestamp) }
        }
        for (a, b) in zip(sent, sent.dropFirst()) { #expect(b.timeIntervalSince(a) >= 0.4) }
        #expect(sent.count >= 9)
    }

    @Test func slowSendsEveryThreeSeconds() {
        var s = AdaptiveSampler()
        #expect(s.admit(sample(0, speed: 2)) == .slow)
        #expect(s.admit(sample(1, speed: 2)) == nil)
        #expect(s.admit(sample(2.99, speed: 2)) == nil)
        #expect(s.admit(sample(3, speed: 2)) == .slow)
    }

    @Test func stationarySendsOnceOnEntry() {
        var s = AdaptiveSampler()
        #expect(s.admit(sample(0, speed: 20)) == .driving)
        #expect(s.admit(sample(0.1, speed: 0, stationary: true)) == .stationary)
        #expect(s.admit(sample(10, speed: 0, stationary: true)) == nil)
        #expect(s.admit(sample(600, speed: 0, stationary: true)) == nil)
        // Moving again sends at once.
        #expect(s.admit(sample(601, speed: 2)) == .slow)
    }

    @Test func modeChangeSendsImmediately() {
        var s = AdaptiveSampler()
        #expect(s.admit(sample(0, speed: 2)) == .slow)
        #expect(s.admit(sample(1, speed: 10)) == .driving)
        #expect(s.admit(sample(2, speed: 2)) == .slow)
    }

    @Test func clockGoingBackwardsDoesNotFlood() {
        var s = AdaptiveSampler()
        #expect(s.admit(sample(10, speed: 20)) != nil)
        #expect(s.admit(sample(5, speed: 20)) == nil)
    }

    @Test func resetForgetsHistory() {
        var s = AdaptiveSampler()
        #expect(s.admit(sample(0, speed: 0, stationary: true)) == .stationary)
        s.reset()
        #expect(s.mode == nil)
        #expect(s.admit(sample(1, speed: 0, stationary: true)) == .stationary)
    }
}

@Suite struct BackgroundGateTests {
    @Test func offWithoutKeepSharingOrActivity() {
        let g = BackgroundGate()
        #expect(!g.wantsSession)
        #expect(!g.parkedTimerRuns)
        var parked = g
        parked.moved(stationary: true)
        #expect(!parked.wantsSession && !parked.parkedTimerRuns)
    }

    @Test func keepSharingHoldsUntilParkedFiveMinutes() {
        var g = BackgroundGate()
        g.keepSharing = true
        #expect(g.wantsSession)
        #expect(!g.parkedTimerRuns)            // moving
        g.moved(stationary: true)
        #expect(g.wantsSession)
        #expect(g.parkedTimerRuns)             // the 5-minute clock is running
        g.parkedOut = true                     // it fired
        #expect(!g.wantsSession)
        #expect(!g.parkedTimerRuns)
        g.moved(stationary: false)             // driving off restarts sharing
        #expect(!g.parkedOut)
        #expect(g.wantsSession)
        #expect(!g.parkedTimerRuns)
    }

    @Test func movementBeforeTheTimerFiresKeepsSharing() {
        var g = BackgroundGate()
        g.keepSharing = true
        g.moved(stationary: true)
        #expect(g.parkedTimerRuns)
        g.moved(stationary: false)
        #expect(!g.parkedTimerRuns)
        #expect(g.wantsSession)
    }

    @Test func activityHoldsWithoutKeepSharingAndSuspendsTheParkedStop() {
        for keep in [false, true] {
            var g = BackgroundGate()
            g.keepSharing = keep
            g.activity = true
            g.moved(stationary: true)
            #expect(g.wantsSession)
            #expect(!g.parkedTimerRuns)
            g.parkedOut = true                  // even after an earlier parked stop
            #expect(g.wantsSession)
        }
    }

    @Test func activityEndingWhileParkedStartsTheClock() {
        var g = BackgroundGate()
        g.keepSharing = true
        g.activity = true
        g.moved(stationary: true)
        #expect(!g.parkedTimerRuns)
        g.activity = false
        #expect(g.parkedTimerRuns)
        #expect(g.wantsSession)
    }

    @Test func activityEndingAfterParkedOutDoesNotRestart() {
        var g = BackgroundGate()
        g.keepSharing = true
        g.moved(stationary: true)
        g.parkedOut = true
        g.activity = true
        #expect(g.wantsSession)
        g.activity = false
        #expect(!g.wantsSession)               // still parked: only movement restarts it
    }

    @Test func losingAlwaysAuthorizationDropsTheSession() {
        var g = BackgroundGate()
        g.keepSharing = true
        #expect(g.wantsSession)
        g.keepSharing = false
        #expect(!g.wantsSession)
    }
}

@Suite struct LocationSampleTests {
    func location(accuracy: Double, course: Double, speed: Double) -> CLLocation {
        CLLocation(coordinate: CLLocationCoordinate2D(latitude: 51.5, longitude: -0.12), altitude: 0,
                   horizontalAccuracy: accuracy, verticalAccuracy: 1, course: course, speed: speed,
                   timestamp: Date(timeIntervalSince1970: 42))
    }

    @Test func mapsAFix() throws {
        let s = try #require(LiveLocationService.sample(from: location(accuracy: 8, course: 270, speed: 13), stationary: false))
        #expect(s.coordinate == Coordinate(latitude: 51.5, longitude: -0.12))
        #expect(s.heading == 270)
        #expect(s.speed == 13)
        #expect(s.horizontalAccuracy == 8)
        #expect(s.timestamp == Date(timeIntervalSince1970: 42))
        #expect(!s.isStationary)
    }

    @Test func invalidCourseAndSpeedAreUnknownNotNegative() throws {
        let s = try #require(LiveLocationService.sample(from: location(accuracy: 8, course: -1, speed: -1), stationary: true))
        #expect(s.heading == nil)
        #expect(s.speed == 0)
        #expect(s.isStationary)
    }

    @Test func invalidFixIsDropped() {
        #expect(LiveLocationService.sample(from: location(accuracy: -1, course: 0, speed: 0), stationary: false) == nil)
    }
}
