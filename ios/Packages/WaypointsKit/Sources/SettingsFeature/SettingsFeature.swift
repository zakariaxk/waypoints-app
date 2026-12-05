import Core
import DesignSystem
import SafetyKit
import SwiftUI
import UserNotifications

/// S1–S6 (plan 10.9) and the X1 report route.
public enum SettingsFeature: FeatureModule {
    public static let isAvailable = true

    @MainActor
    public static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        registry.registerRoute(.settings) { _ in AnyView(SettingsView(env: env)) }
        registry.registerRoute(.settingsPrivacy) { _ in AnyView(PrivacyView(env: env)) }
        registry.registerRoute(.reportContent, presentation: .sheet) { route in
            guard case let .reportContent(ref) = route else { return nil }
            let user = ref.kind == .user ? UserID(string: ref.id) : nil
            return AnyView(ReportSheet(target: ref, thing: reportThing(ref.kind), blockUser: user, safety: env.safety))
        }
        #if DEBUG
        // S3–S6 have no route of their own; these let `waypoints://debug/settings-<name>` open them.
        registry.registerDebugScreen("settings-notifications") { AnyView(NavigationStack { NotificationsView(env: env) }) }
        registry.registerDebugScreen("settings-blocked") { AnyView(NavigationStack { BlockedView(env: env) }) }
        registry.registerDebugScreen("settings-account") { AnyView(NavigationStack { AccountView(env: env) }) }
        registry.registerDebugScreen("settings-about") { AnyView(NavigationStack { AboutView() }) }
        registry.registerDebugScreen("settings-home-zone") { AnyView(NavigationStack { HomeZoneEditor { _ in } }) }
        registry.registerDebugScreen("gallery") { AnyView(NavigationStack { Gallery() }) }
        registry.registerDebugScreen("gallery-icons") {
            AnyView(NavigationStack { ScrollView { MapIconGallery() }.background(Color.asphalt) })
        }
        #endif
    }
}

/// X1's title noun: "Report <thing>".
func reportThing(_ kind: ContentKind) -> String {
    switch kind {
    case .user: String(localized: "person", bundle: .module)
    case .car: String(localized: "car", bundle: .module)
    case .post: String(localized: "post", bundle: .module)
    case .comment: String(localized: "comment", bundle: .module)
    case .message: String(localized: "message", bundle: .module)
    case .listing: String(localized: "listing", bundle: .module)
    case .meet: String(localized: "meet", bundle: .module)
    case .report: String(localized: "map report", bundle: .module)
    case .team: String(localized: "team", bundle: .module)
    case .spot: String(localized: "spot", bundle: .module)
    case .road: String(localized: "road", bundle: .module)
    case .help: String(localized: "help request", bundle: .module)
    }
}

/// Asks for notification permission once, at a moment that gives it a reason (plan 10.2).
@MainActor
func askForNotifications() {
    let key = "notifications.asked"
    guard !UserDefaults.standard.bool(forKey: key) else { return }
    UserDefaults.standard.set(true, forKey: key)
    Task {
        let granted = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        if granted == true { UIApplication.shared.registerForRemoteNotifications() }
    }
}

/// Shared list chrome: rows on asphalt, never a grouped Form.
struct SettingsList<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 0) { content }.padding(.bottom, Space.s32) }
            .background(Color.asphalt.ignoresSafeArea())
            .navigationTitle(Text(title, bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.tarmac, for: .navigationBar)
    }
}

struct NavRow: View {
    let title: LocalizedStringKey
    let destination: () -> AnyView
    var body: some View {
        NavigationLink { destination() } label: { Row(Text(title, bundle: .module), trailing: { Disclosure() }) }
            .buttonStyle(RowButtonStyle())
    }
}

// MARK: S1

struct SettingsView: View {
    let env: AppEnvironment
    /// L10N-2: "" follows the device, "en"/"es" force the app language.
    @AppStorage("appLanguage") private var language = ""

    var body: some View {
        SettingsList(title: "Settings") {
            SectionLabel("APP LANGUAGE", bundle: .module)
            Row(Text("Language", bundle: .module), trailing: {
                Picker(selection: $language) {
                    Text("System", bundle: .module).tag("")
                    Text("English", bundle: .module).tag("en")
                    Text("Español", bundle: .module).tag("es")
                } label: { Text("Language", bundle: .module) }
                .labelsHidden()
                .pickerStyle(.menu)
            })
            .onChange(of: language) { _, new in applyLanguage(new) }
            .task { applyLanguage(language) }
            NavRow(title: "Privacy and location") { AnyView(PrivacyView(env: env)) }
            NavRow(title: "Notifications") { AnyView(NotificationsView(env: env)) }
            NavRow(title: "Blocked people") { AnyView(BlockedView(env: env)) }
            NavRow(title: "Account") { AnyView(AccountView(env: env)) }
            NavRow(title: "About") { AnyView(AboutView()) }
            #if DEBUG
            NavRow(title: "Design gallery") { AnyView(Gallery()) }
            NavRow(title: "MetricKit payload") { AnyView(MetricKitPayloadView()) }
            #endif
        }
    }
}


/// Distances in the device locale's units (SET-3). Stored values stay metric.
enum SettingsUnits {
    static var metric: Bool { Locale.current.measurementSystem == .metric }

    /// The meets-nearby radius: "25 km", or "16 mi".
    static func radius(km: Int) -> String {
        let m = Measurement(value: Double(km), unit: UnitLength.kilometers)
        let v = metric ? m : m.converted(to: .miles)
        return v.formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    /// A short distance such as a home zone: "300 m", or "980 ft".
    static func short(meters: Double) -> String {
        let m = Measurement(value: meters, unit: UnitLength.meters)
        let v = metric ? m : Measurement(value: (m.converted(to: .feet).value / 10).rounded() * 10, unit: UnitLength.feet)
        return v.formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
    }
}

/// L10N-2: writes the `AppleLanguages`/`AppleLocale` defaults iOS reads for bundle lookups
/// and `Locale.current`. "System" clears both so the device decides.
private func applyLanguage(_ lang: String) {
    let defaults = UserDefaults.standard
    if lang.isEmpty {
        defaults.removeObject(forKey: "AppleLanguages")
        defaults.removeObject(forKey: "AppleLocale")
    } else {
        defaults.set([lang], forKey: "AppleLanguages")
        defaults.set(lang == "es" ? "es_ES" : "en_US", forKey: "AppleLocale")
    }
}

