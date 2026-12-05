import Core
import SwiftUI
import Testing
@testable import DesignSystem

@Suite struct SilhouetteTests {
    static let all = MapIconSet.freeVehicles + MapIconSet.earnedVehicles
    static let box = CGRect(x: 0, y: 0, width: 240, height: 240)

    @Test func theSetIsThePlans() {
        #expect(MapIconSet.freeVehicles == MapGlyph.freeVehicles.map(\.name))
        #expect(MapIconSet.freeVehicles.count == 16 && MapIconSet.earnedVehicles.count == 20)
        #expect(Set(Self.all).count == 36)
        #expect(Set(SilhouetteSpec.table.keys) == Set(Self.all))
    }

    /// Every silhouette draws, nose up, inside its 24-unit box, and no two are the same shape.
    @Test(arguments: all)
    func drawsInsideTheGrid(_ name: String) {
        let bounds = VehicleSilhouette(name).path(in: Self.box).boundingRect
        #expect(!bounds.isEmpty)
        #expect(Self.box.insetBy(dx: -0.5, dy: -0.5).contains(bounds), "\(name) spills out: \(bounds)")
        // Taller than wide: nose up, except the wing and bar cars can be close to square.
        #expect(bounds.height > bounds.width * 0.9, "\(name) is not nose up")
        // Centred on the box, so rotation to a heading turns it in place (within one grid unit:
        // the camper's spare wheel hangs off its tail).
        #expect(abs(bounds.midX - Self.box.midX) < 1 && abs(bounds.midY - Self.box.midY) < 10)
    }

    @Test func everyTypeHasItsOwnOutline() {
        let outlines = Self.all.map { VehicleSilhouette($0).path(in: Self.box).description }
        #expect(Set(outlines).count == Self.all.count)
    }

    @Test func proportionsTellTypesApart() {
        func size(_ name: String) -> CGSize { VehicleSilhouette(name).path(in: Self.box).boundingRect.size }
        #expect(size("kei").height < size("hatch").height && size("hatch").height < size("sedan").height)
        #expect(size("microcar").height < size("kei").height)
        #expect(size("sport_bike").width < size("roadster").width)
        // A wing reaches past the body it sits on.
        #expect(size("time_attack").width > size("coupe").width + 20)
        #expect(size("dually").width > size("pickup").width)
    }

    /// The signature cuts and add-ons (bed seam, light bar, open roof, carried car) are gaps you
    /// can see: the centre of the cut is outside the filled shape.
    @Test func cutsAreHoles() {
        let r = Self.box
        func filled(_ name: String, _ gx: CGFloat, _ gy: CGFloat) -> Bool {
            let spec = SilhouetteSpec.named(name)
            let u = r.width / 24
            let top = r.midY - spec.length * u / 2
            return VehicleSilhouette(name).path(in: r).contains(CGPoint(x: r.midX + gx * u, y: top + gy * u))
        }
        let pickup = SilhouetteSpec.named("pickup")
        #expect(!filled("pickup", 0, pickup.bed! + 0.4))
        #expect(filled("pickup", 0, pickup.bed! - 1))
        let targa = SilhouetteSpec.named("targa")
        #expect(!filled("targa", 0, (targa.frontAxle + targa.rearAxle) / 2 - 1.3))
        let safety = SilhouetteSpec.named("safety_car")
        #expect(!filled("safety_car", 0, (safety.frontAxle + safety.rearAxle) / 2 - 1.25))
        #expect(filled("safety_car", 0, (safety.frontAxle + safety.rearAxle) / 2))
        // The box truck's cab stands apart from the box.
        let box = SilhouetteSpec.named("box_truck")
        #expect(!filled("box_truck", 0, box.cab!.length + 0.4))
    }

    @Test func unknownNamesDrawTheCoupe() {
        #expect(VehicleSilhouette("hovercraft").path(in: Self.box).description
            == VehicleSilhouette("coupe").path(in: Self.box).description)
    }

    @Test func titles() {
        #expect(MapIconSet.title("hot_rod") == "Hot rod")
        #expect(MapIconSet.title("gt_wing_hatch") == "Gt wing hatch")
        #expect(MapIconSet.title("coupe") == "Coupe")
        #expect(MapIconSet.title("") == "")
    }
}

@Suite struct GlyphTests {
    static let box = CGRect(x: 0, y: 0, width: 240, height: 240)

    private func bounds(_ d: GlyphDrawing) -> CGRect {
        let stroked = d.stroke.isEmpty ? Path() : d.stroke.strokedPath(StrokeStyle(lineWidth: d.line, lineCap: .round))
        return d.fill.boundingRect.union(stroked.boundingRect)
    }

    @Test(arguments: ReportKind.allCases.map(\.rawValue) + ["help"])
    func everyReportKindHasItsOwnMark(_ kind: String) {
        let d = GlyphArt.report(kind, in: Self.box)
        let b = bounds(d)
        #expect(!b.isEmpty && Self.box.contains(b))
        // Inside the badge's safe area: at most 18.5 of the 24 units, so it clears the diamond.
        #expect(b.width <= 185 && b.height <= 185, "\(kind) too large: \(b)")
        if kind != "hazard" {
            #expect(d.fill.description + d.stroke.description
                != GlyphArt.report("hazard", in: Self.box).fill.description, "\(kind) falls back to hazard")
        }
    }

    @Test func cameraKindsShareTheMarkButNotTheBadgeName() {
        #expect(ReportBadge.name("speed_camera") != ReportBadge.name("red_light_camera"))
        let names = (ReportKind.allCases.map(\.rawValue) + ["help"]).map(ReportBadge.name)
        #expect(Set(names).count == names.count)
        #expect(ReportBadge.name("something_new") == ReportBadge.name("hazard"))
    }

    @Test(arguments: MeetKind.allCases.map(\.rawValue))
    func everyMeetKindHasItsOwnMark(_ kind: String) {
        let d = GlyphArt.meet(kind, in: Self.box)
        #expect(!bounds(d).isEmpty && Self.box.insetBy(dx: -1, dy: -1).contains(bounds(d)))
        if kind != "meet" {
            #expect(d.fill.description != GlyphArt.meet("meet", in: Self.box).fill.description)
        }
    }

    @Test func trailsDrawExceptNone() {
        for trail in MapIconSet.trails {
            let d = GlyphArt.trail(trail, in: Self.box)
            if trail == "none" {
                #expect(d.fill.isEmpty && d.stroke.isEmpty)
            } else {
                #expect(!bounds(d).isEmpty && Self.box.insetBy(dx: -1, dy: -1).contains(bounds(d)), "\(trail)")
            }
        }
        let marks = MapIconSet.trails.map { GlyphArt.trail($0, in: Self.box) }.map { $0.fill.description + $0.stroke.description }
        #expect(Set(marks).count == MapIconSet.trails.count)
    }
}
