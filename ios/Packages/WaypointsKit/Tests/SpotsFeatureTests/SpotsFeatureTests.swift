import CoreGraphics
import Testing
import UIKit
@testable import SpotsFeature

@MainActor
@Suite struct PlateBlurTests {
    /// A 200x100 image: left half black, right half white, one pixel column of noise.
    private func image() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100), format: format).image { ctx in
            UIColor.black.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            UIColor.white.setFill(); ctx.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
            for y in stride(from: 0, to: 100, by: 2) {
                UIColor.white.setFill(); ctx.fill(CGRect(x: 40, y: y, width: 1, height: 1))
            }
        }
    }

    private func pixel(_ img: UIImage, _ x: Int, _ y: Int) -> UInt8 {
        let cg = img.cgImage!
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: -x, y: y - cg.height + 1, width: cg.width, height: cg.height))
        return px[0]
    }

    @Test func noBoxesLeavesTheImageAlone() {
        let img = image()
        #expect(PlateBlur.apply([], to: img).size == img.size)
    }

    @Test func boxBlursInsideOnly() {
        let img = image()
        // A box over the noise column (top-left origin, normalized).
        let out = PlateBlur.apply([BlurBox(rect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.5))], to: img)
        #expect(out.size == img.size)
        #expect(out !== img)
        // Outside the box the halves stay pure.
        #expect(pixel(out, 150, 90) > 240)
        #expect(pixel(out, 5, 95) < 15)
        // Inside the box the alternating white/black noise is pixellated into flat blocks:
        // neighbouring rows that differed now match (one pair may straddle a block edge).
        #expect(pixel(img, 40, 30) != pixel(img, 40, 31))
        #expect(pixel(out, 40, 30) == pixel(out, 40, 31) || pixel(out, 40, 34) == pixel(out, 40, 35))
    }

    @Test func uprightKeepsUpImages() {
        let img = image()
        #expect(PlateBlur.upright(img) === img)
        let rotated = UIImage(cgImage: img.cgImage!, scale: 1, orientation: .right)
        let up = PlateBlur.upright(rotated)
        #expect(up.imageOrientation == .up)
        #expect(up.size == CGSize(width: 100, height: 200))
    }

    @Test func pickedLabelReadsYearMakeModel() {
        #expect(SpotFlow.PickedModel(make: "Porsche", model: "911", id: 1, year: 1995).label == "1995 Porsche 911")
        #expect(SpotFlow.PickedModel(make: "Mazda", model: "MX-5", id: 2, year: nil).label == "Mazda MX-5")
    }

    @Test func spotActionOpensTheSpotRoute() {
        #expect(SpotAction().title == "Spot a car")
        #expect(SpotAction().id == "spot")
    }
}
