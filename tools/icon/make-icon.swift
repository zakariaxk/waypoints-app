#!/usr/bin/env swift
// CMP-6: draws the 1024 px app icon from the design tokens (docs/PLAN.md 9.2) and writes it
// into ios/App/Assets.xcassets/AppIcon.appiconset. No dependencies beyond the macOS SDK.
//
//     swift tools/icon/make-icon.swift            (from the repository root)
//
// The mark is your own map marker read as a gauge (plan 9.1, 9.8): a top-down coupe in chalk,
// nose up and turned onto a heading, inside the sodium ring, with a dial of tick marks around it
// on graphite. Flat fills only: no gradients, no shadows, no alpha (App Store icons are opaque).

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconSet = root.appending(path: "ios/App/Assets.xcassets/AppIcon.appiconset")
let fileName = "AppIcon-1024.png"

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}
let asphalt = color(0x0D0D0E)
let tarmac = color(0x161617)
let seam = color(0x37373B)
let gravel = color(0x94928D)
let sodium = color(0xFFB224)
let chalk = color(0xF3F1EC)

guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
    fatalError("Could not create the drawing context.")
}
// Draw in top-left coordinates.
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

ctx.setFillColor(tarmac)
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

let centre = CGPoint(x: 512, y: 512)

// The dial: 41 ticks over a 270° sweep, every fifth one long and in gravel, open at the bottom
// like a speedometer face.
for i in 0...40 {
    let a = CGFloat.pi * 0.75 + CGFloat(i) / 40 * CGFloat.pi * 1.5
    let major = i % 5 == 0
    let outer: CGFloat = 430
    let inner: CGFloat = major ? 372 : 398
    ctx.move(to: CGPoint(x: centre.x + cos(a) * inner, y: centre.y + sin(a) * inner))
    ctx.addLine(to: CGPoint(x: centre.x + cos(a) * outer, y: centre.y + sin(a) * outer))
    ctx.setStrokeColor(major ? gravel : seam)
    ctx.setLineWidth(major ? 18 : 10)
    ctx.setLineCap(.round)
    ctx.strokePath()
}

// The ring: your marker's sodium ring around an asphalt disc.
let ring: CGFloat = 300
ctx.setFillColor(asphalt)
ctx.fillEllipse(in: CGRect(x: centre.x - ring, y: centre.y - ring, width: ring * 2, height: ring * 2))
ctx.setStrokeColor(sodium)
ctx.setLineWidth(44)
ctx.strokeEllipse(in: CGRect(x: centre.x - ring, y: centre.y - ring, width: ring * 2, height: ring * 2))

// A top-down coupe on the silhouettes' 24-unit grid (DesignSystem/MapIcons), drawn with fewer
// knots than the map icon so the outline stays smooth at 1024 px, and with its glass cut out in
// asphalt so it reads as a car at every icon size. Turned 30° onto a heading.
let unit: CGFloat = 22
let half: CGFloat = 19 / 2
let right: [(CGFloat, CGFloat)] = [(2.3, 0), (4.4, 0.9), (5.3, 4.2), (4.85, 9.6), (5.35, 14.6), (4.9, 18.2), (2.6, 19)]
func spline(_ points: [CGPoint]) -> CGMutablePath {
    let path = CGMutablePath()
    let n = points.count
    path.move(to: points[0])
    for i in 0..<n {
        let p0 = points[(i - 1 + n) % n], p1 = points[i], p2 = points[(i + 1) % n], p3 = points[(i + 2) % n]
        path.addCurve(to: p2, control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                      control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
    }
    path.closeSubpath()
    return path
}
let car = spline(right.map { CGPoint(x: $0.0, y: $0.1 - half) } + right.reversed().map { CGPoint(x: -$0.0, y: $0.1 - half) })
func quad(_ pts: [(CGFloat, CGFloat)]) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: pts.map { CGPoint(x: $0.0, y: $0.1 - half) })
    path.closeSubpath()
    return path
}
// Windscreen and rear window.
let glass = CGMutablePath()
glass.addPath(quad([(-3.9, 6.4), (3.9, 6.4), (3.2, 8.9), (-3.2, 8.9)]))
glass.addPath(quad([(-3.2, 13.4), (3.2, 13.4), (3.7, 15.1), (-3.7, 15.1)]))
var place = CGAffineTransform(translationX: centre.x, y: centre.y).rotated(by: .pi / 6).scaledBy(x: unit, y: unit)
let placed = car.copy(using: &place)!
// The asphalt keyline, then the chalk body.
ctx.addPath(placed)
ctx.setStrokeColor(asphalt)
ctx.setLineWidth(28)
ctx.setLineJoin(.round)
ctx.strokePath()
ctx.addPath(placed)
ctx.setFillColor(chalk)
ctx.fillPath()
let placedGlass = glass.copy(using: &place)!
ctx.addPath(placedGlass)
ctx.setFillColor(asphalt)
ctx.fillPath()

guard let image = ctx.makeImage() else { fatalError("Could not render the icon.") }
let out = iconSet.appending(path: fileName)
guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("Could not write \(out.path).")
}
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("Could not write \(out.path).") }

let contents = """
{
  "images" : [
    {
      "filename" : "\(fileName)",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}

"""
try contents.write(to: iconSet.appending(path: "Contents.json"), atomically: true, encoding: .utf8)
print("Wrote \(out.path)")
