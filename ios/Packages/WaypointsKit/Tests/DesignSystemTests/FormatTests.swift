import Foundation
import Testing
@testable import DesignSystem

@Suite struct FormatTests {
    @Test func money() {
        #expect(Format.money(cents: 129_900) == "$1,299")
        #expect(Format.money(cents: 0) == "$0")
    }

    @Test func delta() {
        #expect(Format.delta(1.24, fractionDigits: 1) == "+1.2")
        #expect(Format.delta(-0.4, fractionDigits: 1) == "-0.4")
        #expect(Format.delta(0) == "0")
    }

    @Test func range() {
        #expect(Format.range(8.4...9.1, fractionDigits: 1) == "8.4–9.1")
    }
}
