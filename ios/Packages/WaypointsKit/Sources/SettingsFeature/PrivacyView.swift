import Core
import DesignSystem
import MapKit
import SwiftUI

// MARK: S2 Privacy and location

@MainActor
@Observable
final class PrivacyModel {
    let env: AppEnvironment
    var settings = PrivacySettings.defaults
    var zones: [HomeZone] = []
    var error: String?
    /// "Keep sharing when the app is closed" follows the Always grant; only iOS Settings can take it back.
    var background = false
    var loaded = false
    /// The preview strip draws your own marker in your car's paint.
    var icon = "coupe"
    var paint: Color = .dust

    init(env: AppEnvironment) { self.env = env }

    func load() async {
        if let s = try? await env.profiles.myPrivacySettings() {
            settings = s
            loaded = true
        } else {
            error = String(localized: "Couldn't load your settings. Check your connection and try again.", bundle: .module)
        }
        if let me = try? await env.profiles.myProfile() {
            icon = me.markerIcon
            if let id = me.primaryCarID, let hex = (try? await env.garage.car(id))?.colorHex { paint = Color(paintHex: hex) ?? .dust }
        }
        for await z in await env.location.homeZones() { zones = z }
    }

    func save(_ new: PrivacySettings) {
        guard loaded else {
            error = String(localized: "Couldn't save. Try again.", bundle: .module)
            return
        }
        let old = settings
        settings = new
        error = nil
        Task {
            do { try await env.gateway.updatePrivacy(new) } catch {
                settings = old
                self.error = String(localized: "Couldn't save. Try again.", bundle: .module)
            }
        }
    }

    /// Ghost on until `until`, or off with nil.
    func ghost(until: Date?) {
        var s = settings
        s.ghostUntil = until
        save(s)
    }

    func set(_ key: WritableKeyPath<PrivacySettings, PrivacyLevel>, _ level: PrivacyLevel) {
        var s = settings
        s[keyPath: key] = level
        save(s)
    }

    func saveZones(_ new: [HomeZone]) {
        Task {
            do { try await env.location.setHomeZones(new) } catch {
                self.error = String(localized: "Couldn't save. Try again.", bundle: .module)
            }
        }
    }
}

struct PrivacyView: View {
    @State private var model: PrivacyModel
    @State private var askGhost = false
    @State private var addZone = false
    @State private var askBackground = false
    @AppStorage("recordDrives") private var recordDrives = false
    @Environment(\.openURL) private var openURL

    init(env: AppEnvironment) { _model = State(initialValue: PrivacyModel(env: env)) }

    var body: some View {
        SettingsList(title: "Privacy and location") {
            previews
            Row(Text("Ghost mode", bundle: .module), subtitle: PrivacyCopy.ghostLine(model.settings), trailing: {
                Toggle(isOn: Binding(get: { model.settings.isGhost() }, set: { on in
                    if on { askGhost = true } else { model.ghost(until: nil) }
                })) { Text("Ghost mode", bundle: .module) }.labelsHidden().tint(.sodium)
            })
            SectionLabel("WHO SEES YOU", bundle: .module)
            levelRow("Friends", \.friendsLevel, options: [.precise, .approx, .hidden])
            levelRow("Teams", \.teamLevel, options: [.precise, .approx, .hidden])
            levelRow("Drivers nearby", \.nearbyLevel, options: [.approx, .hidden])
            SectionLabel("HOME ZONES", bundle: .module)
            ForEach(model.zones) { zone in
                Row(Text(verbatim: zone.name), trailing: {
                    Text(verbatim: SettingsUnits.short(meters: Double(zone.radiusMeters))).typeStyle(.readoutS)
                })
                .contextMenu {
                    Button(role: .destructive) { model.saveZones(model.zones.filter { $0.id != zone.id }) } label: { Text("Remove", bundle: .module) }
                }
            }
            if model.zones.count < HomeZone.maximumCount {
                Button { addZone = true } label: { Row(Text("Add a zone", bundle: .module), trailing: { Disclosure() }) }
                    .buttonStyle(RowButtonStyle())
            }
            Text("Inside a zone, nobody gets your exact position. Zones are stored on this phone.", bundle: .module)
                .typeStyle(.foot).foregroundStyle(Color.dust).padding(.horizontal, Space.margin).padding(.top, Space.s8)
            SectionLabel("BACKGROUND", bundle: .module)
            Row(Text("Keep sharing when the app is closed", bundle: .module), trailing: {
                Toggle(isOn: Binding(get: { model.background }, set: { on in
                    if on { askBackground = true } else if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                })) { Text("Keep sharing when the app is closed", bundle: .module) }.labelsHidden().tint(.sodium)
            })
            Row(Text("Record my drives on this phone", bundle: .module), showsDivider: false, trailing: {
                Toggle(isOn: $recordDrives) { Text("Record my drives on this phone", bundle: .module) }.labelsHidden().tint(.sodium)
            })
            if let error = model.error {
                Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake).padding(Space.margin)
            }
        }
        .task { await model.load() }
        .task {
            for await status in await model.env.location.authorization() { model.background = status == .always }
        }
        .confirmationDialog(Text("Go ghost", bundle: .module), isPresented: $askGhost) {
            Button { model.ghost(until: .now.addingTimeInterval(3600)) } label: { Text("For 1 hour", bundle: .module) }
            Button { model.ghost(until: PrivacyCopy.nextMorning()) } label: { Text("Until \(PrivacyCopy.nextMorning().formatted(date: .omitted, time: .shortened))", bundle: .module) }
            Button { model.ghost(until: .distantFuture) } label: { Text("Until I turn it off", bundle: .module) }
        }
        .alert(Text("Keep sharing when the app is closed", bundle: .module), isPresented: $askBackground) {
            Button { Task { await model.env.location.requestAlways() } } label: { Text("Turn on", bundle: .module) }
            Button(role: .cancel) {} label: { Text("Cancel", bundle: .module) }
        } message: {
            Text("This uses more battery. Sharing stops by itself after 5 minutes parked.", bundle: .module)
        }
        .sheet(isPresented: $addZone) {
            HomeZoneEditor { zone in model.saveZones(model.zones + [zone]) }
        }
    }

    private func levelRow(_ title: LocalizedStringKey, _ key: WritableKeyPath<PrivacySettings, PrivacyLevel>,
                          options: [PrivacyLevel]) -> some View {
        Menu {
            ForEach(options, id: \.self) { level in
                Button { model.set(key, level) } label: {
                    Text(Self.name(level), bundle: .module)
                    Text(Self.blurb(level), bundle: .module)
                }
            }
        } label: {
            Row(Text(title, bundle: .module), trailing: {
                Text(Self.name(model.settings[keyPath: key]), bundle: .module).typeStyle(.sub)
            })
        }
    }

    static func name(_ l: PrivacyLevel) -> LocalizedStringKey {
        switch l { case .precise: "Precise"; case .approx: "Approximate"; case .hidden: "Hidden" }
    }
    static func blurb(_ l: PrivacyLevel) -> LocalizedStringKey {
        switch l {
        case .precise: "Your exact position, live."
        case .approx: "A half-mile area, updated every 15 seconds."
        case .hidden: "Nothing. You look offline."
        }
    }

    private var previews: some View {
        let s = model.settings
        let ghost = s.isGhost()
        let levels: [(LocalizedStringKey, PrivacyLevel)] = [
            ("Friends see", ghost ? .hidden : s.friendsLevel),
            ("Teams see", ghost ? .hidden : s.teamLevel),
            ("Drivers nearby see", ghost ? .hidden : s.nearbyLevel),
        ]
        // One map strip, three audiences side by side (S2), with the captions in the same columns.
        return VStack(spacing: Space.s8) {
            HStack(spacing: 0) {
                ForEach(0..<levels.count, id: \.self) { preview(levels[$0].1) }
            }
            .frame(minHeight: Size.Marker.approximateRing + Space.s48)
            .background {
                Map(initialPosition: .userLocation(fallback: .automatic), interactionModes: [])
                    .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.r12))
            .environment(\.colorScheme, .dark)
            HStack(alignment: .top, spacing: 0) {
                ForEach(0..<levels.count, id: \.self) {
                    Text(levels[$0].0, bundle: .module).typeStyle(.foot).foregroundStyle(Color.dust)
                        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                }
            }
        }
        .padding(Space.margin)
        .motion(.standard, value: s)
    }

    private func preview(_ level: PrivacyLevel) -> some View {
        ZStack {
            switch level {
            case .precise: VehicleMarker(icon: model.icon, paint: model.paint, role: .friend(name: ""))
            case .approx: VehicleMarker(icon: model.icon, paint: model.paint, role: .approximate)
            case .hidden: Text("Nothing", bundle: .module).typeStyle(.foot).foregroundStyle(Color.chalk)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }
}


/// S2 ghost rules, out of the view so they can be tested.
enum PrivacyCopy {
    /// Ghost "until I turn it off" is stored as `distantFuture`; anything a year out reads that way,
    /// since the date round-trips through the database.
    static func isIndefinite(_ until: Date, now: Date = .now) -> Bool { until.timeIntervalSince(now) > 365 * 86400 }

    /// The next 6:00 AM: today's if it is still ahead, else tomorrow's.
    static func nextMorning(after now: Date = .now, calendar: Calendar = .current) -> Date {
        calendar.nextDate(after: now, matching: DateComponents(hour: 6, minute: 0, second: 0), matchingPolicy: .nextTime) ?? now
    }

    /// "Ghost until 6:00 AM. Nobody sees you." while ghost is on; nothing otherwise.
    static func ghostLine(_ s: PrivacySettings, now: Date = .now) -> Text? {
        guard let until = s.ghostUntil, s.isGhost(at: now) else { return nil }
        if isIndefinite(until, now: now) { return Text("Ghost until you turn it off. Nobody sees you.", bundle: .module) }
        return Text("Ghost until \(until.formatted(date: .omitted, time: .shortened)). Nobody sees you.", bundle: .module)
    }
}
