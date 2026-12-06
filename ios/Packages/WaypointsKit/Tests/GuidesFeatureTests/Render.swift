import Core
import SwiftUI
import UIKit

/// Hosts `view` in a window, lays it out, and spins the main run loop so `.task` and `.onAppear`
/// run against the preview store. Returns the window so a test can keep it alive.
@MainActor @discardableResult
func render(_ view: some View, for seconds: Double = 0.3) async -> UIWindow {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
    let host = UIHostingController(rootView: view.environment(\.colorScheme, .dark))
    window.rootViewController = host
    window.isHidden = false
    host.view.layoutIfNeeded()
    await spin(seconds)
    host.view.layoutIfNeeded()
    return window
}

/// Lets queued main-actor work (fire-and-forget tasks, `.task` bodies) run.
@MainActor
func spin(_ seconds: Double = 0.2) async {
    let end = Date.now.addingTimeInterval(seconds)
    while Date.now < end {
        pump()
        await Task.yield()
    }
}

/// `RunLoop.run` is unavailable from async code; this synchronous hop runs it.
@MainActor
private func pump() { RunLoop.main.run(until: .now.addingTimeInterval(0.02)) }

/// Waits up to two seconds for `condition`, spinning the run loop between checks.
@MainActor
func until(_ condition: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<100 {
        if await condition() { return true }
        await spin(0.02)
    }
    return await condition()
}

/// Renders everything a module put in `registry`: tabs (inside a stack, as the shell does), feed
/// modes, debug screens (minus `skipping`), onboarding, and each route the registry can open.
/// Returns the count.
@MainActor @discardableResult
func renderRegistered(_ registry: FeatureRegistry, routes: [Route] = [], skipping: Set<String> = [],
                      seconds: Double = 0.3) async -> Int {
    var n = 0
    for tab in registry.availableTabs { await render(NavigationStack { registry.tabs[tab]!.root() }, for: seconds); n += 1 }
    for mode in registry.feedModes { await render(mode.view(), for: seconds); n += 1 }
    for name in registry.debugScreens.keys.sorted() where !skipping.contains(name) { await render(registry.debugScreens[name]!(), for: seconds); n += 1 }
    if let onboarding = registry.onboarding { await render(onboarding(), for: seconds); n += 1 }
    for route in routes {
        guard let view = registry.view(for: route) else { continue }
        await render(NavigationStack { view }, for: seconds); n += 1
    }
    return n
}
