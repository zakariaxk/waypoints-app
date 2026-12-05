import CoreImage
import SwiftUI
import Testing
import UIKit
@testable import DesignSystem

@Suite struct QRCodeTests {
    /// The rendered code, made scannable again: opaque modules become black on white, scaled up
    /// with nearest-neighbour sampling, then read back by Core Image's QR detector.
    private func decode(_ payload: String) throws -> String? {
        let modules = try #require(QRCodeView.render(payload))
        let field = CIImage(cgImage: modules)
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: modules.width, height: modules.height)))
            .applyingFilter("CIColorInvert")
            .samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        // A white quiet zone around it.
        let page = field.transformed(by: CGAffineTransform(translationX: 48, y: 48))
            .composited(over: CIImage(color: .white).cropped(to: field.extent.insetBy(dx: -48, dy: -48).offsetBy(dx: 48, dy: 48)))
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: CIContext(), options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        return (detector.features(in: page).first as? CIQRCodeFeature)?.messageString
    }

    @Test(arguments: [
        "HELLO",
        "waypoints://profile/6f1c2a52-8d0e-4c43-9a51-3b8f6d1e2c77",
        "https://zakariaxk.github.io/invite/team/K7Q2ZP",
        "Café · 12.5 hp",   // UTF-8 round trip
    ])
    func rendersADecodableCode(_ payload: String) throws {
        #expect(try decode(payload) == payload)
    }

    @Test func modulesAreOpaqueOnATransparentField() throws {
        let image = try #require(QRCodeView.render("HELLO"))
        #expect(image.width == image.height)
        // Version 1 is 21 modules; the generator adds a quiet zone of its own.
        #expect(image.width >= 21 && image.width <= 21 + 2 * 4)
        let w = image.width
        var pixels = [UInt8](repeating: 0, count: w * w * 4)
        let ctx = try #require(CGContext(data: &pixels, width: w, height: w, bitsPerComponent: 8, bytesPerRow: w * 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: w))
        let alphas = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
        // Only fully opaque modules and fully clear background.
        #expect(Set(alphas).isSubset(of: [0, 255]))
        // The corner of the quiet zone is clear; dark modules make up a real share of the code.
        #expect(alphas[0] == 0)
        let dark = alphas.filter { $0 == 255 }.count
        #expect(dark > w * w / 5 && dark < w * w * 3 / 4)
    }

    @Test func longerPayloadsGrowTheCode() throws {
        let short = try #require(QRCodeView.render("A"))
        let long = try #require(QRCodeView.render(String(repeating: "waypoints", count: 20)))
        #expect(long.width > short.width)
    }
}

@Suite struct AvatarTests {
    @Test(arguments: [
        ("Maya Okafor", "MO"),
        ("maya okafor", "MO"),
        ("Dev Patel Junior", "DP"),
        ("@maya.gt", "M"),
        ("  Jae   Kim ", "JK"),
        ("Maya & Jae", "MJ"),
        ("Ólafur Arnalds", "ÓA"),
        ("", ""),
        ("🙂", ""),
    ])
    func initials(_ name: String, _ expected: String) {
        #expect(Avatar.initials(name) == expected)
    }
}

@Suite struct ReadoutTests {
    private func runs(_ s: String) -> [String] {
        Text.readoutRuns(s).map { $0.tight ? "[\($0.text)]" : $0.text }
    }

    /// B612 Mono draws punctuation at the left of a full cell; each one must be its own tight
    /// run so the kern pulls the next digit in ("12.5", never "12. 5").
    @Test func punctuationIsKernedAlone() {
        #expect(runs("12.5") == ["12", "[.]", "5"])
        #expect(runs("8:00") == ["8", "[:]", "00"])
        #expect(runs("$1,299") == ["$1", "[,]", "299"])
        #expect(runs("2019 · 486") == ["2019 ", "[·]", " 486"])
        #expect(runs("486") == ["486"])
        #expect(runs("1.2.3") == ["1", "[.]", "2", "[.]", "3"])
        #expect(runs(".5") == ["[.]", "5"])
        #expect(runs("") == [])
    }

    /// The bug itself: rendered, "12.5" must be clearly narrower than four monospace cells.
    @MainActor @Test func decimalPointDoesNotLeaveAGap() throws {
        let token = TypeToken.readoutL
        func width(_ text: Text) throws -> CGFloat {
            let renderer = ImageRenderer(content: text.fixedSize())
            return try #require(renderer.uiImage).size.width
        }
        let kerned = try width(Text(readout: "12.5", token: token))
        let plain = try width(Text(verbatim: "12.5").font(token.font))
        let digits = try width(Text(verbatim: "125").font(token.font))
        #expect(kerned < plain - token.size * 0.2)
        #expect(kerned > digits)
    }
}

@Suite struct ButtonTests {
    @Test func filledButtonColours() {
        #expect(FilledButtonKind.primary.fill(enabled: true) == .sodium)
        #expect(FilledButtonKind.primary.label(enabled: true) == .asphalt)   // never white on sodium
        #expect(FilledButtonKind.secondary.fill(enabled: true) == .concrete)
        #expect(FilledButtonKind.secondary.label(enabled: true) == .chalk)
        #expect(FilledButtonKind.destructive.fill(enabled: true) == .concrete)
        #expect(FilledButtonKind.destructive.label(enabled: true) == .brake)
        for kind in [FilledButtonKind.primary, .secondary, .destructive] {
            #expect(kind.fill(enabled: false) == .curb)
            #expect(kind.label(enabled: false) == .gravel)
        }
    }
}
