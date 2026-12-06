import Core
import CoreLocation
import Foundation
import Security
import Testing
@testable import LocationKit

private func zones(_ n: Int) -> [HomeZone] {
    (0..<n).map { HomeZone(name: "z\($0)", center: Coordinate(latitude: Double($0), longitude: 1)) }
}

/// A Keychain item and a defaults suite of the test's own, removed afterwards.
private struct Sandbox {
    let store = HomeZoneStore(service: "app.waypoints.test.\(UUID().uuidString)")
    let suite = "app.waypoints.test.\(UUID().uuidString)"
    var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    func service() -> LiveLocationService { LiveLocationService(defaults: defaults, zoneStore: store) }

    func clean() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: store.service] as CFDictionary)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
}

/// The unit test runner has no Keychain entitlement (-34018); an app host does.
private let keychainWorks: Bool = {
    let store = HomeZoneStore(service: "app.waypoints.test.probe.\(UUID().uuidString)")
    defer { SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: store.service] as CFDictionary) }
    return (try? store.save([])) != nil
}()

@Suite struct HomeZoneStoreFailureTests {
    @Test(.enabled(if: !keychainWorks)) func saveFailureIsReportedNotSwallowed() {
        let box = Sandbox()
        #expect(throws: WaypointsError.server("keychain \(errSecMissingEntitlement)")) { try box.store.save(zones(1)) }
        #expect(box.store.load().isEmpty)
    }

    /// A zone list that cannot be saved is not adopted: the gateway must never fuzz against
    /// zones the next launch will not have.
    @Test(.enabled(if: !keychainWorks)) func failedSaveKeepsTheOldZones() async {
        let service = Sandbox().service()
        await #expect(throws: WaypointsError.self) { try await service.setHomeZones(zones(1)) }
        var current = await service.homeZones().makeAsyncIterator()
        #expect(await current.next() == [])
    }
}

@Suite(.enabled(if: keychainWorks)) struct HomeZoneStoreTests {
    @Test func savesLoadsAndReplaces() throws {
        let box = Sandbox()
        defer { box.clean() }
        #expect(box.store.load().isEmpty)
        try box.store.save(zones(2))
        #expect(box.store.load() == zones(2))
        try box.store.save(zones(1))           // the update path: the item exists
        #expect(box.store.load() == zones(1))
        try box.store.save([])
        #expect(box.store.load().isEmpty)
    }

    @Test func unreadableBlobLoadsAsNoZones() {
        let box = Sandbox()
        defer { box.clean() }
        SecItemAdd([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: box.store.service,
                    kSecAttrAccount as String: "home-zones", kSecValueData as String: Data("junk".utf8)] as CFDictionary, nil)
        #expect(box.store.load().isEmpty)
    }

    @Test func storesAreSeparateByService() throws {
        let a = Sandbox(), b = Sandbox()
        defer { a.clean(); b.clean() }
        try a.store.save(zones(3))
        #expect(b.store.load().isEmpty)
    }
}

@Suite struct AuthorizationMapTests {
    @Test func everyStatusMaps() {
        #expect(AuthorizationMonitor.map(.notDetermined) == .notDetermined)
        #expect(AuthorizationMonitor.map(.restricted) == .restricted)
        #expect(AuthorizationMonitor.map(.denied) == .denied)
        #expect(AuthorizationMonitor.map(.authorizedAlways) == .always)
        #expect(AuthorizationMonitor.map(.authorizedWhenInUse) == .whenInUse)
        #expect(AuthorizationMonitor.map(CLAuthorizationStatus(rawValue: 99)!) == .denied)
    }

    @MainActor @Test func monitorReportsTheCurrentStatusAndForwardsChanges() async {
        let seen = Seen()
        let monitor = AuthorizationMonitor { status in Task { await seen.add(status) } }
        let current = monitor.current
        #expect([.notDetermined, .denied, .restricted, .whenInUse, .always].contains(current))
        monitor.locationManagerDidChangeAuthorization(CLLocationManager())
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await seen.values.contains(current))
        monitor.requestWhenInUse()
        monitor.requestAlways()
    }
}

private actor Seen {
    var values: [LocationAuthorization] = []
    func add(_ v: LocationAuthorization) { values.append(v) }
}

@Suite(.serialized) struct LiveLocationServiceTests {
    @Test func sharingDefaultsOnAndPersists() async {
        let box = Sandbox()
        defer { box.clean() }
        let first = box.service()
        #expect(await first.sharing)
        await first.setSharing(false)
        #expect(box.defaults.object(forKey: "app.waypoints.location.sharing") as? Bool == false)
        #expect(await box.service().sharing == false)
    }

    @Test func tooManyZonesAreRefusedBeforeSaving() async {
        let box = Sandbox()
        defer { box.clean() }
        await #expect(throws: WaypointsError.invalid("home_zones")) {
            try await box.service().setHomeZones(zones(HomeZone.maximumCount + 1))
        }
    }

    @Test(.enabled(if: keychainWorks)) func homeZonesArePersistedBroadcastAndCapped() async throws {
        let box = Sandbox()
        defer { box.clean() }
        let service = box.service()
        var stream = await service.homeZones().makeAsyncIterator()
        #expect(await stream.next() == [])
        try await service.setHomeZones(zones(2))
        #expect(await stream.next() == zones(2))
        await #expect(throws: WaypointsError.invalid("home_zones")) {
            try await service.setHomeZones(zones(HomeZone.maximumCount + 1))
        }
        try await service.setHomeZones(zones(HomeZone.maximumCount))
        // A new service (the next launch) reads what was saved.
        var reread = await box.service().homeZones().makeAsyncIterator()
        #expect(await reread.next() == zones(HomeZone.maximumCount))
    }

    @Test func authorizationStreamStartsWithTheCurrentValue() async {
        let box = Sandbox()
        defer { box.clean() }
        let service = box.service()
        var auth = await service.authorization().makeAsyncIterator()
        let first = await auth.next()
        #expect(first != nil)
        await service.authorizationChanged(first == .denied ? .restricted : .denied)
        #expect(await auth.next() != first)
        await service.requestWhenInUse()
        await service.requestAlways()
        _ = await service.samples()
    }

    @Test func updatesRunOnlyWhenSharingAndAuthorized() async {
        let box = Sandbox()
        defer { box.clean() }
        let service = box.service()
        _ = await service.samples()
        await service.authorizationChanged(.denied)
        #expect(await service.updatesTask == nil)
        await service.authorizationChanged(.whenInUse)
        #expect(await service.updatesTask != nil)
        await service.authorizationChanged(.whenInUse)        // unchanged: still one loop
        #expect(await service.updatesTask != nil)
        await service.setSharing(false)
        #expect(await service.updatesTask == nil)
        await service.setSharing(true)
        #expect(await service.updatesTask != nil)
        await service.authorizationChanged(.restricted)
        #expect(await service.updatesTask == nil)
    }

    @Test func backgroundSessionFollowsTheGate() async {
        let box = Sandbox()
        defer { box.clean() }
        let service = box.service()
        _ = await service.samples()
        await service.authorizationChanged(.whenInUse)
        #expect(await service.backgroundSession == nil)        // When In Use, no activity: foreground only
        await service.setActive(.navigation, true)
        #expect(await service.gate.activity)
        #expect(await service.backgroundSession != nil)
        await service.setActive(.navigation, false)
        await service.setActive(.convoy, true)
        #expect(await service.backgroundSession != nil)
        await service.setActive(.convoy, false)
        #expect(await service.backgroundSession == nil)

        await service.authorizationChanged(.always)            // keep sharing with the app closed
        #expect(await service.gate.keepSharing)
        #expect(await service.backgroundSession != nil)
        #expect(await service.parkedTask == nil)               // moving: no parked clock
        await service.setSharing(false)                        // updates off: nothing held
        #expect(await service.backgroundSession == nil)
        #expect(await service.parkedTask == nil)
    }

    @Test func makeLiveBuildsTheLiveService() {
        let config = AppConfig(supabaseURL: URL(string: "http://x")!, supabaseAnonKey: "k", gatewayURL: URL(string: "http://x")!, appVersion: "1")
        #expect(LocationKit.makeLive(config: config) is LiveLocationService)
    }
}

@Suite(.serialized) struct LocationUpdateTests {
    func fix(_ t: TimeInterval, speed: Double = 20, accuracy: Double = 5) -> CLLocation {
        CLLocation(coordinate: CLLocationCoordinate2D(latitude: 39.9, longitude: -75.1), altitude: 0, horizontalAccuracy: accuracy,
                   verticalAccuracy: 1, course: 90, speed: speed, timestamp: Date(timeIntervalSince1970: 1000 + t))
    }

    @Test func admittedFixesReachSubscribers() async {
        let box = Sandbox()
        defer { box.clean() }
        let service = box.service()
        var samples = await service.samples().makeAsyncIterator()
        await service.received(fix(0), stationary: false)
        #expect(await samples.next()?.timestamp == Date(timeIntervalSince1970: 1000))
        await service.received(fix(0.2), stationary: false)          // inside the driving interval: dropped
        await service.received(nil, stationary: false)                // an update without a fix
        await service.received(fix(0.4, accuracy: -1), stationary: false)   // an invalid fix
        await service.received(fix(1.5), stationary: false)
        #expect(await samples.next()?.timestamp == Date(timeIntervalSince1970: 1001.5))
    }

    @Test func parkingStartsTheClockOnlyWhileKeepSharing() async {
        let box = Sandbox()
        defer { box.clean() }
        let service = box.service()
        _ = await service.samples()
        await service.authorizationChanged(.always)
        await service.received(fix(0, speed: 0), stationary: true)
        #expect(await service.gate.parkedTimerRuns)
        #expect(await service.parkedTask != nil)
        await service.received(fix(1, speed: 0), stationary: true)   // still parked: the same clock
        #expect(await service.parkedTask != nil)
        await service.received(fix(2), stationary: false)            // moving again stops it
        #expect(await service.parkedTask == nil)
        #expect(await service.backgroundSession != nil)
        await service.authorizationChanged(.whenInUse)
        await service.received(fix(3, speed: 0), stationary: true)   // When In Use: no parked clock, no session
        #expect(await service.parkedTask == nil)
        #expect(await service.backgroundSession == nil)
    }
}
