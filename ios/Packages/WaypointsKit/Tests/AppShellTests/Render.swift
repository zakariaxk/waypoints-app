import SwiftUI
import UIKit

/// Hosts `view` in a window, lays it out, and spins the main run loop so `.task`, `.onAppear`,
/// and animations run. Returns the host so a test can keep it alive or inspect it.
@MainActor @discardableResult
func render(_ view: some View, for seconds: Double = 0.2, size: CGSize = CGSize(width: 393, height: 852)) async
    -> UIHostingController<AnyView> {
    let window = UIWindow(frame: CGRect(origin: .zero, size: size))
    let host = UIHostingController(rootView: AnyView(view.preferredColorScheme(.dark)))
    window.rootViewController = host
    window.isHidden = false
    host.view.layoutIfNeeded()
    await spin(seconds)
    host.view.layoutIfNeeded()
    hosts.append(window)
    return host
}

/// Keeps rendered windows alive until the process ends, so a late `.task` never runs on a freed host.
@MainActor private var hosts: [UIWindow] = []

@MainActor
func spin(_ seconds: Double) async {
    let end = Date.now.addingTimeInterval(seconds)
    while Date.now < end {
        try? await Task.sleep(for: .milliseconds(20))
    }
}

/// Polls `condition` on the main run loop for up to `seconds`.
@MainActor
func eventually(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
    let end = Date.now.addingTimeInterval(seconds)
    while Date.now < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

/// `eventually` for a condition that has to await (an actor's state).
@MainActor
func eventually(_ seconds: Double = 5, async condition: () async -> Bool) async -> Bool {
    let end = Date.now.addingTimeInterval(seconds)
    while Date.now < end {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}

/// Every accessibility element under `view`, as UIKit sees them.
@MainActor
func accessibilityElements(in view: UIView) -> [NSObject] {
    func walk(_ object: NSObject, depth: Int) -> [NSObject] {
        guard depth < 30 else { return [] }
        var out = [object]
        for child in object.accessibilityElements ?? [] { if let o = child as? NSObject { out += walk(o, depth: depth + 1) } }
        if let v = object as? UIView { for s in v.subviews { out += walk(s, depth: depth + 1) } }
        return out
    }
    return walk(view, depth: 0)
}

/// Activates (taps, for VoiceOver) the first element labelled `label`. Returns false when none is on screen.
@MainActor @discardableResult
func activate(_ label: String, in host: UIViewController) async -> Bool {
    guard let element = accessibilityElements(in: host.view).first(where: { $0.accessibilityLabel == label }) else { return false }
    let done = element.accessibilityActivate()
    await spin(0.1)
    return done
}

/// A value a test can bind a view to and read back.
@MainActor final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
    var binding: Binding<Value> { Binding(get: { self.value }, set: { self.value = $0 }) }
}
