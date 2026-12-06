import Core
import SwiftUI
import UIKit
import UserNotifications

/// APNs registration and notification taps (plan 10.9 S3, 10.2). Permission is asked by the
/// features at their moments (first RSVP, first friend request, meets-nearby switch) through
/// the system prompt; this module notices the grant, registers the device token with the
/// backend, and turns taps into routes. It also owns Activity (NTF-6), the in-app list of the
/// same events, which works with no APNs configured.
public enum PushKitBridge: FeatureModule {
    public static let isAvailable = true

    @MainActor static var env: AppEnvironment?
    @MainActor static let delegate = Delegate()

    @MainActor
    public static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        self.env = env
        registry.registerRoute(.activity, presentation: .push(tab: .garage)) { _ in AnyView(ActivityScreen(env: env)) }
        notificationCenter?.delegate = delegate
        Task {
            for await session in await env.auth.sessions() where session != nil {
                await registerIfAllowed()
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await registerIfAllowed() }
        }
    }

    /// nil outside an app bundle (the unit test runner), where `UNUserNotificationCenter.current()` throws.
    nonisolated static var notificationCenter: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    @MainActor
    static func registerIfAllowed() async {
        guard let status = await notificationStatus() else { return }
        let allowed = status == .authorized || status == .provisional
        if allowed { UIApplication.shared.registerForRemoteNotifications() }
    }

    /// Called by the app delegate with the APNs token.
    @MainActor
    public static func didRegister(deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        #if DEBUG
        let environment = APNsEnvironment.sandbox
        #else
        let environment = APNsEnvironment.production
        #endif
        guard let env else { return }
        Task { try? await env.profiles.registerDeviceToken(token, environment: environment) }
    }

    final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
            -> UNNotificationPresentationOptions { [.banner, .sound] }

        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                    withCompletionHandler completionHandler: @escaping () -> Void) {
            let route = PushKitBridge.route(from: response.notification.request.content.userInfo)
            completionHandler()
            guard let route else { return }
            Task { @MainActor in PushKitBridge.env?.router.open(route) }
        }
    }

    /// The route a notification's `url` payload links to, if any.
    nonisolated static func route(from userInfo: [AnyHashable: Any]) -> Route? {
        guard let raw = userInfo["url"] as? String, let url = URL(string: raw) else { return nil }
        return Route(url: url, host: Route.linkHost)
    }
}

/// Read off the main actor: `UNNotificationSettings` is not Sendable, its status is.
private nonisolated func notificationStatus() async -> UNAuthorizationStatus? {
    await PushKitBridge.notificationCenter?.notificationSettings().authorizationStatus
}
