import Core
import Foundation
import Network
import WireProtocol

/// Owns the gateway WebSocket (plan sections 3.2 and 6).
///
/// One connection is one throwing task group with three children: receive, send, heartbeat.
/// Ending any of them cancels the socket and the other two. A reconnect loop wraps the group with
/// full-jitter backoff (0.5 s doubling to 30 s, reset after 30 s live); a network path change
/// cuts the wait short. Auth session changes restart the loop for a new user or send
/// `RefreshToken` for the same one.
public actor LiveRealtimeService: RealtimeService {
    static let heartbeatInterval: Duration = .seconds(25)
    static let silenceLimit: TimeInterval = 60

    private let config: AppConfig
    private let auth: any AuthService
    private let location: (any LocationService)?
    private let session = URLSession(configuration: .ephemeral)
    private let socketURL: URL

    private var eventBroadcast = Broadcast<ServerEvent>(buffering: .bufferingNewest(256))
    private var stateBroadcast = Broadcast<ConnectionState>()
    private var suspensionBroadcast = Broadcast<Void>()
    private var pathBroadcast = Broadcast<Bool>()
    private var state: ConnectionState = .offline
    private var pathSatisfied = true

    // Desired state, replayed after every `Hello`.
    private var viewport: MapRegion?
    private var convoy: ConvoyID?
    /// What `activeConvoy()` reports: the joined convoy's latest state.
    private var convoyState: ConvoyState?
    private var convoyBroadcast = Broadcast<ConvoyState?>()
    private var zones: [HomeZone] = []
    private var zoneThrottle = ZoneThrottle()
    private var zonesFlush: Task<Void, Never>?

    private var started = false
    private var supervisorTask: Task<Void, Never>?
    private var zonesTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?

    // Per-connection state.
    private var outbox: AsyncStream<Waypoints_V1_ClientFrame>.Continuation?
    private var signedInUser: UserID?
    private var lastToken: String?
    private var liveSince: Date?
    private var lastReceived = Date.distantPast
    private var seq: UInt32 = 0
    private var entities = VisibleEntities()

    public init(config: AppConfig, auth: any AuthService, location: (any LocationService)? = nil) {
        self.config = config
        self.auth = auth
        self.location = location
        socketURL = Self.socketURL(gateway: config.gatewayURL)
    }

    /// `wss://host/v1/rt` for an https gateway, `ws://` otherwise (local development).
    static func socketURL(gateway: URL) -> URL {
        var components = URLComponents(url: gateway, resolvingAgainstBaseURL: false)!
        components.scheme = gateway.scheme == "https" || gateway.scheme == "wss" ? "wss" : "ws"
        components.path = WireProtocol.path
        return components.url!
    }

    // MARK: RealtimeService

    public func events() -> AsyncStream<ServerEvent> {
        start()
        return eventBroadcast.subscribe()
    }

    public func suspensions() -> AsyncStream<Void> {
        start()
        return suspensionBroadcast.subscribe()
    }

    public func connectionState() -> AsyncStream<ConnectionState> {
        start()
        return stateBroadcast.subscribe(initial: state)
    }

    public func setViewport(_ region: MapRegion) {
        start()
        guard region != viewport else { return }
        viewport = region
        outbox?.yield(WireMapping.viewport(region))
    }

    /// Dropped unless live: location is conflatable, and the next fix supersedes this one.
    public func send(_ sample: LocationSample) {
        start()
        guard case .live = state, let outbox else { return }
        seq &+= 1
        outbox.yield(WireMapping.location(sample, seq: seq))
    }

    public func joinConvoy(_ id: ConvoyID) {
        start()
        convoy = id
        if convoyState?.id != id { setConvoy(ConvoyState(id: id, leaderUID: 0, memberUIDs: [])) }
        outbox?.yield(WireMapping.join(id))
    }

    public func leaveConvoy() {
        start()
        guard convoy != nil else { return }
        convoy = nil
        setConvoy(nil)
        outbox?.yield(WireMapping.leave())
    }

    public func activeConvoy() -> AsyncStream<ConvoyState?> {
        start()
        return convoyBroadcast.subscribe(initial: .some(convoyState))
    }

    public func currentConvoy() -> ConvoyState? { convoyState }

    private func setConvoy(_ new: ConvoyState?) {
        guard new != convoyState else { return }
        convoyState = new
        convoyBroadcast.send(new)
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let satisfied = path.status == .satisfied
            Task { await self.pathChanged(satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "app.waypoints.realtime.path"))
        pathMonitor = monitor

        supervisorTask = Task { await self.supervise() }
        if let location {
            zonesTask = Task {
                for await zones in await location.homeZones() { self.zonesChanged(zones) }
            }
        }
    }

    private func supervise() async {
        for await session in await auth.sessions() {
            guard let session else {
                signedInUser = nil
                lastToken = nil
                await stopConnection()
                setState(.offline)
                // Nothing from this account carries over to the next: its convoy, or its markers.
                convoy = nil
                setConvoy(nil)
                let stale = entities.dropStale()
                if !stale.isEmpty { eventBroadcast.send(.gone(stale)) }
                continue
            }
            if session.userID == signedInUser {
                if session.accessToken != lastToken {
                    lastToken = session.accessToken
                    outbox?.yield(WireMapping.refresh(token: session.accessToken))
                }
                continue
            }
            await stopConnection()
            signedInUser = session.userID
            lastToken = session.accessToken
            connectionTask = Task { await self.reconnectLoop() }
        }
    }

    /// Cancels the reconnect loop and waits for it, so no task outlives the old session.
    private func stopConnection() async {
        guard let task = connectionTask else { return }
        connectionTask = nil
        task.cancel()
        await task.value
    }

    private func reconnectLoop() async {
        var schedule = ReconnectSchedule()
        while !Task.isCancelled {
            setState(schedule.attempt == 0 ? .connecting : .reconnecting(attempt: schedule.attempt))
            let (end, liveFor) = await connectOnce()
            if Task.isCancelled { break }
            switch end {
            case .retry: break
            case .fatal: setState(.offline); return
            case .suspended: suspensionBroadcast.send(()); setState(.offline); return
            }
            let attempt = schedule.dropped(liveFor: liveFor)
            setState(pathSatisfied ? .reconnecting(attempt: attempt) : .offline)
            await backoff(attempt: attempt)
        }
    }

    /// Full jitter, cut short when the network path becomes satisfied.
    private func backoff(attempt: Int) async {
        let delay = Double.random(in: 0...ReconnectSchedule.ceiling(attempt: attempt))
        let wake = pathBroadcast.subscribe()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await Task.sleep(for: .seconds(delay)) }
            group.addTask { for await satisfied in wake where satisfied { return } }
            await group.next()
            group.cancelAll()
        }
    }

    // MARK: One connection

    /// Runs one socket until it ends. Returns how it ended and how long it had been live.
    private func connectOnce() async -> (ConnectionEnd, liveFor: TimeInterval?) {
        let token: String
        do { token = try await auth.accessToken() } catch { return (.retry, nil) }
        if Task.isCancelled { return (.retry, nil) }
        lastToken = token

        var request = URLRequest(url: socketURL)
        request.timeoutInterval = 15
        let ws = session.webSocketTask(with: request)

        // Handshake order from plan section 6: Hello, SetHomeZones, SetViewport, JoinConvoy.
        let (frames, continuation) = AsyncStream<Waypoints_V1_ClientFrame>.makeStream()
        continuation.yield(WireMapping.hello(token: token, appVersion: config.appVersion))
        continuation.yield(WireMapping.homeZones(zones))
        if let viewport { continuation.yield(WireMapping.viewport(viewport)) }
        if let convoy { continuation.yield(WireMapping.join(convoy)) }
        zonesFlush?.cancel()
        zonesFlush = nil
        zoneThrottle.lastSent = .now
        outbox = continuation
        liveSince = nil
        lastReceived = .now
        ws.resume()

        var end = ConnectionEnd.retry
        do {
            try await withTaskCancellationHandler {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { try await self.receiveLoop(ws) }
                    group.addTask { try await self.sendLoop(ws, frames) }
                    group.addTask { try await self.heartbeat() }
                    // Whichever child ends first takes the socket down; cancelling the socket
                    // unblocks `receive()`, which does not observe task cancellation on its own.
                    defer {
                        ws.cancel(with: .goingAway, reason: nil)
                        group.cancelAll()
                    }
                    _ = try await group.next()
                }
            } onCancel: {
                ws.cancel(with: .goingAway, reason: nil)
            }
        } catch let thrown as ConnectionEnd {
            end = thrown
        } catch {
            // A send into the closed socket can fail before the receive loop reads the close:
            // the close reason still decides (a suspended account must not retry).
            end = ConnectionEnd(closeReason: ws.closeReason)
        }

        continuation.finish()
        outbox = nil
        let liveFor = liveSince.map { Date.now.timeIntervalSince($0) }
        liveSince = nil
        entities.disconnected()
        return (end, liveFor)
    }

    private func receiveLoop(_ ws: URLSessionWebSocketTask) async throws {
        while true {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await ws.receive()
            } catch {
                // The Error frame before a close can be lost; the close reason says the same.
                throw ConnectionEnd(closeReason: ws.closeReason)
            }
            lastReceived = .now
            guard case .data(let data) = message,
                  let frame = try? Waypoints_V1_ServerFrame(serializedBytes: data) else { continue }
            try handle(frame)
        }
    }

    private func sendLoop(_ ws: URLSessionWebSocketTask, _ frames: AsyncStream<Waypoints_V1_ClientFrame>) async throws {
        for await frame in frames {
            let data: Data = try frame.serializedBytes()
            try await ws.send(.data(data))
        }
    }

    /// Pings every 25 s (the stationary heartbeat of plan 3.3) and gives up on a silent socket.
    private func heartbeat() async throws {
        while true {
            try await Task.sleep(for: Self.heartbeatInterval)
            if Date.now.timeIntervalSince(lastReceived) > Self.silenceLimit { throw ConnectionEnd.retry }
            outbox?.yield(WireMapping.ping())
        }
    }

    private func handle(_ frame: Waypoints_V1_ServerFrame) throws {
        switch frame.body {
        case .welcome:
            liveSince = .now
            setState(.live)
        case .batch(let batch):
            for event in entities.apply(batch) { eventBroadcast.send(event) }
        case .pong:
            break // receiving it is the point: `lastReceived` moved
        case .error(let error):
            switch ErrorAction(error) {
            case .ignore: break
            case .dropConvoy: convoy = nil; setConvoy(nil)
            case .end(let end): throw end
            }
        case .convoy(let state):
            let model = WireMapping.convoy(state)
            if model.id == convoy {
                if model.ended { convoy = nil; setConvoy(nil) } else { setConvoy(model) }
            }
            eventBroadcast.send(.convoy(model))
        case .mapEvent(let event):
            if let event = WireMapping.mapEvent(event) { eventBroadcast.send(.mapEvent(event)) }
        case nil:
            break
        }
    }

    // MARK: State

    private func setState(_ new: ConnectionState) {
        state = new
        stateBroadcast.send(new)
    }

    private func pathChanged(_ satisfied: Bool) {
        guard satisfied != pathSatisfied else { return }
        pathSatisfied = satisfied
        pathBroadcast.send(satisfied)
        if !satisfied, case .reconnecting = state { setState(.offline) }
    }

    private func zonesChanged(_ zones: [HomeZone]) {
        self.zones = zones
        flushZones()
    }

    /// Sends the current zones now, or once the throttle allows. With no socket the next
    /// handshake carries them.
    private func flushZones() {
        zonesFlush?.cancel()
        zonesFlush = nil
        guard let outbox else { return }
        let wait = zoneThrottle.delay(now: .now)
        guard wait > 0 else {
            zoneThrottle.lastSent = .now
            outbox.yield(WireMapping.homeZones(zones))
            return
        }
        zonesFlush = Task {
            try? await Task.sleep(for: .seconds(wait))
            if Task.isCancelled { return }
            self.flushZones()
        }
    }
}
