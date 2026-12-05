import Foundation
import Testing
@testable import DesignSystem

// The simulator runs en_US; Format follows the device locale.
@Suite struct FormatTests {
    @Test func money() {
        #expect(Format.money(cents: 129_900) == "$1,299")
        #expect(Format.money(cents: 0) == "$0")
        #expect(Format.money(cents: 99) == "$1")
        #expect(Format.money(cents: 49) == "$0")
        // Halves round away from zero, not to even.
        #expect(Format.money(cents: 129_850) == "$1,299")
        #expect(Format.money(cents: 129_950) == "$1,300")
        #expect(Format.money(cents: -129_900) == "-$1,299")
        #expect(Format.money(cents: 1_000_000_00) == "$1,000,000")
    }

    @Test func number() {
        #expect(Format.number(1234.5) == "1,235")
        #expect(Format.number(12.25, fractionDigits: 1) == "12.3")
        #expect(Format.number(2.5) == "3")
        #expect(Format.number(-2.5) == "-3")
        #expect(Format.number(3, fractionDigits: 2) == "3.00")
        // Never "-0" for a value that rounds to zero.
        #expect(Format.number(-0.4) == "0")
        #expect(Format.number(-0.04, fractionDigits: 1) == "0.0")
        #expect(Format.number(-0.0) == "0")
    }

    @Test func delta() {
        #expect(Format.delta(1.24, fractionDigits: 1) == "+1.2")
        #expect(Format.delta(-0.4, fractionDigits: 1) == "-0.4")
        #expect(Format.delta(0) == "0")
        #expect(Format.delta(0.04, fractionDigits: 1) == "0.0")
        #expect(Format.delta(-0.04, fractionDigits: 1) == "0.0")
        #expect(Format.delta(0.4) == "0")
        #expect(Format.delta(0.5) == "+1")
        #expect(Format.delta(-1500) == "-1,500")
    }

    @Test func range() {
        #expect(Format.range(8.4...9.1, fractionDigits: 1) == "8.4–9.1")
        #expect(Format.range(400...400) == "400–400")
        #expect(Format.range(-0.2...0.2, fractionDigits: 0) == "0–0")
    }
}
