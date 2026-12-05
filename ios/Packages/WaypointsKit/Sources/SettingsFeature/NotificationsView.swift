import Core
import DesignSystem
import SwiftUI
import UserNotifications

// MARK: S3 Notifications

struct NotificationsView: View {
    let env: AppEnvironment
    @State private var prefs = NotificationPrefs()
    @State private var privacy = PrivacySettings.defaults
    @State private var systemOff = false
    @State private var loaded = false
    @State private var error: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        SettingsList(title: "Notifications") {
            if systemOff {
                VStack(alignment: .leading, spacing: Space.s8) {
                    Text("Notifications are off for Waypoints.", bundle: .module).typeStyle(.body).foregroundStyle(Color.chalk)
                    QuietButton("Open Settings", bundle: .module) { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                }
                .padding(Space.margin)
            }
            toggle("Meets near me", Binding(get: { privacy.notifyMeetsNearby }, set: { v in
                if v { askForNotifications() }
                var p = privacy
                p.notifyMeetsNearby = v
                savePrivacy(p)
            }))
            if privacy.notifyMeetsNearby {
                Row(Text("Radius", bundle: .module), trailing: {
                    Stepper(value: Binding(get: { privacy.notifyRadiusKm }, set: { v in
                        var p = privacy
                        p.notifyRadiusKm = v
                        savePrivacy(p)
                    }), in: 5...50, step: 5) {
                        Text(verbatim: SettingsUnits.radius(km: privacy.notifyRadiusKm)).typeStyle(.readoutS)
                    }
                    .accessibilityLabel(Text("Radius", bundle: .module))
                    .accessibilityValue(Text(verbatim: SettingsUnits.radius(km: privacy.notifyRadiusKm)))
                })
            }
            toggle("Friend requests", pref(\.friendRequests))
            toggle("Messages", pref(\.messages))
            toggle("Mentions", pref(\.mentions))
            toggle("Convoy invites", pref(\.convoyInvites))
            toggle("Meet reminders", pref(\.meetReminders))
            if let error {
                Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake).padding(Space.margin)
            }
        }
        .task {
            systemOff = await notificationStatus() == .denied
            do {
                prefs = try await env.profiles.notificationPrefs()
                privacy = try await env.profiles.myPrivacySettings()
                loaded = true
            } catch {
                self.error = String(localized: "Couldn't load your settings. Check your connection and try again.", bundle: .module)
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

    private func pref(_ key: WritableKeyPath<NotificationPrefs, Bool>) -> Binding<Bool> {
        Binding(get: { prefs[keyPath: key] }, set: { v in
            guard loaded else {
                error = String(localized: "Couldn't save. Try again.", bundle: .module)
                return
            }
            let old = prefs
            prefs[keyPath: key] = v
            error = nil
            let p = prefs
            Task {
                do { try await env.profiles.setNotificationPrefs(p) } catch {
                    prefs = old
                    self.error = String(localized: "Couldn't save. Try again.", bundle: .module)
                }
            }
        })
    }

    private func toggle(_ title: LocalizedStringKey, _ value: Binding<Bool>) -> some View {
        Row(Text(title, bundle: .module), trailing: { Toggle(isOn: value) { Text(title, bundle: .module) }.labelsHidden().tint(.sodium) })
    }
}


/// Read off the main actor: `UNNotificationSettings` is not Sendable, its status is.
private nonisolated func notificationStatus() async -> UNAuthorizationStatus {
    #if DEBUG
    // simctl cannot deny notification permission; this stages the NTF-4 block for a shot.
    if ProcessInfo.processInfo.arguments.contains("-wp-notifs-denied") { return .denied }
    #endif
    return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
}
