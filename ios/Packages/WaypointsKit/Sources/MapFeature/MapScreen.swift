import Core
import DesignSystem
import MapKit
import SwiftUI

/// M1 Map.
struct MapScreen: View {
    @Bindable var model: MapModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var seededFallback = false
    @State private var detent: Detent = .peek
    @State private var showLayers = false
    @State private var showSearch = false
    @State private var showMarkerPicker = false
    @State private var addPoint: Coordinate?
    @State private var dragOffset: CGFloat = 0
    @State private var passenger = false

    /// Above 8 km/h the add button hides unless a passenger confirms (plan 10.3 M4).
    private var moving: Bool { (model.me?.speed ?? 0) > 8 / 3.6 }

    enum Detent { case peek, medium, large }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                map
                overlays
                panel(height: geo.size.height)
            }
        }
        .connectionBanner(model.banner)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showLayers) { LayersSheet(model: model) { showLayers = false; showMarkerPicker = true } }
        .sheet(isPresented: $showMarkerPicker) { MarkerPicker(model: model) }
        .fullScreenCover(isPresented: $showSearch) { SearchView(model: model) }
        .onChange(of: model.recenterTick) {
            withMotion(.standard, reduceMotion: reduceMotion) {
                position = .userLocation(followsHeading: model.follow == .heading, fallback: .automatic)
            }
        }
        .onChange(of: moving) { if !moving { passenger = false } }
        .onChange(of: model.me?.coordinate) {
            // STORE-1: until CoreLocation delivers a fix, .userLocation sits on its fallback —
            // .automatic is a wide regional view. Aim the fallback at the first location
            // sample so the map opens close on the driver on any simulator.
            guard let me = model.me?.coordinate, !seededFallback else { return }
            seededFallback = true
            position = .userLocation(followsHeading: model.follow == .heading,
                                     fallback: .region(MKCoordinateRegion(center: me.cl,
                                                                          span: MKCoordinateSpan(latitudeDelta: 0.08, longitudeDelta: 0.08))))
        }
        .onChange(of: model.selection) {
            guard let selection = model.selection else { return }
            detent = .medium
            switch selection {
            case let .entity(uid):
                if let c = model.entities.first(where: { $0.uid == uid })?.coordinate { focus(c, zoom: 1) }
            case let .item(provider, id):
                if let c = model.items[provider]?.first(where: { $0.id == id })?.coordinate { focus(c, zoom: 1) }
            }
        }
        .toast($model.toast)
    }

    private func focus(_ c: Coordinate, zoom: Double) {
        model.follow = .none
        withAnimation(reduceMotion ? Motion.crossfade : .easeInOut(duration: Timing.camera)) {
            position = .region(MKCoordinateRegion(center: c.cl, span: MKCoordinateSpan(
                latitudeDelta: model.region.latitudeDelta / zoom, longitudeDelta: model.region.longitudeDelta / zoom)))
        }
    }

    // MARK: Map

    private var map: some View {
        let groups = model.groups
        return MapReader { proxy in
            Map(position: $position) {
                if model.authorization.allowsUse, let me = model.me {
                    Annotation("", coordinate: me.coordinate.cl, anchor: .center) {
                        VehicleMarker(icon: model.profile?.markerIcon ?? "coupe", paint: model.primaryCar?.paint ?? .dust,
                                      role: .you, heading: me.speed > 2.2 ? me.heading : nil, moving: me.speed > 2.2,
                                      trail: model.profile?.markerTrail)
                    }
                    .annotationTitles(.hidden)
                }
                ForEach(groups.compactMap { $0.members.count == 1 ? $0.members[0] : nil }) { e in
                    Annotation("", coordinate: e.coordinate.cl, anchor: .center) {
                        Button { model.selection = .entity(e.uid) } label: { marker(for: e) }
                            .buttonStyle(PressScaleStyle())
                    }
                    .annotationTitles(.hidden)
                }
                ForEach(groups.filter { $0.members.count > 1 }) { g in
                    Annotation("", coordinate: g.center.cl, anchor: .center) {
                        Button { focus(g.center, zoom: 2) } label: { cluster(g) }
                            .buttonStyle(PressScaleStyle())
                    }
                    .annotationTitles(.hidden)
                }
                if model.showsCells {
                    ForEach(model.cells, id: \.h3) { cell in
                        Annotation("", coordinate: cell.coordinate.cl, anchor: .center) {
                            Button { focus(cell.coordinate, zoom: 4) } label: { ClusterMarker(count: cell.count) }
                                .buttonStyle(PressScaleStyle())
                        }
                        .annotationTitles(.hidden)
                    }
                }
                ForEach(model.registry.mapLayers, id: \.id) { provider in
                    if model.isOn(provider.id) {
                        ForEach(model.paths[provider.id] ?? []) { path in
                            MapPolyline(coordinates: path.coordinates.map(\.cl))
                                .stroke(path.tint.color, style: StrokeStyle(lineWidth: Space.s4, lineCap: .round, lineJoin: .round))
                        }
                        ForEach(model.items[provider.id] ?? []) { item in
                            Annotation(item.title ?? "", coordinate: item.coordinate.cl, anchor: .center) {
                                Button { model.selection = .item(provider: provider.id, id: item.id) } label: {
                                    MapItemView(item: item, selected: model.selection == .item(provider: provider.id, id: item.id))
                                }
                                .buttonStyle(PressScaleStyle())
                            }
                            .annotationTitles(.hidden)
                        }
                    }
                }
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted,
                                pointsOfInterest: .including([.gasStation, .parking, .evCharger, .carRental]),
                                showsTraffic: model.isOn("traffic")))
            .mapControls {}
            .environment(\.colorScheme, .dark)
            .onMapCameraChange(frequency: .onEnd) { ctx in
                let r = ctx.region
                if position.positionedByUser, model.follow != .none { model.follow = .none }
                model.cameraSettled(MapRegion(center: Coordinate(latitude: r.center.latitude, longitude: r.center.longitude),
                                              latitudeDelta: r.span.latitudeDelta, longitudeDelta: r.span.longitudeDelta))
            }
            .gesture(LongPressGesture(minimumDuration: 0.5).sequenced(before: DragGesture(minimumDistance: 0))
                .onEnded { value in
                    if case let .second(true, drag?) = value, let c = proxy.convert(drag.location, from: .local) {
                        addPoint = Coordinate(latitude: c.latitude, longitude: c.longitude)
                    }
                })
        }
        .ignoresSafeArea(edges: .top)
    }

    @ViewBuilder private func marker(for e: Entity) -> some View {
        let selected = model.selection == .entity(e.uid)
        let paint = e.info.map { Color(rgb: $0.paintRGB) } ?? .dust
        let icon = e.info?.markerIcon.isEmpty == false ? e.info!.markerIcon : "coupe"
        let line = model.distanceLine(to: e.coordinate)
        let place: String? = line.isEmpty ? nil : line
        // Connecting (MAP-13): every marker draws from the last snapshot at half opacity.
        Group {
            switch (e.info?.relation, e.tier) {
            case (.nearby?, _):
                VehicleMarker(icon: icon, paint: .dust, role: .stranger, selected: selected, detail: place)
            case (_, .approximate):
                VehicleMarker(icon: icon, paint: paint, role: .approximate, staleness: e.staleness, selected: selected, detail: place)
            default:
                VehicleMarker(icon: icon, paint: paint, role: .friend(name: e.info?.displayName ?? ""), heading: e.heading,
                              moving: e.moving, staleness: e.staleness, selected: selected, trail: e.info?.markerTrail, detail: place)
            }
        }
        .opacity(model.hasLiveBatch ? 1 : Opacity.connecting)
    }

    /// A cluster: the count circle with its two highest-priority silhouettes peeking from behind (plan 9.8).
    private func cluster(_ g: EntityGroup) -> some View {
        ZStack {
            ForEach(Array(g.peeks.enumerated()), id: \.element.uid) { i, e in
                SilhouetteIcon(e.info?.markerIcon.isEmpty == false ? e.info!.markerIcon : "coupe",
                               paint: e.info?.relation == .nearby ? .dust : e.info.map { Color(rgb: $0.paintRGB) } ?? .dust)
                    .frame(width: Size.Marker.stranger, height: Size.Marker.stranger)
                    .offset(x: i == 0 ? -Space.s16 : Space.s16, y: -Space.s12)
            }
            ClusterMarker(count: g.members.count)
        }
        .opacity(model.hasLiveBatch ? 1 : Opacity.connecting)
    }

    // MARK: Floating controls

    private var overlays: some View {
        VStack(spacing: Space.s8) {
            HStack(alignment: .top, spacing: Space.s12) {
                avatar
                Button { showSearch = true } label: {
                    HStack {
                        Image.symbol(Symbol.search).foregroundStyle(Color.dust)
                        Text("Where to?", bundle: .module).typeStyle(.body).foregroundStyle(Color.dust)
                        Spacer()
                    }
                    .padding(.horizontal, Space.s16)
                    .frame(minHeight: Size.hitTarget)
                    .overMapMaterial(in: RoundedRectangle(cornerRadius: Radius.r12))
                    .contentShape(RoundedRectangle(cornerRadius: Radius.r12))
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityLabel(Text("Search", bundle: .module))
            }
            if model.showsCells {
                Text("Zoom in to see drivers.", bundle: .module).typeStyle(.foot).foregroundStyle(Color.chalk)
                    .padding(.horizontal, Space.s12).padding(.vertical, Space.s4)
                    .overMapMaterial(in: RoundedRectangle(cornerRadius: Radius.r6))
            }
            HStack {
                Spacer()
                VStack(spacing: Space.s8) {
                    IconButton("square.3.layers.3d", label: "Layers", bundle: .module, style: .overMap) { showLayers = true }
                    IconButton(model.follow == .heading ? "location.north.line.fill" : model.follow == .follow ? "location.fill" : "location",
                               label: "Recenter", bundle: .module, style: .overMap) { model.recenter() }
                }
            }
            Spacer()
            HStack {
                Spacer()
                if moving && !passenger && !model.registry.mapActions.isEmpty {
                    QuietButton("I'm a passenger", bundle: .module) { passenger = true }
                        .padding(.horizontal, Space.s12)
                        .overMapMaterial(in: RoundedRectangle(cornerRadius: Radius.r12))
                } else if !model.registry.mapActions.isEmpty {
                    Menu {
                        ForEach(model.registry.mapActions, id: \.id) { action in
                            Button { action.perform(at: model.region.center, router: model.env.router) } label: {
                                Label { Text(verbatim: action.title) } icon: { AddMenuIcon(action.symbol) }
                            }
                        }
                    } label: {
                        Image.symbol(Symbol.add)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Color.asphalt)
                            .frame(width: Size.control, height: Size.control)
                            .background(Color.sodium, in: Circle())
                            .mapShadow()
                    }
                    .buttonStyle(PressScaleStyle())
                    .accessibilityLabel(Text("Add", bundle: .module))
                }
            }
            .padding(.bottom, Size.row * 1.7 + Space.s12)
        }
        .padding(.horizontal, Space.margin)
        .padding(.top, Space.s8)
        .confirmationDialog(Text("Add here", bundle: .module), isPresented: Binding(get: { addPoint != nil }, set: { if !$0 { addPoint = nil } })) {
            ForEach(model.registry.mapActions, id: \.id) { action in
                Button(action.title) {
                    if let p = addPoint { action.perform(at: p, router: model.env.router) }
                    addPoint = nil
                }
            }
        }
    }

    private var avatar: some View {
        let ghost = model.privacy.isGhost()
        let sharing = model.authorization.allowsUse && !ghost
        return Button { model.env.router.open(.settingsPrivacy) } label: {
            Avatar(name: model.profile?.displayName ?? "", url: nil, size: .s40)
                .overlay(Circle().strokeBorder(sharing ? Color.go : Color.dust,
                                               style: StrokeStyle(lineWidth: Size.Marker.ring, dash: ghost ? [3, 3] : [])))
                .mapShadow()
                .frame(width: Size.hitTarget, height: Size.hitTarget)
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle())
        .contextMenu {
            if ghost {
                Button { model.setGhost(until: nil) } label: { Text("Stop ghost mode", bundle: .module) }
            } else {
                Button { model.setGhost(until: .now.addingTimeInterval(3600)) } label: { Text("Go ghost for 1 hour", bundle: .module) }
                Button { model.setGhost(until: Self.tomorrowSix()) } label: { Text("Until tomorrow", bundle: .module) }
                Button { model.setGhost(until: .distantFuture) } label: { Text("Until I turn it off", bundle: .module) }
            }
        }
        .accessibilityLabel(ghost ? Text("Ghost mode on. Privacy settings", bundle: .module) : Text("Privacy settings", bundle: .module))
    }

    /// "Until tomorrow": 6:00 the next morning.
    static func tomorrowSix(from now: Date = .now, calendar cal: Calendar = .current) -> Date {
        let t = cal.date(byAdding: .day, value: 1, to: now) ?? now
        return cal.date(bySettingHour: 6, minute: 0, second: 0, of: t) ?? t
    }

    // MARK: Panel (the map sheet)

    private func panel(height: CGFloat) -> some View {
        let target: CGFloat = switch detent {
        case .peek: Size.row * 1.7
        case .medium: height * 0.45
        case .large: height * 0.88
        }
        let h = max(Size.row * 1.7, min(height * 0.92, target - dragOffset))
        return VStack(spacing: 0) {
            Capsule().fill(Color.gravel).frame(width: Size.hitTarget * 0.8, height: Space.s4).padding(.top, Space.s8)
                .frame(minWidth: Size.hitTarget, minHeight: Size.hitTarget)
                .contentShape(Rectangle())
                .accessibilityElement()
                .accessibilityLabel(Text("Map sheet", bundle: .module))
                .accessibilityValue(detent == .peek ? Text("Collapsed", bundle: .module)
                                    : detent == .medium ? Text("Half height", bundle: .module) : Text("Full height", bundle: .module))
                .accessibilityAdjustableAction { direction in
                    withMotion(.sheet, reduceMotion: reduceMotion) {
                        switch (direction, detent) {
                        case (.increment, .peek): detent = .medium
                        case (.increment, .medium): detent = .large
                        case (.decrement, .large): detent = .medium
                        case (.decrement, .medium): detent = .peek
                        default: break
                        }
                    }
                }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let selection = model.selection {
                        HStack {
                            IconButton(Symbol.back, label: "Back", bundle: .module) { model.selection = nil; detent = .peek }
                            Spacer()
                        }
                        .padding(.horizontal, Space.s8)
                        detail(for: selection)
                    } else {
                        summary
                        sections
                    }
                }
            }
            .scrollDisabled(detent == .peek)
        }
        .frame(height: h)
        .frame(maxWidth: .infinity)
        .overMapMaterial(in: UnevenRoundedRectangle(topLeadingRadius: Radius.r28, topTrailingRadius: Radius.r28))
        .gesture(DragGesture()
            .onChanged { dragOffset = $0.translation.height }
            .onEnded { v in
                let up = v.translation.height < -40, down = v.translation.height > 40
                withMotion(.sheet, reduceMotion: reduceMotion) {
                    switch detent {
                    case .peek: if up { detent = .medium }
                    case .medium: if up { detent = .large } else if down { detent = .peek }
                    case .large: if down { detent = .medium }
                    }
                    dragOffset = 0
                }
            })
        .haptic(.set, trigger: detent)
        .animation(Motion.sheet.resolved(reduceMotion: reduceMotion), value: detent)
    }

    private var summary: some View {
        Group {
            if !model.authorization.allowsUse {
                HStack {
                    Text("Location is off. You're not on the map.", bundle: .module).typeStyle(.sub).foregroundStyle(Color.chalk)
                    Spacer()
                    QuietButton("Turn on", bundle: .module) {
                        if model.authorization == .denied {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        } else {
                            Task { await model.env.location.requestWhenInUse(); await model.env.location.setSharing(true) }
                        }
                    }
                }
            } else {
                let n = model.friendsOut.count
                (n == 0 ? Text("No friends out", bundle: .module) : n == 1 ? Text("1 friend out", bundle: .module) : Text("\(n) friends out", bundle: .module)).typeStyle(.bodyStrong).foregroundStyle(Color.chalk)
            }
        }
        .padding(.horizontal, Space.margin)
        .padding(.vertical, Space.s12)
    }

    @ViewBuilder private var sections: some View {
        friendsSection
        ForEach(model.registry.mapSheetSections, id: \.id) { section in
            section.view(region: model.region)
        }
    }

    @ViewBuilder private var friendsSection: some View {
        SectionLabel("FRIENDS", bundle: .module)
        if model.friendsOut.isEmpty {
            VStack(alignment: .leading, spacing: Space.s12) {
                Text("No friends on the map yet.", bundle: .module).typeStyle(.body).foregroundStyle(Color.dust)
                if let me = model.profile?.userID, let url = Route.profile(me).shareURL {
                    ShareLink(item: url) {
                        Text("Invite a friend", bundle: .module).typeStyle(.bodyStrong).foregroundStyle(Color.sodium)
                            .frame(minHeight: Size.hitTarget).contentShape(Rectangle())
                    }
                }
            }
            .padding(.horizontal, Space.margin)
        }
        ForEach(model.friendsOut) { f in
            let e = model.entities.first { $0.uid == f.profile.uid }
            Button { model.selection = .entity(f.profile.uid) } label: {
                Row(Text(verbatim: f.profile.displayName),
                    subtitle: f.primaryCar.map { Text(verbatim: $0.shortLabel) }, leading: {
                        Avatar(name: f.profile.displayName, size: .s40)
                    }, trailing: {
                        if let e {
                            Text(readout: "\(model.distanceText(to: e.coordinate)) · \(e.moving ? String(localized: "moving", bundle: .module) : String(localized: "parked", bundle: .module))",
                                 token: .readoutS)
                        }
                    })
            }
            .buttonStyle(RowButtonStyle())
        }
    }

    @ViewBuilder private func detail(for selection: Selection) -> some View {
        switch selection {
        case let .entity(uid):
            if let e = model.entities.first(where: { $0.uid == uid }) {
                DriverPeek(model: model, entity: e)
            }
        case let .item(providerID, id):
            if let provider = model.registry.mapLayers.first(where: { $0.id == providerID }),
               let item = model.items[providerID]?.first(where: { $0.id == id }) {
                provider.detail(for: item)
            }
        }
    }
}

/// Renders a plug-in `MapItem` by glyph name.
struct MapItemView: View {
    let item: MapItem
    let selected: Bool
    var body: some View {
        Group {
            if item.glyph.name.hasPrefix("report.") {
                ReportBadge(kind: String(item.glyph.name.dropFirst("report.".count)))
            } else if item.glyph.name.hasPrefix("meet.") {
                MeetPin(kind: String(item.glyph.name.dropFirst("meet.".count)), time: item.title,
                        live: item.tint == .go)
            } else if item.glyph.name == "road" {
                MeetGlyph(kind: "cruise", paint: item.tint.color).frame(width: Size.Marker.reportGlyph, height: Size.Marker.reportGlyph)
                    .frame(width: Size.hitTarget, height: Size.hitTarget)
                    .background(Color.tarmac, in: Circle())
                    .mapShadow()
            } else if item.glyph.name == "driven" {
                // ROAD-5 driven map: one soft square per driven grid cell.
                RoundedRectangle(cornerRadius: Radius.r6).fill(item.tint.color.opacity(Opacity.inactive))
                    .frame(width: Space.s12, height: Space.s12)
                    .allowsHitTesting(false)
            } else if item.glyph.name == "leader" {
                // CNV-5: the convoy leader's sodium tick.
                Image.symbol(Symbol.report).foregroundStyle(Color.sodium)
                    .frame(minWidth: Size.hitTarget, minHeight: Size.hitTarget).contentShape(Rectangle()).mapShadow()
            } else if item.glyph.name == "pin" {
                MeetGlyph(kind: "meet", paint: item.tint.color).frame(width: Size.Marker.reportGlyph, height: Size.Marker.reportGlyph)
                    .frame(minWidth: Size.hitTarget, minHeight: Size.hitTarget).contentShape(Rectangle()).mapShadow()
            } else {
                SilhouetteIcon(item.glyph.name, paint: item.tint.color).frame(width: Size.Marker.friend, height: Size.Marker.friend)
            }
        }
        .scaleEffect(selected ? Size.Marker.selectedScale : 1)
        .motion(.sheet, value: selected)
        .accessibilityLabel(Text(verbatim: item.title ?? item.glyph.name))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Add-menu icon: `MapAction.symbol` names keyed `meet.<kind>` or `report.<kind>` draw the
/// plan-9.8 glyphs; anything else is still an SF Symbol name.
private struct AddMenuIcon: View {
    let symbol: String
    init(_ symbol: String) { self.symbol = symbol }
    var body: some View {
        if symbol.hasPrefix("meet.") {
            MeetGlyph(kind: String(symbol.dropFirst("meet.".count)))
                .frame(width: Size.Marker.reportGlyph, height: Size.Marker.reportGlyph)
        } else if symbol.hasPrefix("report.") {
            ReportGlyph(kind: String(symbol.dropFirst("report.".count)))
                .frame(width: Size.Marker.reportGlyph, height: Size.Marker.reportGlyph)
        } else {
            Image.symbol(symbol)
        }
    }
}

extension Coordinate {
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}
