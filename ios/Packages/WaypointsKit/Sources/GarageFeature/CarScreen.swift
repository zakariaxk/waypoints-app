import Core
import DesignSystem
import PerformanceModel
import PhotosUI
import SwiftUI

// MARK: G3 Car

extension ShowdownClass {
    /// The class names in "Enter Showdown".
    var title: String {
        switch self {
        case .street: String(localized: "Street", bundle: .module)
        case .built: String(localized: "Built", bundle: .module)
        case .show: String(localized: "Show", bundle: .module)
        case .classic: String(localized: "Classic", bundle: .module)
        }
    }
}

extension Clearance {
    var title: String {
        switch self {
        case .stock: String(localized: "Stock", bundle: .module)
        case .lowered: String(localized: "Lowered", bundle: .module)
        case .slammed: String(localized: "Slammed", bundle: .module)
        }
    }
}

@MainActor
@Observable
final class CarModel {
    let ctx: GarageContext
    let carID: CarID
    var car: Car?
    var owner: Profile?
    var photos: [CarPhoto] = []
    var entries: [BuildEntry] = []
    /// GAR-18: cost in cents per entry. Only ever filled for the owner.
    var costs: [BuildEntryID: Int] = [:]
    var variant: CatalogVariant?
    var showdown: ShowdownEntry?
    /// GAR-20: the car's active market listing, visible to owner and visitors alike.
    var listing: Listing?
    var me: UserID?
    var uploading = false
    var failed = false

    init(ctx: GarageContext, carID: CarID) { self.ctx = ctx; self.carID = carID }

    var own: Bool { car?.ownerID == me }

    var estimate: Estimate? {
        guard let car, let spec = VehicleSpec.from(variant: variant, car: car) else { return nil }
        return PerformanceModel.estimate(base: spec, mods: car.mods.compactMap(ModCatalog.mod))
    }

    func load() async {
        let env = ctx.env
        me = await env.auth.currentSession()?.userID
        guard let c = try? await env.garage.car(carID) else { failed = car == nil; return }
        // SAFE-3: a car or owner the user reported is gone for them.
        let hidden = (try? await env.safety.reportedTargets()) ?? []
        if hidden.contains(ContentRef(kind: .car, id: c.id.description))
            || hidden.contains(ContentRef(kind: .user, id: c.ownerID.description)) {
            car = nil
            failed = true
            return
        }
        failed = false
        car = c
        owner = try? await env.profiles.profile(c.ownerID)
        photos = (try? await env.garage.photos(of: carID)) ?? []
        // GAR-19: planned entries sit ahead, then newest first.
        entries = Timeline.ordered((try? await env.garage.buildEntries(of: carID)) ?? [])
        costs = c.ownerID == me ? ((try? await env.garage.buildCosts(of: carID)) ?? [:]) : [:]
        if let v = c.catalogVariantID { variant = try? await env.catalog.variant(v) }
        showdown = try? await env.showdown.entry(for: carID)
        listing = try? await env.market.activeListing(forCar: carID)
    }

    func addPhoto(_ item: PhotosPickerItem) async -> Bool {
        uploading = true
        defer { uploading = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return false }
            let media = try await ctx.env.media.upload(data, contentType: "image/jpeg", to: .cars, progress: { _ in })
            try await ctx.env.garage.addPhoto(to: carID, media: media)
            photos = (try? await ctx.env.garage.photos(of: carID)) ?? photos
            return true
        } catch {
            return false
        }
    }
}

struct CarScreen: View {
    let ctx: GarageContext
    @State private var model: CarModel
    @State private var addEntry = false
    @State private var photoItem: PhotosPickerItem?
    @State private var pickPhoto = false
    @State private var enterClass: ShowdownClass = .street
    @State private var askShowdown = false
    @State private var confirmDelete = false
    @State private var editSpecs = false
    @State private var shared: SharedImage?
    @State private var toast: ToastMessage?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale

    init(ctx: GarageContext, carID: CarID) {
        self.ctx = ctx
        _model = State(initialValue: CarModel(ctx: ctx, carID: carID))
    }

    var body: some View {
        ScrollView {
            if let car = model.car {
                VStack(alignment: .leading, spacing: 0) {
                    pager
                    titleBlock(car)
                    if let est = model.estimate { readouts(est, car: car) }
                    listedRow
                    serviceDue
                    if model.own { ownActions(car) } else { otherActions(car) }
                    timeline
                    costSummary
                    specs(car)
                }
                .padding(.bottom, Space.s48)
            } else if model.failed {
                ErrorState(Text("Couldn't load this car. Check your connection and try again.", bundle: .module)) {
                    Task { await model.load() }
                }
                .padding(.top, Space.s48)
            } else {
                SkeletonBlock(height: Size.row * 4).padding(Space.margin)
            }
        }
        .background(Color.asphalt.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.car != nil {
                // GAR-23: share this car as a card; owner and visitor alike.
                ToolbarItem(placement: .topBarTrailing) {
                    IconButton(Symbol.share, label: "Share car", bundle: .module) { shareCar() }
                }
            }
            if model.own {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(String(localized: "Share build", bundle: .module)) { shareBuild() }
                        Button(String(localized: "Make primary car", bundle: .module)) {
                            Task {
                                do {
                                    try await ctx.env.profiles.updateMyProfile(ProfileUpdate(primaryCarID: model.carID))
                                    toast = ToastMessage(Text("Primary car set", bundle: .module))
                                } catch { toast = ToastMessage(Text(GarageCopy.failed)) }
                            }
                        }
                        Button(String(localized: "Delete car", bundle: .module), role: .destructive) { confirmDelete = true }
                    } label: { Image.symbol(Symbol.more).frame(minWidth: Size.hitTarget, minHeight: Size.hitTarget) }
                    .accessibilityLabel(Text("More options", bundle: .module))
                }
            } else if let car = model.car {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(String(localized: "Share build", bundle: .module)) { shareBuild() }
                        Button(String(localized: "Report", bundle: .module)) { ctx.env.router.open(.reportContent(ContentRef(kind: .car, id: car.id.description))) }
                    } label: { Image.symbol(Symbol.more).frame(minWidth: Size.hitTarget, minHeight: Size.hitTarget) }
                    .accessibilityLabel(Text("More options", bundle: .module))
                }
            }
        }
        .confirmationDialog(Text("Delete this car?", bundle: .module), isPresented: $confirmDelete) {
            Button(String(localized: "Delete car", bundle: .module), role: .destructive) {
                Task {
                    do {
                        try await ctx.env.garage.deleteCar(model.carID)
                        for e in model.entries where e.remindOn != nil { ServiceReminder.cancel(e.id) }
                        dismiss()
                    } catch { toast = ToastMessage(Text(GarageCopy.failed)) }
                }
            }
        } message: { Text("Its photos and timeline are deleted too.", bundle: .module) }
        .sheet(isPresented: $addEntry) {
            if let car = model.car {
                TimelineEntrySheet(ctx: ctx, car: car, variant: model.variant) { Task { await model.load() } }
            }
        }
        .sheet(isPresented: $editSpecs) {
            if let car = model.car {
                SpecSheet(ctx: ctx, car: car, variant: model.variant) { model.car = $0 }
            }
        }
        .confirmationDialog(Text("Enter Showdown", bundle: .module), isPresented: $askShowdown) {
            ForEach(ShowdownClass.allCases, id: \.self) { c in
                Button(c.title) {
                    Task {
                        do { model.showdown = try await ctx.env.showdown.enter(model.carID, class: c) } catch WaypointsError.rateLimited {
                            toast = ToastMessage(Text(GarageCopy.rateLimited))
                        } catch { toast = ToastMessage(Text(GarageCopy.failed)) }
                    }
                }
            }
        } message: { Text("Needs at least one photo.", bundle: .module) }
        .sheet(item: $shared) { ShareSheet(items: [$0.image]).presentationDetents([.medium, .large]) }
        .photosPicker(isPresented: $pickPhoto, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) {
            if let item = photoItem {
                Task {
                    let added = await model.addPhoto(item)
                    if !added { toast = ToastMessage(Text("Couldn't add the photo. Check your connection and try again.", bundle: .module)) }
                    photoItem = nil
                }
            }
        }
        .toast($toast)
        .task { await model.load() }
    }

    /// GAR-15: renders the build card and hands it to the share sheet.
    private func shareBuild() {
        guard let car = model.car else { return }
        Task {
            let image = await BuildShare.render(car: car, photoURL: ctx.url(.cars, model.photos.first?.path),
                                                estimate: model.estimate, handle: model.owner?.handle,
                                                silhouette: model.owner?.markerIcon ?? "coupe", scale: displayScale)
            if let image { shared = SharedImage(image: image) }
        }
    }

    /// GAR-23: renders the car card and hands it to the share sheet.
    private func shareCar() {
        guard let car = model.car else { return }
        Task {
            let image = await CarShare.render(car: car, photoURL: ctx.url(.cars, model.photos.first?.path),
                                              handle: model.owner?.handle,
                                              silhouette: model.owner?.markerIcon ?? "coupe", scale: displayScale)
            if let image { shared = SharedImage(image: image) }
        }
    }

    private var pager: some View {
        TabView {
            if model.photos.isEmpty {
                ZStack {
                    Color.concrete
                    if let car = model.car {
                        SilhouetteIcon(model.owner?.markerIcon ?? "coupe", paint: car.paint).padding(Space.s48)
                    }
                }
            }
            ForEach(model.photos) { p in
                MediaView(url: ctx.url(.cars, p.path), aspectRatio: 4.0 / 3.0, cornerRadius: 0,
                          label: Text(verbatim: model.car?.fullLabel ?? ""))
            }
        }
        .tabViewStyle(.page)
        .aspectRatio(4.0 / 3.0, contentMode: .fit)
        .overlay(alignment: .bottomTrailing) {
            if model.own {
                Button { pickPhoto = true } label: {
                    Image.symbol(Symbol.camera).foregroundStyle(Color.chalk)
                        .frame(width: Size.hitTarget, height: Size.hitTarget)
                        .overMapMaterial(in: Circle())
                }
                .buttonStyle(PressScaleStyle())
                .padding(Space.s12)
                .accessibilityLabel(Text("Add a photo", bundle: .module))
            }
        }
    }

    private func titleBlock(_ car: Car) -> some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if let nick = car.nickname { Text(verbatim: nick).typeStyle(.display).foregroundStyle(Color.chalk) }
            Text(verbatim: car.fullLabel).typeStyle(.title).foregroundStyle(Color.chalk)
            let sub = [car.trim, car.paintName].compactMap { $0 }.joined(separator: " · ")
            if !sub.isEmpty { Text(verbatim: sub).typeStyle(.sub).foregroundStyle(Color.dust) }
        }
        .padding(.horizontal, Space.margin)
        .padding(.top, Space.s16)
    }

    /// Tapping the row opens G6, for the owner only; a visitor sees the same readouts as text.
    @ViewBuilder private func readouts(_ e: Estimate, car: Car) -> some View {
        if model.own, ctx.registry.canOpen(.modSim(car.id)) {
            Button { ctx.env.router.open(.modSim(car.id)) } label: { readoutRow(e) }
                .buttonStyle(PressScaleStyle())
        } else {
            readoutRow(e)
        }
    }

    private func readoutRow(_ e: Estimate) -> some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            HStack(alignment: .top, spacing: Space.s12) {
                readout(e.hp, "EST. HP", digits: 0, bounds: 0...1200)
                readout(e.torque, "EST. TQ", digits: 0, bounds: 0...1000)
                readout(e.zeroToSixty, "EST. 0–60", digits: 1, unit: "s", bounds: 2...12)
                readout(e.quarterET, "EST. ¼ MI", digits: 1, unit: "s", bounds: 8...18)
            }
            Text("Estimates from stock specs and listed mods.", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
        }
        .padding(.horizontal, Space.margin)
        .padding(.top, Space.s24)
    }

    private func readout(_ r: ClosedRange<Double>, _ label: LocalizedStringKey, digits: Int, unit: String? = nil,
                         bounds: ClosedRange<Double>) -> some View {
        Readout(Format.number((r.lowerBound + r.upperBound) / 2, fractionDigits: digits), unit: unit, label: label, bundle: .module,
                range: .init(low: r.lowerBound, high: r.upperBound, bounds: bounds))
            // The bar is hidden from VoiceOver; the range is said instead.
            .accessibilityValue(Text("range \(Format.range(r, fractionDigits: digits))", bundle: .module))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// GAR-20: the listed-for-sale line under the readouts; opens the market listing.
    @ViewBuilder private var listedRow: some View {
        if let listing = model.listing, ctx.registry.canOpen(.listing(listing.id)) {
            Button { ctx.env.router.open(.listing(listing.id)) } label: {
                Row(Text("Listed for", bundle: .module), trailing: {
                    HStack(spacing: Space.s8) {
                        Text(readout: Format.money(cents: listing.priceCents), token: .readoutS)
                        Disclosure()
                    }
                })
            }
            .buttonStyle(RowButtonStyle())
            .padding(.top, Space.s16)
        }
    }

    /// GAR-21: a service entry whose reminder day passed stays "Service due" until the owner
    /// clears it. Owner only; each due entry gets a line naming it and its day.
    @ViewBuilder private var serviceDue: some View {
        if model.own {
            let due = Timeline.due(model.entries)
            ForEach(due) { e in
                Row(Text("Service due", bundle: .module),
                    subtitle: Text(verbatim: "\(e.title) · \((e.remindOn ?? .now).formatted(date: .abbreviated, time: .omitted))"),
                    trailing: { QuietButton("Clear", bundle: .module) { clearReminder(e) } })
            }
            if !due.isEmpty { Spacer().frame(height: Space.s16) }
        }
    }

    @ViewBuilder private func ownActions(_ car: Car) -> some View {
        VStack(spacing: 0) {
            if ctx.registry.canOpen(.modSim(car.id)) {
                actionRow(Text("Mod simulator", bundle: .module)) { ctx.env.router.open(.modSim(car.id)) }
            }
            if ctx.registry.canOpen(.race(car.id)) {
                actionRow(Text("Run the strip", bundle: .module)) { ctx.env.router.open(.race(car.id)) }
            }
            if ctx.registry.canOpen(.shop(car.id)) {
                actionRow(Text("Open in shop", bundle: .module)) { ctx.env.router.open(.shop(car.id)) }
            }
            if ctx.registry.canOpen(.drive(car.id)) {
                actionRow(Text("Test drive", bundle: .module)) { ctx.env.router.open(.drive(car.id)) }
            }
            if let entry = model.showdown {
                Row(Text("In Showdown · \(entry.showdownClass.title)", bundle: .module),
                    trailing: { Text(readout: entry.rating.formatted(.number), token: .readoutS) })
            } else if !ctx.registry.feedModes.isEmpty {
                actionRow(Text("Enter Showdown", bundle: .module)) { askShowdown = true }
                    .disabled(model.photos.isEmpty)
            }
            NavigationLink { GearingScreen(car: car, variant: model.variant) } label: {
                Row(Text("Gearing and tires", bundle: .module), trailing: { Disclosure() })
            }
            .buttonStyle(RowButtonStyle())
            if ctx.registry.canOpen(.guides) {
                actionRow(Text("Guides", bundle: .module)) { ctx.env.router.open(.guides) }
            }
            actionRow(Text("Edit car", bundle: .module)) { ctx.env.router.open(.vehiclePicker(forCar: car.id)) }
            if model.uploading { Text("Uploading photo", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust).padding(Space.margin) }
        }
        .padding(.top, Space.s16)
    }

    private func actionRow(_ title: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) { Row(title, trailing: { Disclosure() }) }.buttonStyle(RowButtonStyle())
    }

    @ViewBuilder private func otherActions(_ car: Car) -> some View {
        if let owner = model.owner {
            Button { ctx.env.router.open(.profile(owner.userID)) } label: {
                Row(Text(verbatim: owner.displayName), subtitle: Text(verbatim: "@\(owner.handle)"), leading: {
                    Avatar(name: owner.displayName, url: ctx.url(.avatars, owner.avatarPath), size: .s40)
                }, trailing: { Disclosure() })
            }
            .buttonStyle(RowButtonStyle())
            .padding(.top, Space.s16)
            SecondaryButton("Message about this car", bundle: .module) {
                Task {
                    if let t = try? await ctx.env.messages.openThread(with: owner.userID, listing: nil) {
                        ctx.env.router.open(.thread(t.id))
                    } else { toast = ToastMessage(Text(GarageCopy.failed)) }
                }
            }
            .padding(.horizontal, Space.margin)
            .padding(.top, Space.s12)
        }
    }

    @ViewBuilder private var timeline: some View {
        SectionLabel("TIMELINE", bundle: .module)
        if model.entries.isEmpty && model.own {
            VStack(alignment: .leading, spacing: Space.s12) {
                Text("No entries yet. Log the first thing you did to it.", bundle: .module).typeStyle(.body).foregroundStyle(Color.dust)
                SecondaryButton("Add an entry", bundle: .module) { addEntry = true }
            }
            .padding(.horizontal, Space.margin)
        } else {
            ForEach(model.entries) { e in
                VStack(alignment: .leading, spacing: Space.s4) {
                    if e.isPlanned {
                        Text("Planned", bundle: .module).typeStyle(.sub).foregroundStyle(Color.sodium)
                    } else {
                        Text(readout: e.happenedOn.formatted(date: .abbreviated, time: .omitted), token: .readoutS).foregroundStyle(Color.dust)
                    }
                    Text(verbatim: e.title).typeStyle(.bodyStrong).foregroundStyle(Color.chalk)
                    if let cents = model.costs[e.id] {
                        Text(verbatim: Format.money(cents: cents)).typeStyle(.sub).foregroundStyle(Color.dust)
                    }
                    if e.isService {
                        let odo = e.odometer.map { GarageUnits.odometer($0, e.odometerUnit ?? GarageUnits.defaultOdometer) }
                        (odo.map { Text("Service · \($0)", bundle: .module) } ?? Text("Service", bundle: .module)).typeStyle(.sub).foregroundStyle(Color.dust)
                        if let day = e.remindOn {
                            if day >= Calendar.current.startOfDay(for: .now) {
                                Text("Reminder \(day.formatted(date: .abbreviated, time: .omitted))", bundle: .module).typeStyle(.sub).foregroundStyle(Color.dust)
                            } else if model.own {
                                Text("Service due \(day.formatted(date: .abbreviated, time: .omitted))", bundle: .module).typeStyle(.sub).foregroundStyle(Color.sodium)
                            }
                        }
                    }
                    if !e.body.isEmpty { Text(verbatim: e.body).typeStyle(.body).foregroundStyle(Color.chalk) }
                    if let path = e.photoPath {
                        MediaView(url: ctx.url(.cars, path), aspectRatio: 4.0 / 3.0, cornerRadius: Radius.r12, label: Text(verbatim: e.title))
                    }
                    if e.isPlanned, model.own {
                        QuietButton("Mark done", bundle: .module) { markDone(e) }
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.s12)
                .overlay(alignment: .bottom) { Hairline().padding(.leading, Space.margin) }
            }
            if model.own { SecondaryButton("Add an entry", bundle: .module) { addEntry = true }.padding(Space.margin) }
        }
    }

    /// GAR-19: marking a planned entry done stamps it today and drops it into the timeline.
    private func markDone(_ entry: BuildEntry) {
        var done = entry
        done.isPlanned = false
        done.happenedOn = .now
        Task {
            do {
                try await ctx.env.garage.updateBuildEntry(done)
                await model.load()
            } catch {
                toast = ToastMessage(Text(GarageCopy.failed))
            }
        }
    }

    /// GAR-21: clearing a due reminder drops the "Service due" mark and the pending notification.
    private func clearReminder(_ entry: BuildEntry) {
        var cleared = entry
        cleared.remindOn = nil
        Task {
            do {
                try await ctx.env.garage.updateBuildEntry(cleared)
                ServiceReminder.cancel(entry.id)
                await model.load()
            } catch {
                toast = ToastMessage(Text(GarageCopy.failed))
            }
        }
    }

    /// GAR-18: the owner's running total and per-year subtotals. Nobody else gets costs.
    /// GAR-19: a planned subtotal sits beside them; planned entries and their cost never
    /// reach a visitor (RLS and `build_costs`).
    @ViewBuilder private var costSummary: some View {
        let cost = BuildCost(entries: model.entries, costs: model.costs)
        if model.own, !cost.years.isEmpty {
            SectionLabel("BUILD COST", bundle: .module)
            Row(Text("Total", bundle: .module), subtitle: Text("Only you can see what the build cost.", bundle: .module), trailing: {
                Text(readout: Format.money(cents: cost.total), token: .readoutM).foregroundStyle(Color.chalk)
            })
            if cost.planned > 0 {
                Row(Text("Planned", bundle: .module), trailing: {
                    Text(readout: Format.money(cents: cost.planned), token: .readoutS)
                })
            }
            ForEach(cost.years, id: \.year) { y in
                Row(Text(verbatim: String(y.year)), showsDivider: y != cost.years.last, trailing: {
                    Text(readout: Format.money(cents: y.cents), token: .readoutS)
                })
            }
        }
    }

    private func specs(_ car: Car) -> some View {
        let v = model.variant, o = car.specOverrides
        let rows: [(String, String?, Bool)] = [
            (String(localized: "Engine", bundle: .module), v?.engine, false),
            (String(localized: "Power", bundle: .module), (o.hp ?? v?.hp).map { "\($0.formatted(.number))\(thinSpace)hp" }, o.hp != nil),
            (String(localized: "Drivetrain", bundle: .module), (o.drivetrain ?? v?.drive)?.rawValue.uppercased(), o.drivetrain != nil),
            (String(localized: "Transmission", bundle: .module), v?.transmission, o.gears != nil),
            (String(localized: "Weight", bundle: .module), (o.weightLb ?? v?.weightLb).map(GarageUnits.weight(lb:)), o.weightLb != nil),
            (String(localized: "Clearance", bundle: .module), car.clearance.title, car.clearance != .stock),
        ]
        return VStack(alignment: .leading, spacing: 0) {
            SectionLabel("SPECS", bundle: .module)
            ForEach(rows.filter { $0.1 != nil }, id: \.0) { label, value, edited in
                HStack(alignment: .firstTextBaseline, spacing: Space.s12) {
                    Text(verbatim: label).typeStyle(.sub).foregroundStyle(Color.dust).frame(width: Size.row * 2, alignment: .leading)
                    Text(verbatim: value ?? "").typeStyle(.body).foregroundStyle(Color.chalk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    (edited ? Text("edited", bundle: .module) : Text("stock", bundle: .module)).typeStyle(.foot).foregroundStyle(Color.gravel)
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.s8)
                .accessibilityElement(children: .combine)
            }
            if model.own {
                Button { editSpecs = true } label: {
                    Row(Text("Edit specs", bundle: .module), trailing: { Disclosure() })
                }
                .buttonStyle(RowButtonStyle())
                Menu {
                    ForEach(Clearance.allCases, id: \.self) { c in
                        Button(c.title) {
                            var updated = car
                            updated.clearance = c
                            Task {
                                if let saved = try? await ctx.env.garage.updateCar(updated) { model.car = saved } else {
                                    toast = ToastMessage(Text(GarageCopy.failed))
                                }
                            }
                        }
                    }
                } label: { Row(Text("Change clearance", bundle: .module), showsDivider: false, trailing: { Disclosure() }) }
            }
        }
    }
}
