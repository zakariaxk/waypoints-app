#if DEBUG
import Darwin
import UIKit

/// `-wp-uicheck` (PRD 7.5, `make test-ui`): once the opened screen settles, writes every
/// accessibility element on screen to `tmp/uicheck.json` in the app container. tools/test/ui.sh
/// reads it and asserts the screen's spec. This walks the tree VoiceOver sees, so it also
/// proves every control is labelled.
@MainActor
enum UICheck {
    /// SwiftUI builds its accessibility tree only for an assistive client. Turn on the switch
    /// XCUITest flips (libAccessibility, debug builds only) before the first screen renders.
    static func enableAccessibility() {
        guard let lib = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW) else { return }
        typealias Setter = @convention(c) (Int32) -> Void
        for name in ["_AXSSetAutomationEnabled", "_AXSApplicationAccessibilitySetEnabled"] {
            if let sym = dlsym(lib, name) { unsafeBitCast(sym, to: Setter.self)(1) }
        }
    }

    static func dump(after delay: Duration = .seconds(4)) async {
        try? await Task.sleep(for: delay)
        var out: [[String: Any]] = []
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows where !window.isHidden { walk(window, into: &out, depth: 0) }
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "uicheck.json")
        let data = try? JSONSerialization.data(withJSONObject: ["elements": out], options: [.prettyPrinted, .sortedKeys])
        try? data?.write(to: url)
        print("UICHECK wrote \(out.count) elements to \(url.path)")
    }

    /// Accessibility children when the object declares them, otherwise subviews; never both,
    /// which would visit a subtree twice per level.
    private static func walk(_ object: NSObject, into out: inout [[String: Any]], depth: Int) {
        guard depth < 60, out.count < 3000 else { return }
        if let view = object as? UIView, view.isHidden || view.alpha < 0.01 { return }
        if object.isAccessibilityElement { out.append(record(object)); return }
        if let elements = object.accessibilityElements as? [NSObject], !elements.isEmpty {
            for e in elements { walk(e, into: &out, depth: depth + 1) }
        } else if let view = object as? UIView {
            for sub in view.subviews { walk(sub, into: &out, depth: depth + 1) }
        }
    }

    private static func record(_ e: NSObject) -> [String: Any] {
        let t = e.accessibilityTraits
        var traits: [String] = []
        for (trait, name) in [(UIAccessibilityTraits.button, "button"), (.header, "header"), (.image, "image"),
                              (.selected, "selected"), (.notEnabled, "disabled"), (.staticText, "text"),
                              (.adjustable, "adjustable"), (.link, "link"), (.searchField, "search")]
        where t.contains(trait) { traits.append(name) }
        let f = e.accessibilityFrame
        return [
            "label": e.accessibilityLabel ?? "",
            "value": e.accessibilityValue ?? "",
            "id": (e as? UIAccessibilityIdentification)?.accessibilityIdentifier ?? "",
            "traits": traits,
            "frame": [f.origin.x, f.origin.y, f.size.width, f.size.height].map { Double($0) },
        ]
    }
}
#endif
