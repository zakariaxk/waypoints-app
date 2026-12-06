import Core
import DesignSystem
import PerformanceModel
import SwiftUI
import VehicleCatalog

/// A bench-race opponent (STR-10): a catalog car, stock or with mods from `ModCatalog`, run by
/// the model with a clean launch, like a house car.
struct BenchCar: Hashable {
    let label: String
    let spec: VehicleSpec
    let mods: [String]

    var title: String {
        mods.isEmpty ? String(localized: "\(label) · stock", bundle: .module)
            : String(localized: "\(label) · \(mods.count) mods", bundle: .module)
    }
}

/// The bench picker's state: the picked car, its spec, and the mods chosen for it.
@MainActor
@Observable
final class BenchModel {
    let env: AppEnvironment
    var car: Car?
    var spec: VehicleSpec?
    var available: [Mod] = []
    var chosen: Set<String> = []
    var noSpec = false

    init(env: AppEnvironment) { self.env = env }

    /// The opponent as picked, mods in catalog order.
    var bench: BenchCar? {
        guard let car, let spec else { return nil }
        return BenchCar(label: car.fullLabel, spec: spec, mods: available.map(\.id).filter(chosen.contains))
    }

    /// The simulator's switch rules; what the mod needs and this car can take comes on with it.
    func toggle(_ m: Mod) {
        chosen = ModCatalog.toggling(m, in: chosen)
        guard chosen.contains(m.id) else { return }
        for r in ModCatalog.missing(for: m, in: chosen, available: available) { chosen = ModCatalog.switchingOn(r, in: chosen) }
    }

    func choose(_ new: NewCar) async {
        var variant: CatalogVariant?
        if let id = new.catalogVariantID { variant = try? await env.catalog.variant(id) }
        let c = Car(ownerID: UserID(raw: UUID()), catalogVariantID: new.catalogVariantID, year: new.year, make: new.make,
                    model: new.model, trim: new.trim)
        guard let s = VehicleSpec.from(variant: variant, car: c) else { noSpec = true; return }
        noSpec = false
        available = ModCatalog.available(for: s, platform: ModCatalog.platform(for: c, variant: variant))
        spec = s
        car = c
    }

    func pickAnother() {
        car = nil
        spec = nil
        chosen = []
    }
}

/// Pick the car with the vehicle picker, then its mods.
struct BenchPicker: View {
    let done: (BenchCar) -> Void
    @State private var model: BenchModel

    init(env: AppEnvironment, done: @escaping (BenchCar) -> Void) { self.init(model: BenchModel(env: env), done: done) }

    init(model: BenchModel, done: @escaping (BenchCar) -> Void) {
        _model = State(initialValue: model)
        self.done = done
    }

    var body: some View {
        NavigationStack {
            Group {
                if let car = model.car, let spec = model.spec {
                    mods(car: car, spec: spec)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        if model.noSpec {
                            Text("The catalog has no power figure for that car. Pick another.", bundle: .module)
                                .typeStyle(.foot).foregroundStyle(Color.brake).padding(.horizontal, Space.margin)
                        }
                        VehiclePicker(catalog: model.env.catalog, garage: model.env.garage, actionTitle: "Race this car") { picked in
                            guard case let .car(new) = picked else { return }
                            Task { await model.choose(new) }
                        }
                    }
                }
            }
            .background(Color.asphalt.ignoresSafeArea())
            .navigationTitle(Text("Bench race", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func mods(car: Car, spec: VehicleSpec) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text(verbatim: car.fullLabel).typeStyle(.title).foregroundStyle(Color.chalk)
                    Text(verbatim: HouseCar.specLine(spec)).typeStyle(.sub).foregroundStyle(Color.dust)
                }
                .padding(.horizontal, Space.margin)
                if !model.available.isEmpty {
                    SectionLabel("MODS", bundle: .module)
                    ForEach(model.available) { m in
                        let on = model.chosen.contains(m.id)
                        Button { model.toggle(m) } label: {
                            Row(Text(verbatim: m.name), subtitle: Text(verbatim: m.rangeText(base: spec.hpCrank)), trailing: {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(on ? Color.sodium : Color.gravel)
                                    .accessibilityHidden(true)
                            })
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                VStack(spacing: Space.s12) {
                    PrimaryButton(model.chosen.isEmpty ? "Race it stock" : "Race it with these mods", bundle: .module) {
                        if let bench = model.bench { done(bench) }
                    }
                    QuietButton("Pick another car", bundle: .module) { model.pickAnother() }
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.s24)
            }
            .padding(.vertical, Space.margin)
        }
    }
}
