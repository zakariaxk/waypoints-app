import SwiftUI
import Testing
import UIKit
@testable import DesignSystem

/// A 2×2 PNG on disk, so `CachedImage` has a real image to load.
private let pngURL: URL = {
    let url = FileManager.default.temporaryDirectory.appending(path: "ds-\(UUID().uuidString).png")
    let png = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 2, height: 2)) }
    try? png.write(to: url)
    return url
}()

@MainActor @Suite(.serialized) struct ComponentRenderTests {
    @Test func buttonsInEveryState() async {
        let calls = Box(0)
        await render(VStack {
            PrimaryButton("Go") { calls.value += 1 }
            PrimaryButton("Go", isLoading: true) { calls.value += 1 }
            PrimaryButton("Go") {}.disabled(true)
            SecondaryButton("Two") {}
            SecondaryButton("Two", isLoading: true) {}
            SecondaryButton("Two") {}.disabled(true)
            QuietButton("Quiet") {}
            QuietButton("Quiet") {}.disabled(true)
            DestructiveButton("Delete", confirmTitle: "Delete it", consequence: "Gone.") {}
            DestructiveButton("Delete", confirmTitle: "Delete it", consequence: "Gone.", isLoading: true) {}
            IconButton(Symbol.add, label: "Add") {}
            IconButton(Symbol.recenter, label: "Recenter", style: .overMap) {}.disabled(true)
            Button("Pressed") {}.buttonStyle(PressScaleStyle())
            Button("Row") {}.buttonStyle(RowButtonStyle())
        }, for: 0.7)                                     // long enough for the loading dots to step
        #expect(calls.value == 0)                         // rendering never fires an action
    }

    @Test func inputsInEveryState() async {
        let text = Box("maya")
        let mode = Box(0)
        await render(VStack {
            Field("Handle", text: text.binding, prompt: "your.handle", limit: 20)          // far from the limit: no count
            Field("Handle", text: .constant(String(repeating: "x", count: 15)), limit: 20) // within 10: count shows
            Field("Handle", text: .constant(String(repeating: "x", count: 25)), limit: 20) // over: count in brake
            Field("Email", text: .constant("maya@"), error: Text(verbatim: "Enter the full address."))
            Field("Notes", text: .constant("a\nb"), axis: .vertical)
            Chip("Street", isSelected: true) {}
            Chip(verbatim: "Mustang", isSelected: false) {}
            SegmentedSwitch(selection: mode.binding, options: [(0, "One"), (1, "Two"), (2, "Three")])
        })
        mode.value = 2
        await render(SegmentedSwitch(selection: mode.binding, options: [(0, "One"), (2, "Three")]))
        #expect(text.value == "maya")
    }

    @Test func mediaAvatarsAndReadouts() async {
        await render(VStack {
            ForEach(Avatar.Diameter.allCases, id: \.self) { Avatar(name: "Dev Patel", size: $0) }
            Avatar(name: "With Photo", url: pngURL, size: .s64)
            Readout("412", unit: "hp", label: "Power", token: .readoutL, range: .init(low: 395, high: 430, bounds: 300...500))
            // Past the bounds on both sides, and an empty axis: clamped, never off the track.
            Readout("1400", range: .init(low: -50, high: 1400, bounds: 0...1200))
            Readout("0", token: .readoutS, range: .init(low: 1, high: 1, bounds: 1...1))
            Readout("11.8", token: .readoutXL)
            MediaView(url: nil, aspectRatio: 4 / 3, label: Text(verbatim: "No photo"))
            MediaView(url: pngURL, aspectRatio: 1, cornerRadius: Radius.r12, label: Text(verbatim: "Photo"))
            CachedImage(url: pngURL) { $0.resizable() } placeholder: { Color.concrete }
            CachedImage(url: nil) { $0.resizable() } placeholder: { Color.concrete }
        }, for: 0.5)
        #expect(await ImageCache.shared.image(for: pngURL) != nil)
    }

    @Test func feedbackInEveryState() async {
        let toast = Box<ToastMessage?>(ToastMessage(Text(verbatim: "Saved"), undo: {}))
        await render(VStack {
            Banner(.offline)
            Banner(.reconnecting)
            EmptyState("Nothing here.", actionTitle: "Add one") {}
            ErrorState(Text(verbatim: "Failed.")) {}
            SkeletonBlock(height: 12)
            SkeletonBlock(width: 80, height: 12, cornerRadius: Radius.r12)
            SkeletonRow()
            SkeletonRow(hasLeading: false)
            Toast(ToastMessage(Text(verbatim: "Posted"))) {}
            Toast(ToastMessage(Text(verbatim: "Deleted"), undo: {})) {}
        }
        .connectionBanner(.offline)
        .toast(toast.binding))
        await render(Color.clear.connectionBanner(nil))
        // The toast clears itself after `Timing.toast`.
        #expect(await eventually(Timing.toast + 2) { toast.value == nil })
    }

    @Test func noToastShowsNothing() async {
        let toast = Box<ToastMessage?>(nil)
        await render(Color.clear.toast(toast.binding))
        #expect(toast.value == nil)
    }

    @Test func toastsCompareByIdentity() {
        let a = ToastMessage(Text(verbatim: "Same"))
        let b = ToastMessage(Text(verbatim: "Same"))
        #expect(a == a && a != b)
    }

    @Test func skeletonWaitsBeforeShowingThePlaceholder() async {
        let loading = Box(true)
        await render(Skeleton(isLoading: loading.value) { Text(verbatim: "Loaded") } placeholder: { SkeletonRow() },
                     for: Timing.skeletonDelay + 0.2)
        await render(Skeleton(isLoading: false) { Text(verbatim: "Loaded") } placeholder: { SkeletonRow() })
    }

    @Test func sheetsRowsAndQRScreen() async {
        await render(VStack {
            Sheet(Text(verbatim: "Title")) { Text(verbatim: "Body") }
            Sheet(Text(verbatim: "Over map"), overMap: true, trailing: { Disclosure() }) { Text(verbatim: "Body") }
            Sheet { Text(verbatim: "Untitled") }
            Text(verbatim: "Chrome").sheetChrome()
            Row(Text(verbatim: "Title"))
            Row(Text(verbatim: "Title"), subtitle: Text(verbatim: "Sub"), showsDivider: false)
            Row(Text(verbatim: "Leading"), leading: { Avatar(name: "A B", size: .s40) })
            Row(Text(verbatim: "Trailing"), trailing: { Disclosure() })
            Row(Text(verbatim: "Both"), leading: { Avatar(name: "A", size: .s28) }, trailing: { Disclosure() })
            SectionLabel("Localized")
            SectionLabel(verbatim: "VERBATIM")
            Hairline()
            Color.clear.frame(height: 4).mapShadow().overMapMaterial(in: Capsule())
        })
        await render(NavigationStack {
            QRCodeScreen(Text(verbatim: "My code"), heading: Text(verbatim: "@maya"), caption: Text(verbatim: "Scan it"),
                         url: URL(string: "waypoints://profile/6f1c2a52-8d0e-4c43-9a51-3b8f6d1e2c77")!)
        })
        await render(NavigationStack {
            QRCodeScreen(Text(verbatim: "Invite"), heading: Text(verbatim: "Team"), url: URL(string: "https://example.com/t")!)
        })
    }

    @Test func markersInEveryState() async {
        let paint = Color(rgb: 0x2B4C7E)
        let roles: [MarkerRole] = [.you, .friend(name: "Maya"), .friend(name: ""), .approximate, .stranger]
        await render(VStack {
            ForEach(Array(roles.enumerated()), id: \.offset) { _, role in
                HStack {
                    VehicleMarker(icon: "pony", paint: paint, role: role, heading: 90, moving: true, trail: "flame", detail: "2 miles north")
                    VehicleMarker(icon: "suv", paint: paint, role: role, staleness: 90, selected: true, trail: "none")
                    VehicleMarker(icon: "hatch", paint: paint, role: role, staleness: 400)
                    VehicleMarker(icon: "no-such-icon", paint: paint, role: role, moving: false)
                }
            }
            HStack {
                ForEach(["hazard", "closure", "pothole", "speed_bump", "steep_entrance", "rough_road", "police",
                         "speed_camera", "red_light_camera", "fuel_e85", "help", "unknown"], id: \.self) { ReportBadge(kind: $0) }
            }
            HStack {
                ForEach(["meet", "cruise", "hangout", "track_day", "show", "other"], id: \.self) { MeetPin(kind: $0) }
                MeetPin(kind: "meet", time: "Now", live: true)
                MeetPin(kind: "show", time: "8:00")
            }
            ClusterMarker(count: 7)
            CarBadge("2019 Mustang GT")
            CarBadge("Wagon", icon: "wagon", paint: .sodium)
            SilhouetteIcon("coupe", paint: .chalk)
            HStack {
                ForEach(MapIconSet.trails, id: \.self) { TrailMark($0) }
                ReportGlyph(kind: "police")
                MeetGlyph(kind: "cruise", paint: .dust)
            }
        }, for: 0.5)
    }

    @Test func reportNamesAreSpoken() {
        let kinds = ["help", "closure", "pothole", "speed_bump", "steep_entrance", "rough_road", "police",
                     "speed_camera", "red_light_camera", "fuel_e85", "hazard"]
        let names = kinds.map(ReportBadge.name)
        #expect(Set(names).count == kinds.count)
        #expect(ReportBadge.name("anything else") == ReportBadge.name("hazard"))
    }

    @Test func tokensAndModifiers() async {
        let flag = Box(false)
        await render(VStack {
            Text(verbatim: "Haptic").haptic(.tap, trigger: flag.value)
            Text(verbatim: "Conditional").haptic(.done, trigger: flag.value) { _, new in new }
            Text(verbatim: "Motion").motion(.standard, value: flag.value)
            Image.symbol(Symbol.ghost)
            Rectangle().fill(Gradients.scrim)
            Rectangle().mask(Gradients.stripEdge)
            ForEach(Motion.allCases) { m in Text(verbatim: m.id).animation(m.animation, value: flag.value) }
            ForEach(Haptic.allCases) { h in Text(verbatim: h.id).sensoryFeedback(h.feedback, trigger: flag.value) }
        })
        flag.value = true
        withMotion(.win, reduceMotion: false) { flag.value = false }
        withMotion(.win, reduceMotion: true) { flag.value = true }
        _ = Motion.travel(interval: 1)
        #expect(Radius.inner(of: Radius.r20, padding: Space.s8) == 12)
        #expect(Radius.inner(of: Radius.r6, padding: Space.s12) == 0)
        #expect(Space.all.count == 9 && Radius.all.count == 4)
        #expect(Size.Chart.stockDash != Size.Chart.moddedDash)
        DesignSystem.prepare()
        #expect(ReadoutFace.postScriptName != nil)
    }

    @Test func orientationLockRemembersTheMask() async {
        await render(Color.clear.orientation(.landscape))
        #expect(OrientationLock.mask == .landscape)
        OrientationLock.set(.portrait)
        #expect(OrientationLock.mask == .portrait)
    }
}
