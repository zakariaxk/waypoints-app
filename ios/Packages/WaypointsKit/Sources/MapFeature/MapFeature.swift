import Core
import DesignSystem
import SwiftUI

/// The Map tab (plan 10.3: M1, M2, M7, M8, M10), the live entity store, and the slots other
/// features plug into (layers, sheet sections, add-menu actions).
public enum MapFeature: FeatureModule {
    public static let isAvailable = true

    @MainActor
    public static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        let model = MapModel(env: env, registry: registry)
        registry.registerTab(.map, onReselect: { model.recenter() }) { AnyView(MapScreen(model: model)) }
        #if DEBUG
        // `make shot` handles for the sheets no deep link reaches: M8, M10, and M7 on the
        // first live entity.
        registry.registerDebugScreen("layers") { AnyView(DebugLayers(model: model)) }
        registry.registerDebugScreen("marker-picker") { AnyView(MarkerPicker(model: model)) }
        registry.registerDebugScreen("marker-picker/trail") { AnyView(MarkerPicker(model: model, tab: 1)) }
        registry.registerDebugScreen("driver-peek") { AnyView(DebugDriverPeek(model: model)) }
        // Registered names win over the built-ins, so `debug/search` opens M2 rather than the tab.
        registry.registerDebugScreen("search") { AnyView(SearchView(model: model)) }
        for state in DebugMapState.allCases {
            registry.registerDebugScreen("map/\(state.rawValue)") { AnyView(DebugMap(env: env, registry: registry, state: state)) }
        }
        #endif
        model.start()
    }
}

/// One live driver as the store knows it.
struct Entity: Identifiable, Hashable, Sendable {
    var id: RealtimeUID { uid }
    var uid: RealtimeUID
    var coordinate: Coordinate
    var heading: Double?
    var tier: LocationTier
    var info: EntityInfo?
    var fixAt: Date
    var previous: Coordinate?

    var staleness: TimeInterval { Date.now.timeIntervalSince(fixAt) }
    var moving: Bool { previous.map { $0.distance(to: coordinate) > 5 } ?? false }
}

/// Consumes server events, keeps the latest state per entity, and publishes snapshots to the
/// main actor at most 10 times per second (plan 3.2).
actor LiveEntityStore {
    private var entities: [RealtimeUID: Entity] = [:]
    private var infos: [RealtimeUID: EntityInfo] = [:]
    private var aggregates: [UInt64: CellAggregate] = [:]
    private var dirty = false
    private var nextHeartbeat = Date.distantPast

    func apply(_ event: ServerEvent) {
        switch event {
        case let .entities(updates):
            for u in updates {
                if let info = u.info { infos[u.uid] = info }
                let old = entities[u.uid]
                entities[u.uid] = Entity(uid: u.uid, coordinate: u.coordinate, heading: u.heading, tier: u.tier,
                                         info: infos[u.uid], fixAt: Date.now.addingTimeInterval(-u.age),
                                         previous: old?.coordinate)
            }
            dirty = true
        case let .gone(uids):
            for uid in uids { entities[uid] = nil }
            dirty = true
        case let .aggregates(cells):
            for c in cells { aggregates[c.h3] = c.count > 0 ? c : nil }
            dirty = true
        case .mapEvent, .convoy:
            break
        }
    }

    /// Drops markers stale for 30 minutes (plan 9.8) and returns a snapshot when something changed.
    /// While any marker is up, a snapshot goes out once a second too: staleness is recomputed
    /// at draw time, so a quiet map still stops rings, dims, and ages labels (MAP-5).
    /// `fresh` is true only when a server batch arrived since the last snapshot, so a heartbeat
    /// never ends the connecting dim (MAP-13).
    func take(now: Date = .now) -> (entities: [Entity], cells: [CellAggregate], fresh: Bool)? {
        let cutoff = now.addingTimeInterval(-30 * 60)
        let before = entities.count
        entities = entities.filter { $0.value.fixAt > cutoff }
        let fresh = dirty
        guard fresh || entities.count != before || (!entities.isEmpty && now >= nextHeartbeat) else { return nil }
        dirty = false
        nextHeartbeat = now.addingTimeInterval(1)
        return (Array(entities.values), Array(aggregates.values), fresh)
    }
}

struct EntityGroup: Identifiable {
    var id: RealtimeUID
    var members: [Entity]
    var center: Coordinate {
        let n = Double(members.count)
        return Coordinate(latitude: members.map(\.coordinate.latitude).reduce(0, +) / n,
                          longitude: members.map(\.coordinate.longitude).reduce(0, +) / n)
    }

    /// The two silhouettes that peek from behind a cluster (plan 9.8): precise friends and
    /// teammates first, then approximate ones, then drivers nearby; ties by uid.
    var peeks: [Entity] {
        func rank(_ e: Entity) -> Int {
            if e.info?.relation == .nearby { return 2 }
            return e.tier == .approximate ? 1 : 0
        }
        return Array(members.sorted { (rank($0), $0.uid) < (rank($1), $1.uid) }.prefix(2))
    }
}

enum Selection: Hashable {
    case entity(RealtimeUID)
    case item(provider: String, id: String)
}

enum FollowMode { case none, follow, heading }

@MainActor
@Observable
final class MapModel {
    let env: AppEnvironment
    @ObservationIgnored let registry: FeatureRegistry
    @ObservationIgnored private let store = LiveEntityStore()
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var layerTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pathTasks: [String: Task<Void, Never>] = [:]

    var entities: [Entity] = []
    var cells: [CellAggregate] = []
    var friends: [Friend] = [] {
        didSet { for f in friends { knownUIDs[f.profile.userID] = f.profile.uid } }
    }
    /// Wire uid by user, remembered from every friends list: a block also ends the friendship,
    /// and the blocked driver must stay off the map until the gateway drops them.
    @ObservationIgnored private var knownUIDs: [UserID: RealtimeUID] = [:]
    var me: LocationSample?
    var profile: Profile?
    var primaryCar: Car?
    var privacy = PrivacySettings.defaults
    var authorization: LocationAuthorization = .notDetermined
    var connection: ConnectionState = .connecting
    var blocked: Set<UserID> = []
    /// SAFE-3: people the user has reported, treated like blocked on the map.
    var reportedUsers: Set<UserID> = []
    var region = MapRegion(center: Coordinate(latitude: 39.95, longitude: -75.16), latitudeDelta: 0.2, longitudeDelta: 0.2)
    var items: [String: [MapItem]] = [:]
    var paths: [String: [MapPath]] = [:]
    var selection: Selection?
    var follow: FollowMode = .follow
    var recenterTick = 0
    var hasLiveBatch = false
    var showBanner = false
    var toast: ToastMessage?

    var layers: [String: Bool] {
        didSet { UserDefaults.standard.set(layers, forKey: "map.layers") }
    }

    init(env: AppEnvironment, registry: FeatureRegistry) {
        self.env = env
        self.registry = registry
        layers = (UserDefaults.standard.dictionary(forKey: "map.layers") as? [String: Bool]) ?? [:]
    }

    func isOn(_ layer: String) -> Bool { layers[layer] ?? (layer != "traffic") }

    func start() {
        guard tasks.isEmpty else { return }
        let env = self.env
        let store = self.store
        tasks.append(Task { [weak self] in
            for await event in await env.realtime.events() {
                await store.apply(event)
                if case .mapEvent = event { self?.reloadLayers() }
            }
        })
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                if let snap = await store.take() {
                    self?.entities = snap.entities
                    self?.cells = snap.cells
                    if snap.fresh { self?.hasLiveBatch = true }
                    if let self, case let .entity(uid) = self.selection, !snap.entities.contains(where: { $0.uid == uid }) {
                        self.selection = nil
                    }
                }
            }
        })
        tasks.append(Task { [weak self] in
            for await state in await env.realtime.connectionState() {
                self?.connection = state
                if case .live = state { self?.showBanner = false } else {
                    // Connecting state (MAP-13): the last snapshot renders at 50% until the
                    // next batch arrives.
                    self?.hasLiveBatch = false
                    Task {
                        try? await Task.sleep(for: .seconds(3))
                        if let self, !(self.connectionIsLive) { self.showBanner = true }
                    }
                }
            }
        })
        tasks.append(Task { [weak self] in
            for await sample in await env.location.samples() {
                self?.me = sample
                await env.realtime.send(sample)
            }
        })
        tasks.append(Task { [weak self] in
            for await a in await env.location.authorization() { self?.authorization = a }
        })
        tasks.append(Task { [weak self] in
            for await list in await env.friends.friendChanges() { self?.friends = list }
        })
        tasks.append(Task { [weak self] in
            for await set in await env.safety.blockedChanges() { self?.blocked = set }
        })
        tasks.append(Task { [weak self] in
            self?.reportedUsers = Set(((try? await env.safety.reportedTargets()) ?? [])
                .filter { $0.kind == .user }
                .compactMap { UserID(string: $0.id) })
        })
        tasks.append(Task { [weak self] in
            for await p in await env.profiles.myProfileChanges() {
                self?.profile = p
                if let id = p.primaryCarID { self?.primaryCar = try? await env.garage.car(id) }
            }
        })
        tasks.append(Task { [weak self] in
            self?.privacy = (try? await env.profiles.myPrivacySettings()) ?? .defaults
            if let p = try? await env.profiles.myProfile() {
                self?.profile = p
                if let id = p.primaryCarID { self?.primaryCar = try? await env.garage.car(id) }
            }
        })
    }

    var connectionIsLive: Bool { if case .live = connection { true } else { false } }

    var banner: BannerState? {
        guard showBanner else { return nil }
        if case .offline = connection { return .offline }
        return .reconnecting
    }

    func recenter() {
        follow = follow == .follow ? .heading : .follow
        recenterTick += 1
    }

    func cameraSettled(_ r: MapRegion) {
        region = r
        Task { await env.realtime.setViewport(r) }
        reloadLayers()
    }

    func reloadLayers() {
        for provider in registry.mapLayers {
            layerTasks[provider.id]?.cancel()
            let r = region
            layerTasks[provider.id] = Task { [weak self] in
                for await list in provider.items(in: r) {
                    self?.items[provider.id] = list
                    if let self, case let .item(p, id) = self.selection, p == provider.id, !list.contains(where: { $0.id == id }) {
                        self.selection = nil
                    }
                }
            }
            pathTasks[provider.id]?.cancel()
            pathTasks[provider.id] = Task { [weak self] in
                for await list in provider.paths(in: r) {
                    self?.paths[provider.id] = list
                }
            }
        }
    }

    /// Friend by wire uid.
    func friend(uid: RealtimeUID) -> Friend? { friends.first { $0.profile.uid == uid } }

    var visibleEntities: [Entity] {
        let hidden = Set(blocked.union(reportedUsers).compactMap { knownUIDs[$0] })
        return entities.filter { e in
            if hidden.contains(e.uid) { return false }
            switch e.info?.relation {
            case .nearby: return isOn("nearby")
            default: return isOn("friends")
            }
        }
    }

    var friendsOut: [Friend] {
        let uids = Set(entities.map(\.uid))
        return friends.filter { uids.contains($0.profile.uid) && !blocked.contains($0.profile.userID) && !reportedUsers.contains($0.profile.userID) }
    }

    /// True while the gateway feeds res-5 cell counts instead of entities: it switches when
    /// the viewport's res-7 covering exceeds 64 cells, ~5.2 km² each (MAP-7, plan 7.3).
    var showsCells: Bool {
        guard !cells.isEmpty else { return false }
        let latKm = region.latitudeDelta * 111
        let lngKm = region.longitudeDelta * 111 * abs(cos(region.center.latitude * .pi / 180))
        return latKm * lngKm > 64 * 5.2
    }

    var groups: [EntityGroup] {
        // Separate axes: lon degrees shrink with latitude, lat degrees don't.
        let cellLng = max(region.longitudeDelta, 0.0008) / 8
        let cellLat = max(region.latitudeDelta, 0.0008) / 8
        return Dictionary(grouping: visibleEntities) { e -> String in
            selection == .entity(e.uid) ? "selected"
                : "\((e.coordinate.latitude / cellLat).rounded(.down)):\((e.coordinate.longitude / cellLng).rounded(.down))"
        }.values.compactMap { members in
            members.map(\.uid).min().map { EntityGroup(id: $0, members: members) }
        }
    }

    func setGhost(until: Date?) {
        let old = privacy
        var s = privacy
        s.ghostUntil = until
        privacy = s
        Task {
            do {
                try await env.gateway.updatePrivacy(s)
            } catch {
                self.privacy = old
                self.toast = ToastMessage(Text("Couldn't change ghost mode. Check your connection and try again.", bundle: .module))
            }
        }
    }

    /// "2.1 mi north east", in the locale's road unit (SET-3).
    func distanceLine(to c: Coordinate) -> String {
        guard let me else { return "" }
        return "\(distanceText(to: c)) \(Self.direction(from: me.coordinate, to: c))"
    }

    /// The eight-point compass direction from `a` to `b`. Longitude degrees shrink with latitude,
    /// so the east-west leg is scaled by cos(latitude) before taking the bearing.
    static func direction(from a: Coordinate, to b: Coordinate) -> String {
        let dLat = b.latitude - a.latitude
        let dLng = (b.longitude - a.longitude) * cos(a.latitude * .pi / 180)
        let angle = (atan2(dLng, dLat) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        let dirs = [String(localized: "north", bundle: .module), String(localized: "north east", bundle: .module), String(localized: "east", bundle: .module),
                    String(localized: "south east", bundle: .module), String(localized: "south", bundle: .module), String(localized: "south west", bundle: .module),
                    String(localized: "west", bundle: .module), String(localized: "north west", bundle: .module)]
        return dirs[Int((angle + 22.5) / 45) % 8]
    }

    /// Straight-line distance from you, miles or kilometres by locale, one decimal.
    func distanceText(to c: Coordinate) -> String {
        guard let me else { return "" }
        let meters = Measurement(value: me.coordinate.distance(to: c), unit: UnitLength.meters)
        let unit: UnitLength = Locale.current.measurementSystem == .metric ? .kilometers : .miles
        return meters.converted(to: unit).formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                                                 numberFormatStyle: .number.precision(.fractionLength(1))))
    }

    /// MAP-12: in a convoy (Core's `RealtimeService.currentConvoy()`), push its join code to this
    /// friend; otherwise open the start sheet.
    func inviteToConvoy(_ user: UserID) {
        let env = self.env
        Task {
            if let id = await env.realtime.currentConvoy()?.id {
                do {
                    try await env.gateway.inviteToConvoy(id, users: [user])
                    self.toast = ToastMessage(Text("Invite sent.", bundle: .module))
                } catch {
                    self.toast = ToastMessage(Text("Couldn't send the invite. Check your connection and try again.", bundle: .module))
                }
            } else {
                env.router.open(.joinConvoy(code: ""))
            }
        }
    }
}

extension MapTint {
    var color: Color {
        switch self {
        case let .paint(rgb): Color(rgb: rgb)
        case .sodium: .sodium
        case .brake: .brake
        case .go: .go
        case .xenon: .xenon
        case .dust: .dust
        case .chalk: .chalk
        }
    }
}

extension Car {
    var paint: Color { colorHex.flatMap { Color(paintHex: $0) } ?? .dust }
}

#if DEBUG
/// `waypoints://debug/layers`: the M8 sheet; "Icon and trail" still opens M10 (in a nested
/// sheet, since the debug screen is itself a sheet).
private struct DebugLayers: View {
    let model: MapModel
    @State private var picker = false
    var body: some View {
        LayersSheet(model: model) { picker = true }
            .sheet(isPresented: $picker) { MarkerPicker(model: model) }
    }
}

/// `waypoints://debug/driver-peek`: the M7 sheet for the first live entity (MAP-12 friend,
/// MAP-4 stranger).
private struct DebugDriverPeek: View {
    let model: MapModel
    var body: some View {
        ScrollView {
            if let e = model.entities.first {
                DriverPeek(model: model, entity: e).padding(.top, Space.s16)
            } else {
                Text("No drivers on the map yet.", bundle: .module)
                    .typeStyle(.sub).foregroundStyle(Color.dust).padding(Space.margin)
            }
        }
        .background(Color.tarmac)
    }
}

/// `waypoints://debug/map/<state>`: M1 in the states the live feed rarely shows (MAP-13).
enum DebugMapState: String, CaseIterable {
    /// The last snapshot at reduced opacity, waiting for the gateway.
    case connecting
    /// The offline banner over the saved snapshot.
    case offline
    /// Nobody around: "No friends on the map yet."
    case empty
    /// Location permission denied.
    case noLocation = "no-location"
}

private struct DebugMap: View {
    @State private var model: MapModel
    let state: DebugMapState

    init(env: AppEnvironment, registry: FeatureRegistry, state: DebugMapState) {
        self.state = state
        let realtime = HeldRealtime(inner: env.realtime, state: state)
        let location: any LocationService = state == .noLocation ? PreviewLocationService(authorization: .denied) : env.location
        _model = State(initialValue: MapModel(env: env.replacing(realtime: realtime, location: location), registry: registry))
    }

    var body: some View {
        MapScreen(model: model).onAppear {
            model.start()
            // The banner normally waits 3 s; show it at once so the state holds still for a shot.
            if state == .offline { model.showBanner = true }
        }
    }
}

/// Forwards to the real feed but keeps only its first entity batch (none when empty) and
/// pins the connection state, so a debug screen holds still in one state.
private actor HeldRealtime: RealtimeService {
    let inner: any RealtimeService
    let state: DebugMapState

    init(inner: any RealtimeService, state: DebugMapState) {
        self.inner = inner
        self.state = state
    }

    func events() async -> AsyncStream<ServerEvent> {
        let (stream, c) = AsyncStream<ServerEvent>.makeStream()
        guard state != .empty else { return stream }
        let inner = self.inner
        let task = Task {
            for await e in await inner.events() {
                if case .entities = e { c.yield(e); break }
            }
        }
        c.onTermination = { _ in task.cancel() }
        return stream
    }

    func connectionState() async -> AsyncStream<ConnectionState> {
        let state = self.state
        return AsyncStream { c in
            let task = Task {
                switch state {
                case .offline: c.yield(.offline)
                case .connecting:
                    // Live long enough for the first batch to land, then the connection drops.
                    c.yield(.live)
                    try? await Task.sleep(for: .seconds(1))
                    c.yield(.connecting)
                case .empty, .noLocation: c.yield(.live)
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    func setViewport(_ region: MapRegion) async { await inner.setViewport(region) }
    func send(_ sample: LocationSample) async {}
    func joinConvoy(_ id: ConvoyID) async { await inner.joinConvoy(id) }
    func leaveConvoy() async { await inner.leaveConvoy() }
    func activeConvoy() async -> AsyncStream<ConvoyState?> { await inner.activeConvoy() }
    func currentConvoy() async -> ConvoyState? { await inner.currentConvoy() }
}

private extension AppEnvironment {
    func replacing(realtime: any RealtimeService, location: any LocationService) -> AppEnvironment {
        AppEnvironment(auth: auth, profiles: profiles, garage: garage, friends: friends, meets: meets, reports: reports,
                       teams: teams, messages: messages, posts: posts, showdown: showdown, market: market, spots: spots,
                       roads: roads, progress: progress, media: media, realtime: realtime, location: location,
                       gateway: gateway, catalog: catalog, safety: safety, router: router, activity: activity, guides: guides)
    }
}
#endif
