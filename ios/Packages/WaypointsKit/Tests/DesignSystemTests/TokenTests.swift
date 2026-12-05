import SwiftUI
import Testing
@testable import DesignSystem

/// WCAG 2.x contrast from the token hex values (plan 9.2).
private func luminance(_ rgb: UInt32) -> Double {
    func linear(_ shift: UInt32) -> Double {
        let v = Double((rgb >> shift) & 0xFF) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
}

private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
    let la = luminance(a), lb = luminance(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
}

@Suite struct ContrastTests {
    static let surfaces = [Palette.asphalt, Palette.tarmac, Palette.concrete, Palette.curb]

    @Test func referenceValues() {
        #expect(abs(contrast(0xFFFFFF, 0x000000) - 21) < 1e-9)
        #expect(contrast(0x777777, 0x777777) == 1)
    }

    @Test func tokensMatchThePlan() {
        let plan: [String: UInt32] = [
            "asphalt": 0x0D0D0E, "tarmac": 0x161617, "concrete": 0x202022, "curb": 0x2B2B2E, "seam": 0x37373B,
            "chalk": 0xF3F1EC, "dust": 0xA8A6A0, "gravel": 0x94928D, "sodium": 0xFFB224, "sodiumDim": 0x3A2A0A,
            "brake": 0xFF4B3A, "go": 0x34D17C, "xenon": 0xBFE2FF,
        ]
        #expect(Dictionary(uniqueKeysWithValues: Palette.all.map { ($0.name, $0.rgb) }) == plan)
        #expect(Palette.gravel.hex == "#94928D")
    }

    /// Text tokens on every surface: 4.5:1, normal and Increase Contrast.
    @Test(arguments: [Palette.chalk, Palette.dust, Palette.gravel, Palette.sodium, Palette.go, Palette.xenon])
    func textOnSurfaces(_ text: ColorToken) {
        for bg in Self.surfaces {
            #expect(contrast(text.rgb, bg.rgb) >= 4.5, "\(text.name) on \(bg.name)")
            if let hc = text.highContrast { #expect(contrast(hc, bg.rgb) >= contrast(text.rgb, bg.rgb), "\(text.name) HC") }
        }
    }

    /// Error text is read on sheets and inputs; on `curb` brake only ever marks a glyph.
    @Test func brake() {
        for bg in [Palette.asphalt, Palette.tarmac, Palette.concrete] {
            #expect(contrast(Palette.brake.rgb, bg.rgb) >= 4.5, "\(bg.name)")
        }
        for bg in Self.surfaces { #expect(contrast(Palette.brake.highContrast!, bg.rgb) >= 4.5, "HC \(bg.name)") }
    }

    /// State colors as glyphs and shapes: 3:1 on every surface.
    @Test(arguments: [Palette.sodium, Palette.brake, Palette.go, Palette.xenon, Palette.chalk, Palette.dust, Palette.gravel])
    func glyphsOnSurfaces(_ glyph: ColorToken) {
        for bg in Self.surfaces { #expect(contrast(glyph.rgb, bg.rgb) >= 3, "\(glyph.name) on \(bg.name)") }
    }

    @Test func accentPairs() {
        // Text on sodium fills is asphalt; sodium text on its tinted fill.
        #expect(contrast(Palette.asphalt.rgb, Palette.sodium.rgb) >= 4.5)
        #expect(contrast(Palette.sodium.rgb, Palette.sodiumDim.rgb) >= 4.5)
        #expect(contrast(Palette.chalk.rgb, Palette.sodiumDim.rgb) >= 4.5)
    }
}

@Suite struct TokenTests {
    @Test func typeScaleMatchesPlan() {
        let plan: [TypeToken: CGFloat] = [.display: 28, .title: 20, .label: 11, .body: 17, .bodyStrong: 17, .sub: 15, .foot: 13,
                                          .readoutXL: 56, .readoutL: 32, .readoutM: 17, .readoutS: 12]
        for t in TypeToken.allCases { #expect(t.size == plan[t], "\(t)") }
        #expect(abs(TypeToken.label.tracking - 0.66) < 1e-9)
        #expect(TypeToken.allCases.filter { $0.tracking != 0 } == [.label])
        #expect(TypeToken.allCases.filter(\.isUppercase) == [.label])
        #expect(TypeToken.allCases.filter(\.isReadout) == [.readoutXL, .readoutL, .readoutM, .readoutS])
    }

    @Test func readoutFaceIsBundled() {
        #expect(ReadoutFace.postScriptName != nil)
    }

    @Test func concentricRadius() {
        #expect(Radius.inner(of: Radius.r20, padding: Space.s8) == 12)
        #expect(Radius.inner(of: Radius.r6, padding: Space.s8) == 0)
    }

    @Test func paintHex() {
        #expect(Color(paintHex: "#B11226") != nil && Color(paintHex: "b11226") != nil)
        #expect(Color(paintHex: "#B1122") == nil && Color(paintHex: "#B112266") == nil && Color(paintHex: "") == nil)
        #expect(Color(paintHex: "#GGGGGG") == nil)
        // Int parsing accepts a sign; a color string does not.
        #expect(Color(paintHex: "+FFFFF") == nil && Color(paintHex: "#-FFFFF") == nil)
    }
}
