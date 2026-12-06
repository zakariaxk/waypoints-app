import Core
import DesignSystem
import PhotosUI
import SwiftUI
import VehicleCatalog

// MARK: K3 List something

struct ListSomething: View {
    let env: AppEnvironment
    /// Set when editing an existing listing (MKT-4); photos stay as they are.
    var editing: Listing?
    @Environment(\.dismiss) private var dismiss
    @State private var items: [PhotosPickerItem] = []
    @State private var images: [Data] = []
    @State private var pick = false
    @State private var kind: ListingKind = .part
    @State private var title = ""
    @State private var price = ""
    @State private var condition: ListingCondition = .used
    @State private var fits: Fitment?
    @State private var car: Car?
    @State private var cars: [Car] = []
    @State private var description = ""
    @State private var region = ""
    @State private var picking = false
    @State private var saving = false
    @State private var error: String?
    @State private var category: ListingCategory?

    private var cents: Int? { Dollars.cents(price) }

    init(env: AppEnvironment, initialKind: ListingKind = .part) {
        self.env = env
        _kind = State(initialValue: initialKind)
    }

    init(env: AppEnvironment, editing l: Listing) {
        self.env = env
        editing = l
        _kind = State(initialValue: l.kind)
        _title = State(initialValue: l.title)
        _price = State(initialValue: String(l.priceCents / 100))
        _condition = State(initialValue: l.condition)
        _fits = State(initialValue: l.fits)
        _description = State(initialValue: l.description)
        _region = State(initialValue: l.region)
        _category = State(initialValue: l.category)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s16) {
                    ScrollView(.horizontal) {
                        HStack(spacing: Space.s8) {
                            ForEach(Array(images.enumerated()), id: \.offset) { i, d in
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
                                            guard let from = dropped.first.flatMap(Int.init), images.indices.contains(from), from != i else { return false }
                                            images.move(fromOffsets: IndexSet(integer: from), toOffset: from < i ? i + 1 : i)
                                            return true
                                        }
                                        .accessibilityLabel(i == 0 ? Text("Cover photo", bundle: .module) : Text("Photo \(i + 1)", bundle: .module))
                                        .accessibilityActions {
                                            if i > 0 { Button { images.move(fromOffsets: IndexSet(integer: i), toOffset: 0) } label: { Text("Make cover", bundle: .module) } }
                                            if i > 0 { Button { images.swapAt(i, i - 1) } label: { Text("Move left", bundle: .module) } }
                                            if i < images.count - 1 { Button { images.swapAt(i, i + 1) } label: { Text("Move right", bundle: .module) } }
                                        }
                                }
                            }
                            if images.count < 8, editing == nil {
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
                    if images.count > 1 {
                        Text("Drag to reorder. The first photo is the cover.", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                    }
                    Text("What is it?", bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                    SegmentedSwitch(selection: $kind, options: [(.part, "Part"), (.car, "Car"), (.wanted, "Wanted")], bundle: .module)
                    Field("Title", text: $title, prompt: kind == .wanted ? "What you're looking for" : nil, bundle: .module, limit: 70)
                    Field(kind == .wanted ? "Budget" : "Price", text: $price, prompt: "$", bundle: .module).keyboardType(.numberPad)
                    if kind != .wanted {
                        HStack(spacing: Space.s8) {
                            Chip("New", bundle: .module, isSelected: condition == .new) { condition = .new }
                            Chip("Used", bundle: .module, isSelected: condition == .used) { condition = .used }
                            Chip("For parts", bundle: .module, isSelected: condition == .forParts) { condition = .forParts }
                        }
                    }
                    if kind != .car {
                        CategoryPicker(selection: $category, noneTitle: "Choose one").padding(.horizontal, -Space.margin)
                    }
                    if kind != .car {
                        Button { picking = true } label: {
                            Row(Text("Fits", bundle: .module), showsDivider: false, trailing: {
                                Text(verbatim: fits?.label ?? String(localized: "Any car", bundle: .module)).typeStyle(.sub)
                            })
                        }
                        .buttonStyle(RowButtonStyle())
                        .padding(.horizontal, -Space.margin)
                    } else {
                        Menu {
                            ForEach(cars) { c in
                                Button {
                                    car = c
                                    if title.isEmpty { title = c.fullLabel }
                                } label: { Text(verbatim: c.shortLabel) }
                            }
                        } label: {
                            Row(Text("Choose from your garage", bundle: .module), showsDivider: false, trailing: { Text(verbatim: car?.shortLabel ?? "").typeStyle(.sub) })
                        }
                        .buttonStyle(RowButtonStyle())
                        .padding(.horizontal, -Space.margin)
                    }
                    Field("Description", text: $description, bundle: .module, limit: 1500, axis: .vertical)
                    Field("Region", text: $region, prompt: "Like 'South Jersey'", bundle: .module, limit: 40)
                    if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                    PrimaryButton(editing == nil ? (kind == .wanted ? "Post it" : "List it") : "Save changes", bundle: .module, isLoading: saving) { save() }
                        .disabled(title.isEmpty || cents == nil || region.isEmpty)
                }
                .padding(Space.margin)
            }
            .background(Color.asphalt.ignoresSafeArea())
            .navigationTitle(editing == nil ? Text("List something", bundle: .module) : Text("Edit listing", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { QuietButton("Cancel", bundle: .module) { dismiss() } } }
            .photosPicker(isPresented: $pick, selection: $items, maxSelectionCount: 8, matching: .images)
            .sheet(isPresented: $picking) {
                NavigationStack {
                    VehiclePicker(catalog: env.catalog, mode: .range) { p in
                        if case let .fitment(f) = p { fits = f }
                        picking = false
                    }
                    .navigationTitle(Text("Fits", bundle: .module))
                }
            }
        }
        .onChange(of: items) {
            Task {
                var out = images
                for i in items {
                    if let d = try? await i.loadTransferable(type: Data.self), let jpeg = UIImage(data: d)?.jpegData(compressionQuality: 0.85) { out.append(jpeg) }
                }
                images = Array(out.prefix(8))
            }
        }
        .task {
            if let me = await env.auth.currentSession()?.userID { cars = (try? await env.garage.cars(of: me)) ?? [] }
            if region.isEmpty { region = (try? await env.profiles.myProfile().homeRegion) ?? "" }
        }
    }

    private func save() {
        guard !saving, let cents else { return }
        saving = true
        Task {
            if case .blocked = await env.safety.check(title + " " + description) {
                error = String(localized: "That listing can't be posted.", bundle: .module)
                saving = false
                return
            }
            let cat = kind == .car ? nil : category
            if var l = editing {
                l.kind = kind; l.title = title; l.priceCents = cents; l.condition = condition; l.description = description
                l.fits = kind == .car ? nil : fits; l.region = region; l.category = cat
                l.carID = l.keptCar(as: kind, picked: car?.id)
                do {
                    _ = try await env.market.updateListing(l)
                    dismiss()
                } catch {
                    self.error = message(for: error, fallback: String(localized: "Couldn't save it. Check your connection and try again.", bundle: .module))
                }
                saving = false
                return
            }
            do {
                var paths: [String] = []
                for d in images { paths.append(try await env.media.upload(d, contentType: "image/jpeg", to: .listings) { _ in }.path) }
                _ = try await env.market.createListing(ListingDraft(kind: kind, title: title, priceCents: cents,
                                                                   condition: condition, description: description,
                                                                   fits: kind == .car ? nil : fits,
                                                                   carID: kind == .car ? car?.id : nil, region: region,
                                                                   photoPaths: paths, category: cat, near: Coarse.here()))
                dismiss()
            } catch {
                self.error = message(for: error, fallback: String(localized: "Couldn't list it. Check your connection and try again.", bundle: .module))
            }
            saving = false
        }
    }
}

