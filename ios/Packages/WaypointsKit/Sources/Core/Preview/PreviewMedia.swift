import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PreviewMedia {
    static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("wp-preview-media-2", isDirectory: true)

    static func fileURL(bucket: MediaBucket, path: String) -> URL {
        let ext = (path as NSString).pathExtension
        return directory.appendingPathComponent("\(bucket.rawValue)-\(String(hash(path), radix: 16)).\(ext.isEmpty ? "jpg" : ext)")
    }

    static func url(bucket: MediaBucket, path: String) -> URL {
        let url = fileURL(bucket: bucket, path: path)
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let seed = hash(path)
        let paints: [UInt32] = [0xB11226, 0x2B4C7E, 0xE2591B, 0xD8D8D4, 0x1F4E3D, 0xF2C230, 0x6E7377]
        let car = seedCar(for: path)
        let paint = car?.colorHex.flatMap { UInt32($0.dropFirst(), radix: 16) }
            ?? paints[Int(seed % UInt64(paints.count))]
        let part = seedListing(for: path).flatMap { $0.kind == .car ? nil : partGlyph($0.category, seed: seed) }
        try? jpeg(seed: seed, portrait: bucket == .posts, paint: paint,
                  shape: bodyShape(of: car, seed: seed), part: part).write(to: url, options: .atomic)
        return url
    }

    static func store(_ data: Data, bucket: MediaBucket, path: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL(bucket: bucket, path: path), options: .atomic)
    }

    static func hash(_ string: String) -> UInt64 {
        string.utf8.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
    }

    static func seedCar(for path: String) -> Car? {
        let seed = PreviewSeed.self
        let id = seed.posts.first { $0.posterPath == path || $0.photoPaths.contains(path) }?.carID
            ?? seed.listings.first { listing in listing.photos.contains { $0.path == path } }?.carID
        return seed.cars.first { $0.id == id || path.contains("/\($0.id)/") }
    }

    static func seedListing(for path: String) -> Listing? {
        PreviewSeed.listings.first { listing in listing.photos.contains { $0.path == path } }
    }

    /// `MapGlyph` vehicle name → index into `shapes` in `jpeg`:
    /// 0 fastback/coupe, 1 notchback sedan, 2 long-roof hatch/wagon, 3 upright truck/van.
    static let bodyShapes: [String: Int] = [
        "coupe": 0, "pony": 0, "roadster": 0, "supercar": 0, "drift": 0, "time_attack": 0,
        "targa": 0, "shooting_brake": 0, "fastback_classic": 0, "wide_body": 0, "hot_rod": 0,
        "rat_rod": 0, "sport_bike": 0, "cruiser_bike": 0,
        "sedan": 1, "muscle": 1, "classic": 1, "restomod": 1, "lowrider": 1, "safety_car": 1,
        "hatch": 2, "wagon": 2, "rally": 2, "suv": 2, "gt_wing_hatch": 2, "woody_wagon": 2,
        "microcar": 2, "ute": 2,
        "kei": 3, "pickup": 3, "lifted_truck": 3, "dually": 3, "van": 3, "van_camper": 3,
        "box_truck": 3, "flatbed": 3,
    ]

    /// The drawn body follows the car's glyph (`PreviewSeed.bodies`, else the owner's marker
    /// icon, else the app's "coupe" default); unknown paths keep the old hash pick.
    static func bodyShape(of car: Car?, seed: UInt64) -> Int {
        guard let car else { return Int((seed >> 4) % 4) }
        let glyph = PreviewSeed.bodies[car.id]
            ?? PreviewSeed.profiles.first { $0.userID == car.ownerID }?.markerIcon
        return glyph.flatMap { bodyShapes[$0] } ?? 0
    }

    enum PartArt {
        case wheel, exhaust, turbo, seat, steeringWheel, coilover, block, ecu, wing
    }

    /// Part listings (and wanted ads) draw a part, not a car.
    static func partGlyph(_ category: ListingCategory?, seed: UInt64) -> PartArt {
        switch category {
        case .wheelsTires, .brakes: return .wheel
        case .suspension: return .coilover
        case .exhaust: return .exhaust
        case .intakeFuel, .forcedInduction: return .turbo
        case .interior: return (seed >> 4) & 1 == 0 ? .seat : .steeringWheel
        case .exteriorAero: return .wing
        case .lighting, .electronicsTuning, .tools: return .ecu
        case .engine, .drivetrain, .apparel, .other, nil: return .block
        }
    }

}

// The seed photo art (PRD 2.2: drawn in code, no stock photos): a car or a part in a parking
// lot at night under one sodium lamp (plan 9.1). Flat fills in posterized steps; the only
// transparency is light and shadow. Plain Core Graphics, so it draws the same on every platform.
extension PreviewMedia {
    static func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
    }

    /// `rgb` scaled toward black (`k` < 1) or white (`k` > 1), for the flat shade steps.
    static func shade(_ rgb: UInt32, _ k: CGFloat) -> UInt32 {
        func ch(_ s: UInt32) -> UInt32 {
            let v = CGFloat((rgb >> s) & 0xFF)
            let out = k < 1 ? v * k : v + (255 - v) * (k - 1)
            return UInt32(min(max(out.rounded(), 0), 255)) << s
        }
        return ch(16) | ch(8) | ch(0)
    }

    /// A closed polygon with each corner rounded by its own radius (in points).
    static func rounded(_ pts: [(CGPoint, CGFloat)]) -> CGPath {
        let path = CGMutablePath()
        let n = pts.count
        let mid = { (a: CGPoint, b: CGPoint) in CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        path.move(to: mid(pts[n - 1].0, pts[0].0))
        for i in 0..<n {
            path.addArc(tangent1End: pts[i].0, tangent2End: pts[(i + 1) % n].0, radius: pts[i].1)
        }
        path.closeSubpath()
        return path
    }

    static func jpeg(seed: UInt64, portrait: Bool, paint: UInt32, shape: Int, part: PartArt?) -> Data {
        let size = portrait ? CGSize(width: 720, height: 1280) : CGSize(width: 1200, height: 800)
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        draw(ctx, size: size, seed: seed, portrait: portrait, paint: paint, shape: shape, part: part)
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    // Top-left origin, y down.
    static func draw(_ ctx: CGContext, size: CGSize, seed: UInt64, portrait: Bool, paint: UInt32, shape: Int, part: PartArt?) {
        let w = size.width, h = size.height
        let ground = h * (portrait ? 0.62 : 0.7)
        let length = w * (portrait ? 0.88 : 0.7)
        let left = (w - length) / 2 + (portrait ? 0 : w * 0.02)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: left + x * length, y: ground - y * length) }
        let lampLeft = (seed >> 12) % 2 == 0
        let lampX = w * (lampLeft ? 0.12 : 0.88)
        let horizon = ground - length * (portrait ? 0.34 : 0.27)

        // Night sky and a far tree line with distant lot lamps.
        ctx.setFillColor(color(0x0C0C0E))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let trees = CGMutablePath()
        trees.move(to: CGPoint(x: 0, y: horizon + 2))
        var x: CGFloat = 0
        var k = seed
        while x < w {
            k = k &* 6364136223846793005 &+ 1442695040888963407
            let step = w * (0.03 + CGFloat(k >> 59) / 32 * 0.05)
            let rise = length * (0.04 + CGFloat((k >> 40) & 0xFF) / 255 * 0.07)
            trees.addQuadCurve(to: CGPoint(x: x + step, y: horizon - rise * 0.4),
                               control: CGPoint(x: x + step / 2, y: horizon - rise))
            x += step
        }
        trees.addLine(to: CGPoint(x: w, y: horizon + 2))
        trees.closeSubpath()
        ctx.addPath(trees)
        ctx.setFillColor(color(0x141416))
        ctx.fillPath()
        for i in 0..<5 {
            let fx = w * (0.08 + CGFloat(i) * 0.21 + CGFloat((seed >> UInt64(20 + i * 3)) & 7) / 7 * 0.06)
            ctx.setFillColor(color(0xFFB224, 0.55))
            ctx.fillEllipse(in: CGRect(x: fx, y: horizon - length * 0.06, width: length * 0.008, height: length * 0.006))
        }

        // Asphalt.
        ctx.setFillColor(color(0x19181A))
        ctx.fill(CGRect(x: 0, y: horizon, width: w, height: h - horizon))

        // The lamp's pool of light, in three flat steps, and the cone it falls through.
        let lampTop = ground - length * (portrait ? 0.78 : 0.6)
        let pool = CGPoint(x: lampX + (lampLeft ? 1 : -1) * length * 0.2, y: ground + (h - ground) * 0.25)
        let cone = CGMutablePath()
        cone.move(to: CGPoint(x: lampX - length * 0.03, y: lampTop + length * 0.03))
        cone.addLine(to: CGPoint(x: lampX + length * 0.03, y: lampTop + length * 0.03))
        cone.addLine(to: CGPoint(x: pool.x + length * 0.5, y: pool.y))
        cone.addLine(to: CGPoint(x: pool.x - length * 0.5, y: pool.y))
        cone.closeSubpath()
        ctx.addPath(cone)
        ctx.setFillColor(color(0xFFB224, 0.05))
        ctx.fillPath()
        for (rx, alpha) in [(0.62, 0.07), (0.44, 0.07), (0.27, 0.08)] as [(CGFloat, CGFloat)] {
            let ry = rx * 0.34 * (portrait ? 1.2 : 1)
            ctx.setFillColor(color(0xFFB224, alpha))
            ctx.fillEllipse(in: CGRect(x: pool.x - rx * length, y: pool.y - ry * length,
                                       width: rx * 2 * length, height: ry * 2 * length))
        }

        // Bay lines in perspective and a painted stop bar.
        ctx.setStrokeColor(color(0xF3F1EC, 0.16))
        ctx.setLineWidth(length * 0.009)
        let offset = CGFloat((seed >> 16) % 100) / 100 * w / 3
        for i in -1..<4 {
            let bx = offset + CGFloat(i) * w / 2.6
            ctx.move(to: CGPoint(x: bx, y: horizon + length * 0.06))
            ctx.addLine(to: CGPoint(x: bx - (h - horizon) * 0.55, y: h))
        }
        ctx.strokePath()

        // Lamp pole and head.
        ctx.setFillColor(color(0x2A2A2D))
        ctx.fill(CGRect(x: lampX - length * 0.007, y: lampTop, width: length * 0.014, height: ground - lampTop + length * 0.04))
        let armEnd = lampX + (lampLeft ? 1 : -1) * length * 0.07
        ctx.fill(CGRect(x: min(lampX, armEnd), y: lampTop, width: abs(armEnd - lampX), height: length * 0.01))
        ctx.setFillColor(color(0x2A2A2D))
        ctx.fill(CGRect(x: armEnd - length * 0.035, y: lampTop - length * 0.004, width: length * 0.07, height: length * 0.02))
        ctx.setFillColor(color(0xFFD27A))
        ctx.fill(CGRect(x: armEnd - length * 0.028, y: lampTop + length * 0.016, width: length * 0.056, height: length * 0.008))

        func disc(_ center: CGPoint, _ r: CGFloat, _ fill: CGColor) {
            ctx.setFillColor(fill)
            ctx.fillEllipse(in: CGRect(x: center.x - r * length, y: center.y - r * length, width: r * 2 * length, height: r * 2 * length))
        }
        func bar(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ r: CGFloat, _ fill: CGColor) {
            let a = p(x0, y0), b = p(x1, y1)
            ctx.setFillColor(fill)
            ctx.addPath(CGPath(roundedRect: CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                                   width: abs(b.x - a.x), height: abs(b.y - a.y)),
                               cornerWidth: r * length, cornerHeight: r * length, transform: nil))
            ctx.fillPath()
        }
        func drawPart(_ kind: PartArt) {
            switch kind {
            case .wheel:
                let rear = p(0.63, 0.135), front = p(0.4, 0.165)
                disc(rear, 0.135, color(0x0B0B0C))
                disc(rear, 0.086, color(0x8E8C88))
                disc(rear, 0.028, color(0x1A1A1C))
                disc(front, 0.165, color(0x0B0B0C))
                disc(front, 0.105, color(0x8E8C88))
                for i in 0..<5 {
                    let t = CGFloat(i) * 2 * .pi / 5 - .pi / 2
                    disc(CGPoint(x: front.x + cos(t) * 0.062 * length, y: front.y + sin(t) * 0.062 * length),
                         0.012, color(0x1A1A1C))
                }
                disc(front, 0.032, color(0x1A1A1C))
            case .exhaust:
                ctx.setFillColor(color(0x8E8C88))
                ctx.fillEllipse(in: CGRect(x: left + length * 0.4, y: p(0.4, 0.245).y,
                                           width: length * 0.36, height: length * 0.175))
                bar(0.5, 0.07, 0.54, 0.245, 0.012, color(0x6E7377))
                bar(0.12, 0.125, 0.42, 0.17, 0.021, color(0x8E8C88))
                bar(0.12, 0.055, 0.42, 0.095, 0.017, color(0x8E8C88))
                bar(0.74, 0.105, 0.88, 0.14, 0.015, color(0x8E8C88))
                disc(p(0.88, 0.1225), 0.02, color(0x0B0B0C))
            case .turbo:
                bar(0.5, 0.085, 0.72, 0.135, 0.022, color(0x8E8C88))
                bar(0.68, 0.045, 0.74, 0.135, 0.02, color(0x8E8C88))
                let c = p(0.45, 0.155)
                disc(c, 0.135, color(0x8E8C88))
                disc(c, 0.09, color(0x1A1A1C))
                disc(c, 0.045, color(0x8E8C88))
                disc(c, 0.017, color(0x1A1A1C))
                bar(0.39, 0.27, 0.49, 0.31, 0.018, color(0x8E8C88))
                bar(0.37, 0.26, 0.41, 0.32, 0.011, color(0x6E7377))
            case .seat:
                bar(0.32, 0.02, 0.68, 0.045, 0.01, color(0x6E7377))
                bar(0.3, 0.045, 0.72, 0.115, 0.03, color(0x0E1114))
                let back = CGMutablePath()
                back.move(to: p(0.3, 0.045))
                back.addLine(to: p(0.45, 0.045))
                back.addLine(to: p(0.4, 0.13))
                back.addQuadCurve(to: p(0.3, 0.3), control: p(0.35, 0.25))
                back.addLine(to: p(0.22, 0.3))
                back.addQuadCurve(to: p(0.3, 0.115), control: p(0.26, 0.22))
                back.closeSubpath()
                ctx.addPath(back)
                ctx.setFillColor(color(0x0E1114))
                ctx.fillPath()
                bar(0.22, 0.26, 0.31, 0.305, 0.02, color(0x1A1A1C))
                bar(0.335, 0.13, 0.365, 0.27, 0.007, color(paint))
            case .steeringWheel:
                let hub = p(0.5, 0.18)
                ctx.setStrokeColor(color(0x0B0B0C))
                ctx.setLineWidth(length * 0.036)
                ctx.strokeEllipse(in: CGRect(x: hub.x - 0.135 * length, y: hub.y - 0.135 * length,
                                             width: 0.27 * length, height: 0.27 * length))
                bar(0.365, 0.16, 0.465, 0.195, 0.011, color(0x1A1A1C))
                bar(0.535, 0.16, 0.635, 0.195, 0.011, color(0x1A1A1C))
                bar(0.48, 0.045, 0.52, 0.165, 0.011, color(0x1A1A1C))
                disc(hub, 0.046, color(0x1A1A1C))
                disc(hub, 0.02, color(0x8E8C88))
            case .coilover:
                bar(0.455, 0.045, 0.545, 0.3, 0.018, color(0x1A1A1C))
                for i in 0..<5 {
                    let y = 0.075 + CGFloat(i) * 0.033
                    bar(0.41, y, 0.59, y + 0.021, 0.009, color(paint))
                }
                bar(0.43, 0.3, 0.57, 0.335, 0.013, color(0x8E8C88))
                bar(0.48, 0.335, 0.52, 0.365, 0.009, color(0x1A1A1C))
                bar(0.42, 0.02, 0.58, 0.045, 0.011, color(0x8E8C88))
            case .block:
                bar(0.28, 0.045, 0.7, 0.21, 0.022, color(0x1A1A1C))
                bar(0.34, 0.21, 0.6, 0.27, 0.018, color(0x8E8C88))
                for i in 0..<4 {
                    bar(0.35 + CGFloat(i) * 0.07, 0.27, 0.39 + CGFloat(i) * 0.07, 0.295, 0.009, color(paint))
                }
                bar(0.7, 0.095, 0.78, 0.17, 0.014, color(0x8E8C88))
                bar(0.24, 0.085, 0.28, 0.165, 0.011, color(0x6E7377))
                for i in 0..<4 {
                    bar(0.32 + CGFloat(i) * 0.09, 0.045, 0.36 + CGFloat(i) * 0.09, 0.065, 0.007, color(0x0B0B0C))
                }
            case .ecu:
                bar(0.34, 0.05, 0.66, 0.23, 0.026, color(0x1A1A1C))
                bar(0.38, 0.11, 0.52, 0.2, 0.013, color(0x0B0B0C))
                disc(p(0.6, 0.155), 0.014, color(paint))
                for i in 0..<4 {
                    bar(0.36 + CGFloat(i) * 0.08, 0.23, 0.395 + CGFloat(i) * 0.08, 0.265, 0.006, color(0x8E8C88))
                }
            case .wing:
                bar(0.28, 0.045, 0.34, 0.235, 0.013, color(0x1A1A1C))
                bar(0.66, 0.045, 0.72, 0.235, 0.013, color(0x1A1A1C))
                bar(0.18, 0.235, 0.82, 0.28, 0.02, color(0x0E1114))
                bar(0.15, 0.215, 0.21, 0.315, 0.011, color(0x0E1114))
                bar(0.79, 0.215, 0.85, 0.315, 0.011, color(0x0E1114))
            }
        }
        if let part {
            ctx.setFillColor(color(0x000000, 0.5))
            ctx.fillEllipse(in: CGRect(x: left + length * 0.26, y: ground - length * 0.014,
                                       width: length * 0.48, height: length * 0.045))
            drawPart(part)
            return
        }

        // The car, side on, nose right: one rounded polygon per body type (`bodyShapes`), wheels
        // in arches cut from it, glass, and three flat paint steps: rocker, flank, shoulder.
        let bodies: [[(CGFloat, CGFloat, CGFloat)]] = [
            // 0 fastback coupe
            [(0.015, 0.06, 0.01), (0.008, 0.17, 0.02), (0.05, 0.215, 0.03), (0.34, 0.33, 0.12), (0.5, 0.338, 0.08),
             (0.66, 0.232, 0.04), (0.88, 0.2, 0.06), (0.99, 0.15, 0.03), (0.985, 0.06, 0.01)],
            // 1 notchback sedan
            [(0.015, 0.06, 0.01), (0.006, 0.18, 0.02), (0.04, 0.228, 0.02), (0.2, 0.236, 0.02), (0.3, 0.33, 0.04),
             (0.56, 0.336, 0.05), (0.68, 0.238, 0.04), (0.88, 0.212, 0.06), (0.99, 0.16, 0.03), (0.985, 0.06, 0.01)],
            // 2 long roof: hatch, wagon, SUV
            [(0.015, 0.06, 0.01), (0.006, 0.22, 0.02), (0.03, 0.345, 0.03), (0.56, 0.352, 0.05),
             (0.7, 0.252, 0.04), (0.89, 0.222, 0.06), (0.99, 0.17, 0.03), (0.985, 0.06, 0.01)],
            // 3 upright: pickup cab and bed, van
            [(0.012, 0.07, 0.008), (0.008, 0.25, 0.008), (0.4, 0.25, 0.006), (0.42, 0.41, 0.02), (0.63, 0.415, 0.03),
             (0.7, 0.29, 0.02), (0.93, 0.272, 0.03), (0.995, 0.21, 0.02), (0.99, 0.07, 0.01)],
        ]
        let glasses: [[(CGFloat, CGFloat)]] = [
            [(0.14, 0.222), (0.36, 0.312), (0.49, 0.318), (0.62, 0.238)],
            [(0.27, 0.238), (0.32, 0.316), (0.55, 0.32), (0.645, 0.243)],
            [(0.04, 0.24), (0.06, 0.328), (0.55, 0.334), (0.665, 0.256)],
            [(0.44, 0.29), (0.45, 0.392), (0.61, 0.395), (0.665, 0.296)],
        ]
        let axles: [(CGFloat, CGFloat)] = [(0.19, 0.81), (0.19, 0.8), (0.18, 0.81), (0.17, 0.8)]
        let wheelR: CGFloat = shape == 3 ? 0.085 : 0.076
        let body = rounded(bodies[shape].map { (p($0.0, $0.1), $0.2 * length) })
        let wheels = [p(axles[shape].0, wheelR), p(axles[shape].1, wheelR)]

        ctx.setFillColor(color(0x000000, 0.6))
        ctx.fillEllipse(in: CGRect(x: left - length * 0.02, y: ground - length * 0.016, width: length * 1.04, height: length * 0.05))

        ctx.addPath(body)
        ctx.setFillColor(color(paint))
        ctx.fillPath()
        ctx.saveGState()
        ctx.addPath(body)
        ctx.clip()
        // Flat shade steps: the shoulder catches the lamp, the rocker falls into shadow.
        ctx.setFillColor(color(shade(paint, 1.22)))
        ctx.fill(CGRect(x: 0, y: p(0, 0.23).y, width: w, height: length * 0.02))
        ctx.setFillColor(color(shade(paint, 0.62)))
        ctx.fill(CGRect(x: 0, y: p(0, 0.1).y, width: w, height: length * 0.1))
        ctx.setFillColor(color(0xFFB224, 0.16))
        ctx.fill(CGRect(x: 0, y: p(0, 0.5).y, width: w, height: length * 0.25))
        // Arches.
        for wheel in wheels {
            ctx.setFillColor(color(0x070708))
            let r = (wheelR + 0.016) * length
            ctx.fillEllipse(in: CGRect(x: wheel.x - r, y: wheel.y - r, width: r * 2, height: r * 2))
        }
        // Door seams.
        ctx.setStrokeColor(color(shade(paint, 0.55)))
        ctx.setLineWidth(length * 0.003)
        let doors: [CGFloat] = shape == 3 ? [0.53] : [0.42, 0.62]
        for d in doors {
            ctx.move(to: p(d, 0.075))
            ctx.addLine(to: p(d + 0.005, 0.235))
        }
        if shape == 3 {
            ctx.move(to: p(0.41, 0.075)); ctx.addLine(to: p(0.41, 0.25))
        }
        ctx.strokePath()
        ctx.restoreGState()

        // Glass, with the lamp reflected as one diagonal band.
        let glass = rounded(glasses[shape].map { (p($0.0, $0.1), length * 0.012) })
        ctx.addPath(glass)
        ctx.setFillColor(color(0x0B0D10))
        ctx.fillPath()
        ctx.saveGState()
        ctx.addPath(glass)
        ctx.clip()
        let band = CGMutablePath()
        let gx = glasses[shape][1].0 + 0.1
        band.move(to: p(gx, 0.45)); band.addLine(to: p(gx + 0.06, 0.45))
        band.addLine(to: p(gx - 0.08, 0.2)); band.addLine(to: p(gx - 0.14, 0.2)); band.closeSubpath()
        ctx.addPath(band)
        ctx.setFillColor(color(0xFFB224, 0.22))
        ctx.fillPath()
        ctx.restoreGState()
        // The pillar between the windows, in paint.
        if shape != 3 {
            let g = glasses[shape]
            let px = g[0].0 + (g[3].0 - g[0].0) * 0.58
            ctx.saveGState()
            ctx.addPath(body)
            ctx.clip()
            ctx.setStrokeColor(color(paint))
            ctx.setLineWidth(length * 0.013)
            ctx.move(to: p(px, 0.23)); ctx.addLine(to: p(px - 0.012, 0.36))
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Lamps: headlight chalk, taillight brake.
        let nose = bodies[shape][bodies[shape].count - 2]
        ctx.setFillColor(color(0xF3F1EC))
        ctx.addPath(CGPath(roundedRect: CGRect(origin: p(nose.0 - 0.055, nose.1 + 0.002), size: CGSize(width: length * 0.05, height: length * 0.02)),
                           cornerWidth: length * 0.008, cornerHeight: length * 0.008, transform: nil))
        ctx.fillPath()
        let tail = bodies[shape][1]
        ctx.setFillColor(color(0xFF4B3A))
        ctx.fill(CGRect(origin: p(tail.0, tail.1 - 0.008), size: CGSize(width: length * 0.026, height: length * 0.026)))

        // Wheels: tyre, five-spoke rim, hub.
        for wheel in wheels {
            disc(wheel, wheelR, color(0x0B0B0C))
            disc(wheel, wheelR * 0.68, color(0x8E8C88))
            disc(wheel, wheelR * 0.54, color(0x232325))
            ctx.setStrokeColor(color(0x8E8C88))
            ctx.setLineWidth(length * wheelR * 0.16)
            ctx.setLineCap(.round)
            for i in 0..<5 {
                let t = CGFloat(i) * 2 * .pi / 5 + CGFloat(seed % 7) * 0.3
                ctx.move(to: wheel)
                ctx.addLine(to: CGPoint(x: wheel.x + cos(t) * wheelR * 0.56 * length, y: wheel.y + sin(t) * wheelR * 0.56 * length))
            }
            ctx.strokePath()
            disc(wheel, wheelR * 0.14, color(0x8E8C88))
        }
    }
}
