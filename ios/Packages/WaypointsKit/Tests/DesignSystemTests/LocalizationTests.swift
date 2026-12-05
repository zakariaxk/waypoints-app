import SwiftUI
import Testing
import UIKit
@testable import DesignSystem

/// Components look their copy up in the bundle they are given, so a feature's String Catalog
/// (passed as `bundle: .module`) is used rather than the main bundle.
@MainActor @Suite struct ComponentBundleTests {
    static let key = "wp.test.key"
    /// A bundle whose only entry translates `key` into something far wider than the key.
    static let bundle: Bundle = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wp-l10n-\(UUID().uuidString)")
        let lproj = dir.appendingPathComponent("en.lproj")
        try! FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
        let strings = "\"\(key)\" = \"A much longer translated title that is wide\";"
        try! strings.write(to: lproj.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        return Bundle(url: dir)!
    }()

    private func width(_ view: some View) -> CGFloat {
        let host = UIHostingController(rootView: view.fixedSize().environment(\.locale, Locale(identifier: "en")))
        return host.sizeThatFits(in: CGSize(width: 2000, height: 2000)).width
    }

    @Test func bundleIsReadable() {
        #expect(Self.bundle.localizedString(forKey: Self.key, value: nil, table: nil).hasPrefix("A much longer"))
    }

    @Test func componentsResolveFromTheGivenBundle() {
        let k = LocalizedStringKey(Self.key), b = Self.bundle
        let pairs: [(String, CGFloat, CGFloat)] = [
            ("QuietButton", width(QuietButton(k, bundle: b) {}), width(QuietButton(k) {})),
            ("SecondaryButton", width(SecondaryButton(k, bundle: b) {}), width(SecondaryButton(k) {})),
            ("Chip", width(Chip(k, bundle: b, isSelected: false) {}), width(Chip(k, isSelected: false) {})),
            ("SegmentedSwitch", width(SegmentedSwitch(selection: .constant(0), options: [(0, k)], bundle: b)),
             width(SegmentedSwitch(selection: .constant(0), options: [(0, k)]))),
            ("Readout", width(Readout("1", label: k, bundle: b)), width(Readout("1", label: k))),
        ]
        for (name, translated, unresolved) in pairs {
            #expect(translated > unresolved + 100, "\(name): \(translated) vs \(unresolved)")
        }
    }

    @Test func verbatimChipIsNeverLookedUp() {
        let verbatim = width(Chip(verbatim: Self.key, isSelected: false) {})
        #expect(verbatim == width(Chip(LocalizedStringKey(Self.key), isSelected: false) {}))
        #expect(verbatim + 100 < width(Chip(LocalizedStringKey(Self.key), bundle: Self.bundle, isSelected: false) {}))
    }
}
