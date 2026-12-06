import Core
import DesignSystem
import SwiftUI
import UserNotifications

// MARK: S3 Notifications

@MainActor
@Observable
final class NotificationsModel {
    let env: AppEnvironment
    var prefs = NotificationPrefs()
    var privacy = PrivacySettings.defaults
    var systemOff = false
    var loaded = false
    var error: String?

    init(env: AppEnvironment) { self.env = env }

    func load(status: UNAuthorizationStatus) async {
        systemOff = status == .denied
        do {
            prefs = try await env.profiles.notificationPrefs()
            privacy = try await env.profiles.myPrivacySettings()
            loaded = true
        } catch {
            self.error = String(localized: "Couldn't load your settings. Check your connection and try again.", bundle: .module)
        }
    }

    func setMeetsNearby(_ on: Bool) {
        if on { askForNotifications() }
        var p = privacy
        p.notifyMeetsNearby = on
        savePrivacy(p)
    }

    func setRadius(_ km: Int) {
        var p = privacy
        p.notifyRadiusKm = km
        savePrivacy(p)
    }

    func set(_ key: WritableKeyPath<NotificationPrefs, Bool>, _ on: Bool) {
        guard loaded else {
            error = String(localized: "Couldn't save. Try again.", bundle: .module)
            return
        }
        let old = prefs
        prefs[keyPath: key] = on
        error = nil
        let p = prefs
        Task {
            do { try await env.profiles.setNotificationPrefs(p) } catch {
                prefs = old
                self.error = String(localized: "Couldn't save. Try again.", bundle: .module)
            }
        }
    }

    private func savePrivacy(_ new: PrivacySettings) {
        guard loaded else {
            error = String(localized: "Couldn't save. Try again.", bundle: .module)
            return
        }
        let old = privacy
        privacy = new
        error = nil
        Task {
            do { try await env.gateway.updatePrivacy(new) } catch {
                privacy = old
                self.error = String(localized: "Couldn't save. Try again.", bundle: .module)
            }
        }
    }
}

struct NotificationsView: View {
    @State private var model: NotificationsModel
    /// Injected so a test can stage it: the system center needs an app bundle.
    let status: @Sendable () async -> UNAuthorizationStatus
    @Environment(\.openURL) private var openURL

    init(env: AppEnvironment, status: @escaping @Sendable () async -> UNAuthorizationStatus = notificationStatus) {
        _model = State(initialValue: NotificationsModel(env: env))
        self.status = status
    }

    var body: some View {
        SettingsList(title: "Notifications") {
            if model.systemOff {
                VStack(alignment: .leading, spacing: Space.s8) {
                    Text("Notifications are off for Waypoints.", bundle: .module).typeStyle(.body).foregroundStyle(Color.chalk)
                    QuietButton("Open Settings", bundle: .module) { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                }
                .padding(Space.margin)
            }
            toggle("Meets near me", Binding(get: { model.privacy.notifyMeetsNearby }, set: { model.setMeetsNearby($0) }))
            if model.privacy.notifyMeetsNearby {
                Row(Text("Radius", bundle: .module), trailing: {
                    Stepper(value: Binding(get: { model.privacy.notifyRadiusKm }, set: { model.setRadius($0) }), in: 5...50, step: 5) {
                        Text(verbatim: SettingsUnits.radius(km: model.privacy.notifyRadiusKm)).typeStyle(.readoutS)
                    }
                    .accessibilityLabel(Text("Radius", bundle: .module))
                    .accessibilityValue(Text(verbatim: SettingsUnits.radius(km: model.privacy.notifyRadiusKm)))
                })
            }
            toggle("Friend requests", pref(\.friendRequests))
            toggle("Messages", pref(\.messages))
            toggle("Mentions", pref(\.mentions))
            toggle("Convoy invites", pref(\.convoyInvites))
            toggle("Meet reminders", pref(\.meetReminders))
            if let error = model.error {
                Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake).padding(Space.margin)
            }
        }
        .task { await model.load(status: await status()) }
    }

    private func pref(_ key: WritableKeyPath<NotificationPrefs, Bool>) -> Binding<Bool> {
        Binding(get: { model.prefs[keyPath: key] }, set: { model.set(key, $0) })
    }

    private func toggle(_ title: LocalizedStringKey, _ value: Binding<Bool>) -> some View {
        Row(Text(title, bundle: .module), trailing: { Toggle(isOn: value) { Text(title, bundle: .module) }.labelsHidden().tint(.sodium) })
    }
}

/// Read off the main actor: `UNNotificationSettings` is not Sendable, its status is.
nonisolated func notificationStatus() async -> UNAuthorizationStatus {
    #if DEBUG
    // simctl cannot deny notification permission; this stages the NTF-4 block for a shot.
    if ProcessInfo.processInfo.arguments.contains("-wp-notifs-denied") { return .denied }
    #endif
    return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
}
