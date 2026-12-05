import Core
import DesignSystem
import PerformanceModel
import PhotosUI
import SwiftUI

// MARK: G5 Timeline entry

struct TimelineEntrySheet: View {
    let ctx: GarageContext
    let car: Car
    let variant: CatalogVariant?
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date.now
    @State private var title = ""
    @State private var details = ""
    @State private var photo: PhotosPickerItem?
    @State private var pick = false
    @State private var modID: String?
    /// GAR-16
    @State private var isService = false
    @State private var odometer = ""
    @State private var unit = GarageUnits.defaultOdometer
    @State private var remind = false
    @State private var remindOn = Calendar.current.date(byAdding: .month, value: 6, to: .now) ?? .now
    /// GAR-18
    @State private var cost = ""
    /// GAR-19
    @State private var isPlanned = false
    /// The entry is saved and only its cost failed: the next tap retries the cost alone.
    @State private var costPending: BuildEntryID?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Sheet(Text("Add to timeline", bundle: .module)) {
            Color.clear.frame(height: 0).photosPicker(isPresented: $pick, selection: $photo, matching: .images)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s16) {
                    DatePicker(selection: $date, displayedComponents: .date) { Text("Date", bundle: .module) }.tint(.sodium)
                        .typeStyle(.body).foregroundStyle(Color.chalk)
                    Field("What did you do?", text: $title, bundle: .module, limit: 60)
                    Field("Details", text: $details, bundle: .module, limit: 500, axis: .vertical)
                    Button { pick = true } label: {
                        Row(photo == nil ? Text("Add a photo", bundle: .module) : Text("Photo added", bundle: .module), showsDivider: false, trailing: { Disclosure() })
                    }
                    .buttonStyle(RowButtonStyle())
                    Menu {
                        Button { modID = nil } label: { Text("None", bundle: .module) }
                        ForEach(linkable, id: \.id) { m in Button(m.name) { modID = m.id } }
                    } label: {
                        Row(Text("Link a mod", bundle: .module), showsDivider: false, trailing: {
                            Text(verbatim: modID.flatMap { ModCatalog.mod($0)?.name } ?? "").typeStyle(.sub)
                        })
                    }
                    .buttonStyle(RowButtonStyle())
                    Field("Cost", text: $cost, prompt: "Optional. Only you see it.", bundle: .module).keyboardType(.decimalPad)
                    Toggle(isOn: $isPlanned) { Text("Planned", bundle: .module) }.tint(.sodium).typeStyle(.body).foregroundStyle(Color.chalk)
                    Toggle(isOn: $isService) { Text("Service", bundle: .module) }.tint(.sodium).typeStyle(.body).foregroundStyle(Color.chalk)
                    if isService {
                        HStack(alignment: .bottom, spacing: Space.s12) {
                            Field("Odometer", text: $odometer, prompt: "Optional", bundle: .module).keyboardType(.numberPad)
                            SegmentedSwitch(selection: $unit, options: [(OdometerUnit.mi, "mi"), (OdometerUnit.km, "km")], bundle: .module)
                                .frame(maxWidth: Size.row * 2)
                        }
                        Toggle(isOn: $remind) { Text("Remind me", bundle: .module) }.tint(.sodium).typeStyle(.body).foregroundStyle(Color.chalk)
                        if remind {
                            DatePicker(selection: $remindOn, in: Date.now..., displayedComponents: .date) { Text("On", bundle: .module) }.tint(.sodium)
                                .typeStyle(.body).foregroundStyle(Color.chalk)
                        }
                    }
                    if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                    PrimaryButton("Add to timeline", bundle: .module, isLoading: saving) { save() }.disabled(title.isEmpty)
                }
                .padding(Space.margin)
            }
        }
        .presentationDetents([.large])
    }

    private var linkable: [Mod] {
        guard let spec = VehicleSpec.from(variant: variant, car: car) else { return ModCatalog.all.filter { $0.platforms.isEmpty } }
        return ModCatalog.available(for: spec, platform: ModCatalog.platform(for: car, variant: variant))
    }

    private func save() {
        guard !saving else { return }
        let cents = GarageUnits.cents(cost)
        guard cost.isEmpty || cents != nil else {
            error = String(localized: "Enter the cost as a number, like 349.99.", bundle: .module)
            return
        }
        saving = true
        Task {
            if let costPending {
                do {
                    if let cents { try await ctx.env.garage.setBuildCost(costPending, cents: cents) }
                    onSave()
                    dismiss()
                } catch {
                    self.error = String(localized: "The entry is saved, but its cost isn't. Check your connection and try again.", bundle: .module)
                }
                saving = false
                return
            }
            do {
                var path: String?
                if let photo, let data = try await photo.loadTransferable(type: Data.self) {
                    path = try await ctx.env.media.upload(data, contentType: "image/jpeg", to: .cars, progress: { _ in }).path
                }
                let reading = isService ? Int(odometer.filter(\.isNumber)) : nil
                let saved = try await ctx.env.garage.addBuildEntry(BuildEntry(
                    carID: car.id, happenedOn: date, title: title, body: details, photoPath: path, modID: modID,
                    isService: isService, odometer: reading, odometerUnit: reading == nil ? nil : unit,
                    remindOn: isService && remind ? remindOn : nil, isPlanned: isPlanned))
                await ServiceReminder.sync(saved, car: car)
                if let modID, !car.mods.contains(modID) {
                    var updated = car
                    updated.mods = ModLink.adding(modID, to: car.mods)
                    try await ctx.env.garage.updateCar(updated)
                }
                if let cents {
                    do { try await ctx.env.garage.setBuildCost(saved.id, cents: cents) } catch {
                        costPending = saved.id
                        onSave()
                        self.error = String(localized: "The entry is saved, but its cost isn't. Check your connection and try again.", bundle: .module)
                        saving = false
                        return
                    }
                }
                onSave()
                dismiss()
            } catch WaypointsError.rateLimited {
                error = GarageCopy.rateLimited
            } catch {
                self.error = String(localized: "Couldn't save. Check your connection and try again.", bundle: .module)
            }
            saving = false
        }
    }
}

// MARK: GAR-13 Spec overrides

/// The owner's numbers replace the catalog's (GAR-13). A blank field falls back to the
/// catalog value; a value equal to the catalog's stores no override.
struct SpecSheet: View {
    let ctx: GarageContext
    let car: Car
    let variant: CatalogVariant?
    let onSave: (Car) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var input: SpecInput
    @State private var error: String?
    @State private var saving = false

    init(ctx: GarageContext, car: Car, variant: CatalogVariant?, onSave: @escaping (Car) -> Void) {
        self.ctx = ctx; self.car = car; self.variant = variant; self.onSave = onSave
        _input = State(initialValue: SpecInput(car: car, variant: variant, metric: Locale.current.measurementSystem == .metric))
    }

    var body: some View {
        Sheet(Text("Edit specs", bundle: .module)) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s16) {
                    Text("Your numbers replace the catalog's. Leave a field blank to use the catalog value.", bundle: .module)
                        .typeStyle(.body).foregroundStyle(Color.dust)
                    Field("Horsepower", text: $input.hp, bundle: .module).keyboardType(.numberPad)
                    Field("Torque (lb-ft)", text: $input.torque, bundle: .module).keyboardType(.numberPad)
                    Field(input.metric ? "Weight (kg)" : "Weight (lb)", text: $input.weight, bundle: .module).keyboardType(.numberPad)
                    Field("Redline (rpm)", text: $input.redline, bundle: .module).keyboardType(.numberPad)
                    if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                    PrimaryButton("Save specs", bundle: .module, isLoading: saving) { save() }
                }
                .padding(Space.margin)
            }
        }
        .presentationDetents([.large])
    }

    private func save() {
        guard !saving else { return }
        guard input.isValid else {
            error = String(localized: "Enter each spec as a number.", bundle: .module)
            return
        }
        saving = true
        var updated = car
        updated.specOverrides = input.overrides(for: car, variant: variant)
        Task {
            do {
                onSave(try await ctx.env.garage.updateCar(updated))
                dismiss()
            } catch {
                self.error = GarageCopy.failed
                saving = false
            }
        }
    }
}
