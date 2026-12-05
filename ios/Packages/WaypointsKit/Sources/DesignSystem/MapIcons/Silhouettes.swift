import SwiftUI

// Vehicle silhouettes (plan 9.8): top-down, nose up, on a 24 × 24 grid, filled, no interior
// detail. Types differ by proportion: length, width, how square the nose and tail are, where
// the axles sit, how far the wheel arches flare, the waist between them, a cab or bed seam,
// a wing. Judged at 28 pt over the dark map, where only those read.

/// Proportions of one silhouette, in grid units of a 24 × 24 box, measured from the nose.
struct SilhouetteSpec: Sendable {
    var length: CGFloat
    /// Overall width across the arches (mirrors and wings stick out past it).
    var width: CGFloat
    /// Front and rear edge as a fraction of the body's half-width: 0 pointed, 1 square.
    var nose: CGFloat = 0.6
    var tail: CGFloat = 0.7
    /// How far back from the nose (and forward from the tail) the corner rounds off.
    var noseLength: CGFloat = 3
    var tailLength: CGFloat = 2.4
    /// Axle positions from the nose.
    var frontAxle: CGFloat
    var rearAxle: CGFloat
    /// Wheel-arch bulge past the body side, front and rear.
    var flare: CGFloat = 0.5
    var rearFlare: CGFloat? = nil
    /// The body draws in by this much between the arches (coke bottle, pontoon fenders).
    var waist: CGFloat = 0.3
    /// Door mirrors at this distance from the nose; 0 for none.
    var mirrors: CGFloat = 0
    /// A seam across the body where a pickup bed or ute tray starts.
    var bed: CGFloat? = nil
    /// A cab-over front: the cab (length, width) is its own shape ahead of the box or deck.
    var cab: (length: CGFloat, width: CGFloat)? = nil
    /// Rear wing span past the body on each side; 0 for none.
    var wing: CGFloat = 0
    /// Exposed wheels outboard of a narrow body (hot rods): front and rear tyre widths.
    var openWheels: (front: CGFloat, rear: CGFloat)? = nil
    var extras: Set<Extra> = []

    enum Extra: Sendable { case lightBar, roofScoop, mudFlaps, spareWheel, openRoof, carriedCar, knockOffs }

    static let table: [String: SilhouetteSpec] = [
        // Free set (ICN-1).
        "coupe": .init(length: 19, width: 10.6, nose: 0.5, tail: 0.55, noseLength: 3.6, tailLength: 3.4,
                       frontAxle: 4.3, rearAxle: 14.6, flare: 0.5, waist: 0.4, mirrors: 7.8),
        "sedan": .init(length: 22.5, width: 10.4, nose: 0.62, tail: 0.72, noseLength: 3, tailLength: 2.4,
                       frontAxle: 4.6, rearAxle: 17.4, flare: 0.35, waist: 0.15, mirrors: 8.4),
        "hatch": .init(length: 15.5, width: 10.2, nose: 0.55, tail: 0.92, noseLength: 3, tailLength: 1.2,
                       frontAxle: 3.5, rearAxle: 12.2, flare: 0.4, waist: 0.2, mirrors: 6),
        "wagon": .init(length: 22, width: 10.6, nose: 0.56, tail: 0.93, noseLength: 3, tailLength: 1.2,
                       frontAxle: 4.3, rearAxle: 17.6, flare: 0.35, waist: 0.1, mirrors: 8),
        "roadster": .init(length: 16.5, width: 9.4, nose: 0.4, tail: 0.6, noseLength: 4, tailLength: 2.6,
                          frontAxle: 3.9, rearAxle: 12.7, flare: 0.6, waist: 0.35, mirrors: 7.6),
        "muscle": .init(length: 21.5, width: 12.4, nose: 0.86, tail: 0.86, noseLength: 1.8, tailLength: 1.8,
                        frontAxle: 4.5, rearAxle: 16.6, flare: 0.55, waist: 0.3, mirrors: 10),
        "pony": .init(length: 20, width: 11.4, nose: 0.72, tail: 0.76, noseLength: 2.6, tailLength: 2.2,
                      frontAxle: 4.3, rearAxle: 15.4, flare: 0.6, waist: 0.45, mirrors: 9.2),
        "supercar": .init(length: 19.5, width: 12.4, nose: 0.4, tail: 0.85, noseLength: 4.6, tailLength: 1.6,
                          frontAxle: 4.2, rearAxle: 15.2, flare: 0.5, rearFlare: 1.1, waist: 0.5, mirrors: 7),
        "kei": .init(length: 12, width: 8.4, nose: 0.92, tail: 0.95, noseLength: 1.2, tailLength: 0.9,
                     frontAxle: 2.5, rearAxle: 9.6, flare: 0.25, waist: 0, mirrors: 3.6),
        "pickup": .init(length: 23, width: 11.2, nose: 0.86, tail: 0.97, noseLength: 2, tailLength: 0.7,
                        frontAxle: 4.4, rearAxle: 18.2, flare: 0.5, waist: 0, mirrors: 7.6, bed: 12.2),
        "suv": .init(length: 19.5, width: 11.8, nose: 0.8, tail: 0.92, noseLength: 2.2, tailLength: 1.2,
                     frontAxle: 3.9, rearAxle: 15.4, flare: 0.55, waist: 0.1, mirrors: 6.8),
        "van": .init(length: 22, width: 10.2, nose: 0.72, tail: 0.97, noseLength: 1.6, tailLength: 0.7,
                     frontAxle: 3, rearAxle: 17.8, flare: 0.2, waist: 0, mirrors: 3.6),
        "classic": .init(length: 21, width: 9.8, nose: 0.6, tail: 0.45, noseLength: 3.4, tailLength: 4,
                         frontAxle: 4.6, rearAxle: 15.8, flare: 0.8, waist: 0.4, mirrors: 9.6),
        "hot_rod": .init(length: 18, width: 7, nose: 0.45, tail: 0.6, noseLength: 3, tailLength: 2.6,
                         frontAxle: 3.4, rearAxle: 14, flare: 0, waist: 0.3, openWheels: (1.6, 2.6)),
        "sport_bike": .init(length: 18, width: 4, frontAxle: 1.6, rearAxle: 16.4),
        "cruiser_bike": .init(length: 19.5, width: 5.4, frontAxle: 1.6, rearAxle: 17.6),

        // Earned set (ICN-2).
        "time_attack": .init(length: 19.5, width: 11.8, nose: 0.88, tail: 0.8, noseLength: 1.6, tailLength: 1.8,
                             frontAxle: 4, rearAxle: 15, flare: 0.9, waist: 0.4, mirrors: 8, wing: 2.2),
        "drift": .init(length: 19, width: 12.2, nose: 0.7, tail: 0.76, noseLength: 2.4, tailLength: 2,
                       frontAxle: 4, rearAxle: 14.8, flare: 0.6, rearFlare: 1.4, waist: 0.6, mirrors: 7.8, wing: 1),
        "rally": .init(length: 16.5, width: 10.6, nose: 0.6, tail: 0.9, noseLength: 2.6, tailLength: 1.2,
                       frontAxle: 3.6, rearAxle: 13, flare: 0.6, waist: 0.2, mirrors: 6.2, extras: [.roofScoop, .mudFlaps]),
        "lowrider": .init(length: 23, width: 10.6, nose: 0.94, tail: 0.94, noseLength: 1.4, tailLength: 1.4,
                          frontAxle: 5.6, rearAxle: 17, flare: 0, waist: 0, mirrors: 10, extras: [.knockOffs]),
        "lifted_truck": .init(length: 22.5, width: 12.6, nose: 0.86, tail: 0.97, noseLength: 1.8, tailLength: 0.7,
                              frontAxle: 4.2, rearAxle: 17.8, flare: 1.2, waist: 0, mirrors: 7.4, bed: 12),
        "dually": .init(length: 23, width: 11.2, nose: 0.86, tail: 0.97, noseLength: 2, tailLength: 0.7,
                        frontAxle: 4.4, rearAxle: 18.2, flare: 0.35, rearFlare: 1.8, waist: 0, mirrors: 7.6, bed: 12.6),
        "wide_body": .init(length: 19, width: 12.8, nose: 0.55, tail: 0.65, noseLength: 3.2, tailLength: 2.6,
                           frontAxle: 4.2, rearAxle: 14.6, flare: 1.4, waist: 0.9, mirrors: 7.8, wing: 0.6),
        "fastback_classic": .init(length: 21, width: 10.2, nose: 0.55, tail: 0.3, noseLength: 3.4, tailLength: 5,
                                  frontAxle: 4.5, rearAxle: 16, flare: 0.8, waist: 0.6, mirrors: 9),
        "woody_wagon": .init(length: 22, width: 10, nose: 0.55, tail: 0.95, noseLength: 3.6, tailLength: 1,
                             frontAxle: 4.8, rearAxle: 17.6, flare: 0.9, waist: 0.5, mirrors: 9.4),
        "microcar": .init(length: 11, width: 8, nose: 0.4, tail: 0.5, noseLength: 3, tailLength: 2.8,
                          frontAxle: 2.6, rearAxle: 8.4, flare: 0.2, waist: 0, mirrors: 3.8),
        "van_camper": .init(length: 20.4, width: 10.6, nose: 0.76, tail: 0.97, noseLength: 1.6, tailLength: 0.7,
                            frontAxle: 3, rearAxle: 16.4, flare: 0.25, waist: 0, mirrors: 3.6, extras: [.spareWheel]),
        "ute": .init(length: 21, width: 10.6, nose: 0.55, tail: 0.95, noseLength: 3, tailLength: 0.6,
                     frontAxle: 4.2, rearAxle: 16.8, flare: 0.4, waist: 0, mirrors: 7.6, bed: 10.6),
        "shooting_brake": .init(length: 20, width: 10.4, nose: 0.35, tail: 0.8, noseLength: 4.2, tailLength: 1.6,
                                frontAxle: 4.2, rearAxle: 15.6, flare: 0.6, waist: 0.4, mirrors: 8.6),
        "targa": .init(length: 18, width: 10.4, nose: 0.4, tail: 0.7, noseLength: 4, tailLength: 2.2,
                       frontAxle: 3.8, rearAxle: 14, flare: 0.7, waist: 0.5, mirrors: 7.4, extras: [.openRoof]),
        "gt_wing_hatch": .init(length: 16, width: 10.8, nose: 0.6, tail: 0.9, noseLength: 2.6, tailLength: 1.4,
                               frontAxle: 3.5, rearAxle: 12.6, flare: 0.6, waist: 0.2, mirrors: 6.2, wing: 1.6),
        "rat_rod": .init(length: 19, width: 6.4, nose: 0.3, tail: 0.7, noseLength: 5, tailLength: 1.6,
                         frontAxle: 2.8, rearAxle: 15, flare: 0, waist: 0.4, openWheels: (1.4, 3)),
        "restomod": .init(length: 20, width: 11.2, nose: 0.6, tail: 0.6, noseLength: 3, tailLength: 3,
                          frontAxle: 4.3, rearAxle: 15.4, flare: 1, waist: 0.6, mirrors: 8.8),
        "box_truck": .init(length: 23, width: 11.6, nose: 0.98, tail: 0.98, noseLength: 0.6, tailLength: 0.6,
                           frontAxle: 2.6, rearAxle: 18.4, flare: 0.3, waist: 0, mirrors: 2.4, cab: (5, 9.4)),
        "flatbed": .init(length: 23, width: 11, nose: 0.98, tail: 0.98, noseLength: 0.6, tailLength: 0.6,
                         frontAxle: 2.6, rearAxle: 18.4, flare: 0.3, waist: 0, mirrors: 2.4, cab: (5.2, 10),
                         extras: [.carriedCar]),
        "safety_car": .init(length: 21, width: 10.8, nose: 0.6, tail: 0.7, noseLength: 3, tailLength: 2.4,
                            frontAxle: 4.4, rearAxle: 16.4, flare: 0.5, waist: 0.3, mirrors: 8, extras: [.lightBar]),
    ]

    /// Unknown names draw the app's default, the coupe.
    static func named(_ name: String) -> SilhouetteSpec { table[name] ?? table["coupe"]! }
}

/// The silhouette as a filled shape, nose up.
public struct VehicleSilhouette: Shape {
    let spec: SilhouetteSpec
    let isBike: Bool
    let isCruiser: Bool

    public init(_ name: String) {
        spec = SilhouetteSpec.named(name)
        isBike = name == "sport_bike" || name == "cruiser_bike"
        isCruiser = name == "cruiser_bike"
    }

    public func path(in rect: CGRect) -> Path {
        let u = min(rect.width, rect.height) / 24
        let top = rect.midY - spec.length * u / 2
        // Grid point: `x` from the centre line, `y` back from the nose.
        func g(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.midX + x * u, y: top + y * u) }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
            Path(roundedRect: CGRect(x: rect.midX + x * u, y: top + y * u, width: w * u, height: h * u),
                 cornerRadius: r * u, style: .continuous)
        }
        if isBike { return bike(u, g, box) }

        var shape = Path()
        var bodyStart: CGFloat = 0
        if let cab = spec.cab {
            shape = shape.union(box(-cab.width / 2, 0, cab.width, cab.length, 1.2))
            bodyStart = cab.length + 0.8
        }
        shape = shape.union(body(from: bodyStart, g))

        let half = spec.width / 2
        if spec.mirrors > 0 {
            let side = half - spec.flare
            for s: CGFloat in [-1, 1] {
                shape = shape.union(box(s > 0 ? side - 0.6 : -side - 0.9, spec.mirrors, 1.5, 1, 0.45))
            }
        }
        if let wheels = spec.openWheels {
            for (y, w, l) in [(spec.frontAxle, wheels.front, CGFloat(3.4)), (spec.rearAxle, wheels.rear, CGFloat(4.6))] {
                let x = half + 0.5
                shape = shape.union(box(x, y - l / 2, w, l, 0.6)).union(box(-x - w, y - l / 2, w, l, 0.6))
                // The axle beam: thin enough to read as a gap at 28 pt, so the wheels stay attached.
                shape = shape.union(box(-x - 0.1, y - 0.4, 2 * x + 0.2, 0.8, 0.3))
            }
        }
        if spec.wing > 0 {
            let span = min(half + spec.wing, 11.6)
            let y = spec.length - 1.5
            shape = shape.union(box(-span, y, span * 2, 1.2, 0.4))
            for s: CGFloat in [-1, 1] {   // endplates
                shape = shape.union(box(s > 0 ? span - 0.9 : -span, y - 0.8, 0.9, 2.4, 0.3))
            }
        }
        let side = half - (spec.rearFlare ?? spec.flare)
        if spec.extras.contains(.mudFlaps) {
            for s: CGFloat in [-1, 1] {
                for axle in [spec.frontAxle, spec.rearAxle] {
                    shape = shape.union(box(s > 0 ? side - 0.2 : -side - 1.2, axle + 2.5, 1.4, 0.7, 0.2))
                }
            }
        }
        if spec.extras.contains(.knockOffs) {
            // Wire wheels with spinners poking past the body: the lowrider's tell from above.
            for s: CGFloat in [-1, 1] {
                for axle in [spec.frontAxle, spec.rearAxle] {
                    shape = shape.union(box(s > 0 ? side - 0.4 : -side - 1.2, axle - 0.8, 1.6, 1.6, 0.8))
                }
            }
        }
        if spec.extras.contains(.spareWheel) {
            shape = shape.union(Path(ellipseIn: CGRect(origin: g(-1.7, spec.length - 1.4), size: CGSize(width: 3.4 * u, height: 3 * u))))
        }

        // Cuts: seams and openings read as gaps of the map behind.
        var cuts = Path()
        if let bed = spec.bed {
            cuts.addPath(box(-half - 1, bed, spec.width + 2, 0.8, 0))
        }
        let roof = (spec.frontAxle + spec.rearAxle) / 2
        if spec.extras.contains(.lightBar) {
            cuts.addPath(box(-half - 1, roof - 1.6, spec.width + 2, 0.7, 0))
            cuts.addPath(box(-half - 1, roof + 0.9, spec.width + 2, 0.7, 0))
        }
        if spec.extras.contains(.roofScoop) {
            cuts.addPath(box(-1.2, roof - 1.4, 2.4, 1.6, 0.5))
        }
        if spec.extras.contains(.openRoof) {
            cuts.addPath(box(-2.6, roof - 2.6, 5.2, 2.6, 0.6))
        }
        if spec.extras.contains(.carriedCar), let cab = spec.cab {
            // A small coupe outline riding the deck.
            let deck = CGRect(origin: g(-4, cab.length + 2.4), size: CGSize(width: 8 * u, height: 13.6 * u))
            let rider = VehicleSilhouette("coupe").path(in: deck.insetBy(dx: -2.6 * u, dy: 0))
            cuts.addPath(rider.strokedPath(StrokeStyle(lineWidth: 0.8 * u, lineJoin: .round)))
        }
        return cuts.isEmpty ? shape : shape.subtracting(cuts)
    }

    /// The body outline, `from` grid units back of the nose (after a cab-over cab).
    private func body(from start: CGFloat, _ g: (CGFloat, CGFloat) -> CGPoint) -> Path {
        let s = spec
        let half = s.width / 2
        let frontSide = half - s.flare
        let rearSide = half - (s.rearFlare ?? s.flare)
        let side = min(frontSide, rearSide)
        let end = s.length
        // The right-hand side, nose to tail, as (half-width, y) knots for a smooth spline.
        var knots: [(CGFloat, CGFloat)] = [
            (side * s.nose, start),
            (side * (s.nose + (1 - s.nose) * 0.8), start + s.noseLength * 0.45),
            (frontSide, start + s.noseLength),
        ]
        func arch(_ axle: CGFloat, _ body: CGFloat, _ bulge: CGFloat) {
            guard bulge > 0 else { return }
            knots += [(body, axle - 2.4), (body + bulge, axle - 1.1), (body + bulge, axle + 1.1), (body, axle + 2.4)]
        }
        if s.cab == nil { arch(s.frontAxle, frontSide, s.flare) }
        knots.append((min(frontSide, rearSide) - s.waist, (s.frontAxle + s.rearAxle) / 2))
        arch(s.rearAxle, rearSide, s.rearFlare ?? s.flare)
        knots += [
            (rearSide, end - s.tailLength),
            (side * (s.tail + (1 - s.tail) * 0.8), end - s.tailLength * 0.45),
            (side * s.tail, end),
        ]
        // Keep the knots in order down the car; arches that crowd a short nose drop the corner knot.
        var right: [(CGFloat, CGFloat)] = []
        for k in knots where right.last.map({ k.1 > $0.1 + 0.3 }) ?? true { right.append(k) }
        let loop = right.map { g($0.0, $0.1) } + right.reversed().map { g(-$0.0, $0.1) }
        return Self.spline(loop)
    }

    /// Motorbikes: a slim body, both tyres, and the handlebar across.
    private func bike(_ u: CGFloat, _ g: (CGFloat, CGFloat) -> CGPoint,
                      _ box: (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) -> Path) -> Path {
        let l = spec.length
        let w = spec.width / 2
        var shape = box(-0.8, 0, 1.6, 4, 0.8)                       // front tyre
            .union(box(-1, l - 4.4, 2, 4.4, 1))                      // rear tyre
        let side: [(CGFloat, CGFloat)] = isCruiser
            ? [(0.8, 2.6), (w * 0.8, 6), (w, 8.4), (w * 0.75, 11), (w * 0.7, 14), (0.9, l - 2.6)]
            : [(0.6, 1.8), (w * 0.9, 4.4), (w, 7.6), (w * 0.7, 11), (w * 0.85, 13.4), (0.5, l - 1.6)]
        let loop = side.map { g($0.0, $0.1) } + side.reversed().map { g(-$0.0, $0.1) }
        shape = shape.union(Self.spline(loop))
        if isCruiser {
            // Wide pulled-back bars and floorboards.
            var bars = Path()
            bars.move(to: g(-5.6, 3.2))
            bars.addQuadCurve(to: g(5.6, 3.2), control: g(0, 5.6))
            shape = shape.union(bars.strokedPath(StrokeStyle(lineWidth: 0.9 * u, lineCap: .round)))
            shape = shape.union(box(-w - 1.2, 10, 1.4, 2.6, 0.4)).union(box(w - 0.2, 10, 1.4, 2.6, 0.4))
        } else {
            shape = shape.union(box(-3.4, 4.6, 6.8, 0.9, 0.45))     // clip-ons
        }
        return shape
    }

    /// A closed Catmull-Rom spline through `points`.
    static func spline(_ points: [CGPoint]) -> Path {
        var p = Path()
        let n = points.count
        guard n > 2 else { return p }
        p.move(to: points[0])
        for i in 0..<n {
            let p0 = points[(i - 1 + n) % n], p1 = points[i], p2 = points[(i + 1) % n], p3 = points[(i + 2) % n]
            p.addCurve(to: p2,
                       control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                       control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
        p.closeSubpath()
        return p
    }
}

/// Names and unlock state for the marker picker (M10).
public enum MapIconSet {
    /// The 16 silhouettes free from the start; the same list as `MapGlyph.freeVehicles` in Core.
    public static let freeVehicles = [
        "coupe", "sedan", "hatch", "wagon", "roadster", "muscle", "pony", "supercar",
        "kei", "pickup", "suv", "van", "classic", "hot_rod", "sport_bike", "cruiser_bike",
    ]
    public static let earnedVehicles = [
        "time_attack", "drift", "rally", "lowrider", "lifted_truck", "dually", "wide_body", "fastback_classic",
        "woody_wagon", "microcar", "van_camper", "ute", "shooting_brake", "targa", "gt_wing_hatch", "rat_rod",
        "restomod", "box_truck", "flatbed", "safety_car",
    ]
    public static let trails = ["none", "dash", "double", "chevrons", "dots", "checker", "tread", "comet"]

    /// Display name: "hot_rod" → "Hot rod".
    public static func title(_ name: String) -> String {
        let s = name.replacingOccurrences(of: "_", with: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}
