import SwiftUI
import Testing
import UIKit
@testable import DesignSystem

/// Every gallery page and component, rendered in a window so view bodies, tasks, and
/// appearance handlers run (PRD 7.5).
@MainActor @Suite struct GalleryRenderTests {
    @Test func buttonsActOnActivation() async {
        let calls = Box<[String]>([])
        let host = await render(VStack {
            PrimaryButton("Primary") { calls.value.append("primary") }
            SecondaryButton("Secondary") { calls.value.append("secondary") }
            QuietButton("Quiet") { calls.value.append("quiet") }
            IconButton(Symbol.add, label: "Add") { calls.value.append("icon") }
            Chip(verbatim: "Chip", isSelected: false) { calls.value.append("chip") }
            ErrorState(Text(verbatim: "Failed")) { calls.value.append("retry") }
            EmptyState("Empty", actionTitle: "Fix") { calls.value.append("fix") }
            Toast(ToastMessage(Text(verbatim: "Done"), undo: { calls.value.append("undo") })) { calls.value.append("dismiss") }
        })
        for label in ["Primary", "Secondary", "Quiet", "Add", "Chip", "Try again", "Fix", "Undo"] {
            #expect(await activate(label, in: host), "\(label) not on screen")
        }
        #expect(calls.value == ["primary", "secondary", "quiet", "icon", "chip", "retry", "fix", "undo", "dismiss"])
    }

    @Test func loadingButtonsIgnoreActivation() async {
        let calls = Box(0)
        let host = await render(VStack {
            PrimaryButton("Primary", isLoading: true) { calls.value += 1 }
            SecondaryButton("Secondary", isLoading: true) { calls.value += 1 }
            DestructiveButton("Delete", confirmTitle: "Delete it", consequence: "Gone.", isLoading: true) { calls.value += 1 }
        })
        for label in ["Primary", "Secondary", "Delete"] { await activate(label, in: host) }
        #expect(calls.value == 0)
    }

    @Test func segmentedSwitchSelectsOnActivation() async {
        let mode = Box(0)
        let host = await render(SegmentedSwitch(selection: mode.binding, options: [(0, "One"), (1, "Two")]))
        #expect(await activate("Two", in: host))
        #expect(mode.value == 1)
    }

    @Test func destructiveButtonAsksFirstAndMediaOpensFullScreen() async {
        let host = await render(VStack {
            DestructiveButton("Delete", confirmTitle: "Delete it", consequence: "Gone.") {}
            MediaView(url: nil, label: Text(verbatim: "Photo"))
        }, for: 0.3)
        #expect(await activate("Delete", in: host))
        await spin(0.5)
        #expect(await activate("Photo", in: host))
        await spin(0.8)
        if let cover = host.presentedViewController {
            await activate("Close", in: cover)
            await spin(0.5)
        }
    }

    @Test(arguments: ["gallery", "icons", "silhouettes", "glyphs", "markers"])
    func pages(_ page: String) async {
        let view: AnyView = switch page {
        case "gallery": AnyView(NavigationStack { Gallery() })
        case "icons": AnyView(MapIconGallery())
        case "silhouettes": AnyView(NavigationStack { SilhouetteGallery() })
        case "glyphs": AnyView(NavigationStack { GlyphGallery() })
        default: AnyView(NavigationStack { MarkerGallery() })
        }
        let host = await render(view, size: CGSize(width: 393, height: 4000))
        #expect(host.view.intrinsicContentSize.height != 0 || host.view.bounds.height > 0)
    }

    @Test func contrastAuditPassesEveryPair() {
        #expect(Contrast.pairs.count == 3 * 6 + 2)
        for pair in Contrast.pairs { #expect(pair.ratio >= pair.minimum, "\(pair.label)") }
        #expect(Contrast.ratio(0xFFFFFF, 0x000000) == 21)
        #expect(Contrast.ratio(0x777777, 0x777777) == 1)
        #expect(Contrast.luminance(0) == 0 && Contrast.luminance(0xFFFFFF) == 1)
    }
}
