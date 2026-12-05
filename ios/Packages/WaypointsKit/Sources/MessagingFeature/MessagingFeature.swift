import Core
import SwiftUI

/// Channel and thread chat (plan 10.7 T2, T7). Routes `channel` and `thread`.
public enum MessagingFeature: FeatureModule {
    public static let isAvailable = true

    @MainActor
    public static func register(in registry: FeatureRegistry, env: AppEnvironment) {
        registry.registerRoute(.channel, presentation: .push(tab: .teams)) { route in
            guard case let .channel(id) = route else { return nil }
            return AnyView(ChatView(env: env, target: .channel(id)))
        }
        registry.registerRoute(.thread, presentation: .push(tab: .teams)) { route in
            guard case let .thread(id, draft) = route else { return nil }
            return AnyView(ChatView(env: env, target: .thread(id), draft: draft))
        }
    }
}

