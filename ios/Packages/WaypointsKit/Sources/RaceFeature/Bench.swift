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

/// Pick the car with the vehicle picker, then its mods.
struct BenchPicker: View {
    let env: AppEnvironment
    let done: (BenchCar) -> Void
    @State private var car: Car?
    @State private var spec: VehicleSpec?
    @State private var available: [Mod] = []
    @State private var chosen: Set<String> = []
    @State private var noSpec = false

    var body: some View {
        NavigationStack {
            Group {
                if let car, let spec {
                    mods(car: car, spec: spec)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        if noSpec {
                            Text("The catalog has no power figure for that car. Pick another.", bundle: .module)
                                .typeStyle(.foot).foregroundStyle(Color.brake).padding(.horizontal, Space.margin)
                        }
                        VehiclePicker(catalog: env.catalog, garage: env.garage, actionTitle: "Race this car") { picked in
                            guard case let .car(new) = picked else { return }
                            Task { await choose(new) }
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
                if !available.isEmpty {
                    SectionLabel("MODS", bundle: .module)
                    ForEach(available) { m in
                        Button { toggle(m) } label: {
                            Row(Text(verbatim: m.name), subtitle: Text(verbatim: m.rangeText(base: spec.hpCrank)), trailing: {
                                Image(systemName: chosen.contains(m.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(chosen.contains(m.id) ? Color.sodium : Color.gravel)
                                    .accessibilityHidden(true)
                            })
                        }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityAddTraits(chosen.contains(m.id) ? .isSelected : [])
                    }
                }
                VStack(spacing: Space.s12) {
                    PrimaryButton(chosen.isEmpty ? "Race it stock" : "Race it with these mods", bundle: .module) {
                        let ids = available.map(\.id).filter(chosen.contains)
                        done(BenchCar(label: car.fullLabel, spec: spec, mods: ids))
                    }
                    QuietButton("Pick another car", bundle: .module) { self.car = nil; self.spec = nil; chosen = [] }
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.s24)
            }
            .padding(.vertical, Space.margin)
        }
    }

    /// The simulator's switch rules; what the mod needs and this car can take comes on with it.
    private func toggle(_ m: Mod) {
        chosen = ModCatalog.toggling(m, in: chosen)
        guard chosen.contains(m.id) else { return }
        for r in ModCatalog.missing(for: m, in: chosen, available: available) { chosen = ModCatalog.switchingOn(r, in: chosen) }
    }

    private func choose(_ new: NewCar) async {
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
}
