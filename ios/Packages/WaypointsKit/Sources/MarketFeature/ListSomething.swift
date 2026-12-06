import Core
import DesignSystem
import PhotosUI
import SwiftUI
import VehicleCatalog

// MARK: K3 List something

/// K3's form: what the listing says and the save, apart from the view so they can be driven directly.
@MainActor
@Observable
final class ListingForm {
    let env: AppEnvironment
    /// Set when editing an existing listing (MKT-4); photos stay as they are.
    let editing: Listing?
    var images: [Data] = []
    var kind: ListingKind
    var title = ""
    var price = ""
    var condition: ListingCondition = .used
    var fits: Fitment?
    var car: Car?
    var cars: [Car] = []
    var description = ""
    var region = ""
    var saving = false
    var error: String?
    var category: ListingCategory?

    var cents: Int? { Dollars.cents(price) }
    var canSave: Bool { !title.isEmpty && cents != nil && !region.isEmpty }

    init(env: AppEnvironment, kind: ListingKind = .part) {
        self.env = env
        self.editing = nil
        self.kind = kind
    }

    init(env: AppEnvironment, editing l: Listing) {
        self.env = env
        editing = l
        kind = l.kind
        title = l.title
        price = String(l.priceCents / 100)
        condition = l.condition
        fits = l.fits
        description = l.description
        region = l.region
        category = l.category
    }

    /// The garage for a car listing, and the profile's home region as the default region.
    func load() async {
        if let me = await env.auth.currentSession()?.userID { cars = (try? await env.garage.cars(of: me)) ?? [] }
        if region.isEmpty { region = (try? await env.profiles.myProfile().homeRegion) ?? "" }
    }

    /// A car from the garage; it names an untitled listing.
    func choose(_ c: Car) {
        car = c
        if title.isEmpty { title = c.fullLabel }
    }

    /// Creates or updates the listing; true when it went through.
    func save() async -> Bool {
        guard !saving, let cents else { return false }
        saving = true
        defer { saving = false }
        if case .blocked = await env.safety.check(title + " " + description) {
            error = String(localized: "That listing can't be posted.", bundle: .module)
            return false
        }
        let cat = kind == .car ? nil : category
        if var l = editing {
            l.kind = kind; l.title = title; l.priceCents = cents; l.condition = condition; l.description = description
            l.fits = kind == .car ? nil : fits; l.region = region; l.category = cat
            l.carID = l.keptCar(as: kind, picked: car?.id)
            do {
                _ = try await env.market.updateListing(l)
                return true
            } catch {
                self.error = message(for: error, fallback: String(localized: "Couldn't save it. Check your connection and try again.", bundle: .module))
                return false
            }
        }
        do {
            var paths: [String] = []
            for d in images { paths.append(try await env.media.upload(d, contentType: "image/jpeg", to: .listings) { _ in }.path) }
            _ = try await env.market.createListing(ListingDraft(kind: kind, title: title, priceCents: cents,
                                                               condition: condition, description: description,
                                                               fits: kind == .car ? nil : fits,
                                                               carID: kind == .car ? car?.id : nil, region: region,
                                                               photoPaths: paths, category: cat, near: Coarse.here()))
            return true
        } catch {
            self.error = message(for: error, fallback: String(localized: "Couldn't list it. Check your connection and try again.", bundle: .module))
            return false
        }
    }
}

struct ListSomething: View {
    @State private var form: ListingForm
    @Environment(\.dismiss) private var dismiss
    @State private var items: [PhotosPickerItem] = []
    @State private var pick = false
    @State private var picking = false

    init(env: AppEnvironment, initialKind: ListingKind = .part) { self.init(form: ListingForm(env: env, kind: initialKind)) }
    init(env: AppEnvironment, editing l: Listing) { self.init(form: ListingForm(env: env, editing: l)) }
    init(form: ListingForm) { _form = State(initialValue: form) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s16) {
                    ScrollView(.horizontal) {
                        HStack(spacing: Space.s8) {
                            ForEach(Array(form.images.enumerated()), id: \.offset) { i, d in
                                if let ui = UIImage(data: d) {
                                    Image(uiImage: ui).resizable().scaledToFill().frame(width: Size.row * 1.6, height: Size.row * 1.6)
                                        .clipShape(RoundedRectangle(cornerRadius: Radius.r12))
                                        .overlay(alignment: .bottomLeading) {
                                            if i == 0 {
                                                Text("Cover", bundle: .module).typeStyle(.label).foregroundStyle(Color.chalk)
                                                    .padding(Space.s4).background(Color.asphalt, in: RoundedRectangle(cornerRadius: Radius.r6))
                                                    .padding(Space.s4)
                                            }
                                        }
                                        .draggable(String(i)) {
                                            Image(uiImage: ui).resizable().scaledToFill().frame(width: Size.row, height: Size.row)
                                                .clipShape(RoundedRectangle(cornerRadius: Radius.r6))
                                        }
                                        .dropDestination(for: String.self) { dropped, _ in
                                            guard let from = dropped.first.flatMap(Int.init), form.images.indices.contains(from), from != i else { return false }
                                            form.images.move(fromOffsets: IndexSet(integer: from), toOffset: from < i ? i + 1 : i)
                                            return true
                                        }
                                        .accessibilityLabel(i == 0 ? Text("Cover photo", bundle: .module) : Text("Photo \(i + 1)", bundle: .module))
                                        .accessibilityActions {
                                            if i > 0 { Button { form.images.move(fromOffsets: IndexSet(integer: i), toOffset: 0) } label: { Text("Make cover", bundle: .module) } }
                                            if i > 0 { Button { form.images.swapAt(i, i - 1) } label: { Text("Move left", bundle: .module) } }
                                            if i < form.images.count - 1 { Button { form.images.swapAt(i, i + 1) } label: { Text("Move right", bundle: .module) } }
                                        }
                                }
                            }
                            if form.images.count < 8, form.editing == nil {
                                Button { pick = true } label: {
                                    Image.symbol(Symbol.camera).foregroundStyle(Color.sodium)
                                        .frame(width: Size.row * 1.6, height: Size.row * 1.6)
                                        .background(Color.concrete, in: RoundedRectangle(cornerRadius: Radius.r12))
                                }
                                .buttonStyle(PressScaleStyle())
                                .accessibilityLabel(Text("Add photos", bundle: .module))
                            }
                        }
                    }
                    if form.images.count > 1 {
                        Text("Drag to reorder. The first photo is the cover.", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                    }
                    Text("What is it?", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                    SegmentedSwitch(selection: $form.kind, options: [(.part, "Part"), (.car, "Car"), (.wanted, "Wanted")], bundle: .module)
                    Field("Title", text: $form.title, prompt: form.kind == .wanted ? "What you're looking for" : nil, bundle: .module, limit: 70)
                    Field(form.kind == .wanted ? "Budget" : "Price", text: $form.price, prompt: "$", bundle: .module).keyboardType(.numberPad)
                    if form.kind != .wanted {
                        HStack(spacing: Space.s8) {
                            Chip("New", bundle: .module, isSelected: form.condition == .new) { form.condition = .new }
                            Chip("Used", bundle: .module, isSelected: form.condition == .used) { form.condition = .used }
                            Chip("For parts", bundle: .module, isSelected: form.condition == .forParts) { form.condition = .forParts }
                        }
                    }
                    if form.kind != .car {
                        CategoryPicker(selection: $form.category, noneTitle: "Choose one").padding(.horizontal, -Space.margin)
                    }
                    if form.kind != .car {
                        Button { picking = true } label: {
                            Row(Text("Fits", bundle: .module), showsDivider: false, trailing: {
                                Text(verbatim: form.fits?.label ?? String(localized: "Any car", bundle: .module)).typeStyle(.sub)
                            })
                        }
                        .buttonStyle(RowButtonStyle())
                        .padding(.horizontal, -Space.margin)
                    } else {
                        Menu {
                            ForEach(form.cars) { c in
                                Button { form.choose(c) } label: { Text(verbatim: c.shortLabel) }
                            }
                        } label: {
                            Row(Text("Choose from your garage", bundle: .module), showsDivider: false, trailing: { Text(verbatim: form.car?.shortLabel ?? "").typeStyle(.sub) })
                        }
                        .buttonStyle(RowButtonStyle())
                        .padding(.horizontal, -Space.margin)
                    }
                    Field("Description", text: $form.description, bundle: .module, limit: 1500, axis: .vertical)
                    Field("Region", text: $form.region, prompt: "Like 'South Jersey'", bundle: .module, limit: 40)
                    if let error = form.error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                    PrimaryButton(form.editing == nil ? (form.kind == .wanted ? "Post it" : "List it") : "Save changes", bundle: .module,
                                  isLoading: form.saving) { Task { if await form.save() { dismiss() } } }
                        .disabled(!form.canSave)
                }
                .padding(Space.margin)
            }
            .background(Color.asphalt.ignoresSafeArea())
            .navigationTitle(form.editing == nil ? Text("List something", bundle: .module) : Text("Edit listing", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { QuietButton("Cancel", bundle: .module) { dismiss() } } }
            .photosPicker(isPresented: $pick, selection: $items, maxSelectionCount: 8, matching: .images)
            .sheet(isPresented: $picking) {
                NavigationStack {
                    VehiclePicker(catalog: form.env.catalog, mode: .range) { p in
                        if case let .fitment(f) = p { form.fits = f }
                        picking = false
                    }
                    .navigationTitle(Text("Fits", bundle: .module))
                }
            }
        }
        .onChange(of: items) {
            Task {
                var out = form.images
                for i in items {
                    if let d = try? await i.loadTransferable(type: Data.self), let jpeg = UIImage(data: d)?.jpegData(compressionQuality: 0.85) { out.append(jpeg) }
                }
                form.images = Array(out.prefix(8))
            }
        }
        .task { await form.load() }
    }
}
