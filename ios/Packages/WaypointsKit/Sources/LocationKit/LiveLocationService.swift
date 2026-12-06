import Core
import CoreLocation
import Foundation

/// Wraps `CLLocationUpdate.liveUpdates(.automotiveNavigation)` and applies the send-rate policy of
/// plan section 3.3. Updates run only while sharing is on and location is authorized.
public actor LiveLocationService: LocationService {
    private static let sharingKey = "app.waypoints.location.sharing"
    static let parkedLimit: Duration = .seconds(300)

    private let zoneStore: HomeZoneStore
    private let defaults: UserDefaults

    private var authorizationValue: LocationAuthorization = .notDetermined
    private(set) var sharing: Bool
    private var zones: [HomeZone]
    private var navigationActive = false
    private var convoyActive = false
    private(set) var gate = BackgroundGate()

    private var sampleBroadcast = Broadcast<LocationSample>(buffering: .bufferingNewest(1))
    private var authBroadcast = Broadcast<LocationAuthorization>()
    private var zoneBroadcast = Broadcast<[HomeZone]>()

    private var monitorTask: Task<AuthorizationMonitor, Never>?
    private(set) var updatesTask: Task<Void, Never>?
    private(set) var backgroundSession: CLBackgroundActivitySession?
    private(set) var parkedTask: Task<Void, Never>?
    private var sampler = AdaptiveSampler()

    public init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, zoneStore: HomeZoneStore())
    }

    init(defaults: UserDefaults, zoneStore: HomeZoneStore) {
        self.defaults = defaults
        self.zoneStore = zoneStore
        self.sharing = defaults.object(forKey: Self.sharingKey) as? Bool ?? true
        self.zones = zoneStore.load()
    }

    // MARK: LocationService

    public func samples() async -> AsyncStream<LocationSample> {
        _ = await monitor()
        return sampleBroadcast.subscribe()
    }

    public func authorization() async -> AsyncStream<LocationAuthorization> {
        _ = await monitor()
        return authBroadcast.subscribe(initial: authorizationValue)
    }

    public func requestWhenInUse() async {
        let monitor = await monitor()
        await monitor.requestWhenInUse()
    }

    public func requestAlways() async {
        let monitor = await monitor()
        await monitor.requestAlways()
    }

    public func setSharing(_ on: Bool) async {
        _ = await monitor()
        sharing = on
        defaults.set(on, forKey: Self.sharingKey)
        reconcile()
    }

    public func setActive(_ activity: LocationActivity, _ active: Bool) async {
        switch activity {
        case .navigation: navigationActive = active
        case .convoy: convoyActive = active
        }
        reconcile()
    }

    public func homeZones() async -> AsyncStream<[HomeZone]> { zoneBroadcast.subscribe(initial: zones) }

    public func setHomeZones(_ zones: [HomeZone]) async throws {
        guard zones.count <= HomeZone.maximumCount else { throw WaypointsError.invalid("home_zones") }
        try zoneStore.save(zones)
        self.zones = zones
        zoneBroadcast.send(zones)
    }

    // MARK: Authorization

    /// Creates the main-actor authorization monitor once; later callers await the same instance.
    private func monitor() async -> AuthorizationMonitor {
        if let monitorTask { return await monitorTask.value }
        let task = Task { @MainActor in
            AuthorizationMonitor { [weak self] status in
                guard let self else { return }
                Task { await self.authorizationChanged(status) }
            }
        }
        monitorTask = task
        let monitor = await task.value
        authorizationChanged(await monitor.current)
        return monitor
    }

    func authorizationChanged(_ value: LocationAuthorization) {
        guard value != authorizationValue else { reconcile(); return }
        authorizationValue = value
        authBroadcast.send(value)
        reconcile()
    }

    // MARK: Updates

    /// Starts or stops the update loop so it runs exactly when sharing is on and authorized,
    /// then brings the background session in line with the gate.
    private func reconcile() {
        gate.keepSharing = authorizationValue == .always
        gate.activity = navigationActive || convoyActive
        let shouldRun = sharing && authorizationValue.allowsUse
        if shouldRun, updatesTask == nil {
            sampler.reset()
            updatesTask = Task { await self.runUpdates() }
        } else if !shouldRun, let task = updatesTask {
            task.cancel()
            updatesTask = nil
        }
        applyGate()
    }

    /// Holds `CLBackgroundActivitySession` and runs the 5-minute parked timer exactly as the gate
    /// says, and neither while updates are off.
    private func applyGate() {
        let running = updatesTask != nil
        if running, gate.wantsSession {
            if backgroundSession == nil { backgroundSession = CLBackgroundActivitySession() }
        } else {
            backgroundSession?.invalidate()
            backgroundSession = nil
        }
        if running, gate.parkedTimerRuns {
            guard parkedTask == nil else { return }
            parkedTask = Task {
                try? await Task.sleep(for: Self.parkedLimit)
                if Task.isCancelled { return }
                self.parkedTask = nil
                self.gate.parkedOut = true
                self.applyGate()
            }
        } else {
            parkedTask?.cancel()
            parkedTask = nil
        }
    }

    private func runUpdates() async {
        do {
            for try await update in CLLocationUpdate.liveUpdates(.automotiveNavigation) {
                if Task.isCancelled { break }
                received(update.location, stationary: update.stationary)
            }
        } catch {
            // The stream ends on cancellation or a Core Location failure; `reconcile` restarts it
            // on the next sharing or authorization change.
        }
        if !Task.isCancelled {
            updatesTask = nil
            applyGate()
        }
    }

    /// One Core Location update: moves the background gate, then sends the fix if the sampler admits it.
    func received(_ location: CLLocation?, stationary: Bool) {
        if gate.stationary != stationary {
            gate.moved(stationary: stationary)
            applyGate()
        }
        guard let location, let sample = Self.sample(from: location, stationary: stationary),
              sampler.admit(sample) != nil else { return }
        sampleBroadcast.send(sample)
    }

    /// nil for a fix Core Location marks invalid (negative horizontal accuracy).
    static func sample(from location: CLLocation, stationary: Bool) -> LocationSample? {
        guard location.horizontalAccuracy >= 0 else { return nil }
        return LocationSample(
            coordinate: Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude),
            heading: location.course >= 0 ? location.course : nil,
            speed: max(0, location.speed),
            horizontalAccuracy: location.horizontalAccuracy,
            timestamp: location.timestamp,
            isStationary: stationary
        )
    }
}

/// PRV-12 background policy as a value. Location may stay alive with the app closed only under
/// Always authorization (the "Keep sharing when the app is closed" setting) or during an active
/// navigation or convoy. Five minutes parked ends keep-sharing; the next movement restarts it.
/// An activity holds the session parked or not.
struct BackgroundGate: Equatable {
    var keepSharing = false
    var activity = false
    private(set) var stationary = false
    /// Five minutes parked ended the session; cleared by movement.
    var parkedOut = false

    var wantsSession: Bool { activity || (keepSharing && !parkedOut) }
    var parkedTimerRuns: Bool { keepSharing && !activity && stationary && !parkedOut }

    mutating func moved(stationary: Bool) {
        self.stationary = stationary
        if !stationary { parkedOut = false }
    }
}
