import Core
import DesignSystem
import SwiftUI

/// What the picker returns.
public enum PickedVehicle: Sendable, Hashable {
    /// Full mode: everything needed to create a car.
    case car(NewCar)
    /// Model-only mode (Spots).
    case model(make: String, model: String, modelID: Int64, year: Int?)
    /// Range mode (Market "Fits").
    case fitment(Fitment)
}

public enum PickerMode: Sendable, Hashable { case full, modelOnly, range }

/// The 16 paint families with representative colors (plan 11.1).
public enum PaintFamily: String, CaseIterable, Sendable {
    case black, white, silver, gray, red, maroon, orange, yellow, gold, green, teal, blue, navy, purple, brown, beige

    public var hex: String {
        switch self {
        case .black: "#111214"
        case .white: "#F2F2F0"
        case .silver: "#A7A9AC"
        case .gray: "#5E6266"
        case .red: "#B11226"
        case .maroon: "#5C1A22"
        case .orange: "#E2641B"
        case .yellow: "#F2C21B"
        case .gold: "#B8963E"
        case .green: "#2F6B3A"
        case .teal: "#1F7A80"
        case .blue: "#2B6CD1"
        case .navy: "#1C2A4A"
        case .purple: "#5B3A7A"
        case .brown: "#5A3B26"
        case .beige: "#CDBB98"
        }
    }

    public var title: String { rawValue.capitalized }
}

/// The picker's answers and every transition between steps. The view only renders it, so the
/// flow is driven and checked without a screen.
@MainActor @Observable final class VehiclePickerModel {
    let catalog: any VehicleCatalogService
    /// GAR-5: supplies paint names other owners used on the picked make; nil in previews.
    let garage: (any GarageRepository)?
    let mode: PickerMode
    let onPick: @MainActor (PickedVehicle) -> Void

    var query = ""
    var results: [CatalogVariant] = []
    var popular: [CatalogMake] = []
    var allMakes: [CatalogMake] = []
    var models: [CatalogModel] = []
    var years: [Int] = []
    var variants: [CatalogVariant] = []

    var make: CatalogMake?
    var model: CatalogModel?
    var year: Int?
    var yearTo: Int?
    var variant: CatalogVariant?
    var manualTrim: ManualTrim?
    var family: PaintFamily?
    var customColor: Color = .gray
    var useCustom = false
    var paintName = ""
    var paintSuggestions: [String] = []
    var showVIN = false
    var vin = ""
    var vinError: String?
    var vinLoading = false
    var scanning = false
    var tick = 0
    var draftTrim = ManualTrim()
    var showManual = false
    /// The step whose "Mine isn't listed" form is open.
    var unlistedAt: Step?
    var draftCar = UnlistedCar()

    /// "Mine isn't listed" at the trim step: a car row stores make, model, and trim as text, and
    /// nothing else, so the trim name is all the form asks for.
    struct ManualTrim: Hashable { var trim = "" }
    /// The free-text car typed after "Mine isn't listed" at the make or model step (GAR-3).
    struct UnlistedCar: Hashable { var make = ""; var model = ""; var year = ""; var trim = "" }

    enum Step: Hashable { case make, model, year, yearTo, trim, color }

    init(catalog: any VehicleCatalogService, garage: (any GarageRepository)?, mode: PickerMode,
         onPick: @escaping @MainActor (PickedVehicle) -> Void) {
        self.catalog = catalog; self.garage = garage; self.mode = mode; self.onPick = onPick
    }

    var step: Step {
        guard make != nil else { return .make }
        guard model != nil else { return .model }
        switch mode {
        case .modelOnly: return .year
        case .range: return year == nil ? .year : .yearTo
        case .full:
            if year == nil { return .year }
            if variant == nil && manualTrim == nil { return .trim }
            return .color
        }
    }

    /// The trim shown in the breadcrumb: the catalog's, or a typed one.
    var trimName: String? { variant?.trim ?? (manualTrim?.trim.isEmpty == false ? manualTrim?.trim : nil) }

    var paint: Color {
        if useCustom { return customColor }
        return family.flatMap { Color(paintHex: $0.hex) } ?? .dust
    }

    // MARK: Loading

    func load() async {
        popular = (try? await catalog.popularMakes()) ?? []
        allMakes = (try? await catalog.makes()) ?? []
    }

    func loadPaintSuggestions() async {
        guard let garage, let name = make?.name else { paintSuggestions = []; return }
        paintSuggestions = (try? await garage.paintNames(forMake: name)) ?? []
    }

    /// Debounced: a newer query cancels this one.
    func runSearch(debounce: Duration = .milliseconds(150)) async {
        guard !query.isEmpty else { results = []; return }
        try? await Task.sleep(for: debounce)
        guard !Task.isCancelled else { return }
        let found = (try? await catalog.search(query, limit: 8)) ?? []
        if !Task.isCancelled { results = found }
    }

    // MARK: Steps

    func clear(from step: Step) {
        switch step {
        case .make: make = nil; fallthrough
        case .model: model = nil; fallthrough
        case .year: year = nil; fallthrough
        case .yearTo: yearTo = nil; fallthrough
        case .trim: variant = nil; manualTrim = nil; fallthrough
        case .color: family = nil
        }
        showManual = false
        unlistedAt = nil
    }

    func pickMake(_ m: CatalogMake) async {
        make = m
        models = []
        let list = (try? await catalog.models(of: m.id)) ?? []
        if make?.id == m.id { models = list }
    }

    func pickModel(_ m: CatalogModel) async {
        model = m
        years = []
        var list = (try? await catalog.years(of: m.id)) ?? []
        if list.isEmpty, m.yearFrom <= m.yearTo { list = Array((m.yearFrom...m.yearTo).reversed()) }
        if model?.id == m.id { years = list }
    }

    /// Years offered at the current step: "To" never goes below "From".
    var yearOptions: [Int] { step == .yearTo ? years.filter { $0 >= (year ?? 0) } : years }

    func pickYear(_ y: Int) async {
        guard let make, let model else { return }
        tick += 1
        switch (mode, step) {
        case (.modelOnly, _):
            onPick(.model(make: make.name, model: model.name, modelID: model.id, year: y))
        case (.range, .yearTo):
            yearTo = y
            onPick(.fitment(Fitment(make: make.name, model: model.name, yearFrom: year, yearTo: y)))
        default:
            year = y
            guard mode == .full else { return }
            let list = (try? await catalog.variants(of: model.id, year: y)) ?? []
            guard self.model?.id == model.id, year == y, variant == nil, manualTrim == nil else { return }
            variants = list
            if list.count == 1 { variant = list[0] }
            if list.isEmpty { manualTrim = ManualTrim() }
        }
    }

    /// Spots: any year of the picked model.
    func pickAnyYear() {
        guard let make, let model else { return }
        onPick(.model(make: make.name, model: model.name, modelID: model.id, year: nil))
    }

    func pickFamily(_ f: PaintFamily) {
        family = f
        useCustom = false
        tick += 1
    }

    func finish() {
        guard let make, let model, let year else { return }
        let hex = useCustom ? customColor.hexString : family?.hex
        onPick(.car(NewCar(catalogVariantID: variant?.id, year: year, make: make.name, model: model.name, trim: trimName,
                           colorFamily: useCustom ? nil : family?.rawValue, colorHex: hex,
                           paintName: paintName.isEmpty ? nil : paintName)))
    }

    // MARK: Mine isn't listed (make and model steps)

    private var currentYear: Int { Calendar.current.component(.year, from: .now) }

    /// The typed year when it is a plausible model year, otherwise nil.
    var draftYear: Int? {
        guard let y = Int(draftCar.year.trimmingCharacters(in: .whitespaces)), (1886...currentYear + 2).contains(y) else { return nil }
        return y
    }

    func draftReady(at step: Step) -> Bool {
        let makeName = step == .make ? draftCar.make : (make?.name ?? "")
        guard !makeName.trimmingCharacters(in: .whitespaces).isEmpty,
              !draftCar.model.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        // A car needs its year; Spots and Fits can leave it open, but not half typed.
        if mode == .full { return draftYear != nil }
        return draftCar.year.isEmpty || draftYear != nil
    }

    func openUnlisted(at step: Step) {
        draftCar = UnlistedCar()
        unlistedAt = step
    }

    /// Stores the typed car as text: no catalog ids, straight to colour (or back to the caller
    /// in model-only and range modes).
    func useUnlisted(at step: Step) {
        guard draftReady(at: step) else { return }
        let makeName = step == .make ? draftCar.make.trimmingCharacters(in: .whitespaces) : (make?.name ?? "")
        let modelName = draftCar.model.trimmingCharacters(in: .whitespaces)
        let trim = draftCar.trim.trimmingCharacters(in: .whitespaces)
        tick += 1
        switch mode {
        case .modelOnly:
            onPick(.model(make: makeName, model: modelName, modelID: 0, year: draftYear))
        case .range:
            onPick(.fitment(Fitment(make: makeName, model: modelName, yearFrom: draftYear, yearTo: draftYear)))
        case .full:
            guard let y = draftYear else { return }
            let picked = step == .make ? CatalogMake(id: -1, name: makeName) : (make ?? CatalogMake(id: -1, name: makeName))
            make = picked
            if step == .make { models = [] }
            model = CatalogModel(id: -1, makeID: picked.id, name: modelName, yearFrom: y, yearTo: y)
            years = [y]
            year = y
            variants = []
            variant = nil
            manualTrim = ManualTrim(trim: trim)
        }
        unlistedAt = nil
    }

    // MARK: Search

    /// A search result answers every step it covers at once.
    func jump(to v: CatalogVariant) async {
        query = ""
        make = allMakes.first { $0.name == v.make } ?? CatalogMake(id: -1, name: v.make)
        let makeID = make?.id ?? -1
        model = CatalogModel(id: v.modelID, makeID: makeID, name: v.model, yearFrom: v.year, yearTo: v.year)
        yearTo = nil
        manualTrim = nil
        unlistedAt = nil
        models = []
        years = [v.year]
        variants = [v]
        switch mode {
        case .full:
            year = v.year
            variant = v
        case .modelOnly:
            onPick(.model(make: v.make, model: v.model, modelID: v.modelID, year: v.year))
            return
        case .range:
            year = v.year
        }
        let m = makeID == -1 ? [] : (try? await catalog.models(of: makeID)) ?? []
        let y = (try? await catalog.years(of: v.modelID)) ?? []
        let t = mode == .full ? (try? await catalog.variants(of: v.modelID, year: v.year)) ?? [] : []
        guard model?.id == v.modelID else { return }
        if make?.id == makeID { models = m }
        if !y.isEmpty { years = y }
        if !t.isEmpty, year == v.year { variants = t }
    }

    // MARK: VIN

    func lookUpVIN() async {
        vinError = nil
        vinLoading = true
        defer { vinLoading = false }
        do {
            let d = try await catalog.decodeVIN(vin)
            if let id = d.variantID, let v = try await catalog.variant(id) {
                let trims = (try? await catalog.variants(of: v.modelID, year: v.year)) ?? []
                await jump(to: v)
                if trims.count > 1 {
                    variants = trims
                    variant = d.trim.flatMap { t in trims.first { $0.trim?.lowercased() == t.lowercased() } }
                }
            } else if let makeName = d.make, let found = allMakes.first(where: { $0.name.lowercased() == makeName.lowercased() }) {
                clear(from: .make)
                await pickMake(found)
            } else {
                vinError = String(localized: "That VIN isn't in the catalog. Pick the car by hand.", bundle: .module)
                return
            }
            showVIN = false
        } catch WaypointsError.offline {
            vinError = String(localized: "VIN lookup needs a connection.", bundle: .module)
        } catch {
            vinError = String(localized: "That VIN didn't decode. Check the 17 characters.", bundle: .module)
        }
    }
}

/// G4 Vehicle picker (plan 11.1): one question at a time, a breadcrumb of answers, search always on top.
public struct VehiclePicker: View {
    let markerIcon: String
    let actionTitle: LocalizedStringKey
    @State private var model: VehiclePickerModel

    public init(catalog: any VehicleCatalogService, garage: (any GarageRepository)? = nil, mode: PickerMode = .full,
                markerIcon: String = "coupe",
                actionTitle: LocalizedStringKey = "Add to garage", onPick: @escaping @MainActor (PickedVehicle) -> Void) {
        self.init(model: VehiclePickerModel(catalog: catalog, garage: garage, mode: mode, onPick: onPick),
                  markerIcon: markerIcon, actionTitle: actionTitle)
    }

    init(model: VehiclePickerModel, markerIcon: String = "coupe", actionTitle: LocalizedStringKey = "Add to garage") {
        _model = State(initialValue: model)
        self.markerIcon = markerIcon
        self.actionTitle = actionTitle
    }

    private typealias Step = VehiclePickerModel.Step

    public var body: some View {
        VStack(spacing: 0) {
            Field("Search", text: $model.query, prompt: "Search, like '2019 mustang gt'", bundle: .module)
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.s8)
            breadcrumb
            ScrollView {
                if !model.query.isEmpty {
                    searchResults
                } else {
                    stepView.transition(.opacity)
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color.asphalt)
        .motion(.standard, value: model.step)
        .haptic(.tick, trigger: model.tick)
        .toolbar {
            if model.mode == .full {
                ToolbarItem(placement: .topBarTrailing) { QuietButton("Use VIN", bundle: .module) { model.showVIN = true } }
            }
        }
        .sheet(isPresented: $model.showVIN) { vinSheet }
        .task { await model.load() }
        .task(id: model.make?.name) { await model.loadPaintSuggestions() }
        .task(id: model.query) { await model.runSearch() }
    }

    // MARK: Breadcrumb

    @ViewBuilder private var breadcrumb: some View {
        let tokens: [(String, () -> Void)] = [
            model.make.map { m in (m.name, { model.clear(from: .make) }) },
            model.model.map { m in (m.name, { model.clear(from: .model) }) },
            model.year.map { y in (String(y), { model.clear(from: .year) }) },
            model.yearTo.map { y in (String(localized: "to \(y)", bundle: .module), { model.clear(from: .yearTo) }) },
            model.trimName.map { t in (t, { model.clear(from: .trim) }) },
        ].compactMap { $0 }
        if !tokens.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s4) {
                    ForEach(Array(tokens.enumerated()), id: \.offset) { index, token in
                        if index > 0 { Text(verbatim: "·").foregroundStyle(Color.gravel).accessibilityHidden(true) }
                        Button(action: token.1) {
                            Text(verbatim: token.0).typeStyle(.sub).foregroundStyle(Color.sodium)
                                .frame(minWidth: Size.hitTarget, minHeight: Size.hitTarget)
                                .contentShape(Rectangle())
                        }
                        .accessibilityHint(Text("Changes this choice", bundle: .module))
                    }
                }
                .padding(.horizontal, Space.margin)
            }
        }
    }

    // MARK: Steps

    @ViewBuilder private var stepView: some View {
        switch model.step {
        case .make: makeStep
        case .model: modelStep
        case .year: yearStep(title: model.mode == .range ? "From" : "Year")
        case .yearTo: yearStep(title: "To")
        case .trim: trimStep
        case .color: colorStep
        }
    }

    private var makeStep: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if !model.popular.isEmpty {
                SectionLabel("Popular", bundle: .module)
                ForEach(model.popular) { m in makeRow(m) }
            }
            SectionLabel("All makes", bundle: .module)
            ForEach(model.allMakes) { m in makeRow(m) }
            unlistedEntry(at: .make)
        }
    }

    private func makeRow(_ m: CatalogMake) -> some View {
        Button { Task { await model.pickMake(m) } } label: { Row(Text(verbatim: m.name)) }
            .buttonStyle(RowButtonStyle())
    }

    private var modelStep: some View {
        let current = model.models.filter { $0.yearTo >= Calendar.current.component(.year, from: .now) - 1 }
        let older = model.models.filter { !current.contains($0) }
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(current) { modelRow($0) }
            if !older.isEmpty {
                SectionLabel("Older models", bundle: .module)
                ForEach(older) { modelRow($0) }
            }
            unlistedEntry(at: .model)
        }
    }

    @ViewBuilder private func unlistedEntry(at step: Step) -> some View {
        if model.unlistedAt == step {
            VStack(spacing: Space.s12) {
                if step == .make {
                    Field("Make", text: $model.draftCar.make, prompt: "Like 'Datsun'", bundle: .module, limit: 40)
                }
                Field("Model", text: $model.draftCar.model, prompt: "Like 'Skyline GT-R'", bundle: .module, limit: 60)
                Field(model.mode == .full ? LocalizedStringKey("Year") : LocalizedStringKey("Year (optional)"),
                      text: $model.draftCar.year, prompt: "Like '1999'", bundle: .module)
                    .keyboardType(.numberPad)
                if model.mode == .full {
                    Field("Trim (optional)", text: $model.draftCar.trim, prompt: "Like 'V-Spec'", bundle: .module, limit: 40)
                }
                SecondaryButton("Use this", bundle: .module) { model.useUnlisted(at: step) }
                    .disabled(!model.draftReady(at: step))
            }
            .padding(Space.margin)
        } else {
            Button { model.openUnlisted(at: step) } label: { Row(Text("Mine isn't listed", bundle: .module), showsDivider: false) }
                .buttonStyle(RowButtonStyle())
        }
    }

    private func modelRow(_ m: CatalogModel) -> some View {
        Button { Task { await model.pickModel(m) } } label: {
            Row(Text(verbatim: m.name), trailing: {
                Text(verbatim: "\(m.yearFrom)–\(m.yearTo)").typeStyle(.readoutS)
            })
        }
        .buttonStyle(RowButtonStyle())
    }

    private func yearStep(title: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(title, bundle: .module)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s8) {
                    ForEach(model.yearOptions, id: \.self) { y in
                        Button { Task { await model.pickYear(y) } } label: {
                            Text(verbatim: String(y)).typeStyle(.readoutM).foregroundStyle(Color.chalk)
                                .frame(minWidth: Size.hitTarget * 1.4, minHeight: Size.control)
                                .background(Color.concrete, in: RoundedRectangle(cornerRadius: Radius.r12))
                        }
                    }
                }
                .padding(.horizontal, Space.margin)
            }
            if model.mode == .modelOnly {
                QuietButton("Any year", bundle: .module) { model.pickAnyYear() }
                    .padding(Space.margin)
            }
        }
    }

    private var trimStep: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(model.variants) { v in
                Button { model.variant = v } label: {
                    Row(v.trim.map { Text(verbatim: $0) } ?? Text("Base", bundle: .module),
                        subtitle: Text(verbatim: [v.engine, v.drive?.rawValue.uppercased(), v.transmission].compactMap { $0 }.joined(separator: " · ")))
                }
                .buttonStyle(RowButtonStyle())
            }
            if model.showManual {
                VStack(spacing: Space.s12) {
                    Field("Trim", text: $model.draftTrim.trim, prompt: "Like 'GT Premium'", bundle: .module)
                    SecondaryButton("Use this", bundle: .module) { model.manualTrim = model.draftTrim }
                }
                .padding(Space.margin)
            } else {
                Button { model.showManual = true } label: { Row(Text("Mine isn't listed", bundle: .module), showsDivider: false) }
                    .buttonStyle(RowButtonStyle())
            }
        }
    }

    private var colorStep: some View {
        VStack(alignment: .leading, spacing: Space.s16) {
            SilhouetteIcon(markerIcon, paint: model.paint)
                .frame(width: Size.Marker.you * 3, height: Size.Marker.you * 3)
                .frame(maxWidth: .infinity)
                .padding(.top, Space.s16)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s8), count: 8), spacing: Space.s8) {
                ForEach(PaintFamily.allCases, id: \.self) { f in
                    let selected = model.family == f && !model.useCustom
                    Button { model.pickFamily(f) } label: {
                        Circle().fill(Color(paintHex: f.hex) ?? .dust)
                            .overlay(Circle().strokeBorder(selected ? Color.sodium : Color.seam, lineWidth: Size.Marker.ring))
                            .frame(height: Size.hitTarget)
                    }
                    .accessibilityLabel(Text(verbatim: f.title))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            ColorPicker(selection: $model.customColor, supportsOpacity: false) {
                Text("Exact color", bundle: .module).typeStyle(.body).foregroundStyle(Color.chalk)
            }
            .onChange(of: model.customColor) { model.useCustom = true }
            Field("Paint name", text: $model.paintName, prompt: "Like 'Grabber Blue'", bundle: .module, limit: 40)
            if !model.paintSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: Space.s8) {
                    SectionLabel("Other owners used", bundle: .module)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Space.s8) {
                            ForEach(model.paintSuggestions, id: \.self) { name in
                                Chip(verbatim: name, isSelected: model.paintName == name) { model.paintName = name }
                            }
                        }
                    }
                }
            }
            PrimaryButton(actionTitle, bundle: .module) { model.finish() }
                .disabled(model.family == nil && !model.useCustom)
        }
        .padding(.horizontal, Space.margin)
        .padding(.bottom, Space.s24)
    }

    // MARK: Search

    private var searchResults: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if model.results.isEmpty {
                Text("Nothing found for '\(model.query)'.", bundle: .module).typeStyle(.sub).foregroundStyle(Color.dust).padding(Space.margin)
            }
            ForEach(model.results) { v in
                Button { Task { await model.jump(to: v) } } label: {
                    Row(Text(verbatim: v.label),
                        subtitle: Text(verbatim: [v.engine, v.transmission].compactMap { $0 }.joined(separator: " · ")))
                }
                .buttonStyle(RowButtonStyle())
            }
        }
    }

    // MARK: VIN

    private var vinSheet: some View {
        Sheet(Text("Use VIN", bundle: .module)) {
            VStack(spacing: Space.s16) {
                Field("VIN", text: $model.vin, prompt: "17 characters", bundle: .module, limit: 17,
                      error: model.vinError.map { Text(verbatim: $0) })
                if VINScanner.isAvailable {
                    SecondaryButton("Scan with the camera", bundle: .module) { model.scanning = true }
                }
                PrimaryButton("Look up", bundle: .module, isLoading: model.vinLoading) { Task { await model.lookUpVIN() } }
                    .disabled(model.vin.count != 17 || model.vinLoading)
            }
            .padding(Space.margin)
        }
        .presentationDetents([.medium])
        .fullScreenCover(isPresented: $model.scanning) {
            VINScanner { found in
                model.vin = found
                model.scanning = false
            }
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) {
                IconButton(Symbol.close, label: "Close", bundle: .module, style: .overMap) { model.scanning = false }.padding(Space.margin)
            }
        }
    }
}

extension Color {
    /// "#RRGGBB" for a picked custom color.
    var hexString: String {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ v: CGFloat) -> Int { Int((max(0, min(1, v)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}
