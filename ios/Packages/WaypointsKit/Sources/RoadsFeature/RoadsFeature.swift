import Core
import DesignSystem
import MapKit
import SwiftUI

/// Rated roads (plan 10.3 M11): a map layer, road detail with ratings, and on-device drive
/// recording (opt-in in S2, "Record my drives on this phone"). Traces never leave the phone
/// until a stretch is saved.
public enum RoadsFeature: FeatureModule {
    public static let isAvailable = true

    @MainActor
    public static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        registry.registerMapLayer(RoadsLayer(env: env))
        registry.registerMapLayer(DrivenLayer())
        registry.registerMapSheetSection(DrivesSection(env: env))
        registry.registerRoute(.loop, presentation: .sheet) { route in
            guard case let .loop(id) = route else { return nil }
            return AnyView(LoopDetail(env: env, loopID: id))
        }
        registry.registerRoute(.road, presentation: .sheet) { route in
            guard case let .road(id) = route else { return nil }
            return AnyView(RoadDetail(env: env, roadID: id))
        }
        registry.registerDebugScreen("loop") { AnyView(DebugLoop(env: env, edit: false)) }
        registry.registerDebugScreen("loop-edit") { AnyView(DebugLoop(env: env, edit: true)) }
        DriveRecorder.shared.start(env: env)
    }
}

/// SET-3: lengths follow the device's locale.
enum Units {
    static var metric: Bool { Locale.current.measurementSystem == .metric }
    static func length(_ meters: Int) -> (value: String, unit: String) {
        let v = Double(meters) / (metric ? 1000 : 1609.344)
        return (v.formatted(.number.precision(.fractionLength(1))), metric ? "km" : "mi")
    }
}

/// SAFE-9: the server's abuse limits get their own line; everything else gets the fallback.
func message(for error: any Error, fallback: String) -> String {
    (error as? WaypointsError) == .rateLimited ? String(localized: "You're doing that a lot. Try again in a few minutes.", bundle: .module) : fallback
}

/// One recorded drive, stored as a file in Application Support.
struct Drive: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var startedAt: Date
    var points: [Coordinate]
    var endedAt: Date?
}

@MainActor
final class DriveRecorder {
    static let shared = DriveRecorder()
    private var current: Drive?
    private var lastAt: Date?
    private var started = false

    private var folder: URL { Self.folder }

    nonisolated static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "drives")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    func start(env: AppEnvironment) {
        guard !started else { return }
        started = true
        Task {
            for await s in await env.location.samples() {
                guard UserDefaults.standard.bool(forKey: "recordDrives"), s.speed > 3 else { continue }
                record(s.coordinate, at: s.timestamp)
            }
        }
    }

    private func record(_ c: Coordinate, at t: Date) {
        if let last = lastAt, t.timeIntervalSince(last) > 300 { flush(); current = nil }
        if current == nil { current = Drive(id: UUID().uuidString, startedAt: t, points: []) }
        if let p = current?.points.last, p.distance(to: c) < 15 { return }
        current?.points.append(c)
        current?.endedAt = t
        lastAt = t
        if (current?.points.count ?? 0) % 20 == 0 { flush() }
    }

    private func flush() {
        guard let d = current, d.points.count > 10, let data = try? JSONEncoder().encode(d) else { return }
        try? data.write(to: folder.appending(path: "\(d.id).json"), options: .atomic)
    }

    func drives() -> [Drive] { Self.load() }

    /// NAV-17: a drive counts as in progress while its last sample is inside the split gap.
    var isRecording: Bool {
        lastAt.map { Date().timeIntervalSince($0) < 300 } ?? false
    }

    /// Reads every saved trace; callable off the main actor (ROAD-5).
    nonisolated static func load() -> [Drive] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            var d = try? JSONDecoder().decode(Drive.self, from: Data(contentsOf: url))
            // Traces saved before endedAt existed fall back to the file's last write.
            if d?.endedAt == nil {
                d?.endedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            }
            return d
        }.sorted { $0.startedAt > $1.startedAt }
    }

    func delete(_ d: Drive) {
        if current?.id == d.id { current = nil; lastAt = nil }
        try? FileManager.default.removeItem(at: folder.appending(path: "\(d.id).json"))
    }
}

// MARK: ROAD-5 Driven map

/// A plain lat/lng grid (0.0025 degree, about 280 m north to south), computed on this phone
/// from the drive traces. Nothing here leaves the device. Counts cells, never speed or time.
enum DrivenGrid {
    struct Cell: Hashable, Sendable { let i: Int; let j: Int }
    static let step = 0.0025

    static func cell(_ c: Coordinate) -> Cell { Cell(i: Int((c.latitude / step).rounded(.down)), j: Int((c.longitude / step).rounded(.down))) }
    static func center(_ c: Cell) -> Coordinate { Coordinate(latitude: (Double(c.i) + 0.5) * step, longitude: (Double(c.j) + 0.5) * step) }

    /// Cells a path passes through, filling gaps between points every 100 m.
    static func cells(along path: [Coordinate]) -> Set<Cell> {
        var out = Set<Cell>()
        guard let first = path.first else { return out }
        out.insert(cell(first))
        for (a, b) in zip(path, path.dropFirst()) {
            let n = max(1, Int(a.distance(to: b) / 100))
            for k in 1...n {
                let t = Double(k) / Double(n)
                out.insert(cell(Coordinate(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                           longitude: a.longitude + (b.longitude - a.longitude) * t)))
            }
        }
        return out
    }

    static func contains(_ r: MapRegion, _ c: Cell) -> Bool {
        let p = center(c)
        return (r.minLatitude...r.maxLatitude).contains(p.latitude) && (r.minLongitude...r.maxLongitude).contains(p.longitude)
    }

    static func driven() -> Set<Cell> { DriveRecorder.load().reduce(into: Set<Cell>()) { $0.formUnion(cells(along: $1.points)) } }

    /// ROAD-10, ROAD-11: a drive counts once when at least two of its points are within 100 m
    /// of the path, sampled to about 200 points to keep the comparison cheap.
    static func timesDriven(_ path: [Coordinate], in drives: [Drive]) -> Int {
        let step = max(1, path.count / 200)
        let sampled = stride(from: 0, to: path.count, by: step).map { path[$0] }
        return drives.count { d in
            d.points.count { p in sampled.contains { p.distance(to: $0) < 100 } } >= 2
        }
    }
}

/// Shades the cells you have driven in view. Off when drive recording is off.
struct DrivenLayer: MapLayerProvider {
    var id: String { "driven_map" }
    static let maxItems = 400

    func items(in region: MapRegion) -> AsyncStream<[MapItem]> {
        AsyncStream { c in
            let task = Task.detached(priority: .utility) {
                guard UserDefaults.standard.bool(forKey: "recordDrives") else { c.yield([]); c.finish(); return }
                let cells = DrivenGrid.driven().filter { DrivenGrid.contains(region, $0) }.sorted { ($0.i, $0.j) < ($1.i, $1.j) }
                let every = max(1, cells.count / Self.maxItems)
                let shown = cells.enumerated().filter { $0.offset % every == 0 }.map(\.element)
                c.yield(shown.map { cell in
                    MapItem(id: "driven.\(cell.i).\(cell.j)", coordinate: DrivenGrid.center(cell), glyph: "driven", tint: .sodium,
                            title: String(localized: "Driven", bundle: .module), priority: 0)
                })
                c.finish()
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor func detail(for item: MapItem) -> AnyView? { nil }
}

/// The number: the share of rated-road cells in view that you have driven.
struct DrivenShare: View {
    let env: AppEnvironment
    let region: MapRegion
    @State private var share: (driven: Int, total: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if let share, share.total > 0 {
                SectionLabel("DRIVEN MAP", bundle: .module)
                Readout("\(share.driven * 100 / share.total)", unit: "%", label: "OF RATED ROADS IN VIEW", bundle: .module)
                    .padding(.horizontal, Space.margin)
                Text("\(share.driven) of \(share.total) stretches of road here. Counted on this phone only.", bundle: .module)
                    .typeStyle(.foot).foregroundStyle(Color.dust).padding(.horizontal, Space.margin)
            }
        }
        .task(id: region) {
            guard UserDefaults.standard.bool(forKey: "recordDrives") else { share = nil; return }
            let roads = (try? await env.roads.roads(in: region)) ?? []
            let r = region
            share = await Task.detached(priority: .utility) {
                let road = roads.reduce(into: Set<DrivenGrid.Cell>()) { $0.formUnion(DrivenGrid.cells(along: $1.path)) }
                    .filter { DrivenGrid.contains(r, $0) }
                return (road.intersection(DrivenGrid.driven()).count, road.count)
            }.value
        }
    }
}

struct RoadsLayer: MapLayerProvider {
    let env: AppEnvironment
    var id: String { "rated_roads" }

    func items(in region: MapRegion) -> AsyncStream<[MapItem]> {
        AsyncStream { c in
            let task = Task {
                let roads = (try? await env.roads.roads(in: region)) ?? []
                // SAFE-3: roads and authors the user reported stay hidden for them.
                let hidden = (try? await env.safety.reportedTargets()) ?? []
                c.yield(roads.compactMap { r in
                    guard !r.path.isEmpty,
                          !hidden.contains(ContentRef(kind: .road, id: r.id.description)),
                          !hidden.contains(ContentRef(kind: .user, id: r.authorID.description)) else { return nil }
                    return MapItem(id: r.id.description, coordinate: r.path[r.path.count / 2], glyph: "road", tint: .sodium, title: r.name, priority: 1)
                })
                c.finish()
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor func detail(for item: MapItem) -> AnyView? {
        RoadID(string: item.id).map { AnyView(RoadDetail(env: env, roadID: $0)) }
    }
}

// MARK: M11 Road detail

/// SOC-11: the sheet names up to three friends who rated it, each with their score —
/// "Omar ★4, Priya ★5" — then "and 2 more".
enum RoadFormat {
    /// The overall score is the mean of the three axes, rounded.
    static func score(_ r: RoadRating) -> Int { Int((Double(r.surface + r.scenery + r.traffic) / 3).rounded()) }

    static func friendsRated(_ rated: [(Friend, Int)]) -> String {
        let list = rated.prefix(3).map { "\($0.0.profile.displayName) ★\($0.1)" }.joined(separator: ", ")
        let more = rated.count - min(rated.count, 3)
        return more > 0 ? String(localized: "\(list) and \(more) more rated it", bundle: .module) : list
    }
}

struct RoadDetail: View {
    let env: AppEnvironment
    let roadID: RoadID
    @State private var road: Road?
    @State private var rating = RoadRating(surface: 3, scenery: 3, traffic: 3)
    @State private var friendRatings: [(Friend, Int)] = []
    @State private var ratingOpen = false
    @State private var done = 0
    @State private var error: String?
    @State private var failed = false
    @State private var me: UserID?
    @State private var blocked = false
    @State private var addingToLoop = false
    @State private var toast: ToastMessage?
    @State private var drivenCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s12) {
            if blocked {
                Text("You blocked the person who added this road.", bundle: .module).typeStyle(.body).foregroundStyle(Color.dust)
            } else if let r = road {
                HStack {
                    Text(verbatim: r.name).typeStyle(.title).foregroundStyle(Color.chalk)
                    Spacer()
                    if r.authorID != me {
                        Menu {
                            Button(String(localized: "Report", bundle: .module)) { env.router.open(.reportContent(ContentRef(kind: .road, id: r.id.description))) }
                            Button(String(localized: "Block", bundle: .module), role: .destructive) {
                                Task {
                                    do {
                                        try await env.safety.block(r.authorID)
                                        blocked = true
                                    } catch {
                                        self.error = message(for: error, fallback: String(localized: "Couldn't block them. Check your connection and try again.", bundle: .module))
                                    }
                                }
                            }
                        } label: { Image.symbol(Symbol.more).foregroundStyle(Color.chalk).frame(minWidth: Size.hitTarget, minHeight: Size.hitTarget) }
                        .accessibilityLabel(Text("More options", bundle: .module))
                    }
                }
                let len = Units.length(r.lengthMeters)
                Readout(len.value, unit: len.unit, label: "LENGTH", bundle: .module)
                bar("Surface", r.ratings.surface, count: r.ratings.count)
                bar("Scenery", r.ratings.scenery, count: r.ratings.count)
                bar("Traffic", r.ratings.traffic, count: r.ratings.count)
                if !friendRatings.isEmpty {
                    Text(verbatim: RoadFormat.friendsRated(friendRatings))
                        .typeStyle(.sub).foregroundStyle(Color.dust)
                }
                if drivenCount > 0 {
                    Text("You've driven this \(drivenCount)×", bundle: .module)
                        .typeStyle(.sub).foregroundStyle(Color.dust)
                }
                HStack(spacing: Space.s12) {
                    PrimaryButton("Drive it", bundle: .module) { if let start = r.path.first { env.router.open(.navigate(to: start, name: r.name)) } }
                    SecondaryButton("Rate", bundle: .module) { ratingOpen.toggle() }
                    // FEED-12: shares the road as a post.
                    SecondaryButton("Post it", bundle: .module) { env.router.open(.compose(road: r.id)) }
                }
                // ROAD-9: adds this road to one of your loops, or starts a new one with it.
                SecondaryButton("Add to a loop", bundle: .module) { addingToLoop = true }
                if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                if ratingOpen {
                    RatingSteppers(rating: $rating)
                    SecondaryButton("Save", bundle: .module) {
                        Task {
                            do {
                                try await env.roads.rate(roadID, rating)
                                error = nil
                                done += 1
                                ratingOpen = false
                                road = try? await env.roads.road(roadID)
                            } catch {
                                self.error = message(for: error, fallback: String(localized: "Couldn't save the rating. Check your connection and try again.", bundle: .module))
                            }
                        }
                    }
                }
            } else if failed {
                Text("Couldn't load this road.", bundle: .module).typeStyle(.body).foregroundStyle(Color.dust)
                SecondaryButton("Try again", bundle: .module) { Task { await load() } }
            } else {
                SkeletonRow()
            }
        }
        .padding(.horizontal, Space.margin)
        .haptic(.done, trigger: done)
        .toast($toast)
        .task { await load() }
        .sheet(isPresented: $addingToLoop) {
            if let r = road {
                AddToLoop(env: env, road: r) { name in
                    toast = ToastMessage(Text("Added to \(name)", bundle: .module))
                }
            }
        }
    }

    private func load() async {
        failed = false
        me = await env.auth.currentSession()?.userID
        road = try? await env.roads.road(roadID)
        // SAFE-3: a road or author the user reported is gone for them.
        if let r = road {
            let hidden = (try? await env.safety.reportedTargets()) ?? []
            if hidden.contains(ContentRef(kind: .road, id: r.id.description))
                || hidden.contains(ContentRef(kind: .user, id: r.authorID.description)) {
                road = nil
            } else {
                // SOC-11: friends who rated it; reported raters stay hidden (SAFE-3).
                let scores = Dictionary(uniqueKeysWithValues: (try? await env.roads.ratings(for: roadID)) ?? [])
                friendRatings = ((try? await env.friends.friends()) ?? []).compactMap { f in
                    guard let r = scores[f.id], !hidden.contains(ContentRef(kind: .user, id: f.id.description)) else { return nil }
                    return (f, RoadFormat.score(r))
                }
                let path = r.path
                drivenCount = await Task.detached(priority: .utility) { DrivenGrid.timesDriven(path, in: DriveRecorder.load()) }.value
            }
        }
        failed = road == nil
        if let mine = try? await env.roads.myRating(for: roadID) { rating = mine }
    }

    private func bar(_ title: LocalizedStringKey, _ value: Double, count: Int) -> some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack {
                Text(title, bundle: .module).typeStyle(.sub).foregroundStyle(Color.chalk)
                Spacer()
                Text(readout: count == 0 ? String(localized: "No ratings", bundle: .module)
                     : "\(Format.number(value, fractionDigits: 1)) · \(count.formatted(.number))", token: .readoutS).foregroundStyle(Color.dust)
                    .accessibilityLabel(count == 0 ? Text("No ratings", bundle: .module)
                        : Text("\(Format.number(value, fractionDigits: 1)) of 5 · \(count.formatted(.number)) ratings", bundle: .module))
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.curb)
                    Capsule().fill(Color.chalk).frame(width: g.size.width * value / 5)
                }
            }
            .frame(height: Size.rangeBar)
        }
    }
}

struct RatingSteppers: View {
    @Binding var rating: RoadRating
    var body: some View {
        VStack(spacing: 0) {
            stepper("Surface", $rating.surface)
            stepper("Scenery", $rating.scenery)
            stepper("Traffic", $rating.traffic)
        }
    }
    private func stepper(_ t: LocalizedStringKey, _ v: Binding<Int>) -> some View {
        Row(Text(t, bundle: .module), trailing: {
            Stepper(value: v, in: 1...5) { Text(verbatim: "\(v.wrappedValue)").typeStyle(.readoutM) }
                .accessibilityLabel(Text(t, bundle: .module))
                .accessibilityValue(Text("\(v.wrappedValue) of 5", bundle: .module))
        })
    }
}

// MARK: Drives

struct DrivesSection: MapSheetSection {
    let env: AppEnvironment
    var id: String { "drives" }
    var order: Int { 60 }
    @MainActor func view(region: MapRegion) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            ParkedRow(env: env)
            DrivenShare(env: env, region: region)
            DrivesView(env: env)
            LoopsList(env: env)
        })
    }
}

/// NAV-17: where the last drive ended; one tap navigates back to the car. Hidden while a
/// drive is in progress and when nothing has been recorded yet.
struct ParkedRow: View {
    let env: AppEnvironment
    @State private var drive: Drive?
    @State private var place = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let d = drive, let end = d.points.last {
                SectionLabel("PARKED", bundle: .module)
                Button { env.router.open(.navigate(to: end, name: place.isEmpty ? nil : place)) } label: {
                    Row(Text(verbatim: place.isEmpty ? String(localized: "Your last drive ended here", bundle: .module) : place),
                        subtitle: Text("Ended \((d.endedAt ?? d.startedAt).formatted(.relative(presentation: .named)))", bundle: .module),
                        trailing: { Disclosure() })
                }
                .buttonStyle(RowButtonStyle())
            }
        }
        .onAppear {
            guard !DriveRecorder.shared.isRecording else { return }
            drive = DriveRecorder.shared.drives().first
        }
        .task(id: drive?.id) {
            guard let end = drive?.points.last else { return }
            place = await Self.locality(end)
        }
    }

    /// City only: the end coordinate is reverse-geocoded once and only the locality is kept.
    /// Nonisolated so the non-Sendable placemarks never cross to the main actor.
    nonisolated private static func locality(_ c: Coordinate) async -> String {
        let marks = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude))
        return marks?.first?.locality ?? ""
    }
}

struct DrivesView: View {
    let env: AppEnvironment
    @State private var drives: [Drive] = []
    @State private var open: Drive?
    @State private var shared: SharedImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !drives.isEmpty {
                SectionLabel("YOUR DRIVES", bundle: .module)
                ForEach(drives.prefix(5)) { d in
                    HStack(spacing: 0) {
                        Button { open = d } label: {
                            Row(Text(verbatim: d.startedAt.formatted(date: .abbreviated, time: .shortened)),
                                trailing: { Text("Save a stretch", bundle: .module).typeStyle(.foot).foregroundStyle(Color.sodium) })
                        }
                        .buttonStyle(RowButtonStyle())
                        // ROAD-12: share the drive as a card.
                        IconButton(Symbol.share, label: "Share drive", bundle: .module) { share(d) }
                            .padding(.trailing, Space.margin)
                    }
                }
            }
        }
        .onAppear { drives = DriveRecorder.shared.drives() }
        .sheet(item: $open, onDismiss: { drives = DriveRecorder.shared.drives() }) { d in SaveStretch(env: env, drive: d) }
        .sheet(item: $shared) { ShareSheet(items: [$0.image]).presentationDetents([.medium, .large]) }
    }

    /// ROAD-12: renders the drive card and hands it to the share sheet.
    private func share(_ d: Drive) {
        if let image = DriveShare.render(drive: d, scale: displayScale) {
            shared = SharedImage(image: image)
        }
    }
}

struct SaveStretch: View {
    let env: AppEnvironment
    let drive: Drive
    @Environment(\.dismiss) private var dismiss
    @State private var from = 0.0
    @State private var to = 1.0
    @State private var name = ""
    @State private var rating = RoadRating(surface: 3, scenery: 3, traffic: 3)
    @State private var saving = false
    @State private var error: String?
    @State private var zones: [HomeZone] = []
    @State private var created: RoadID?

    /// ROAD-3: a stretch may not start or end inside one of your home zones.
    private var endsAtHome: Bool {
        guard let a = stretch.first, let b = stretch.last else { return false }
        return zones.contains { z in
            a.distance(to: z.center) <= Double(z.radiusMeters) || b.distance(to: z.center) <= Double(z.radiusMeters)
        }
    }

    private var stretch: [Coordinate] { Self.stretch(drive.points, from: from, to: to) }

    /// The points between the two handles (fractions of the trace), always at least two.
    static func stretch(_ points: [Coordinate], from: Double, to: Double) -> [Coordinate] {
        let n = points.count
        guard n > 1 else { return points }
        let a = min(Int(from * Double(n - 1)), n - 2), b = max(a + 1, Int(to * Double(n - 1)))
        return Array(points[a...min(b, n - 1)])
    }

    var body: some View {
        Sheet(Text("Save a road", bundle: .module)) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s16) {
                    Map {
                        MapPolyline(coordinates: drive.points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) })
                            .stroke(Color.dust, lineWidth: Size.Route.alternate)
                        MapPolyline(coordinates: stretch.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) })
                            .stroke(Color.sodium, lineWidth: Size.Route.selected)
                    }
                    .frame(height: Size.row * 4)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.r20))
                    .environment(\.colorScheme, .dark)
                    Text("Start", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                    Slider(value: $from, in: 0...max(0, to - 0.02)).tint(.sodium)
                        .accessibilityLabel(Text("Start of the stretch", bundle: .module))
                    Text("End", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                    Slider(value: $to, in: min(1, from + 0.02)...1).tint(.sodium)
                        .accessibilityLabel(Text("End of the stretch", bundle: .module))
                    Field("Name", text: $name, prompt: "Like 'Route 9 through the pines'", bundle: .module, limit: 50)
                    RatingSteppers(rating: $rating)
                    if endsAtHome {
                        Text("A road can't start or end in one of your home zones. Move the handles.", bundle: .module)
                            .typeStyle(.foot).foregroundStyle(Color.brake)
                    }
                    if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                    PrimaryButton("Save road", bundle: .module, isLoading: saving) {
                        guard !endsAtHome, !saving else { return }
                        saving = true
                        Task {
                            do {
                                let id: RoadID
                                if let created {
                                    id = created
                                } else {
                                    id = try await env.roads.createRoad(name: name, path: stretch).id
                                    created = id
                                }
                                try await env.roads.rate(id, rating)
                                dismiss()
                            } catch {
                                self.error = message(for: error, fallback: String(localized: "Couldn't save the road. Check your connection and try again.", bundle: .module))
                            }
                            saving = false
                        }
                    }
                    .disabled(name.isEmpty || stretch.count < 2 || endsAtHome)
                    DestructiveButton("Delete this drive", confirmTitle: "Delete drive", consequence: "The trace is removed from this phone.", bundle: .module) {
                        DriveRecorder.shared.delete(drive)
                        dismiss()
                    }
                }
                .padding(Space.margin)
            }
        }
        .presentationDetents([.large])
        .task { for await z in await env.location.homeZones() { zones = z } }
    }
}
