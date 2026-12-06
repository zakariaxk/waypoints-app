import Core
import SwiftUI
import UIKit

// View harness (PRD 7.5): hosts a screen in a window against the preview store, lets its
// `.task`s run, and drives it through the accessibility tree the way VoiceOver does.

/// Hosts `view` in a window, lays it out, and spins the main run loop so `.task` and `.onAppear`
/// run. The window stays alive until the process ends, so a late task never runs on a freed host.
@MainActor @discardableResult
func render(_ view: some View, for seconds: Double = 0.3, height: CGFloat = 852) async -> UIWindow {
    // A taller window lays out a whole lazy list, so its paging row appears.
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: height))
    window.rootViewController = UIHostingController(rootView: view.environment(\.colorScheme, .dark))
    window.isHidden = false
    windows.append(window)
    await spin(seconds)
    return window
}

@MainActor private var windows: [UIWindow] = []

/// Lets queued main-actor work (fire-and-forget tasks, `.task` bodies) run, laying out between.
@MainActor
func spin(_ seconds: Double = 0.2) async {
    let end = Date.now.addingTimeInterval(seconds)
    while Date.now < end {
        for w in windows { w.rootViewController?.view.layoutIfNeeded() }
        pump()
        await Task.yield()
    }
}

/// `RunLoop.run` is unavailable from async code; this synchronous hop runs it.
@MainActor
private func pump() { RunLoop.main.run(until: .now.addingTimeInterval(0.02)) }

/// Waits up to `seconds` for `condition`, spinning the run loop between checks.
@MainActor
func until(_ seconds: Double = 3, _ condition: @MainActor () async -> Bool) async -> Bool {
    let end = Date.now.addingTimeInterval(seconds)
    while Date.now < end {
        if await condition() { return true }
        await spin(0.05)
    }
    return await condition()
}

/// Every accessibility element and view under `root`, depth first.
@MainActor
func elements(_ root: NSObject) -> [NSObject] {
    var out: [NSObject] = [root]
    var kids: [NSObject] = (root.accessibilityElements as? [NSObject]) ?? []
    if kids.isEmpty, root.accessibilityElementCount() != NSNotFound {
        kids = (0..<max(0, root.accessibilityElementCount())).compactMap { root.accessibilityElement(at: $0) as? NSObject }
    }
    if let v = root as? UIView { kids += v.subviews }
    for k in kids where k !== root { out += elements(k) }
    return out
}

/// Every non-empty accessibility label on screen.
@MainActor
func labels(_ window: UIWindow) -> [String] {
    elements(window).compactMap(\.accessibilityLabel).filter { !$0.isEmpty }
}

/// Whether some label on screen contains `text`.
@MainActor
func shows(_ text: String, in window: UIWindow) -> Bool {
    // Label styles set text in capitals ("WHO'S GOING · 2"), so the match ignores case.
    labels(window).contains { $0.localizedCaseInsensitiveContains(text) }
}

/// Activates the first element labelled `label` (VoiceOver's double tap), buttons first, then spins.
/// Returns false when nothing on screen carries the label.
@MainActor @discardableResult
func tap(_ label: String, in window: UIWindow, settle seconds: Double = 0.3) async -> Bool {
    let everything = elements(window)
    // A row reads its title and subtitle as one label ("Police, Confirmed by 1"): match its start.
    var all = everything.filter { $0.accessibilityLabel == label }
    if all.isEmpty { all = everything.filter { $0.accessibilityLabel?.localizedCaseInsensitiveCompare(label) == .orderedSame } }
    if all.isEmpty { all = everything.filter { $0.accessibilityLabel?.hasPrefix(label + ",") == true } }
    // A row with a leading badge reads it first ("Hangout, Thursday night hangout, …").
    if all.isEmpty { all = everything.filter { $0.accessibilityLabel?.contains(", " + label + ",") == true } }
    guard let e = all.first(where: { $0.accessibilityTraits.contains(.button) }) ?? all.first else { return false }
    _ = e.accessibilityActivate()
    await spin(seconds)
    return true
}

/// Runs the custom accessibility action named `name` (VoiceOver's actions rotor), then spins.
@MainActor @discardableResult
func perform(_ name: String, in window: UIWindow) async -> Bool {
    for e in elements(window) {
        guard let action = e.accessibilityCustomActions?.first(where: { $0.name == name }) else { continue }
        if let handler = action.actionHandler { _ = handler(action) } else if let target = action.target as? NSObject {
            _ = target.perform(action.selector, with: action)
        }
        await spin(0.3)
        return true
    }
    return false
}

/// Adjusts the first adjustable element labelled `label` up or down (VoiceOver's swipe).
@MainActor @discardableResult
func adjust(_ label: String, up: Bool, in window: UIWindow) async -> Bool {
    guard let e = elements(window).first(where: { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.adjustable) })
    else { return false }
    if up { e.accessibilityIncrement() } else { e.accessibilityDecrement() }
    await spin(0.2)
    return true
}

/// Types into the text field or view whose label (or placeholder) is `label`.
@MainActor @discardableResult
func type(_ text: String, into label: String, in window: UIWindow) async -> Bool {
    let inputs = elements(window).compactMap { $0 as? UIView }.filter { $0 is UITextField || $0 is UITextView }
    func matches(_ v: UIView) -> Bool {
        v.accessibilityLabel == label || (v as? UITextField)?.placeholder == label
            || (v as? UITextField)?.attributedPlaceholder?.string == label
    }
    guard let input = inputs.first(where: matches) else { return false }
    window.makeKey()
    _ = input.becomeFirstResponder()
    // Without an app, `sendActions` has no UIApplication to route through: call the targets.
    if let field = input as? UITextField {
        field.text = (field.text ?? "") + text
        for target in field.allTargets {
            for action in field.actions(forTarget: target, forControlEvent: .editingChanged) ?? [] {
                _ = (target as NSObject).perform(NSSelectorFromString(action), with: field)
            }
        }
    } else if let view = input as? UITextView {
        view.text = (view.text ?? "") + text
        view.delegate?.textViewDidChange?(view)
    }
    await spin(0.2)
    _ = input.resignFirstResponder()
    await spin(0.1)
    return true
}

/// The labels and inputs on screen, for a failing test's message.
@MainActor
func dump(_ window: UIWindow) -> String {
    labels(window).joined(separator: " | ")
}

/// The preview feed plus events a test pushes (map events, convoy frames).
actor PushRealtime: RealtimeService {
    let inner = PreviewRealtimeService()
    private var sinks: [UUID: AsyncStream<ServerEvent>.Continuation] = [:]

    func push(_ event: ServerEvent) { for s in sinks.values { s.yield(event) } }
    /// How many `events()` streams are open: a test waits for the screen to subscribe before pushing.
    var listeners: Int { sinks.count }

    func events() async -> AsyncStream<ServerEvent> {
        let (stream, c) = AsyncStream<ServerEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let id = UUID()
        sinks[id] = c
        let upstream = await inner.events()
        let task = Task { for await e in upstream { c.yield(e) } }
        c.onTermination = { _ in task.cancel(); Task { await self.drop(id) } }
        return stream
    }
    private func drop(_ id: UUID) { sinks[id] = nil }
    func connectionState() async -> AsyncStream<ConnectionState> { await inner.connectionState() }
    func setViewport(_ region: MapRegion) async { await inner.setViewport(region) }
    func send(_ sample: LocationSample) async {}
    func joinConvoy(_ id: ConvoyID) async { await inner.joinConvoy(id) }
    func leaveConvoy() async { await inner.leaveConvoy() }
    func activeConvoy() async -> AsyncStream<ConvoyState?> { await inner.activeConvoy() }
    func currentConvoy() async -> ConvoyState? { await inner.currentConvoy() }
}

/// A preview environment over `store` with the given realtime feed and location.
func makeEnv(_ store: PreviewStore = PreviewStore(), realtime: any RealtimeService = PreviewRealtimeService(),
                 location: any LocationService = PreviewLocationService(), router: any Router = PreviewRouter()) -> AppEnvironment {
    AppEnvironment(
        auth: store, profiles: store, garage: store, friends: store, meets: store, reports: store,
        teams: store, messages: store, posts: store, showdown: store, market: store, spots: store,
        roads: store, progress: store, media: store, realtime: realtime, location: location, gateway: store,
        catalog: PreviewVehicleCatalogService(), safety: store, router: router, activity: PreviewActivity(), guides: store
    )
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
