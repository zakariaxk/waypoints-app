import Core
import DesignSystem
import MapKit
import Network
import SwiftUI

// MARK: M7 Driver peek

struct DriverPeek: View {
    let model: MapModel
    let entity: Entity
    @State private var whyOpen = false
    @State private var confirmRemove = false

    var body: some View {
        if let friend = model.friend(uid: entity.uid), entity.info?.relation != .nearby {
            friendPeek(friend)
        } else {
            strangerPeek
        }
    }

    private func friendPeek(_ f: Friend) -> some View {
        VStack(alignment: .leading, spacing: Space.s12) {
            HStack(spacing: Space.s12) {
                Avatar(name: f.profile.displayName, size: .s64)
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(verbatim: f.profile.displayName).typeStyle(.title).foregroundStyle(Color.chalk)
                    Text(verbatim: "@\(f.profile.handle)").typeStyle(.sub).foregroundStyle(Color.dust)
                    if let car = f.primaryCar {
                        CarBadge(car.shortLabel, icon: f.profile.markerIcon, paint: car.paint)
                    }
                }
                Spacer()
                Menu {
                    Button { model.env.router.open(.profile(f.profile.userID)) } label: { Text("View profile", bundle: .module) }
                    Button { model.inviteToConvoy(f.profile.userID) } label: { Text("Invite to convoy", bundle: .module) }
                    Button(role: .destructive) { confirmRemove = true } label: { Text("Remove friend", bundle: .module) }
                    Button(role: .destructive) {
                        Task {
                            do {
                                try await model.env.safety.block(f.profile.userID)
                                model.selection = nil
                            } catch {
                                model.toast = ToastMessage(Text("Couldn't block. Check your connection and try again.", bundle: .module))
                            }
                        }
                    } label: { Text("Block", bundle: .module) }
                    Button { model.env.router.open(.reportContent(.user(f.profile.userID))) } label: { Text("Report", bundle: .module) }
                } label: { Image.symbol(Symbol.more).foregroundStyle(Color.chalk).frame(width: Size.hitTarget, height: Size.hitTarget) }
                    .accessibilityLabel(Text("More", bundle: .module))
            }
            Text(readout: "\(model.distanceLine(to: entity.coordinate)) · " + (entity.tier == .approximate
                 ? String(localized: "approximate", bundle: .module)
                 : entity.staleness < 60 ? String(localized: "updated now", bundle: .module)
                 : String(localized: "updated \(Int(entity.staleness / 60)) min ago", bundle: .module)),
                 token: .readoutS).foregroundStyle(Color.dust)
            HStack(spacing: Space.s12) {
                PrimaryButton("Directions", bundle: .module) {
                    model.env.router.open(.navigate(to: entity.coordinate, name: f.profile.displayName))
                }
                SecondaryButton("Message", bundle: .module) {
                    Task {
                        do {
                            let thread = try await model.env.messages.openThread(with: f.profile.userID, listing: nil)
                            model.env.router.open(.thread(thread.id))
                        } catch {
                            model.toast = ToastMessage(Text("Couldn't open the conversation. Check your connection and try again.", bundle: .module))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Space.margin)
        .confirmationDialog(Text("Remove \(f.profile.displayName) as a friend?", bundle: .module), isPresented: $confirmRemove,
                            titleVisibility: .visible) {
            Button(role: .destructive) {
                Task {
                    do {
                        try await model.env.friends.remove(f.profile.userID)
                        model.selection = nil
                    } catch {
                        model.toast = ToastMessage(Text("Couldn't remove the friend. Check your connection and try again.", bundle: .module))
                    }
                }
            } label: { Text("Remove friend", bundle: .module) }
        }
    }

    private var strangerPeek: some View {
        VStack(alignment: .leading, spacing: Space.s12) {
            HStack(spacing: Space.s12) {
                SilhouetteIcon(entity.info?.markerIcon ?? "coupe", paint: .dust).frame(width: Size.Marker.you, height: Size.Marker.you)
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text("A driver nearby", bundle: .module).typeStyle(.title).foregroundStyle(Color.chalk)
                    Text("Approximate location", bundle: .module).typeStyle(.sub).foregroundStyle(Color.dust)
                }
            }
            QuietButton("Why can't I see more?", bundle: .module) { whyOpen.toggle() }
            if whyOpen {
                Text("Drivers who aren't your friends choose whether to show up at all, and when they do, only a half-mile area is shared. Your own setting works the same way.", bundle: .module)
                    .typeStyle(.sub).foregroundStyle(Color.dust)
                QuietButton("Your privacy settings", bundle: .module) { model.env.router.open(.settingsPrivacy) }
            }
        }
        .padding(.horizontal, Space.margin)
    }
}

// MARK: M8 Layers

struct LayersSheet: View {
    @Bindable var model: MapModel
    let openMarkerPicker: () -> Void

    var body: some View {
        Sheet(Text("Layers", bundle: .module)) {
            ScrollView {
                VStack(spacing: 0) {
                    toggle("Friends", "friends")
                    toggle("Drivers nearby", "nearby")
                    ForEach(model.registry.mapLayers, id: \.id) { provider in
                        toggle(LocalizedStringKey(MapIconSet.title(provider.id)), provider.id)
                    }
                    toggle("Traffic", "traffic")
                    SectionLabel("YOUR MARKER", bundle: .module)
                    Button(action: openMarkerPicker) {
                        Row(Text("Icon and trail", bundle: .module), leading: {
                            SilhouetteIcon(model.profile?.markerIcon ?? "coupe", paint: model.primaryCar?.paint ?? .dust)
                                .frame(width: Size.Marker.stranger, height: Size.Marker.stranger)
                        }, trailing: { Disclosure() })
                    }
                    .buttonStyle(RowButtonStyle())
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func toggle(_ title: LocalizedStringKey, _ key: String) -> some View {
        Row(Text(title, bundle: .module), trailing: {
            Toggle("", isOn: Binding(get: { model.isOn(key) }, set: { model.layers[key] = $0 })).labelsHidden().tint(.sodium)
        })
    }
}

// MARK: M10 Marker picker

struct MarkerPicker: View {
    let model: MapModel
    /// 0 icons, 1 trails.
    @State var tab = 0
    @State private var progress: [AchievementProgress] = []
    @State private var requirement: String?
    @State private var tick = 0
    @State private var working = false

    /// What earns each unlock, by achievement key (`Unlock.all`, plan 9.8 and W5-5).
    static let requirements: [String: String] = [
        "first_meet": String(localized: "First meet: RSVP Going and show up.", bundle: .module),
        "host_3": String(localized: "Host 3 meets with at least 5 people checked in.", bundle: .module),
        "reports_10": String(localized: "Rally: get 10 reports confirmed.", bundle: .module),
        "reports_50": String(localized: "Get 50 reports confirmed.", bundle: .module),
        "spots_25": String(localized: "Spot 25 different models.", bundle: .module),
        "spots_100": String(localized: "Spot 100 different models.", bundle: .module),
        "roads_5": String(localized: "Rate 5 roads.", bundle: .module),
        "build_10": String(localized: "Log 10 timeline entries on one car.", bundle: .module),
        "showdown_top10": String(localized: "Get a car into the weekly top 10 of its class.", bundle: .module),
        "convoy_lead": String(localized: "Lead a convoy of 5 or more to its destination.", bundle: .module),
        "strip_12s": String(localized: "Run a virtual quarter mile under 12 seconds.", bundle: .module),
        "strip_10s": String(localized: "Run a virtual quarter mile under 10 seconds.", bundle: .module),
        "teams_join": String(localized: "Join a team.", bundle: .module),
        "meets_5": String(localized: "Go to 5 meets.", bundle: .module),
        "friends_5": String(localized: "Add 5 friends.", bundle: .module),
        "convoy_3": String(localized: "Drive in 3 convoys.", bundle: .module),
        "listing_1": String(localized: "List something in the market.", bundle: .module),
        "showdown_50": String(localized: "Judge 50 Showdown pairs.", bundle: .module),
        "build_25": String(localized: "Log 25 timeline entries.", bundle: .module),
        "venue_5": String(localized: "Add 5 venue notes.", bundle: .module),
        "reports_1": String(localized: "Post your first report.", bundle: .module),
        "meets_1": String(localized: "Go to a meet.", bundle: .module),
        "convoy_1": String(localized: "Drive in a convoy.", bundle: .module),
        "spots_5": String(localized: "Spot 5 models.", bundle: .module),
        "strip_1": String(localized: "Run the strip once.", bundle: .module),
        "roads_1": String(localized: "Rate a road.", bundle: .module),
        "posts_5": String(localized: "Post 5 videos.", bundle: .module),
    ]

    var body: some View {
        Sheet(Text("Your marker", bundle: .module)) {
            VStack(spacing: Space.s16) {
                VehicleMarker(icon: model.profile?.markerIcon ?? "coupe", paint: model.primaryCar?.paint ?? .dust, role: .you)
                    .scaleEffect(2)
                    .frame(height: Size.Marker.you * 2.5).accessibilityHidden(true)
                    .frame(maxWidth: .infinity)
                    .background(Color.asphalt, in: RoundedRectangle(cornerRadius: Radius.r20))
                if let requirement {
                    Text(verbatim: requirement).typeStyle(.sub).foregroundStyle(Color.sodium)
                }
                SegmentedSwitch(selection: $tab, options: [(0, "Icon"), (1, "Trail")], bundle: .module)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .top), count: 4), spacing: Space.s16) {
                        ForEach(tab == 0 ? MapGlyph.freeVehicles.map(\.name) + MapIconSet.earnedVehicles : MapIconSet.trails,
                                id: \.self) { name in cell(name) }
                    }
                }
            }
            .padding(.horizontal, Space.margin)
        }
        .presentationDetents([.large])
        .haptic(.tick, trigger: tick)
        .task { progress = (try? await model.env.progress.myProgress()) ?? [] }
    }

    /// Puts `name` on as your icon or trail; nil when it worked, else the line to show.
    static func wear(_ name: String, trail: Bool, env: AppEnvironment) async -> String? {
        do {
            try await env.profiles.updateMyProfile(trail ? ProfileUpdate(markerTrail: name) : ProfileUpdate(markerIcon: name))
            return nil
        } catch {
            return String(localized: "Couldn't change your marker. Check your connection and try again.", bundle: .module)
        }
    }

    /// What earns a locked marker, with how far along you are when progress knows.
    static func locked(_ name: String, progress: [AchievementProgress]) -> String? {
        guard let key = Unlock.byName[name]?.key, let text = requirements[key] else { return nil }
        let p = progress.first { $0.key == key }
        return p.map { String(localized: "\(text) You're at \($0.current).", bundle: .module) } ?? text
    }

    private func unlocked(_ name: String) -> Bool {
        guard let u = Unlock.byName[name] else { return true }
        return progress.first { $0.key == u.key }?.earnedAt != nil
    }

    private func cell(_ name: String) -> some View {
        let open = unlocked(name)
        let isCurrent = tab == 0 ? model.profile?.markerIcon == name : model.profile?.markerTrail == name
        return Button {
            if open {
                guard !working else { return }
                working = true
                tick += 1
                requirement = nil
                let trail = tab == 1
                Task {
                    requirement = await Self.wear(name, trail: trail, env: model.env)
                    working = false
                }
            } else {
                requirement = Self.locked(name, progress: progress)
            }
        } label: {
            VStack(spacing: Space.s4) {
                ZStack(alignment: .bottomTrailing) {
                    if tab == 0 {
                        SilhouetteIcon(name, paint: open ? (model.primaryCar?.paint ?? .chalk) : .curb)
                            .frame(width: Size.Marker.friend, height: Size.Marker.friend)
                    } else {
                        TrailMark(name)
                            .frame(width: Size.Marker.friend, height: Size.Marker.friend)
                            .opacity(open ? 1 : Opacity.inactive)
                    }
                    if !open { Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(Color.gravel).accessibilityHidden(true) }
                }
                Text(verbatim: MapIconSet.title(name)).typeStyle(.foot).foregroundStyle(Color.dust)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: Size.row)
            .background((model.profile?.markerIcon == name || model.profile?.markerTrail == name) ? Color.sodiumDim : Color.clear,
                        in: RoundedRectangle(cornerRadius: Radius.r12))
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(open ? Text(verbatim: MapIconSet.title(name)) : Text("\(MapIconSet.title(name)), locked", bundle: .module))
        .accessibilityAddTraits(open && isCurrent ? .isSelected : [])
    }
}

// MARK: M2 Search

@MainActor
@Observable
final class SearchModel: NSObject, MKLocalSearchCompleterDelegate {
    var query = "" { didSet { completer.queryFragment = query } }
    struct Place: Hashable, Sendable { var title: String; var subtitle: String }
    var results: [Place] = []
    var people: [Profile] = []
    var meets: [Meet] = []
    /// Search needs the network; offline it shows recents only (NAV-1).
    var online = true
    var lookupFailed = false
    @ObservationIgnored private let completer = MKLocalSearchCompleter()
    @ObservationIgnored private var monitor: NWPathMonitor?

    func watchNetwork() {
        guard monitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { @Sendable [weak self] path in
            let ok = path.status == .satisfied
            Task { @MainActor [weak self] in self?.online = ok }
        }
        m.start(queue: .global(qos: .utility))
        monitor = m
    }

    func stopWatching() {
        monitor?.cancel()
        monitor = nil
    }

    func configure(region: MapRegion) {
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
        completer.region = MKCoordinateRegion(center: region.center.cl,
                                              span: MKCoordinateSpan(latitudeDelta: region.latitudeDelta, longitudeDelta: region.longitudeDelta))
    }

    /// The first match for a place search, as plain values: MapKit's response is not Sendable,
    /// so the call runs off the main actor.
    nonisolated static func place(_ request: sending MKLocalSearch.Request) async -> (name: String?, at: Coordinate)? {
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else { return nil }
        let c = item.placemark.coordinate
        return (item.name, Coordinate(latitude: c.latitude, longitude: c.longitude))
    }

    /// Recent searches, newest first, stored as newline-separated text.
    static func recents(_ raw: String) -> [String] { raw.split(separator: "\n").map(String.init) }

    /// `title` moved to the front, without duplicates, the last five kept (M2 "Recent").
    static func recents(adding title: String, to raw: String) -> String {
        ([title] + recents(raw).filter { $0 != title }).prefix(5).joined(separator: "\n")
    }

    /// Meets that have not ended or been cancelled, soonest first. SAFE-3: meets and hosts the
    /// user reported stay hidden.
    static func upcoming(_ meets: [Meet], hiding reported: Set<ContentRef>, now: Date = .now) -> [Meet] {
        meets.filter {
            $0.cancelledAt == nil && $0.endsAt > now
                && !reported.contains(ContentRef(kind: .meet, id: $0.id.description))
                && !reported.contains(.user($0.hostID))
        }
        .sorted { $0.startsAt < $1.startsAt }
    }

    /// "Meets tonight": upcoming meets that start before the end of today.
    static func tonight(_ upcoming: [Meet], now: Date = .now, calendar: Calendar = .current) -> [Meet] {
        guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return [] }
        return upcoming.filter { $0.startsAt < end }
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let r = completer.results.prefix(10).map { Place(title: $0.title, subtitle: $0.subtitle) }
        MainActor.assumeIsolated { self.results = r }
    }
}

struct SearchView: View {
    let model: MapModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = SearchModel()
    @State private var upcoming: [Meet] = []
    @State private var savedRoads: [Road] = []
    /// SAFE-3: people and meets the user reported stay hidden from results too.
    @State private var reported: Set<ContentRef> = []
    @FocusState private var focused: Bool
    @AppStorage("map.recents") private var recentsRaw = ""

    private var recents: [String] { SearchModel.recents(recentsRaw) }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if search.query.isEmpty {
                        if !recents.isEmpty {
                            SectionLabel("Recent", bundle: .module)
                            ForEach(recents.prefix(5), id: \.self) { r in
                                Button { search.query = r } label: { Row(Text(verbatim: r)) }.buttonStyle(RowButtonStyle())
                            }
                        }
                        if !search.online {
                            offlineLine
                        } else {
                            let tonight = SearchModel.tonight(upcoming)
                            if !tonight.isEmpty {
                                SectionLabel("Meets tonight", bundle: .module)
                                ForEach(tonight.prefix(3)) { meetRow($0) }
                            }
                            if !savedRoads.isEmpty {
                                SectionLabel("Saved roads", bundle: .module)
                                ForEach(savedRoads.prefix(3)) { roadRow($0) }
                            }
                        }
                    } else if !search.online {
                        offlineLine
                    } else {
                        if search.lookupFailed {
                            Text("Couldn't find that place. Try again.", bundle: .module).typeStyle(.sub).foregroundStyle(Color.brake).padding(Space.margin)
                        }
                        ForEach(search.results, id: \.self) { r in
                            Button { pick(r) } label: {
                                Row(Text(verbatim: r.title), subtitle: Text(verbatim: r.subtitle))
                            }
                            .buttonStyle(RowButtonStyle())
                        }
                        if !search.people.isEmpty {
                            SectionLabel("People", bundle: .module)
                            ForEach(search.people) { p in
                                Button {
                                    dismiss()
                                    model.env.router.open(.profile(p.userID))
                                } label: {
                                    Row(Text(verbatim: p.displayName), subtitle: Text(verbatim: "@\(p.handle)"), leading: {
                                        Avatar(name: p.displayName, size: .s40)
                                    })
                                }
                                .buttonStyle(RowButtonStyle())
                            }
                        }
                        let meets = upcoming.filter { $0.title.localizedCaseInsensitiveContains(search.query) }
                        if !meets.isEmpty {
                            SectionLabel("Meets", bundle: .module)
                            ForEach(meets) { meetRow($0) }
                        }
                        if search.results.isEmpty && search.people.isEmpty && meets.isEmpty {
                            Text("Nothing found for '\(search.query)'.", bundle: .module).typeStyle(.sub).foregroundStyle(Color.dust).padding(Space.margin)
                        }
                    }
                }
            }
            .background(Color.asphalt.ignoresSafeArea())
            .safeAreaInset(edge: .top) {
                HStack(alignment: .bottom, spacing: Space.s12) {
                    Field("Search", text: $search.query, prompt: "Where to?", bundle: .module).focused($focused)
                    QuietButton("Cancel", bundle: .module) { dismiss() }.frame(minHeight: Size.control)
                }
                .padding(.horizontal, Space.margin)
                .padding(.bottom, Space.s8)
                .background(Color.asphalt)
            }
        }
        .onAppear { focused = true; search.configure(region: model.region); search.watchNetwork() }
        .onDisappear { search.stopWatching() }
        .task {
            reported = (try? await model.env.safety.reportedTargets()) ?? []
            upcoming = SearchModel.upcoming((try? await model.env.meets.meets(in: model.region)) ?? [], hiding: reported)
        }
        .task {
            guard let me = await model.env.auth.currentSession()?.userID else { return }
            savedRoads = (try? await model.env.roads.roads(by: me)) ?? []
        }
        .task(id: search.query) {
            guard search.query.count >= 2 else { search.people = []; return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let found = (try? await model.env.profiles.search(search.query, limit: 5)) ?? []
            guard !Task.isCancelled else { return }
            search.people = found.filter { !reported.contains(ContentRef(kind: .user, id: $0.userID.description)) }
        }
    }

    private var offlineLine: some View {
        Text("Search needs a connection.", bundle: .module).typeStyle(.sub).foregroundStyle(Color.dust).padding(Space.margin)
    }

    /// A saved road opens directions to where it starts.
    private func roadRow(_ r: Road) -> some View {
        Button {
            guard let start = r.path.first else { return }
            dismiss()
            model.env.router.open(.navigate(to: start, name: r.name))
        } label: {
            Row(Text(verbatim: r.name), trailing: {
                Text(readout: Self.length(r.lengthMeters), token: .readoutS)
            })
        }
        .buttonStyle(RowButtonStyle())
    }

    /// Road length in miles or kilometres by locale (SET-3).
    static func length(_ meters: Int) -> String {
        let unit: UnitLength = Locale.current.measurementSystem == .metric ? .kilometers : .miles
        return Measurement(value: Double(meters), unit: UnitLength.meters).converted(to: unit)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))))
    }

    private func meetRow(_ m: Meet) -> some View {
        Button {
            dismiss()
            model.env.router.open(.meet(m.id))
        } label: {
            Row(Text(verbatim: m.title), trailing: {
                Text(readout: m.startsAt.formatted(date: .omitted, time: .shortened), token: .readoutS)
            })
        }
        .buttonStyle(RowButtonStyle())
    }

    private func pick(_ completion: SearchModel.Place) {
        recentsRaw = SearchModel.recents(adding: completion.title, to: recentsRaw)
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = "\(completion.title) \(completion.subtitle)"
        search.lookupFailed = false
        Task {
            guard let place = await SearchModel.place(request) else {
                search.lookupFailed = true
                return
            }
            dismiss()
            model.env.router.open(.navigate(to: place.at, name: place.name))
        }
    }
}
